import Testing
import Foundation
@testable import SriVibeCore

@Test func mappedDoubleTapWaitsBeforeFiringSingleTap() {
    var engine = ButtonGestureEngine(holdThresholdMilliseconds: 600, doubleTapIntervalMilliseconds: 300)
    let start = Date(timeIntervalSince1970: 10)
    engine.press(.center, at: start)
    #expect(engine.advance(to: start.addingTimeInterval(0.5)).isEmpty)
    #expect(engine.release(.center, at: start.addingTimeInterval(0.51)).isEmpty)
    #expect(engine.advance(to: start.addingTimeInterval(0.82)) == [.perform(.center, .tap)])
}

@Test func doubleTapSuppressesThePendingSingleTap() {
    var engine = ButtonGestureEngine(holdThresholdMilliseconds: 600, doubleTapIntervalMilliseconds: 300)
    let start = Date(timeIntervalSince1970: 10)
    engine.press(.center, at: start)
    #expect(engine.release(.center, at: start.addingTimeInterval(0.05)).isEmpty)
    engine.press(.center, at: start.addingTimeInterval(0.15))
    #expect(engine.release(.center, at: start.addingTimeInterval(0.20)) == [.perform(.center, .doubleTap)])
    #expect(engine.advance(to: start.addingTimeInterval(0.60)).isEmpty)
}

@Test func holdSuppressesTap() {
    var engine = ButtonGestureEngine(holdThresholdMilliseconds: 600)
    let start = Date(timeIntervalSince1970: 10)
    engine.press(.playPause, at: start)
    #expect(engine.advance(to: start.addingTimeInterval(0.6)) == [.perform(.playPause, .hold)])
    #expect(engine.release(.playPause, at: start.addingTimeInterval(0.7)).isEmpty)
}

@Test func cancellationPreventsAStaleHoldOrTap() {
    var engine = ButtonGestureEngine(holdThresholdMilliseconds: 600)
    let start = Date(timeIntervalSince1970: 10)
    engine.press(.playPause, at: start)
    engine.cancelAll()
    #expect(engine.advance(to: start.addingTimeInterval(1)).isEmpty)
    #expect(engine.release(.playPause, at: start.addingTimeInterval(1)).isEmpty)
}

@Test func profileResolutionAndDefaultMappings() {
    #expect(AppProfile.forBundleIdentifier("com.mitchellh.ghostty") == .ghostty)
    #expect(AppProfile.forBundleIdentifier("io.appmakes.otty") == .otty)
    #expect(AppProfile.forBundleIdentifier("com.google.Chrome") == .chrome)
    #expect(AppProfile.forBundleIdentifier("com.microsoft.edgemac") == .edge)
    #expect(AppProfile.forBundleIdentifier("unknown") == .default)
    let config = AppConfiguration()
    #expect(config.holdThresholdMilliseconds == 400)
    #expect(config.doubleTapIntervalMilliseconds == 200)
    #expect(config.mappings[.terminal]?.action(for: .center, gesture: .tap) == .confirm)
    #expect(config.mappings[.default]?.action(for: .back, gesture: .hold) == RemoteAction.none)
    #expect(config.mappings[.chatGPT]?.action(for: .playPause, gesture: .tap) == RemoteAction.none)
    #expect(config.mappings[.chatGPT]?.action(for: .tv, gesture: .hold) == .useDefault)
    #expect(config.mappings[.terminal]?.action(for: .playPause, gesture: .tap) == RemoteAction.none)
    #expect(config.mappings[.terminal]?.action(for: .playPause, gesture: .hold) == RemoteAction.none)
    #expect(config.mappings[.otty]?.action(for: .playPause, gesture: .tap) == RemoteAction.none)
    #expect(config.mappings[.chrome]?.action(for: .up, gesture: .tap) == .arrowUp)
    #expect(config.mappings[.chrome]?.action(for: .playPause, gesture: .tap) == .togglePlayPause)
    #expect(config.mappings[.chrome]?.action(for: .playPause, gesture: .hold) == RemoteAction.none)
    #expect(config.mappings[.default]?.action(for: .mute, gesture: .tap) == .toggleMute)
    #expect(config.mappings[.default]?.action(for: .siri, gesture: .tap) == .toggleVoiceTranscription)
    for profile in AppProfile.allCases {
        for button in RemoteButton.allCases {
            #expect(config.mappings[profile]?.action(for: button, gesture: .doubleTap) == RemoteAction.none)
        }
    }
}

