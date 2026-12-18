import AppKit
import Carbon.HIToolbox
import LegacyFullscreenKit

@MainActor
final class GlobalShortcuts {
    private static let signature: OSType = 0x4C465343 // LFSC
    private var handler: EventHandlerRef?
    private var registrations: [ShortcutAction: EventHotKeyRef] = [:]
    private var assigned: [ShortcutAction: Shortcut] = [:]
    private let trace = CommandLine.arguments.contains("--trace-fullscreen")
    var perform: ((ShortcutAction) -> Void)?

    func start() throws {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            guard result == noErr else { return result }
            return MainActor.assumeIsolated {
                guard hotKey.signature == GlobalShortcuts.signature, let action = ShortcutAction(rawValue: hotKey.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                let owner = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
                if owner.trace { print("HOTKEY pressed \(action)") }
                owner.perform?(action)
                return noErr
            }
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func assign(_ shortcut: Shortcut?, to action: ShortcutAction) throws {
        guard assigned[action] != shortcut else { return }
        var replacement: EventHotKeyRef?
        if let shortcut {
            try start()
            var mask = 0
            if shortcut.flags.contains(.command) { mask |= cmdKey }
            if shortcut.flags.contains(.option) { mask |= optionKey }
            if shortcut.flags.contains(.control) { mask |= controlKey }
            if shortcut.flags.contains(.shift) { mask |= shiftKey }
            let key = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            let status = RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(mask), key, GetApplicationEventTarget(),
                                             OptionBits(kEventHotKeyExclusive), &replacement)
            guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        if let old = registrations[action] { UnregisterEventHotKey(old) }
        registrations[action] = replacement
        assigned[action] = shortcut
        if trace { print("HOTKEY \(action) registered=\(replacement != nil)") }
    }

    func stop() {
        for key in registrations.values { UnregisterEventHotKey(key) }
        registrations.removeAll()
        assigned.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
