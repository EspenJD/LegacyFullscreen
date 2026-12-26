import SwiftUI
import LegacyFullscreenKit

struct DiagnosticsView: View {
    let controller: Controller

    var body: some View {
        Form {
            Section("Built-in display") {
                if let screen = controller.panel {
                    LabeledContent("Display", value: screen.localizedName)
                    LabeledContent("Full size", value: "\(Int(screen.frame.width)) × \(Int(screen.frame.height)) pt")
                    LabeledContent("Camera inset", value: "\(Int(screen.safeAreaInsets.top)) pt")
                    LabeledContent("Backing scale", value: "\(Int(screen.backingScaleFactor))×")
                } else {
                    LabeledContent("Notched display", value: "Unavailable")
                }
            }
            Section("Compatibility") {
                LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Native Space controls", value: FullscreenManager.available ? "Available" : "Unavailable")
                LabeledContent("Fullscreen coverage", value: controller.integrationStatus)
                LabeledContent("Extended Spaces", value: String(controller.managedCount))
                LabeledContent("Last fullscreen check", value: controller.lastResult)
                LabeledContent("Last controls check", value: controller.lastControls)
                LabeledContent(WindowControl.permissionName, value: controller.accessibilityGranted ? "Allowed" : "Not granted")
                LabeledContent("Reveal in other apps", value: controller.revealStatus)
                LabeledContent("Dock push duration", value: "\(controller.dockDelay) ms")
                LabeledContent("LegacyFullscreen", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
            }
            Button("Refresh Diagnostics", systemImage: "arrow.clockwise", action: controller.refreshDiagnostics)
        }
        .formStyle(.grouped)
        .onAppear(perform: controller.refresh)
    }
}
