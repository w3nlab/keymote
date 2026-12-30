import Foundation
import SriVibeCore

enum VoiceModelCheck {
    enum CheckError: LocalizedError {
        case noSample
        var errorDescription: String? { "macOS could not synthesize the test phrase. Check the installed English system voices." }
    }

    // Generate a fixed phrase locally. Never send the microphone, dictionary or focused text for a check.
    static func sample(mixed: Bool = false) async throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        for voice in (mixed ? ["Tingting", ""] : ["Samantha", "Alex", ""]) {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent(voice + "check.wav")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = (voice.isEmpty ? [] : ["-v", voice]) + [
                "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", mixed ? "先启动 Docker，然后连接 Redis 和 MySQL。" : "Hello, this is a voice input test."
            ]
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() }
                catch { continuation.resume(throwing: error) }
            }
            if status == 0, let data = try? Data(contentsOf: url), data.count > 3200 { return data }
        }
        throw CheckError.noSample
    }

    static func run(provider: CloudProvider, configuration: CloudProviderConfiguration, audio: Bool,
                    gateway: CloudModelGateway = CloudModelGateway()) async throws -> String {
        guard configuration.isEnabled, configuration.encryptedAPIKey != nil else { throw CloudModelError.notConfigured(provider) }
        if audio {
            let data = try await sample()
            try Task.checkCancellation()
            return try await gateway.transcribe(audio: data, provider: provider, configuration: configuration, languageCode: "en").text
        }
        return try await gateway.generateText("Reply only with OK.", provider: provider, configuration: configuration)
    }
}
