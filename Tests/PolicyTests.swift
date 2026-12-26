import AppKit
import Testing
@testable import LegacyFullscreenKit

struct PolicyTests {
    @Test func shortcutOnlyStillHonorsAppAndEnableSettings() {
        var policy = FullscreenPolicy()
        #expect(policy.overrideGreenButton)
        #expect(policy.mode(for: "editor", requested: false) == .extend)
        policy.overrideGreenButton = false
        policy.overrides = ["system": .exclude, "native": .protect]
        #expect(policy.mode(for: "editor", requested: false) == .exclude)
        #expect(policy.mode(for: "editor", requested: true) == .extend)
        #expect(policy.mode(for: "native", requested: false) == .exclude)
        #expect(policy.mode(for: "native", requested: true) == .protect)
        #expect(policy.mode(for: "system", requested: true) == .exclude)
        policy.enabled = false
        #expect(policy.mode(for: "editor", requested: true) == .exclude)
    }

    @Test func migratesOldShortcutsWithoutOverwritingOrReassigningClearedKeys() throws {
        struct OldSettings: Encodable {
            var enabled = true
            var defaultMode = FullscreenPolicy.Mode.extend
            var overrides = ["player": FullscreenPolicy.Mode.exclude]
            var delayMilliseconds = 310
            var fullscreenShortcut: Shortcut?
            var rememberFullscreen = true
            var animateEntry = false
        }
        let encoder = PropertyListEncoder()
        let decoder = PropertyListDecoder()
        var policy = try decoder.decode(FullscreenPolicy.self, from: encoder.encode(OldSettings()))
        #expect(policy.overrideGreenButton)
        #expect(policy.fullscreenShortcut?.label == "⌃⇧⌘F")
        #expect(policy.controlsShortcut?.label == "⌃⇧⌘M")
        #expect(policy.overrides["player"] == .exclude)
        #expect(policy.rememberFullscreen && !policy.animateEntry && policy.delayMilliseconds == 310)
        let conflict = OldSettings(fullscreenShortcut: .controls)
        let migrated = try decoder.decode(FullscreenPolicy.self, from: encoder.encode(conflict))
        #expect(migrated.fullscreenShortcut == .controls)
        #expect(migrated.controlsShortcut == nil)
        policy.overrideGreenButton = false
        policy.fullscreenShortcut = nil
        policy.controlsShortcut = nil
        let saved = try decoder.decode(FullscreenPolicy.self, from: encoder.encode(policy))
        #expect(saved == policy)
    }

    @Test func overridesAndDisable() {
        var policy = FullscreenPolicy()
        #expect(policy.mode(for: "other") == .extend)
        policy.overrides = ["preview": .protect, "system": .exclude]
        #expect(policy.mode(for: "preview") == .protect)
        #expect(policy.mode(for: "system") == .exclude)
        policy.enabled = false
        #expect(policy.mode(for: "preview") == .exclude)
        #expect(policy.mode(for: "other") == .exclude)
        policy.enabled = true
        policy.defaultMode = .exclude
        #expect(policy.mode(for: "other") == .exclude)
        #expect(policy.mode(for: "preview") == .protect)
        #expect(policy.hasActiveLayouts)
        #expect(!policy.extendsOrdinaryApps)
        policy.overrides["editor"] = .extend
        #expect(policy.extendsOrdinaryApps)
        policy.enabled = false
        #expect(!policy.hasActiveLayouts)
        #expect(!policy.extendsOrdinaryApps)
    }