@Test func nonTerminalProfilesRejectTerminalTabActions() {
    var config = AppConfiguration()
    var chatGPT = config.mappings[.chatGPT]!
    chatGPT.set(.nextTerminalTab, for: .center, gesture: .tap)
    config.mappings[.chatGPT] = chatGPT
    #expect(config.normalized().mappings[.chatGPT]?.action(for: .center, gesture: .tap) == RemoteAction.none)
}

@Test func profileCanInheritADefaultBinding() {
    var config = AppConfiguration()
    var chrome = config.mappings[.chrome]!
    chrome.set(.useDefault, for: .tv, gesture: .tap)
    config.mappings[.chrome] = chrome
    #expect(config.mappings[.default]?.action(for: .tv, gesture: .tap) == .launchSelectedApplication)
}

@Test func siriRemoteA2854AdapterMapsOnlyVerifiedHIDUsages() {
    let adapter = AppleSiriRemoteA2854Adapter()
    #expect(adapter.vendorID == 0x004C)
    #expect(adapter.productID == 0x0315)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0x30)) == .power)
    #expect(adapter.button(for: .init(page: 0x01, usage: 0x30)) == nil)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0x42)) == .up)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0x80)) == .center)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0x60)) == .tv)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0x04)) == .siri)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0xE9)) == .volumeUp)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0xEA)) == .volumeDown)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0xE2)) == .mute)
    #expect(adapter.button(for: .init(page: 0x01, usage: 0x86)) == .back)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0xFFFF)) == nil)
}

@Test func cloudVoiceDefaultsToOpenAIAndDisabled() {
    let configuration = AppConfiguration()
    #expect(configuration.smartVoice?.enabled != true)
    #expect(configuration.cloudTranscriptionProvider == .openAI)
    #expect(configuration.normalized().cloudProviders?[.openAI] != nil)
    #expect(CloudProvider.anthropic.supportsTranscription == false)
    #expect(CloudProvider.openRouter.supportsTranscription == true)
}

@Test func mircDescriptorReportDecodesKeyboardArrays() {
    let up = HIDUsage(page: 7, usage: 0x52)
    let down = HIDUsage(page: 7, usage: 0x51)
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [0x52, 0, 0, 0, 0, 0]) == [up])
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [1, 0x52, 0, 0x51, 0, 0, 0]) == [up, down])
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [0, 0, 0, 0, 0, 0]) == [])
    // Captured from the connected MIRC: the key occupies the second array slot.
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [1, 0, 0, 0x28, 0, 0, 0]) == [.init(page: 7, usage: 0x28)])
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [0x52, 0, 0x52, 0, 0, 0]) == [up])
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 6, bytes: [0, 0, 0, 0, 0, 0]) == nil)
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [0x52, 0]) == nil)
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [1, 0, 0, 0, 0, 0]) == nil)
    #expect(XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [0, 1, 0, 0, 0, 0]) == nil)
}

