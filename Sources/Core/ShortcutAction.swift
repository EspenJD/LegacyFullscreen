enum ShortcutAction: UInt32, Identifiable, CaseIterable {
    case settings = 1
    case toggle
    case fullscreen
    var id: UInt32 { rawValue }
    var label: String {
        switch self {
        case .settings: "Open Settings"
        case .toggle: "Enable or disable"
        case .fullscreen: "Toggle fullscreen"
        }
    }
}
