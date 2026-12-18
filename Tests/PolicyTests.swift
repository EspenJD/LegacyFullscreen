import AppKit
import Testing
@testable import LegacyFullscreenKit

struct PolicyTests {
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
    }
}