@Test func mircMapsAllVerifiedButtonsAndAllowsCalibrationOverrides() {
    let adapter = XiaomiMIRCAdapter()
    let captured: [(UInt8, RemoteButton)] = [
        (0x52, .up), (0x51, .down), (0x50, .left), (0x4F, .right),
        (0x28, .center), (0xF1, .back), (0x4A, .home), (0x65, .menu),
        (0x80, .volumeUp), (0x81, .volumeDown), (0x3E, .voice), (0x66, .power),
        (0x35, .tv)
    ]
    for (code, expected) in captured {
        let usages = XiaomiMIRCAdapter.keyboardUsages(reportID: 1, bytes: [1, 0, 0, code, 0, 0, 0])
        #expect(usages?.compactMap { adapter.button(for: $0) } == [expected])
    }
    #expect(Set(adapter.effectiveMappings.map(\.button)) == Set(adapter.supportedButtons))
    #expect(adapter.button(for: .init(page: 7, usage: 0xFE)) == nil)
    #expect(adapter.button(for: .init(page: 0x0C, usage: 0x52)) == nil)
    let overridden = XiaomiMIRCAdapter(learnedMappings: [.init(input: .init(page: 7, usage: 0x40), button: .up)])
    #expect(overridden.button(for: .init(page: 7, usage: 0x40)) == .up)
    #expect(overridden.button(for: .init(page: 7, usage: 0x52)) == nil)
    #expect(overridden.button(for: .init(page: 7, usage: 0x51)) == .down)
    let reassigned = XiaomiMIRCAdapter(learnedMappings: [.init(input: .init(page: 7, usage: 0x52), button: .voice)])
    #expect(reassigned.button(for: .init(page: 7, usage: 0x52)) == .voice)
    #expect(reassigned.button(for: .init(page: 7, usage: 0x3E)) == nil)
    #expect(RemoteAdapterRegistry.adapter(vendorID: 0x2717, productID: 0x32B8)?.identifier == adapter.identifier)
    #expect(RemoteAdapterRegistry.adapter(vendorID: 0x2717, productID: 0xFFFF) == nil)
    #expect(AppleSiriRemoteA2854Adapter().supportedButtons.contains(.power))
    #expect(adapter.supportedButtons.contains(.tv))
}

@Test func duplicateInterfacesAndRepeatedReportsEmitOneTransition() {
    var state = HIDButtonState()
    let down = state.update(source: "first", pressed: [.up])
    #expect(down.count == 1 && down[0].0 == .up && down[0].1)
    #expect(state.update(source: "first", pressed: [.up]).isEmpty)
    #expect(state.update(source: "second", pressed: [.up]).isEmpty)
    #expect(state.update(source: "first", pressed: []).isEmpty)
    let release = state.update(source: "second", pressed: [])
    #expect(release.count == 1 && release[0].0 == .up && !release[0].1)
    _ = state.update(source: "first", pressed: [.center])
    state.reset()
    #expect(state.update(source: "first", pressed: []).isEmpty)
    #expect(state.update(source: "first", pressed: [.center]).count == 1)
}

@Test func modelMappingsAreIndependentAndInheritWithinModel() {
    var config = AppConfiguration()
    config.initializeModelMappings()
    config.setAction(.delete, for: .back, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID)
    #expect(config.resolvedAction(for: .back, gesture: .tap, profile: .chrome, modelID: RemoteAdapterRegistry.mircID) == .delete)
    #expect(config.resolvedAction(for: .back, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.appleID) == .escape)
    #expect(config.resolvedAction(for: .volumeUp, gesture: .tap, profile: .chrome, modelID: RemoteAdapterRegistry.mircID) == .adjustVolumeUp)
    #expect(config.resolvedAction(for: .voice, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID) == .toggleVoiceTranscription)
    for button in XiaomiMIRCAdapter().supportedButtons {
        #expect(config.resolvedAction(for: button, gesture: .hold, profile: .default, modelID: RemoteAdapterRegistry.mircID) == .none)
        #expect(config.resolvedAction(for: button, gesture: .doubleTap, profile: .default, modelID: RemoteAdapterRegistry.mircID) == .none)
    }
}

@Test func legacyConfigurationMigratesWithoutOverwritingNewChoices() throws {
    let suite = "Keymote.Tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var legacy = AppConfiguration()
    legacy.mappings[.default]?.set(.delete, for: .center, gesture: .tap)
    // Encode the pre-feature schema, omitting all new optional fields.
    let data = try JSONEncoder().encode(legacy)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object.removeValue(forKey: "modelMappings")
    object.removeValue(forKey: "mircHIDMappings")
    defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: "Keymote.configuration.v1")
    var loaded = store.load()
    #expect(loaded.mappings(for: RemoteAdapterRegistry.appleID)[.default]?.action(for: .center, gesture: .tap) == .delete)
    #expect(loaded.mappings(for: RemoteAdapterRegistry.mircID)[.default]?.action(for: .center, gesture: .tap) == .confirm)
    loaded.setAction(.none, for: .tv, gesture: .hold, profile: .chrome, modelID: RemoteAdapterRegistry.appleID)
    loaded.setAction(.delete, for: .home, gesture: .doubleTap, profile: .default, modelID: RemoteAdapterRegistry.mircID)
    loaded.mircHIDMappings = [.init(input: .init(page: 7, usage: 0x52), button: .up)]
    store.save(loaded)
    let reloaded = store.load()
    #expect(reloaded == loaded)
    store.save(reloaded)
    #expect(store.load() == reloaded)
}

