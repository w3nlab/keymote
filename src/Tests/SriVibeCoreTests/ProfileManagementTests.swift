import Foundation
import Testing
@testable import SriVibeCore

private func requireProfile(_ candidate: AppProfile?) throws -> AppProfile {
    try #require(candidate)
}

@Test func copiedProfilesAreIndependentSnapshotsAcrossRemoteModels() throws {
    var config = AppConfiguration()
    config.initializeModelMappings()
    config.setAction(.delete, for: .center, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID)
    config.setAction(.escape, for: .center, gesture: .hold, profile: .chrome, modelID: RemoteAdapterRegistry.appleID)
    let copy = try requireProfile(config.createProfile(name: "  My browser  ", copying: .chrome))
    #expect(config.customProfiles?.first?.name == "My browser")
    #expect(config.executionProfile(for: copy) == .chrome)
    for model in [RemoteAdapterRegistry.appleID, RemoteAdapterRegistry.mircID] {
        for button in RemoteButton.allCases {
            for gesture in ButtonGesture.allCases {
                #expect(config.resolvedAction(for: button, gesture: gesture, profile: copy, modelID: model)
                        == config.resolvedAction(for: button, gesture: gesture, profile: .chrome, modelID: model))
            }
        }
        #expect(config.mappings(for: model)[copy]?.bindings.contains { $0.action == .useDefault } == false)
    }
    config.setAction(.confirm, for: .center, gesture: .tap, profile: .default, modelID: RemoteAdapterRegistry.mircID)
    #expect(config.resolvedAction(for: .center, gesture: .tap, profile: copy, modelID: RemoteAdapterRegistry.mircID) == .delete)
    config.setAction(.confirm, for: .center, gesture: .hold, profile: copy, modelID: RemoteAdapterRegistry.appleID)
    #expect(config.resolvedAction(for: .center, gesture: .hold, profile: .chrome, modelID: RemoteAdapterRegistry.appleID) == .escape)
    #expect(config.resolvedAction(for: .center, gesture: .hold, profile: copy, modelID: RemoteAdapterRegistry.mircID) == RemoteAction.none)
}

@Test func profilesCanBeCopiedFromCustomProfilesAndSurviveSourceDeletion() throws {
    var config = AppConfiguration()
    let original = try requireProfile(config.createProfile(name: "First", copying: .chrome))
    config.setAction(.delete, for: .center, gesture: .tap, profile: original, modelID: RemoteAdapterRegistry.appleID)
    let copy = try requireProfile(config.createProfile(name: "Second", copying: original))
    #expect(config.executionProfile(for: copy) == .chrome)
    let deletedSource = config.deleteProfile(original)
    #expect(deletedSource)
    #expect(config.resolvedAction(for: .center, gesture: .tap, profile: copy, modelID: RemoteAdapterRegistry.appleID) == .delete)
    #expect(!config.profiles.contains(original))
    #expect(config.profiles.contains(copy))
}

@Test func profileAppAssociationOverridesBuiltinsAndDeletionFallsBack() throws {
    var config = AppConfiguration()
    let copy = try requireProfile(config.createProfile(name: "Browser", copying: .default, bundleIdentifier: "com.google.Chrome", applicationName: "Chrome"))
    #expect(config.profile(forBundleIdentifier: "com.google.Chrome") == copy)
    #expect(config.profile(forBundleIdentifier: nil) == .default)
    let duplicateAppRejected = config.createProfile(name: "Duplicate app", copying: .default, bundleIdentifier: "com.google.Chrome") == nil
    #expect(duplicateAppRejected)
    let deletedCustom = config.deleteProfile(copy)
    #expect(deletedCustom)
    #expect(config.profile(forBundleIdentifier: "com.google.Chrome") == .chrome)
    let deletedBuiltin = config.deleteProfile(.chrome)
    #expect(deletedBuiltin)
    #expect(config.profile(forBundleIdentifier: "com.google.Chrome") == .default)
}

@Test func defaultProfileCannotBeDeletedAndInvalidProfilesAreRejected() throws {
    var config = AppConfiguration()
    let before = config
    let defaultDeletionRejected = !config.deleteProfile(.default)
    #expect(defaultDeletionRejected)
    #expect(config == before)
    let blankNameRejected = config.createProfile(name: " \n ", copying: .default) == nil
    #expect(blankNameRejected)
    let unknownSourceRejected = config.createProfile(name: "Missing", copying: AppProfile(rawValue: "missing")) == nil
    #expect(unknownSourceRejected)
    let copy = try requireProfile(config.createProfile(name: "Work", copying: .default))
    let duplicateNameRejected = config.createProfile(name: " work ", copying: copy) == nil
    #expect(duplicateNameRejected)
}

