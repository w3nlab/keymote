import XCTest
@testable import KeymoteASR

final class RecognitionTests: XCTestCase {
    func testSimplifiedTranscript() {
        let input = "錄音測試，請開啟 Metal 和 API。https://example.com/測試 `變數`"
        XCTAssertEqual(RecognitionResult(text: input, device: "CPU").text,
                       "录音测试，请开启 Metal 和 API。https://example.com/測試 `變數`")
        XCTAssertEqual(ChineseTranscript.simplified("今日は電車です"), "今日は電車です")
    }

    func testRetiredQ4SettingsMigrateToQ5() throws {
        let legacy = Data(#"{"model":"q4","local":true,"metal":false,"preload":false,"beam":3,"previewIntervalMS":300}"#.utf8)
        let settings = try JSONDecoder().decode(RecognitionSettings.self, from: legacy)
        XCTAssertEqual(settings.model, .q5)
        XCTAssertTrue(settings.local)
        XCTAssertFalse(settings.metal)
        XCTAssertFalse(settings.preload)
        XCTAssertEqual(settings.beam, 3)
        XCTAssertEqual(settings.previewIntervalMS, 300)
        XCTAssertNil(ASRModel(rawValue: "q4"))
        XCTAssertEqual(try JSONEncoder().encode(settings.model), Data(#""q5""#.utf8))
    }

    func testCatalog() throws {
        XCTAssertEqual(ASRModel.allCases, [.q5, .sense, .tiny])
        XCTAssertEqual(ASRModel.allCases.map(\.size),[593751680,239549735,39185302])
        XCTAssertEqual(ASRModel.allCases.filter(\.supportsMetal),[.q5])
        XCTAssertEqual(ASRModel.tiny.language(nil),"zh-Hans")
        XCTAssertEqual(ASRModel.sense.language(nil),"auto")
        for part in ASRModel.allCases.flatMap(\.files) {
            XCTAssertEqual(part.digest.count,64)
            XCTAssertEqual(part.url.scheme,"https")
        }
    }

    func testInvalidAudioAndIntegrity() throws {
        XCTAssertThrowsError(try AudioConverter.pcm(Data([0,1,2])))
        let file = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        try Data("abc".utf8).write(to:file)
        let part = ModelFile("tiny",3,"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","https://example.com/model")
        try part.validate(file)
        try Data("abd".utf8).write(to:file)
        XCTAssertThrowsError(try part.validate(file))
    }

    func testDeleteOnlySelectedModelAndItsSidecars() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = ModelStore(root: root)
        for model in [ASRModel.sense, .tiny] {
            try fm.createDirectory(at: store.directory(model), withIntermediateDirectories: true)
            for part in model.files {
                try Data([1]).write(to: store.directory(model).appending(path: part.name))
            }
        }
        let extra = store.directory(.sense).appending(path: "notes.txt")
        try Data([2]).write(to: extra)
        try store.remove(.sense)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.directory(.sense).path), ["notes.txt"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.directory(.tiny).path).count, 2)
        try store.remove(.tiny)
        XCTAssertFalse(fm.fileExists(atPath: store.directory(.tiny).path))
        try store.remove(.tiny)
    }

    func testRejectIncompletePackage() throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = ModelStore(root: temp)
        XCTAssertThrowsError(try store.install(.sense, from:temp))
        XCTAssertFalse(store.installed(.sense))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:temp.path).isEmpty)
    }

    func testLocalCorpus() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["ASR_CORPUS"], let helpers = env["ASR_HELPERS"] else {
            throw XCTSkip("Set ASR_CORPUS and ASR_HELPERS for the native regression suite")
        }
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = ModelStore(root:temp)
        let runtime = RuntimeManager(store:store, helpers:URL(filePath:helpers))
        let root = URL(filePath:path, directoryHint:.isDirectory)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        let inputs = try (0..<3).flatMap { v in
            try ((v == 2 ? 2 : 0)..<14).map { i in
                try AudioConverter.pcm(Data(contentsOf:root.appending(path:"\(v)-\(i).wav")))
            }
        }
        XCTAssertEqual(inputs.count,40)
        for model in ASRModel.allCases {
            try store.install(model,from:model == .tiny ? root : root.appending(path:"compare",directoryHint:.isDirectory))
            XCTAssertThrowsError(try store.install(model,from:temp))
            XCTAssertTrue(store.installed(model))
            var options = RecognitionSettings()
            options.local = true
            options.model = model
            var seconds = 0.0, nonempty = 0
            for (i,pcm) in inputs.enumerated() {
                let r = try await runtime.run(options,language:"zh",pcm:pcm)
                seconds += r.inference
                if !r.text.isEmpty { nonempty += 1 }
                if i == 9 {
                    print(model,r.device,r.text)
                    if model.supportsMetal { XCTAssertTrue(r.text.lowercased().contains("docker")) }
                    if env["ASR_METAL"] == "1" && model.supportsMetal { XCTAssertEqual(r.device,"Metal") }
                }
            }
            print(model,nonempty,seconds)
            XCTAssertGreaterThan(nonempty,30)
            if model == .q5 {
                options.metal = false
                let cpu = try await runtime.run(options,language:"zh",pcm:inputs[9])
                XCTAssertEqual(cpu.device, "CPU")
                XCTAssertTrue(cpu.text.lowercased().contains("docker"))
            }
            await runtime.unload()
            try store.remove(model)
        }
    }
}