@Test func newModelMappingsNormalizeActionsWithinEachProfile() {
    var config = AppConfiguration()
    config.initializeModelMappings()
    config.modelMappings?[RemoteAdapterRegistry.mircID]?[.chatGPT]?.set(.nextTerminalTab, for: .home, gesture: .tap)
    #expect(config.normalized().mappings(for: RemoteAdapterRegistry.mircID)[.chatGPT]?.action(for: .home, gesture: .tap) == RemoteAction.none)
}

@Test func mircTVBindingsMigrateAndRemainIndependent() throws {
    let suite = "Keymote.TV.Tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var config = AppConfiguration()
    config.initializeModelMappings()
    for profile in AppProfile.allCases {
        config.modelMappings?[RemoteAdapterRegistry.mircID]?[profile]?.bindings.removeAll { $0.button == .tv }
    }
    config.setAction(.delete, for: .home, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID)
    store.save(config)
    var loaded = store.load()
    for profile in AppProfile.allCases {
        for gesture in ButtonGesture.allCases {
            #expect(loaded.mappings(for: RemoteAdapterRegistry.mircID)[profile]?.bindings.contains { $0.button == .tv && $0.gesture == gesture } == true)
        }
    }
    loaded.setAction(.escape, for: .tv, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID)
    loaded.setAction(.confirm, for: .tv, gesture: .hold, profile: .chrome, modelID: RemoteAdapterRegistry.mircID)
    store.save(loaded)
    let reloaded = store.load()
    #expect(reloaded.resolvedAction(for: .tv, gesture: .tap, profile: .chrome, modelID: RemoteAdapterRegistry.mircID) == .escape)
    #expect(reloaded.resolvedAction(for: .tv, gesture: .hold, profile: .chrome, modelID: RemoteAdapterRegistry.mircID) == .confirm)
    #expect(reloaded.resolvedAction(for: .home, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID) == .delete)
    #expect(reloaded.resolvedAction(for: .tv, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.appleID) == .launchSelectedApplication)
    #expect(reloaded == loaded)
}

@Test func unmappedDoubleTapFiresEveryTapImmediately() {
    var engine = ButtonGestureEngine()
    let start = Date(timeIntervalSince1970: 100)
    for offset in [0.0, 0.1] {
        engine.press(.center, at: start.addingTimeInterval(offset), detectsDoubleTap: false)
        #expect(engine.release(.center, at: start.addingTimeInterval(offset + 0.04)) == [.perform(.center, .tap)])
    }
    #expect(engine.advance(to: start.addingTimeInterval(1)).isEmpty)
}

@Test func fastHoldSuppressesImmediateTap() {
    var engine = ButtonGestureEngine()
    let start = Date(timeIntervalSince1970: 100)
    engine.press(.center, at: start, detectsDoubleTap: false)
    #expect(engine.advance(to: start.addingTimeInterval(0.39)).isEmpty)
    #expect(engine.advance(to: start.addingTimeInterval(0.41)) == [.perform(.center, .hold)])
    #expect(engine.release(.center, at: start.addingTimeInterval(0.45)).isEmpty)
    #expect(engine.advance(to: start.addingTimeInterval(1)).isEmpty)
}

@Test func releaseRecognizesHoldWhenTimerIsLate() {
    var engine = ButtonGestureEngine()
    let start = Date(timeIntervalSince1970: 100)
    engine.press(.center, at: start, detectsDoubleTap: false)
    #expect(engine.release(.center, at: start.addingTimeInterval(0.45)) == [.perform(.center, .hold)])
    #expect(engine.advance(to: start.addingTimeInterval(1)).isEmpty)
}