@Test func profileCreationDeletionAndAppLinksPersistAcrossRestarts() throws {
    let suite = "Keymote.Profile.Tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var config = store.load().normalized()
    let copy = try requireProfile(config.createProfile(name: "Custom", copying: .chrome, bundleIdentifier: "example.app", applicationName: "Example"))
    config.setAction(.delete, for: .tv, gesture: .hold, profile: copy, modelID: RemoteAdapterRegistry.appleID)
    let deletedChrome = config.deleteProfile(.chrome)
    #expect(deletedChrome)
    let deletedOtty = config.deleteProfile(.otty)
    #expect(deletedOtty)
    store.save(config)
    let loaded = store.load()
    #expect(loaded == config)
    #expect(loaded.profile(forBundleIdentifier: "example.app") == copy)
    #expect(loaded.resolvedAction(for: .tv, gesture: .hold, profile: copy, modelID: RemoteAdapterRegistry.appleID) == .delete)
    #expect(!loaded.profiles.contains(.chrome))
    #expect(!loaded.profiles.contains(.otty))
    for model in [RemoteAdapterRegistry.appleID, RemoteAdapterRegistry.mircID] {
        #expect(loaded.mappings(for: model)[.chrome] == nil)
        #expect(loaded.mappings(for: model)[.otty] == nil)
    }
    var deleted = loaded
    let deletedCustom = deleted.deleteProfile(copy)
    #expect(deletedCustom)
    store.save(deleted)
    let reloaded = store.load()
    #expect(!reloaded.profiles.contains(copy))
    #expect(reloaded.profile(forBundleIdentifier: "example.app") == .default)
    #expect(reloaded.mappings(for: RemoteAdapterRegistry.appleID)[copy] == nil)
    #expect(reloaded.mappings(for: RemoteAdapterRegistry.mircID)[copy] == nil)
}

@Test func profileIdentifiersDecodeTheOriginalEnumDictionaryFormat() throws {
    enum LegacyProfile: String, Codable { case chrome, `default` }
    let legacy: [LegacyProfile: ProfileMappings] = [.chrome: ProfileMappings(bindings: [.init(button: .center, gesture: .tap, action: .delete)]), .default: ProfileMappings()]
    let data = try JSONEncoder().encode(legacy)
    let decoded = try JSONDecoder().decode([AppProfile: ProfileMappings].self, from: data)
    #expect(decoded[.chrome]?.action(for: .center, gesture: .tap) == .delete)
    #expect(decoded[.default] != nil)
}

@Test func rexHasIndependentOttyDefaultsAndMigratesExistingRemotes() throws {
    let fresh = AppConfiguration()
    let models = [RemoteAdapterRegistry.appleID, RemoteAdapterRegistry.mircID]
    let bundle = "com.superlogical.rex"
    #expect(fresh.profile(forBundleIdentifier: bundle) == .rex)
    #expect(AppConfiguration.allowedActions(for: .rex) == AppConfiguration.allowedActions(for: .otty))
    var old = fresh.normalized()
    old.initializeModelMappings()
    for model in models {
        let defaults = try #require(fresh.mappings(for: model)[.otty])
        #expect(fresh.mappings(for: model)[.rex] == defaults)
        old.setAction(.delete, for: .center, gesture: .tap, profile: .otty, modelID: model)
        old.modelMappings?[model]?[.rex] = nil
    }
    old.mappings[.rex] = nil
    let suite = "Keymote.Rex.Tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    store.save(old)
    var migrated = store.load()
    for model in models {
        #expect(migrated.mappings(for: model)[.rex] == fresh.mappings(for: model)[.otty])
        migrated.setAction(.escape, for: .center, gesture: .tap, profile: .rex, modelID: model)
    }
    store.save(migrated)
    var loaded = store.load()
    for model in models {
        #expect(loaded.resolvedAction(for: .center, gesture: .tap, profile: .rex, modelID: model) == .escape)
        #expect(loaded.resolvedAction(for: .center, gesture: .tap, profile: .otty, modelID: model) == .delete)
    }
    let removed = loaded.deleteProfile(.rex)
    #expect(removed)
    store.save(loaded)
    #expect(store.load().profile(forBundleIdentifier: bundle) == .default)
}
