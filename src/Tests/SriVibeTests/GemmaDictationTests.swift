import Foundation
import KeymoteASR
import SriVibeCore
import Testing
@testable import SriVibe

@Test func gemmaSoftwareVersions() throws {
    let source = "明天八点四十分检查 MySQL 八点四的镜像，不要下载"
    let request = TextProcessingRequest(mode: .dictate, transcript: source, targetLanguage: nil,
        selectedText: nil, style: .terminal, subject: false, dictionary: [])
    let normalized = "明天八点四十分检查 MySQL 8.4的镜像，不要下载"
    #expect(LocalTextProcessor.normalizeVersions(source) == normalized)
    #expect(LocalTextProcessor.normalizeVersions("Redis 七点零二版本") == "Redis 7.02版本")
    #expect(LocalTextProcessor.normalizeVersions("Microsoft 八最新的镜像") == "Microsoft 8最新的镜像")
    #expect(LocalTextProcessor.safe(normalized, request: request, model: .gemma4))
    for wrong in ["明天八点四十分检查 MySQL 8.5 的镜像，不要下载",
                  "明天八点四十分检查 MySQL 8 的镜像。\n4. 不要下载",
                  "明天九点四十分检查 MySQL 8.4 的镜像，不要下载",
                  "明天八点四十分检查 MySQL 8.4 的镜像，下载"] {
        #expect(!LocalTextProcessor.safe(wrong, request: request, model: .gemma4))
    }
    let gemma = try LocalTextProcessor.prompt(request, model: .gemma4)
    #expect(gemma.contains(normalized))
    #expect(try LocalTextProcessor.prompt(request, model: .qwen8).contains(source))
}

@Test func gemmaLocalAliasesStayLocal() throws {
    let request = TextProcessingRequest(mode: .dictate, transcript: "第一打开管理工具第二查找测试镜像",
        targetLanguage: nil, selectedText: nil, style: .general, subject: false, dictionary: [])
    var entry = DictionaryEntry()
    entry.term = "LocalTool"
    entry.aliases = "管理工具"
    entry.cloud = false
    let prompt = try LocalTextProcessor.prompt(request, model: .gemma4, localTerms: [entry])
    #expect(prompt.contains("LocalTool"))
    #expect(try !PromptBuilder.input(request).contains("LocalTool"))
    var conflict = entry
    conflict.term = "OtherTool"
    let ambiguous = try LocalTextProcessor.prompt(request, model: .gemma4, localTerms: [entry, conflict])
    #expect(!ambiguous.contains("LocalTool") && !ambiguous.contains("OtherTool"))
    entry.enabled = false
    #expect(try !LocalTextProcessor.prompt(request, model: .gemma4, localTerms: [entry]).contains("LocalTool"))
}

// Opt-in offline check against installed weights. Use a synthetic WAV only.
@Test @MainActor func gemmaTechnicalDictation() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["KEYMOTE_DICTATION_HELPERS"] else { return }
    let helpers = URL(fileURLWithPath: path)
    let runtime = LanguageRuntime(executable: helpers.appending(path: "keymote-language"))
    defer { runtime.unload() }
    var settings = VoiceConfiguration()
    settings.localPolishingModel = .gemma4
    var samples = [
        "MySQL 8.4的镜像下载",
        "一，打开 Docker 管理器\n二，看一下 MySQL 官方的镜像\n三，寻找 MySQL 八点四最新的镜像\n四，将它下载",
        "现在按以下操作步骤操作第一打开DOCKER管理器第二看一下MySQL官方的镜像第三找到MySQL 8.4最新的镜像第四将它下载",
        "一，打开 Docker 管理器\n二，看一下 Microsoft 官方的镜像\n三，寻找 Microsoft 八最新的镜像\n四，将它下载",
        "第一打开盗卡管理器第二寻找美色口官方镜像第三检查美色口八点四的镜像第四下载该镜像",
        "明天上午八点四十分检查 MySQL 8.4 的镜像，不要下载",
        "第一打开 Docker 管理器第二找到 Redis 7.2 的镜像第三下载这个镜像"
    ]
    let withTerms = samples.count
    samples.append(samples[4])
    let audioStart = samples.count
    if let wav = env["KEYMOTE_DICTATION_WAV"] {
        let asr = RuntimeManager(helpers: helpers)
        var options = RecognitionSettings()
        options.local = true
        options.model = .q5
        let pcm = try AudioConverter.pcm(Data(contentsOf: URL(fileURLWithPath: wav)))
        for keywords in [[], ["Docker", "MySQL"]] {
            let result = try await asr.run(options, language: "zh", pcm: pcm, keywords: keywords)
            samples.append(result.text)
        }
        await asr.unload()
    }
    for (i, source) in samples.enumerated() {
        var terms: [DictionaryEntry] = []
        if i == withTerms {
            for (term, alias) in [("Docker 管理器", "盗卡管理器"), ("MySQL", "美色口")] {
                var entry = DictionaryEntry()
                entry.cloud = false
                entry.term = term
                entry.aliases = alias
                terms.append(entry)
            }
        }
        let request = TextProcessingRequest(mode: .dictate, transcript: source, targetLanguage: nil,
            selectedText: nil, style: .terminal, subject: false, dictionary: [])
        let prompt = try LocalTextProcessor.prompt(request, model: .gemma4, localTerms: terms)
        let result = try await runtime.run(settings, prompt: prompt)
        let text = try #require(result.text)
        let safe = LocalTextProcessor.safe(text, request: request, model: .gemma4)
        #expect(safe)
        #expect(!VoiceLanguageGuard.changedLanguage(text, request: request))
        if i == 1 || i == 2 || i >= audioStart {
            #expect(text.contains("Docker") && text.contains("MySQL 8.4"))
            #expect(text.matches(of: /(?:^|\n)[1-4]\.\h/).count == 4)
        }
        if i == 3 {
            #expect(text.contains("Microsoft") && !text.contains("8.4"))
        }
        if i == withTerms {
            #expect(text.contains("Docker") && text.contains("管理器") && text.contains("MySQL 8.4"))
        }
        if i == 6 { #expect(text.contains("Redis 7.2")) }
        print("CASE", i, safe, result.elapsed ?? 0, source.debugDescription, "=>", text.debugDescription)
    }
}
