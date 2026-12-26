import SwiftUI
import LegacyFullscreenKit

struct ShortcutsView: View {
    @Bindable var controller: Controller
    @State private var recording: ShortcutAction?
    @State private var monitor: Any?

    var body: some View {
        Form {
            Section("Global") {
                row(.settings)
                row(.toggle)
            }
            Section("Fullscreen") {
                row(.fullscreen)
                row(.controls)
                Toggle("Override green fullscreen button", isOn: $controller.policy.overrideGreenButton)
                    .help("Turn off to keep standard fullscreen for the green button. Use the shortcut to extend a window.")
                if !controller.accessibilityGranted {
                    LabeledContent("Control other windows") {
                        Button(WindowControl.permissionAction, action: controller.requestAccess)
                            .help("Privacy & Security → \(WindowControl.permissionName)")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear(perform: finish)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in finish() }
    }

    private func row(_ action: ShortcutAction) -> some View {
        LabeledContent(action.label) {
            Button(recording == action ? "Press keys…" : controller.shortcuts[action]?.label ?? "Record Shortcut") {
                if recording == action { finish() } else { start(action) }
            }
            .buttonStyle(.glass)
            .accessibilityLabel("\(action.label), \(recording == action ? "Press keys" : controller.shortcuts[action]?.label ?? "Unassigned")")
            if controller.shortcuts[action] != nil {
                Button("Clear \(action.label)", systemImage: "xmark.circle.fill") {
                    finish()
                    controller.record(nil, for: action)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).labelStyle(.iconOnly)
            }
        }
    }

    private func start(_ action: ShortcutAction) {
        finish()
        recording = action
        controller.beginRecording()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.isARepeat { return }
                finish()
                switch event.keyCode {
                case 53: break
                case 51, 117: controller.record(nil, for: action)
                default:
                    if let key = Shortcut(event: event) {
                        controller.record(key, for: action)
                    } else {
                        controller.issue = "Use Command, Control or Option with a letter, digit or Space."
                    }
                }
            }
            return nil
        }
        if monitor == nil {
            finish()
            controller.issue = "The shortcut recorder could not start."
        }
    }

    private func finish() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        controller.endRecording()
    }
}
