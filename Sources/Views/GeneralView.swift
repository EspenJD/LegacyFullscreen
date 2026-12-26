import SwiftUI
import LegacyFullscreenKit
import ServiceManagement

struct GeneralView: View {
    @Bindable var controller: Controller
    @State private var draggedDelay: Int?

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
                        Slider(value: Binding(get: { Double(draggedDelay ?? current) },
                            set: { value in
                                if draggedDelay != nil { draggedDelay = Int(value) }
                                else { controller.policy.delayMilliseconds = Int(value) }
                            }), in: 0...1000, step: 10, onEditingChanged: { editing in
                                if editing { draggedDelay = controller.policy.delayMilliseconds }
                                else { commitDelay() }
                            })
                            .frame(maxWidth: 180)
                            .accessibilityLabel("Push duration in milliseconds")
                        Text("\(draggedDelay ?? current) ms").monospacedDigit().frame(minWidth: 65, alignment: .trailing)
                    }
                    .onDisappear(perform: commitDelay)
                }
            }
            Section("Application") {
                Picker("Show in", selection: $controller.presentation) {
                    ForEach(Presentation.allCases) { value in Text(value.label).tag(value) }
                }
                if controller.loginStatus == .requiresApproval {
                    LabeledContent("Launch at login") {
                        Text("Approval required").foregroundStyle(.secondary)
                        Button("Open Login Items", action: SMAppService.openSystemSettingsLoginItems)
                        Button("Remove") { controller.setLogin(false) }
                            .disabled(controller.changingLogin)
                    }
                } else {
                    Toggle("Launch at login", isOn: Binding(
                        get: { controller.loginStatus == .enabled },
                        set: { controller.setLogin($0) }))
                        .disabled(controller.changingLogin)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func commitDelay() {
        if let draggedDelay, controller.policy.delayMilliseconds != nil {
            controller.policy.delayMilliseconds = draggedDelay
        }
        draggedDelay = nil
    }
}
