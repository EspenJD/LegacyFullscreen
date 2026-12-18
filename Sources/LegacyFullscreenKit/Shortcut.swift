import AppKit

/// A physical key plus the standard macOS modifiers. No global keystroke observer.
public struct Shortcut: Codable, Hashable, Sendable {
    public let keyCode: UInt16
    public let modifiers: UInt
    private let character: String

    public var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    public var label: String {
        var value = ""
        if flags.contains(.control) { value += "⌃" }
        if flags.contains(.option) { value += "⌥" }
        if flags.contains(.shift) { value += "⇧" }
        if flags.contains(.command) { value += "⌘" }
        return value + character
    }

    public init?(event: NSEvent) {
        let flags = Self.normalized(event.modifierFlags)
        guard event.type == .keyDown, !flags.intersection([.control, .option, .command]).isEmpty,
              let text = event.charactersIgnoringModifiers?.uppercased(), text.count == 1,
              let character = text.first, character.isLetter || character.isNumber || character == " " else { return nil }
        self.character = text == " " ? "Space" : text
        keyCode = event.keyCode
        modifiers = flags.rawValue
    }

    public func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == keyCode && Self.normalized(event.modifierFlags) == flags
    }

    private static func normalized(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags.intersection([.control, .option, .command, .shift])
    }
}
