import AppKit
import LegacyFullscreenKit

struct ApplicationInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL?
    let declared: Bool

    @MainActor
    init(id: String, url: URL? = nil) {
        self.id = id
        self.url = url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        let bundle = self.url.flatMap { Bundle(url: $0) }
        self.name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? self.url?.deletingPathExtension().lastPathComponent ?? id
        self.declared = (bundle?.object(forInfoDictionaryKey: "LegacyFullscreenIntegrationVersion") as? Int) == 1
    }

    @MainActor var icon: NSImage {
        guard let url else { return NSWorkspace.shared.icon(for: .application) }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
