import Testing
import SwiftUI
@testable import KeymoteDotMatrix
@testable import SriVibe

@Test func matrixPatternsAreBoundedAndRespectReduceMotion() {
    #expect(DotMatrixState.allCases.count == 20)
    for state in DotMatrixState.allCases {
        func frame(_ time: Double, reduced: Bool = false) -> [Double] {
            (0..<25).map { state.brightness($0, at: time, levels: [], reduced: reduced) }
        }
        let frames = (0..<30).map { frame(Double($0) / 30) }
        #expect(frames.joined().allSatisfy { (0...1).contains($0) })
        #expect((frames.first != frames.last) == state.animates)
        #expect(frame(0, reduced: true) == frame(0.3, reduced: true))
    }
}

@Test func matrixDirectionAndAudioResponse() {
    func intensity(_ state: DotMatrixState, _ index: Int, _ time: Double = 0) -> Double {
        state.brightness(index, at: time, levels: [], reduced: false)
    }
    #expect(intensity(.thinking, 1) == intensity(.thinking, 5))
    #expect(intensity(.searching, 0) == intensity(.searching, 20))
    #expect(intensity(.searching, 1, 0.12) > intensity(.searching, 0, 0.12))
    #expect(intensity(.connecting, 12) > intensity(.connecting, 0))
    #expect(intensity(.streaming, 5, 0.12) > intensity(.streaming, 0, 0.12))
    let levels = [0.0, 0.4, 1, 0.4, 0]
    let columns = (0..<5).map { DotMatrixState.listening.brightness($0, at: 0, levels: levels, reduced: false) }
    #expect(columns[2] > columns[1] && columns[1] > columns[0])
}

@Test @MainActor func voiceMatrixTracksSessionAndSearchWithoutParsingTitles() {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    hud.show(.preparing, "…")
    #expect(hud.indicator == .connecting)
    hud.show(.recording, "…")
    #expect(hud.levels.count == 24)
    hud.show(.recognizing, "…")
    #expect(hud.indicator == .loading)
    hud.show(.processing, "…", searching: true)
    #expect(hud.indicator == .searching)
    hud.show(.processing, "…")
    #expect(hud.indicator == .thinking)
    hud.show(.inserting, "…")
    #expect(hud.indicator == .streaming)
    hud.show(.completed, "…")
    #expect(hud.indicator == .success)
    hud.show(.noSpeech, "未识别到内容")
    #expect(hud.indicator == .warning && hud.panel.frame.height == 32)
    hud.show(.cancelled, "已取消")
    #expect(hud.indicator == .idle && !hud.panel.isVisible && hud.panel.ignoresMouseEvents)
    hud.show(.failed, "…")
    #expect(hud.indicator == .error)
}

@Test func matrixPaletteAndLoadingRing() {
    let states: [DotMatrixState] = [.connecting, .listening, .loading, .thinking, .searching,
                                    .streaming, .waiting, .success, .error]
    #expect(Set(states.map(\.tint)).count == states.count)
    #expect(DotMatrixState.highlight(0.2) == 0)
    #expect(DotMatrixState.highlight(0.9) < DotMatrixState.highlight(1))
    func light(_ i: Int, _ t: Double) -> Double {
        DotMatrixState.loading.brightness(i, at: t, levels: [], reduced: false)
    }
    #expect(light(14, 0) > light(22, 0))
    #expect(light(14, 0.3125) < light(22, 0.3125))
    #expect(light(12, 0) == light(12, 0.3125))
}
