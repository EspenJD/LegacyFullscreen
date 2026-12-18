import SwiftUI

struct SettingsView: View {
    @Bindable var controller: Controller
    @State private var selected: Page? = .general

    enum Page: String, Identifiable, CaseIterable {
        case general = "General"
        case apps = "Applications"
        case shortcuts = "Shortcuts"
        case diagnostics = "Diagnostics"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: "gearshape"
            case .apps: "square.grid.2x2"
            case .shortcuts: "keyboard"
            case .diagnostics: "waveform.path.ecg"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $selected) { page in
                Label(page.rawValue, systemImage: page.icon).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 158, ideal: 175, max: 240)
            .safeAreaInset(edge: .bottom) {
                Label(controller.policy.enabled ? "Enabled" : "Disabled",
                      systemImage: controller.policy.enabled ? "checkmark.circle.fill" : "pause.circle.fill")
                    .font(.callout)
                    .foregroundStyle(controller.policy.enabled ? Color.green : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        } detail: {
            Group {
                switch selected ?? .general {
                case .general: GeneralView(controller: controller)
                case .apps: ApplicationsView(controller: controller)
                case .shortcuts: ShortcutsView(controller: controller)
                case .diagnostics: DiagnosticsView(controller: controller)
                }
            }
            .navigationTitle((selected ?? .general).rawValue)
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button("Open Test Window", systemImage: "macwindow.badge.plus", action: controller.openPreview)
                        .labelStyle(.titleAndIcon)
                        .disabled(controller.panel == nil)
                }
            }
        }
        .frame(minWidth: 690, minHeight: 570)
        .alert("LegacyFullscreen", isPresented: Binding(get: { controller.issue != nil }, set: { if !$0 { controller.issue = nil } })) {
            Button("OK") { controller.issue = nil }
        } message: {
            Text(controller.issue ?? "")
        }
    }
}
