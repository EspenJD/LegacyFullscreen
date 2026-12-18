import SwiftUI
import LegacyFullscreenKit
import ServiceManagement

struct GeneralView: View {
    @Bindable var controller: Controller

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $controller.policy.enabled) {
                    HStack(spacing: 14) {
                        DisplayMark(extended: controller.policy.enabled && controller.policy.defaultMode != .exclude)
                            .frame(width: 85, height: 58)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("LegacyFullscreen").font(.title3.bold())
                            Text(controller.panel?.localizedName ?? "No notched display").foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityLabel("Enable LegacyFullscreen")
                .padding(.vertical, 4)
                LabeledContent("Fullscreen coverage", value: controller.integrationStatus)
                Picker("Default layout", selection: $controller.policy.defaultMode) {
                    ForEach(FullscreenPolicy.Mode.allCases) { mode in
                        Text(mode == .protect ? "Protect controls (integrated only)" : mode.label).tag(mode)
                    }
                }
                Toggle("Override green fullscreen button", isOn: $controller.policy.overrideGreenButton)
                    .help("Turn off to keep standard fullscreen for the green button. Use the shortcut to extend a window.")
                Toggle(controller.accessibilityGranted ? "Remember fullscreen between launches" : "Remember fullscreen in integrated windows",
                       isOn: $controller.policy.rememberFullscreen)
                Toggle("Animate integrated windows", isOn: $controller.policy.animateEntry)
            }
            Section("Menu bar") {
                LabeledContent("Reveal in other apps") {
                    Text(controller.revealStatus)
                    if !controller.accessibilityGranted {
                        Button(WindowControl.permissionAction, action: controller.requestAccess)
                            .help("Privacy & Security → \(WindowControl.permissionName)")
                    }
                }
                Picker("Reveal delay", selection: Binding(
                    get: { controller.policy.delayMilliseconds != nil },
                    set: { controller.policy.delayMilliseconds = $0 ? min(controller.dockDelay, 1000) : nil }
                )) {
                    Text("Match Dock · \(controller.dockDelay) ms").tag(false)
                    Text("Custom").tag(true)
                }
                if let current = controller.policy.delayMilliseconds {
                    LabeledContent("Push duration") {
                        Slider(value: Binding(get: { Double(current) },
                            set: { controller.policy.delayMilliseconds = Int($0) }), in: 0...1000, step: 10)
                            .frame(maxWidth: 180)
                            .accessibilityLabel("Push duration in milliseconds")
                        Text("\(current) ms").monospacedDigit().frame(minWidth: 65, alignment: .trailing)
                    }
                }
            }
            Section("Application") {
                Picker("Show in", selection: $controller.presentation) {
                    ForEach(Presentation.allCases) { value in Text(value.label).tag(value) }
                }
                Toggle("Launch at login", isOn: Binding(
                    get: { controller.loginStatus == .enabled || controller.loginStatus == .requiresApproval },
                    set: controller.setLogin))
                    .disabled(controller.changingLogin)
                if controller.loginStatus == .requiresApproval {
                    Button("Open Login Items", action: SMAppService.openSystemSettingsLoginItems)
                }
            }
        }
        .formStyle(.grouped)
    }
}