    @Test func preferencesRoundTripAndInvalidValues() throws {
        let suite = "LegacyFullscreenTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var policy = try FullscreenPolicy.load(from: defaults)
        #expect(policy == FullscreenPolicy())
        policy.rememberFullscreen = true
        policy.animateEntry = false
        policy.delayMilliseconds = 410
        policy.overrides["preview"] = .protect
        try policy.save(to: defaults)
        #expect(try FullscreenPolicy.load(from: defaults) == policy)
        policy.delayMilliseconds = -1
        #expect(throws: FullscreenPolicy.InvalidPreference.self) { try policy.save(to: defaults) }
        #expect(try FullscreenPolicy.load(from: defaults).delayMilliseconds == 410)
        policy.delayMilliseconds = 1001
        defaults.set(try PropertyListEncoder().encode(policy), forKey: FullscreenPolicy.policyKey)
        #expect(throws: FullscreenPolicy.InvalidPreference.self) { try FullscreenPolicy.load(from: defaults) }
        defaults.set("invalid", forKey: FullscreenPolicy.policyKey)
        #expect(throws: FullscreenPolicy.InvalidPreference.self) { try FullscreenPolicy.load(from: defaults) }
        defaults.set(Data([0, 1]), forKey: FullscreenPolicy.policyKey)
        #expect(throws: DecodingError.self) { try FullscreenPolicy.load(from: defaults) }
    }

    @Test @MainActor func aRelaunchBelongsToJustOneEligibleLaunch() throws {
        let suite = "LegacyFullscreenTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "reopenFullscreen.v1"
        defaults.set(["editor", "integrated", "excluded", "neverLaunched"], forKey: key)
        let restoration = FullscreenRestoration(defaults: defaults)
        defer { restoration.stop() }
        var policy = FullscreenPolicy()
        policy.enabled = false
        restoration.update(policy)
        #expect(defaults.stringArray(forKey: key)?.count == 4)
        policy.enabled = true
        policy.rememberFullscreen = true
        policy.overrides = ["excluded": .exclude]
        restoration.update(policy)
        #expect(!restoration.consumeLaunch(for: "excluded", integrated: false))
        #expect(!restoration.consumeLaunch(for: "integrated", integrated: true))
        #expect(!restoration.consumeLaunch(for: "integrated", integrated: false))
        #expect(restoration.consumeLaunch(for: "editor", integrated: false))
        #expect(!restoration.consumeLaunch(for: "editor", integrated: false))
        #expect(defaults.stringArray(forKey: key) == ["neverLaunched"])
        policy.rememberFullscreen = false
        restoration.update(policy)
        #expect(defaults.object(forKey: key) == nil)
    }

    @Test func expiredRelaunchStopsBeforeConsultingAnotherApp() async {
        do {
            _ = try await WindowAccess.shared.setFullscreen(true, pid: 0, panel: .zero,
                                                           deadline: .now - .milliseconds(1))
            Issue.record("An expired request should fail")
        } catch WindowControl.Failure.timedOut {
            // The deadline check precedes even the first focused-window lookup.
        } catch {
            Issue.record("Unexpected error for an expired request: \(error)")
        }
    }

    @Test @MainActor func shortcutUsesPhysicalKeyAndUsualModifiers() throws {
        func event(_ flags: NSEvent.ModifierFlags, _ letter: String, _ code: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 1, windowNumber: 0, context: nil, characters: letter,
                charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
        }
        #expect(Shortcut(event: try event([], "f", 3)) == nil)
        #expect(Shortcut(event: try event(.shift, "F", 3)) == nil)
        #expect(Shortcut(event: try event(.command, "!", 18)) == nil)
        let shortcut = try #require(Shortcut(event: event([.command, .control, .capsLock], "f", 3)))
        #expect(shortcut.label == "⌃⌘F")
        #expect(shortcut.matches(try event([.command, .control], "F", 3)))
        #expect(!shortcut.matches(try event([.command, .control], "f", 4)))
        #expect(!shortcut.matches(try event([.command, .control, .shift], "f", 3)))
        #expect(Shortcut(event: try event(.option, " ", 49))?.label == "⌥Space")
        let shifted = try event([.control, .shift], "!", 18)
        if shifted.characters(byApplyingModifiers: []) == "1" {
            #expect(Shortcut(event: shifted)?.label == "⌃⇧1")
        }
    }
}
