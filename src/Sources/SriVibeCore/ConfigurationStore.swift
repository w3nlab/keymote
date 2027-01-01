import Foundation

public final class ConfigurationStore {
    private let defaults: UserDefaults
    private let key = "Keymote.configuration.v1"
    private let legacyKey = "SriVibe.configuration.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // Decode retired fields only during migration. Newly saved configurations
    // contain no source selector. Local capture never implied consent to upload.
    private struct LegacyVoice: Decodable {
        // Only used to distinguish releases that already migrated the other defaults.
        struct Settings: Decodable {
            struct Advanced: Decodable { let sharingEnabled: Bool? }
            let advanced: Advanced?
        }
        let smartVoice: Settings?
        let transcriptionSource: String?
        let voiceInputMode: String?
        let voiceTranscriptionTiming: String?
        var needsMigration: Bool {
            transcriptionSource != nil || voiceInputMode != nil || voiceTranscriptionTiming != nil
        }
    }

    public func load() -> AppConfiguration {
        guard let data = defaults.data(forKey: key) ?? defaults.data(forKey: legacyKey),
              let value = try? JSONDecoder().decode(AppConfiguration.self, from: data) else {
            return AppConfiguration()
        }
        var configuration = value
        let legacyVoice = try? JSONDecoder().decode(LegacyVoice.self, from: data)
        if let legacyVoice, legacyVoice.needsMigration {
            if legacyVoice.transcriptionSource != "cloud" {
                configuration.smartVoice?.enabled = false
            } else if configuration.smartVoice == nil && legacyVoice.voiceInputMode == "macMicrophone" {
                var voice = VoiceConfiguration()
                voice.enabled = true
                voice.keyboard = false
                voice.ai = false
                voice.context = false
                configuration.smartVoice = voice
            }
        }
        for profile in [AppProfile.otty, .rex, .chrome, .edge] {
            if configuration.mappings[profile] == nil, let defaults = AppConfiguration.defaultMappings[profile] {
                configuration.mappings[profile] = defaults
            }
        }
        // Existing per-remote Apple maps take precedence over the legacy table.
        let apple = RemoteAdapterRegistry.appleID
        if configuration.modelMappings?[apple] != nil, configuration.modelMappings?[apple]?[.rex] == nil,
           configuration.profiles.contains(.rex) {
            configuration.modelMappings?[apple]?[.rex] = configuration.mappings[.rex]
        }
        configuration = configuration.normalized()
        for profile in AppProfile.allCases where profile != .default {
            guard var mapping = configuration.mappings[profile] else { continue }
            mapping.set(.useDefault, for: .tv, gesture: .tap)
            mapping.set(.useDefault, for: .tv, gesture: .hold)
            configuration.mappings[profile] = mapping
        }
        for profile in AppProfile.allCases where profile != .default && profile != .chrome && profile != .edge {
            guard var mapping = configuration.mappings[profile] else { continue }
            mapping.set(.none, for: .playPause, gesture: .tap)
            mapping.set(.none, for: .playPause, gesture: .hold)
            configuration.mappings[profile] = mapping
        }
        for profile in AppProfile.allCases {
            guard var mapping = configuration.mappings[profile], let defaults = AppConfiguration.defaultMappings[profile] else { continue }
            if !profile.supportsTabs {
                mapping.bindings.removeAll { binding in
                    (binding.button == .volumeUp || binding.button == .volumeDown) &&
                    (binding.action == .adjustVolumeUp || binding.action == .adjustVolumeDown)
                }
            }
            for button in [RemoteButton.volumeUp, .volumeDown, .mute] where !mapping.bindings.contains(where: { $0.button == button }) {
                for gesture in ButtonGesture.allCases {
                    let action = defaults.action(for: button, gesture: gesture)
                    if action != .none { mapping.set(action, for: button, gesture: gesture) }
                }
            }
            configuration.mappings[profile] = mapping
        }
        // Existing configurations predate the TV-hold binding. Add the new
        // default only when the user has not assigned that gesture themselves.
        for profile in AppProfile.allCases {
            guard var mapping = configuration.mappings[profile],
                  !mapping.bindings.contains(where: { $0.button == .tv && $0.gesture == .hold })
            else { continue }
            mapping.set(.switchApplication, for: .tv, gesture: .hold)
            configuration.mappings[profile] = mapping
        }
        configuration.initializeModelMappings()
        // Apply once to the authoritative Apple table, including profiles
        // copied from the old defaults. Later manual assignments must survive.
        if value.siriPowerDefaultsVersion == nil {
            for profile in configuration.profiles {
                guard var mapping = configuration.modelMappings?[apple]?[profile],
                      mapping.action(for: .back, gesture: .hold) == .quitApplication else { continue }
                mapping.set(.none, for: .back, gesture: .hold)
                configuration.modelMappings?[apple]?[profile] = mapping
            }
            configuration.siriPowerDefaultsVersion = 1
        }
        // New model mappings are authoritative; Apple legacy migrations above
        // must not rewrite choices saved by the multi-remote editor.
        configuration.removeDeletedProfileMappings()
        configuration.mappings = configuration.mappings(for: RemoteAdapterRegistry.appleID)
        let previous = configuration.smartVoice?.advanced
        configuration.smartVoice?.advanced?.upgradeDefaults(
            previouslyMigrated: legacyVoice?.smartVoice?.advanced?.sharingEnabled != nil)
        if value.siriPowerDefaultsVersion == nil || value.gestureTimingVersion == nil || legacyVoice?.needsMigration == true || previous != configuration.smartVoice?.advanced {
            save(configuration)
        }
        return configuration
    }

    public func save(_ configuration: AppConfiguration) {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: key)
    }
}
