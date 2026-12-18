import AppKit

struct DisplayLayout: Equatable {
    let bounds: CGRect
    let inset: CGFloat
    let builtIn: Bool
    let mirrored: Bool
    let leading: CGRect?
    let trailing: CGRect?

    init(bounds: CGRect, inset: CGFloat, builtIn: Bool, mirrored: Bool, leading: CGRect?, trailing: CGRect?) {
        self.bounds = bounds
        self.inset = inset
        self.builtIn = builtIn
        self.mirrored = mirrored
        self.leading = leading
        self.trailing = trailing
    }

    @MainActor
    init?(_ screen: NSScreen) {
        guard let id = screen.cgDirectDisplayID else { return nil }
        self.init(bounds: screen.frame, inset: screen.safeAreaInsets.top,
                  builtIn: CGDisplayIsBuiltin(id) != 0, mirrored: CGDisplayIsInMirrorSet(id) != 0,
                  leading: screen.auxiliaryTopLeftArea, trailing: screen.auxiliaryTopRightArea)
    }

    var eligible: Bool {
        guard builtIn, !mirrored, inset > 0, inset < bounds.height, let leading, let trailing else { return false }
        return !leading.isEmpty && !trailing.isEmpty && leading.maxX < trailing.minX
            && bounds.contains(leading) && bounds.contains(trailing)
            && leading.maxY == bounds.maxY && trailing.maxY == bounds.maxY
    }

    /// Preserve AppKit's proposed frame for split tiles, animations and other screens.
    func extendedFrame(for proposal: CGRect) -> CGRect? {
        let missing = bounds.height - proposal.height
        guard eligible, !proposal.isEmpty, proposal.minX == bounds.minX, proposal.minY == bounds.minY,
              proposal.width == bounds.width, missing >= inset, missing <= inset + 2 else { return nil }
        return bounds
    }
}
