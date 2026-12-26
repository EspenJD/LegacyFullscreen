import SwiftUI
import LegacyFullscreenKit

struct ApplicationsView: View {
    @Bindable var controller: Controller
    @State private var filter = ""

    private var visible: [ApplicationInfo] {
        guard !filter.isEmpty else { return controller.apps }
        return controller.apps.filter {
            $0.name.localizedCaseInsensitiveContains(filter) || $0.id.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        let rows = visible
        VStack(spacing: 0) {
            HStack {
                TextField("Filter applications", text: $filter)
                    .textFieldStyle(.roundedBorder)
                Button("Add Applications…", systemImage: "plus", action: controller.addApps)
                    .buttonStyle(.glass)
            }
            .padding()
            List(rows) { app in
                HStack(spacing: 10) {
                    Image(nsImage: app.icon).resizable().frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).lineLimit(1)
                        Text(app.declared ? "Integrated window" : "Native fullscreen Space")
                            .foregroundStyle(.secondary).font(.caption)
                    }
                    Spacer()
                    Picker("Layout for \(app.name)", selection: Binding(
                        get: { controller.policy.overrides[app.id] },
                        set: { controller.policy.overrides[app.id] = $0 }
                    )) {
                        Text("Default").tag(FullscreenPolicy.Mode?.none)
                        Divider()
                        ForEach(FullscreenPolicy.Mode.allCases.filter { app.declared || $0 != .protect }) { mode in
                            Text(mode.label).tag(Optional(mode))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(.vertical, 3)
            }
            .overlay {
                if rows.isEmpty { ContentUnavailableView.search(text: filter) }
            }
        }
        .onAppear(perform: controller.refreshApplications)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshApplications()
        }
    }
}
