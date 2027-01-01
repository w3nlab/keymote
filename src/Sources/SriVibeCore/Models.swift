import KeymoteASR
import Foundation

public enum RemoteButton: String, CaseIterable, Codable, Hashable, Sendable {
    case up, down, left, right, center, back, tv, playPause, mute, volumeUp, volumeDown, siri, home, menu, power, voice
}

public enum ButtonGesture: String, CaseIterable, Codable, Hashable, Sendable {
    case tap, doubleTap, hold
}

public enum AppLanguage: String, CaseIterable, Codable, Hashable, Sendable {
    case system, english, chinese

    public func resolved(preferredLanguages: [String]? = nil) -> AppLanguage {
        guard self == .system else { return self }
        for identifier in preferredLanguages ?? Locale.preferredLanguages {
            switch Locale.Language(identifier: identifier).languageCode?.identifier {
            case "zh": return .chinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    public var locale: Locale {
        Locale(identifier: resolved() == .chinese ? "zh-Hans" : "en")
    }
}

public enum AppPalette: String, CaseIterable, Sendable {
    case graphiteOrange, appleNative, midnightBlue
}

public enum AppAppearance: String, CaseIterable, Codable, Hashable, Sendable {
    case system, light, dark
}

public enum SpeechRecognitionLanguage: String, CaseIterable, Codable, Hashable, Sendable {
    case automatic
    case englishUS
    case chineseSimplified

    public var languageCode: String? {
        switch self {
        case .automatic: nil
        case .englishUS: "en"
        case .chineseSimplified: "zh"
        }
    }
}

public enum CloudProvider: String, CaseIterable, Codable, Hashable, Sendable {
    case openAI
    case anthropic
    case openRouter

    public var supportsTranscription: Bool { self != .anthropic }
}

public struct CloudProviderConfiguration: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    /// AES-GCM combined representation, encrypted with a per-installation key.
    public var encryptedAPIKey: String?
    public var isReadyForTranscription: Bool {
        isEnabled && encryptedAPIKey?.isEmpty == false && !transcriptionModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    public var isReadyForText: Bool {
        isEnabled && encryptedAPIKey?.isEmpty == false && !textModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var transcriptionModel: String
    public var textModel: String
    public var openAIModels: OpenAIModelCatalog?

    public init(isEnabled: Bool = false, encryptedAPIKey: String? = nil, transcriptionModel: String = "", textModel: String = "") {
        self.isEnabled = isEnabled
        self.encryptedAPIKey = encryptedAPIKey
        self.transcriptionModel = transcriptionModel
        self.textModel = textModel
    }
}

public enum RemoteAction: String, CaseIterable, Codable, Hashable, Sendable {
    case none
    case useDefault
    case toggleVoiceTranscription
    case arrowUp, arrowDown, arrowLeft, arrowRight
    case confirm, escape, delete
    case nextTerminalTab, previousTerminalTab
    case togglePlayPause
    case toggleMute
    case quitApplication
    case adjustVolumeUp, adjustVolumeDown
    case switchApplication, exitApplicationSwitcher
    case launchSelectedApplication
    /// Legacy value retained only to migrate existing configurations.
    case activateChatGPT
}

public struct AppProfile: RawRepresentable, CaseIterable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let `default` = AppProfile(rawValue: "default")
    public static let terminal = AppProfile(rawValue: "terminal")
    public static let ghostty = AppProfile(rawValue: "ghostty")
    public static let otty = AppProfile(rawValue: "otty")
    public static let rex = AppProfile(rawValue: "rex")
    public static let kitty = AppProfile(rawValue: "kitty")
    public static let chrome = AppProfile(rawValue: "chrome")
    public static let edge = AppProfile(rawValue: "edge")
    public static let chatGPT = AppProfile(rawValue: "chatGPT")
    public static let allCases: [AppProfile] = [.default, .terminal, .ghostty, .otty, .rex, .kitty, .chrome, .edge, .chatGPT]
    public var isCustom: Bool { !Self.allCases.contains(self) }

    // Preserve the original enum's single-string encoding, including dictionary keys.
    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    fileprivate static let bundleIdentifiers: [AppProfile: String] = [
        .terminal: "com.apple.Terminal",
        .ghostty: "com.mitchellh.ghostty",
        .otty: "io.appmakes.otty",
        .rex: "com.superlogical.rex",
        .kitty: "net.kovidgoyal.kitty",
        .chrome: "com.google.Chrome",
        .edge: "com.microsoft.edgemac",
        .chatGPT: "com.openai.chat"
    ]

    public static func forBundleIdentifier(_ identifier: String?) -> AppProfile {
        guard let identifier else { return .default }
        return bundleIdentifiers.first { $0.value == identifier }?.key ?? .default
    }

    public var supportsTabs: Bool {
        isCustom || self == .terminal || self == .ghostty || self == .otty || self == .rex || self == .kitty || self == .chrome || self == .edge
    }
}

public struct CustomProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: AppProfile
    public var name: String
    public var bundleIdentifier: String?
    public var applicationName: String?
    public var shortcutProfile: AppProfile
}

public struct ButtonBinding: Codable, Hashable, Sendable, Identifiable {
    public var button: RemoteButton
    public var gesture: ButtonGesture
    public var action: RemoteAction

    public var id: String { "\(button.rawValue).\(gesture.rawValue)" }

    public init(button: RemoteButton, gesture: ButtonGesture, action: RemoteAction) {
        self.button = button
        self.gesture = gesture
        self.action = action
    }
}

public struct ProfileMappings: Codable, Hashable, Sendable {
    public var bindings: [ButtonBinding]

    public init(bindings: [ButtonBinding] = []) { self.bindings = bindings }

    public func action(for button: RemoteButton, gesture: ButtonGesture) -> RemoteAction {
        bindings.first(where: { $0.button == button && $0.gesture == gesture })?.action ?? .none
    }

    public mutating func set(_ action: RemoteAction, for button: RemoteButton, gesture: ButtonGesture) {
        bindings.removeAll { $0.button == button && $0.gesture == gesture }
        bindings.append(ButtonBinding(button: button, gesture: gesture, action: action))
    }
}

public enum CapsuleWaveform: String, CaseIterable, Sendable {
    case bars, line
    case equalizer, oscilloscope, pulse, voiceMemo, sunburst, vuMeter
    case spectrum, vinyl, ledMatrix, sineStack, speaker, dotRing
    case volume, stepLine, microphone, blob, peakHold, cassette
    case mountain, stereo, arcs, piano, spectrogram, knob
    case voiceMessage, ringWave, metronome, bubbles, faders, strings
    case broadcast, jumpingDots, drum, headphones, helix, nowPlaying
}

public struct AppConfiguration: Codable, Hashable, Sendable {
    public var holdThresholdMilliseconds: Int
    /// Nil is retained for configurations saved before double-click support.
    public var doubleTapIntervalMilliseconds: Int?
    /// Versioned so the old default timings are upgraded only once.
    public var gestureTimingVersion: Int?
    // Older configurations assigned Quit to Back hold on the Siri Remote.
    var siriPowerDefaultsVersion: Int?
    public var selectedDeviceID: String?
    /// Nil is retained for configurations saved before Dock visibility existed.
    public var showsInDock: Bool?
    /// Nil follows window width until the user chooses a sidebar size.
    public var sidebarCollapsed: Bool?
    /// Nil is retained for configurations saved before language and theme preferences existed.
    public var interfaceLanguage: AppLanguage?
    public var appearance: AppAppearance?
    private var paletteID: String?
    public var palette: AppPalette {
        get { paletteID.flatMap(AppPalette.init(rawValue:)) ?? .midnightBlue }
        set { paletteID = newValue.rawValue }
    }
    // Store stable IDs so an unknown future preset cannot invalidate the configuration.
    private var waveformIDs: [String: String]?

    public func waveformOverride(for profile: AppProfile) -> CapsuleWaveform? {
        waveformIDs?[profile.rawValue].flatMap(CapsuleWaveform.init(rawValue:))
    }

    public func waveform(for profile: AppProfile) -> CapsuleWaveform {
        waveformOverride(for: profile) ?? waveformOverride(for: .default) ?? .bars
    }

    public mutating func setWaveform(_ preset: CapsuleWaveform?, for profile: AppProfile) {
        var ids = waveformIDs ?? [:]
        ids[profile.rawValue] = preset?.rawValue
        waveformIDs = ids.isEmpty ? nil : ids
    }

    public var tvApplicationBundleIdentifier: String?
    public var tvApplicationName: String?
    public var smartVoice: VoiceConfiguration?
    public var speechRecognitionLanguage: SpeechRecognitionLanguage?
    public var recognitionSettings: RecognitionSettings?
    public var cloudTranscriptionProvider: CloudProvider?
    public var cloudTranscriptionModel: String?
    public var cloudProviders: [CloudProvider: CloudProviderConfiguration]?
    public var mappings: [AppProfile: ProfileMappings]
    /// Additive storage: legacy mappings remain the Apple configuration.
    public var modelMappings: [String: [AppProfile: ProfileMappings]]?
    public var mircHIDMappings: [HIDButtonMapping]?
    public var customProfiles: [CustomProfile]?
    public var deletedProfiles: [AppProfile]?

    public var profiles: [AppProfile] {
        AppProfile.allCases.filter { $0 == .default || !(deletedProfiles ?? []).contains($0) }
            + (customProfiles ?? []).map(\.id)
    }

    public func bundleIdentifier(for profile: AppProfile) -> String? {
        AppProfile.bundleIdentifiers[profile] ?? customProfiles?.first { $0.id == profile }?.bundleIdentifier
    }

    public func profile(forBundleIdentifier identifier: String?) -> AppProfile {
        if let identifier, let custom = customProfiles?.first(where: { $0.bundleIdentifier == identifier }) {
            return custom.id
        }
        let builtin = AppProfile.forBundleIdentifier(identifier)
        return profiles.contains(builtin) ? builtin : .default
    }

    public func executionProfile(for profile: AppProfile) -> AppProfile {
        customProfiles?.first(where: { $0.id == profile })?.shortcutProfile ?? profile
    }

    @discardableResult
    public mutating func createProfile(name: String, copying source: AppProfile, bundleIdentifier: String? = nil, applicationName: String? = nil) -> AppProfile? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, profiles.contains(source),
              !(customProfiles ?? []).contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
              bundleIdentifier == nil || !(customProfiles ?? []).contains(where: { $0.bundleIdentifier == bundleIdentifier })
        else { return nil }
        initializeModelMappings()
        let id = AppProfile(rawValue: "custom-" + UUID().uuidString)
        let modelIDs = Set((modelMappings ?? [:]).keys).union([RemoteAdapterRegistry.appleID, RemoteAdapterRegistry.mircID])
        for modelID in modelIDs {
            // Materialize inherited actions so subsequent edits to the source
            // or Default cannot change this independent snapshot.
            let bindings = RemoteButton.allCases.flatMap { button in
                ButtonGesture.allCases.map { gesture in
                    ButtonBinding(button: button, gesture: gesture,
                                  action: resolvedAction(for: button, gesture: gesture, profile: source, modelID: modelID))
                }
            }
            modelMappings?[modelID]?[id] = ProfileMappings(bindings: bindings)
        }
        if source != .default { setWaveform(waveformOverride(for: source), for: id) }
        let shortcutProfile = executionProfile(for: source)
        if customProfiles == nil { customProfiles = [] }
        customProfiles?.append(CustomProfile(id: id, name: name, bundleIdentifier: bundleIdentifier,
                                            applicationName: applicationName, shortcutProfile: shortcutProfile))
        mappings = modelMappings?[RemoteAdapterRegistry.appleID] ?? mappings
        return id
    }

    @discardableResult
    public mutating func deleteProfile(_ profile: AppProfile) -> Bool {
        guard profile != .default, profiles.contains(profile) else { return false }
        setWaveform(nil, for: profile)
        customProfiles?.removeAll { $0.id == profile }
        if !profile.isCustom {
            if deletedProfiles == nil { deletedProfiles = [] }
            deletedProfiles?.append(profile)
        }
        removeDeletedProfileMappings()
        mappings.removeValue(forKey: profile)
        for modelID in Array((modelMappings ?? [:]).keys) {
            modelMappings?[modelID]?.removeValue(forKey: profile)
        }
        return true
    }

    public mutating func removeDeletedProfileMappings() {
        for profile in deletedProfiles ?? [] where profile != .default {
            mappings.removeValue(forKey: profile)
            for modelID in Array((modelMappings ?? [:]).keys) {
                modelMappings?[modelID]?.removeValue(forKey: profile)
            }
        }
    }

    public init(holdThresholdMilliseconds: Int = 400, doubleTapIntervalMilliseconds: Int? = 200, selectedDeviceID: String? = nil, showsInDock: Bool? = true, interfaceLanguage: AppLanguage? = .system, appearance: AppAppearance? = .system, tvApplicationBundleIdentifier: String? = nil, tvApplicationName: String? = nil, speechRecognitionLanguage: SpeechRecognitionLanguage? = .automatic, cloudTranscriptionProvider: CloudProvider? = .openAI, cloudProviders: [CloudProvider: CloudProviderConfiguration]? = nil, mappings: [AppProfile: ProfileMappings] = AppConfiguration.defaultMappings) {
        self.gestureTimingVersion = 1
        self.siriPowerDefaultsVersion = 1
        self.holdThresholdMilliseconds = min(1_500, max(300, holdThresholdMilliseconds))
        self.doubleTapIntervalMilliseconds = doubleTapIntervalMilliseconds.map { min(800, max(150, $0)) }
        self.selectedDeviceID = selectedDeviceID
        self.showsInDock = showsInDock
        self.interfaceLanguage = interfaceLanguage
        self.appearance = appearance
        self.tvApplicationBundleIdentifier = tvApplicationBundleIdentifier
        self.tvApplicationName = tvApplicationName
        self.speechRecognitionLanguage = speechRecognitionLanguage
        self.cloudTranscriptionProvider = cloudTranscriptionProvider
        self.cloudProviders = cloudProviders
        self.mappings = mappings
    }

    public static let defaultMappings: [AppProfile: ProfileMappings] = {
        let universalBindings: [ButtonBinding] = [
            .init(button: .up, gesture: .tap, action: .arrowUp),
            .init(button: .down, gesture: .tap, action: .arrowDown),
            .init(button: .left, gesture: .tap, action: .arrowLeft),
            .init(button: .right, gesture: .tap, action: .arrowRight),
            .init(button: .center, gesture: .tap, action: .confirm),
            .init(button: .back, gesture: .tap, action: .escape),
            .init(button: .back, gesture: .hold, action: .none),
            .init(button: .tv, gesture: .tap, action: .launchSelectedApplication),
            .init(button: .tv, gesture: .hold, action: .switchApplication),
            .init(button: .playPause, gesture: .tap, action: .togglePlayPause),
            .init(button: .mute, gesture: .tap, action: .toggleMute),
            .init(button: .siri, gesture: .tap, action: .toggleVoiceTranscription),
            .init(button: .siri, gesture: .hold, action: .none)
        ]
        var terminal = ProfileMappings(bindings: universalBindings.filter { $0.button != .playPause } + [
            .init(button: .volumeUp, gesture: .tap, action: .nextTerminalTab),
            .init(button: .volumeDown, gesture: .tap, action: .previousTerminalTab)
        ])
        var browser = ProfileMappings(bindings: [
            .init(button: .up, gesture: .tap, action: .arrowUp),
            .init(button: .down, gesture: .tap, action: .arrowDown),
            .init(button: .left, gesture: .tap, action: .arrowLeft),
            .init(button: .right, gesture: .tap, action: .arrowRight),
            .init(button: .playPause, gesture: .tap, action: .togglePlayPause),
            .init(button: .volumeUp, gesture: .tap, action: .nextTerminalTab),
            .init(button: .volumeDown, gesture: .tap, action: .previousTerminalTab),
            .init(button: .volumeUp, gesture: .hold, action: .adjustVolumeUp),
            .init(button: .volumeDown, gesture: .hold, action: .adjustVolumeDown),
            .init(button: .siri, gesture: .tap, action: .toggleVoiceTranscription),
            .init(button: .siri, gesture: .hold, action: .none)
        ])
        let universal = ProfileMappings(bindings: universalBindings)
        var noPlayPause = ProfileMappings(bindings: universalBindings.filter { $0.button != .playPause })
        terminal.set(.useDefault, for: .tv, gesture: .tap)
        terminal.set(.useDefault, for: .tv, gesture: .hold)
        browser.set(.useDefault, for: .tv, gesture: .tap)
        browser.set(.useDefault, for: .tv, gesture: .hold)
        noPlayPause.set(.useDefault, for: .tv, gesture: .tap)
        noPlayPause.set(.useDefault, for: .tv, gesture: .hold)
        var mappings: [AppProfile: ProfileMappings] = [
            .default: universal,
            .terminal: terminal,
            .ghostty: terminal,
            .otty: terminal,
            .rex: terminal,
            .kitty: terminal,
            .chrome: browser,
            .edge: browser,
            .chatGPT: noPlayPause
        ]
        // Double-tap is deliberately explicit so every profile presents the
        // same safe default in the mapping UI.
        for profile in AppProfile.allCases {
            guard var mapping = mappings[profile] else { continue }
            mapping.set(profile == .default ? .quitApplication : .useDefault, for: .power, gesture: .tap)
            for button in RemoteButton.allCases {
                mapping.set(.none, for: button, gesture: .doubleTap)
            }
            mappings[profile] = mapping
        }
        return mappings
    }()

    public static var mircDefaultMappings: [AppProfile: ProfileMappings] {
        let taps: [RemoteButton: RemoteAction] = [
            .up: .arrowUp, .down: .arrowDown, .left: .arrowLeft, .right: .arrowRight,
            .center: .confirm, .back: .escape, .volumeUp: .adjustVolumeUp,
            .volumeDown: .adjustVolumeDown, .voice: .toggleVoiceTranscription
        ]
        return Dictionary(uniqueKeysWithValues: AppProfile.allCases.map { profile in
            let bindings = XiaomiMIRCAdapter().supportedButtons.flatMap { button in
                ButtonGesture.allCases.map { gesture in
                    ButtonBinding(button: button, gesture: gesture,
                                  action: gesture == .tap ? (profile == .default ? (taps[button] ?? .none) : .useDefault) : .none)
                }
            }
            return (profile, ProfileMappings(bindings: bindings))
        })
    }

    public func mappings(for modelID: String) -> [AppProfile: ProfileMappings] {
        modelMappings?[modelID] ?? (modelID == RemoteAdapterRegistry.mircID ? Self.mircDefaultMappings : mappings)
    }

    public func resolvedAction(for button: RemoteButton, gesture: ButtonGesture, profile: AppProfile, modelID: String) -> RemoteAction {
        let mappings = mappings(for: modelID)
        let action = mappings[profile]?.action(for: button, gesture: gesture) ?? .none
        return action == .useDefault && profile != .default
            ? (mappings[.default]?.action(for: button, gesture: gesture) ?? .none) : action
    }

    public mutating func setAction(_ action: RemoteAction, for button: RemoteButton, gesture: ButtonGesture, profile: AppProfile, modelID: String) {
        guard Self.allowedActions(for: profile).contains(action) else { return }
        var profiles = mappings(for: modelID)
        var mapping = profiles[profile] ?? ProfileMappings()
        mapping.set(action, for: button, gesture: gesture)
        profiles[profile] = mapping
        if modelMappings == nil { modelMappings = [:] }
        modelMappings?[modelID] = profiles
        if modelID == RemoteAdapterRegistry.appleID { mappings = profiles }
    }

    public mutating func initializeModelMappings() {
        if modelMappings == nil { modelMappings = [:] }
        if modelMappings?[RemoteAdapterRegistry.appleID] == nil {
            modelMappings?[RemoteAdapterRegistry.appleID] = mappings
        }
        if modelMappings?[RemoteAdapterRegistry.mircID] == nil {
            modelMappings?[RemoteAdapterRegistry.mircID] = Self.mircDefaultMappings
        }
        // Older Siri Remote profiles predate the power key. Preserve explicit
        // choices, including None, when reloading or copying profiles.
        let apple = RemoteAdapterRegistry.appleID
        for profile in profiles {
            var mapping = modelMappings?[apple]?[profile] ?? mappings[profile] ?? ProfileMappings()
            guard !mapping.bindings.contains(where: { $0.button == .power && $0.gesture == .tap }) else { continue }
            mapping.set(profile == .default ? .quitApplication : .useDefault, for: .power, gesture: .tap)
            modelMappings?[apple]?[profile] = mapping
        }
        // Add newly supported buttons without replacing saved assignments.
        for (profile, defaults) in Self.mircDefaultMappings where profiles.contains(profile) {
            var mapping = modelMappings?[RemoteAdapterRegistry.mircID]?[profile] ?? ProfileMappings()
            for binding in defaults.bindings where !mapping.bindings.contains(where: { $0.id == binding.id }) {
                mapping.bindings.append(binding)
            }
            modelMappings?[RemoteAdapterRegistry.mircID]?[profile] = mapping
        }
        removeDeletedProfileMappings()
    }

    public static func allowedActions(for profile: AppProfile) -> [RemoteAction] {
        var actions: [RemoteAction] = [.none, .toggleVoiceTranscription, .arrowUp, .arrowDown, .arrowLeft, .arrowRight, .confirm, .escape, .delete, .togglePlayPause, .toggleMute, .quitApplication, .adjustVolumeUp, .adjustVolumeDown, .switchApplication, .exitApplicationSwitcher, .launchSelectedApplication]
        if profile != .default { actions.insert(.useDefault, at: 1) }
        if profile.supportsTabs {
            actions.insert(.nextTerminalTab, at: 7)
            actions.insert(.previousTerminalTab, at: 8)
        }
        return actions
    }

    public func normalized() -> AppConfiguration {
        var copy = self
        if copy.gestureTimingVersion == nil {
            if copy.holdThresholdMilliseconds == 600 { copy.holdThresholdMilliseconds = 400 }
            if copy.doubleTapIntervalMilliseconds == 300 { copy.doubleTapIntervalMilliseconds = 200 }
            copy.gestureTimingVersion = 1
        }
        copy.doubleTapIntervalMilliseconds = min(800, max(150, copy.doubleTapIntervalMilliseconds ?? 200))
        copy.speechRecognitionLanguage = copy.speechRecognitionLanguage ?? .automatic
        if copy.cloudTranscriptionProvider?.supportsTranscription != true { copy.cloudTranscriptionProvider = .openAI }
        var providers = copy.cloudProviders ?? [:]
        for provider in CloudProvider.allCases where providers[provider] == nil {
            providers[provider] = CloudProviderConfiguration()
        }
        copy.cloudProviders = providers
        for profile in copy.profiles {
            var mapping = copy.mappings[profile] ?? ProfileMappings()
            let allowed = Set(Self.allowedActions(for: profile))
            mapping.bindings = mapping.bindings.map {
                let action: RemoteAction = $0.action == .activateChatGPT ? .launchSelectedApplication : $0.action
                return ButtonBinding(button: $0.button, gesture: $0.gesture, action: allowed.contains(action) ? action : .none)
            }
            for button in RemoteButton.allCases where !mapping.bindings.contains(where: { $0.button == button && $0.gesture == .doubleTap }) {
                mapping.set(.none, for: button, gesture: .doubleTap)
            }
            copy.mappings[profile] = mapping
        }
        if let models = copy.modelMappings {
            for (modelID, profiles) in models {
                for (profile, mapping) in profiles {
                    let allowed = Set(Self.allowedActions(for: profile))
                    copy.modelMappings?[modelID]?[profile] = ProfileMappings(bindings: mapping.bindings.map {
                        let action: RemoteAction = $0.action == .activateChatGPT ? .launchSelectedApplication : $0.action
                        return ButtonBinding(button: $0.button, gesture: $0.gesture, action: allowed.contains(action) ? action : .none)
                    })
                }
            }
        }
        copy.removeDeletedProfileMappings()
        return copy
    }
}
