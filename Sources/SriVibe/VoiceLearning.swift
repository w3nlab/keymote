import CryptoKit
import Foundation
import SriVibeCore

struct DictionaryVault {
    var file = URL.applicationSupportDirectory.appending(path: "Keymote/Dictionary.enc")
    var key: () throws -> SymmetricKey = { try InstallationKeyStore(account: "voice-dictionary-key").symmetricKey() }

    func read() throws -> [DictionaryEntry] {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        return try JSONDecoder().decode([DictionaryEntry].self, from: AES.GCM.open(box, using: key()))
    }
    func write(_ entries: [DictionaryEntry]) throws {
        guard let data = try AES.GCM.seal(JSONEncoder().encode(entries), using: key()).combined else {
            throw SecretStoreError.encryptionFailed
        }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        guard try read() == entries else { throw SecretStoreError.encryptionFailed }
    }
    func load(_ old: [DictionaryEntry]) throws -> [DictionaryEntry] {
        if FileManager.default.fileExists(atPath: file.path) {
            let entries = try read()
            guard old.isEmpty || entries == old else { throw SecretStoreError.encryptionFailed }
            return entries
        }
        if !old.isEmpty { try write(old) }
        return old
    }
    func digest(_ item: DictionaryEntry) throws -> String {
        let bytes = Data([item.term, item.aliases, item.scope ?? ""].joined(separator: "\u{0}").utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: bytes, using: try key())).base64EncodedString()
    }
}

enum VoiceLearning {
    static func sensitive(_ text: String) -> Bool {
        text.range(
            of:
                #"(?i)https?:|www\.|[\\/@{}<>]|[0-9]{5}|sk-|token|secret|password|api.?key|bearer|密码|密钥|验证码|[A-Za-z0-9_-]{28,}|\+?\d[\d -]{7,}"#,
            options: .regularExpression) != nil || text.contains(Character(UnicodeScalar(96)))
    }
    static func correction(_ old: String, _ new: String) -> DictionaryEntry? {
        guard old != new, max(old.utf16.count, new.utf16.count) <= 512,
            !sensitive(old), !sensitive(new)
        else { return nil }
        guard !old.contains("="), !new.contains("="),
            old.range(of: #"\d"#, options: .regularExpression) == nil,
            new.range(of: #"\d"#, options: .regularExpression) == nil
        else { return nil }
        // Strip only whole unchanged words. Preserve the full spelling around the edit.
        let left = zip(old, new).prefix { $0 == $1 }.count
        var start = old.index(old.startIndex, offsetBy: left)
        while start > old.startIndex {
            let previous = old.index(before: start)
            if !old[previous].isASCII || !old[previous].isLetter { break }
            start = previous
        }
        let prefix = old.distance(from: old.startIndex, to: start)
        let right = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        var suffix = right
        while suffix > 0 {
            let c = old[old.index(old.endIndex, offsetBy: -suffix)]
            if !c.isASCII || !c.isLetter { break }
            suffix -= 1
        }
        let old = String(old.dropFirst(prefix).dropLast(suffix))
        let new = String(new.dropFirst(prefix).dropLast(suffix))
        guard old.wholeMatch(of: /[A-Za-z]+(?: [A-Za-z]+){0,2}/) != nil,
            new.wholeMatch(of: /[A-Za-z]{4,24}/) != nil,
            new.contains(where: \.isUppercase), new.contains(where: \.isLowercase)
        else { return nil }
        let alias = old.lowercased().replacingOccurrences(of: " ", with: "")
        let term = new.lowercased()
        guard
            alias == term
                || (alias.count >= 6 && alias.count == term.count && zip(alias, term).filter({ $0 != $1 }).count == 1)
        else { return nil }
        var item = DictionaryEntry()
        item.term = new
        item.aliases = old
        item.source = "candidate"
        item.cloud = false
        item.updated = Date()
        item.hits = 1
        return item
    }
    static func conflict(_ item: DictionaryEntry, in words: [DictionaryEntry]) -> Bool {
        let keys = Set(item.variants + [item.term])
        return item.term.isEmpty
            || words.contains {
                $0.id != item.id && ($0.scope == nil || item.scope == nil || $0.scope == item.scope)
                    && !keys.isDisjoint(with: $0.variants + [$0.term])
            }
    }
    static func apply(_ text: String, settings: VoiceConfiguration) -> String {
        guard settings.dictionary, !sensitive(text), !text.contains("=") else { return text }
        let words = settings.words.filter { $0.enabled && !$0.pending }
        var aliases = [String: String]()
        var counts = [String: Int]()
        for word in words {
            for token in Set(word.variants + [word.term]) { counts[token, default: 0] += 1 }
        }
        for word in words where word.cloud == false && counts[word.term] == 1 && !sensitive(word.term) {
            for variant in word.variants where counts[variant] == 1 { aliases[variant] = word.term }
        }
        guard !aliases.isEmpty else { return text }
        let names = aliases.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(
            separator: "|")
        guard
            let regex = try? NSRegularExpression(
                pattern: #"(?<![\p{L}\p{M}\d_.-])(?:"# + names + #")(?![\p{L}\p{M}\d_-]|\.\w)"#)
        else { return text }
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            if let term = aliases[result.substring(with: match.range)] {
                result.replaceCharacters(in: match.range, with: term)
            }
        }
        return result as String
    }
    static func spoken(_ text: String) -> DictionaryEntry {
        var item = DictionaryEntry()
        item.cloud = false
        let parts = text.replacingOccurrences(of: #"^标准词是\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[,，]?\s*(常被识别为|别名是|误识别为|alias)\s*"#, with: "|", options: .regularExpression)
            .components(separatedBy: "|").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " 。.,，")) }
        item.term = parts.first ?? ""
        item.aliases = parts.dropFirst().joined(separator: ",")
        return item
    }
}