@Test func secondPressReservesDoubleTapUntilRelease() {
    var engine = ButtonGestureEngine()
    let start = Date(timeIntervalSince1970: 100)
    engine.press(.center, at: start)
    #expect(engine.release(.center, at: start.addingTimeInterval(0.04)).isEmpty)
    engine.press(.center, at: start.addingTimeInterval(0.20))
    #expect(engine.advance(to: start.addingTimeInterval(0.26)).isEmpty)
    #expect(engine.release(.center, at: start.addingTimeInterval(0.30)) == [.perform(.center, .doubleTap)])
    #expect(engine.advance(to: start.addingTimeInterval(1)).isEmpty)
}

@Test func expiredTapIsNotLostWhenTimerIsLate() {
    var engine = ButtonGestureEngine()
    let start = Date(timeIntervalSince1970: 100)
    engine.press(.center, at: start)
    #expect(engine.release(.center, at: start.addingTimeInterval(0.04)).isEmpty)
    engine.press(.center, at: start.addingTimeInterval(0.30))
    #expect(engine.release(.center, at: start.addingTimeInterval(0.34)) == [.perform(.center, .tap)])
    #expect(engine.advance(to: start.addingTimeInterval(0.55)) == [.perform(.center, .tap)])
}

@Test func secondPressHoldKeepsFirstTapAndDoesNotDoubleTap() {
    var engine = ButtonGestureEngine()
    let start = Date(timeIntervalSince1970: 100)
    engine.press(.center, at: start)
    #expect(engine.release(.center, at: start.addingTimeInterval(0.04)).isEmpty)
    engine.press(.center, at: start.addingTimeInterval(0.20))
    #expect(engine.advance(to: start.addingTimeInterval(0.61)) == [.perform(.center, .tap), .perform(.center, .hold)])
    #expect(engine.release(.center, at: start.addingTimeInterval(0.65)).isEmpty)
    #expect(engine.advance(to: start.addingTimeInterval(1)).isEmpty)
}

@Test func cancellingImmediatePressDoesNotAffectNextGesture() {
    var engine = ButtonGestureEngine()
    let start = Date(timeIntervalSince1970: 100)
    engine.press(.center, at: start, detectsDoubleTap: false)
    engine.cancelAll()
    #expect(engine.release(.center, at: start.addingTimeInterval(0.04)).isEmpty)
    engine.press(.center, at: start.addingTimeInterval(0.10))
    #expect(engine.release(.center, at: start.addingTimeInterval(0.14)).isEmpty)
    #expect(engine.advance(to: start.addingTimeInterval(0.35)) == [.perform(.center, .tap)])
}

@Test func legacyTimingsUpgradeOnceAndPreserveCustomValues() throws {
    let suite = "Keymote.timing-tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var legacy = AppConfiguration(holdThresholdMilliseconds: 600, doubleTapIntervalMilliseconds: 300)
    legacy.gestureTimingVersion = nil
    store.save(legacy)
    let upgraded = store.load()
    #expect(upgraded.holdThresholdMilliseconds == 400)
    #expect(upgraded.doubleTapIntervalMilliseconds == 200)
    #expect(upgraded.gestureTimingVersion == 1)
    #expect(store.load() == upgraded)

    legacy.holdThresholdMilliseconds = 750
    legacy.doubleTapIntervalMilliseconds = 250
    store.save(legacy)
    #expect(store.load().holdThresholdMilliseconds == 750)
    #expect(store.load().doubleTapIntervalMilliseconds == 250)

    // Users can still choose the old values after the one-time upgrade.
    store.save(AppConfiguration(holdThresholdMilliseconds: 600, doubleTapIntervalMilliseconds: 300))
    #expect(store.load().holdThresholdMilliseconds == 600)
    #expect(store.load().doubleTapIntervalMilliseconds == 300)
}

@Test func siriPowerDefaultsMigrateWithoutChangingSavedBindings() throws {
    let apple = RemoteAdapterRegistry.appleID
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var config = AppConfiguration()
    for profile in AppProfile.allCases {
        #expect(config.resolvedAction(for: .power, gesture: .tap, profile: profile, modelID: apple) == .quitApplication)
    }
    for profile in AppProfile.allCases {
        config.mappings[profile]?.bindings.removeAll { $0.button == .power && $0.gesture == .tap }
    }
    config.setAction(.escape, for: .power, gesture: .tap, profile: .chrome, modelID: apple)
    store.save(config)
    var loaded = store.load()
    #expect(loaded.resolvedAction(for: .power, gesture: .tap, profile: .terminal, modelID: apple) == .quitApplication)
    #expect(loaded.resolvedAction(for: .power, gesture: .tap, profile: .chrome, modelID: apple) == .escape)
    #expect(loaded.resolvedAction(for: .power, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID) == .none)
    loaded.setAction(.none, for: .power, gesture: .tap, profile: .default, modelID: apple)
    store.save(loaded)
    #expect(store.load().resolvedAction(for: .power, gesture: .tap, profile: .terminal, modelID: apple) == .none)
}

