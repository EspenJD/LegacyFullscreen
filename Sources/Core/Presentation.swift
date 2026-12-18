import Foundation

enum Presentation: String, CaseIterable, Identifiable {
    case menuBar, background, application
    var id: String { rawValue }

    var label: String {
        switch self {
        case .menuBar: "Menu bar"
        case .background: "Background"
        case .application: "Dock and menu bar"
        }
    }
}
