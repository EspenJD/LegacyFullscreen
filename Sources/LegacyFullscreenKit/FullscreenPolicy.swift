import Foundation

/// Shared by the Space controller and integrated windows. The Dock domain is read-only.
public struct FullscreenPolicy: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable, Identifiable {
        case extend, protect, exclude

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .extend: "Behind camera"
            case .protect: "Protect controls"
            case .exclude: "System fullscreen"
            }
        }
    }

    public static let controllerID = "com.EspenJD.LegacyFullscreen"
    public static let updated = Notification.Name(controllerID + ".policyChanged")
    public static let policyKey = "fullscreenPolicy.v1"
    public var enabled = true
    public var defaultMode: Mode = .extend
    public var overrides: [String: Mode] = [:]
    public var delayMilliseconds: Int?
    public var overrideGreenButton = true
    public var fullscreenShortcut: Shortcut? = .fullscreen
    public var controlsShortcut: Shortcut? = .controls

    public static var dockDelayMilliseconds: Int {
        let seconds = DockPush.Tuning.system(overrideMilliseconds: nil).duration
        return Int((min(seconds, 86_400) * 1000).rounded())
    }
    public var rememberFullscreen = false
    public var animateEntry = true

    public enum InvalidPreference: Error, LocalizedError {
        case format
        case delay

        public var errorDescription: String? {
            switch self {
            case .format: "The stored fullscreen policy has an invalid format."
            case .delay: "The reveal delay must be between 0 and 1000 ms."
            }
        }
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        defaultMode = try values.decode(Mode.self, forKey: .defaultMode)
        overrides = try values.decode([String: Mode].self, forKey: .overrides)
        delayMilliseconds = try values.decodeIfPresent(Int.self, forKey: .delayMilliseconds)
        rememberFullscreen = try values.decode(Bool.self, forKey: .rememberFullscreen)
        animateEntry = try values.decode(Bool.self, forKey: .animateEntry)
        let existing = try values.decodeIfPresent(Shortcut.self, forKey: .fullscreenShortcut)
        if values.contains(.overrideGreenButton) {
            overrideGreenButton = try values.decode(Bool.self, forKey: .overrideGreenButton)
            // An absent optional in the new format means the user cleared it.
            fullscreenShortcut = existing
            controlsShortcut = try values.decodeIfPresent(Shortcut.self, forKey: .controlsShortcut)
        } else {
            fullscreenShortcut = existing ?? .fullscreen
            if existing?.hasSameKeys(as: .controls) == true { controlsShortcut = nil }
        }
    }

    public func mode(for appID: String) -> Mode {
        enabled ? overrides[appID] ?? defaultMode : .exclude
    }

    public var extendsOrdinaryApps: Bool {
        enabled && (defaultMode == .extend || overrides.values.contains(.extend))
    }

    public var hasActiveLayouts: Bool {
        enabled && (defaultMode != .exclude || overrides.values.contains { $0 != .exclude })
    }

    func mode(for appID: String, requested: Bool) -> Mode {
        overrideGreenButton || requested ? mode(for: appID) : .exclude
    }

    public static func load(from defaults: UserDefaults) throws -> Self {
        guard let value = defaults.object(forKey: policyKey) else { return Self() }
        guard let data = value as? Data else { throw InvalidPreference.format }
        let result = try PropertyListDecoder().decode(Self.self, from: data)
        try result.validate()
        return result
    }

    public func save(to defaults: UserDefaults) throws {
        try validate()
        defaults.set(try PropertyListEncoder().encode(self), forKey: Self.policyKey)
    }

    private func validate() throws {
        if let delayMilliseconds, !(0...1000).contains(delayMilliseconds) {
            throw InvalidPreference.delay
        }
    }
}