@Test func siriPowerTapHoldAndRepeatedInput() {
    var engine = ButtonGestureEngine(holdThresholdMilliseconds: 400, doubleTapIntervalMilliseconds: 200)
    let now = Date()
    engine.press(.power, at: now)
    engine.press(.power, at: now.addingTimeInterval(0.02))
    #expect(engine.release(.power, at: now.addingTimeInterval(0.06)).isEmpty)
    #expect(engine.advance(to: now.addingTimeInterval(0.3)) == [.perform(.power, .tap)])
    #expect(engine.advance(to: now.addingTimeInterval(0.6)).isEmpty)
    engine.press(.power, at: now.addingTimeInterval(1))
    #expect(engine.release(.power, at: now.addingTimeInterval(1.6)) == [.perform(.power, .hold)])
    for gesture in [ButtonGesture.hold, .doubleTap] {
        #expect(AppConfiguration().resolvedAction(for: .power, gesture: gesture, profile: .default,
                                                  modelID: RemoteAdapterRegistry.appleID) == .none)
    }
}

@Test func migrateBackHoldOnceOnSiriRemoteOnly() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    let apple = RemoteAdapterRegistry.appleID
    let mirc = RemoteAdapterRegistry.mircID
    var old = AppConfiguration()
    old.siriPowerDefaultsVersion = nil
    for profile in AppProfile.allCases {
        #expect(old.resolvedAction(for: .back, gesture: .hold, profile: profile, modelID: apple) == .none)
        old.mappings[profile]?.set(.quitApplication, for: .back, gesture: .hold)
    }
    store.save(old)
    #expect(store.load().resolvedAction(for: .back, gesture: .hold, profile: .default, modelID: apple) == .none)
    old.setAction(.confirm, for: .back, gesture: .hold, profile: .chrome, modelID: apple)
    old.setAction(.quitApplication, for: .back, gesture: .hold, profile: .default, modelID: mirc)
    store.save(old)
    var loaded = store.load()
    #expect(loaded.resolvedAction(for: .back, gesture: .tap, profile: .default, modelID: apple) == .escape)
    #expect(loaded.resolvedAction(for: .back, gesture: .hold, profile: .terminal, modelID: apple) == .none)
    #expect(loaded.resolvedAction(for: .back, gesture: .hold, profile: .chrome, modelID: apple) == .confirm)
    #expect(loaded.resolvedAction(for: .back, gesture: .hold, profile: .default, modelID: mirc) == .quitApplication)
    #expect(loaded.resolvedAction(for: .power, gesture: .tap, profile: .default, modelID: apple) == .quitApplication)
    loaded.setAction(.quitApplication, for: .back, gesture: .hold, profile: .default, modelID: apple)
    store.save(loaded)
    #expect(store.load().resolvedAction(for: .back, gesture: .hold, profile: .default, modelID: apple) == .quitApplication)
}

@Test func profileIconsUseLinkedApplicationInsteadOfShortcutSource() throws {
    var config = AppConfiguration()
    #expect(config.bundleIdentifier(for: .default) == nil)
    for profile in AppProfile.allCases where profile != .default {
        let identifier = try #require(config.bundleIdentifier(for: profile))
        #expect(AppProfile.forBundleIdentifier(identifier) == profile)
    }
    let unlinkedID = config.createProfile(name: "Unlinked", copying: .chrome)
    let unlinked = try #require(unlinkedID)
    let linkedID = config.createProfile(name: "Linked", copying: .terminal, bundleIdentifier: "org.example.Editor")
    let linked = try #require(linkedID)
    #expect(config.bundleIdentifier(for: unlinked) == nil)
    #expect(config.bundleIdentifier(for: linked) == "org.example.Editor")
}
