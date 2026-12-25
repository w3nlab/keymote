// Optional on-device model for the macOS server smoke test. No networking or tools.
import Foundation
import FoundationModels

@main
enum LocalPlanner {
    static func main() async {
        guard #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable else { exit(69) }
        guard let request = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8),
            !request.isEmpty
        else { exit(64) }
        do {
            let session = LanguageModelSession(
                instructions: """
                    You plan small software changes. Give three short numbered steps with a concrete
                    acceptance check, in the language of the request. Return only the plan.
                    Do not claim execution, ask for credentials or add unrelated requirements.
                    """)
            #if compiler(>=6.4)
                let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 500)
            #else
                let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 500)
            #endif
            var previous = ""
            for try await snapshot in session.streamResponse(to: request, options: options) {
                let content = snapshot.content
                guard content.hasPrefix(previous) else { exit(65) }
                guard content != previous else { continue }
                var line = try JSONEncoder().encode(String(content.dropFirst(previous.count)))
                line.append(10)
                try FileHandle.standardOutput.write(contentsOf: line)
                previous = content
            }
            guard !previous.isEmpty else { exit(65) }
        } catch {
            // Do not put the request or a partial response in system logs.
            exit(70)
        }
    }
}
