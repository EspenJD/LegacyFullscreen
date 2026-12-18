import AppKit
import LegacyFullscreenKit

/// Static calibration marks. The first colored row belongs to the actual content view.
@MainActor
final class TestPattern: NSView {
    private let control = NSButton(title: "Enter Full Screen", target: nil, action: #selector(NSWindow.toggleFullScreen(_:)))
    private let measurement = NSTextField(labelWithString: "")
    private var isFullscreen: Bool { window?.styleMask.contains(.fullScreen) == true }
    private var accent: NSColor { NSColor(srgbRed: 0.33, green: 0.93, blue: 0.94, alpha: 1) }
    private var quiet: NSColor { NSColor(srgbRed: 0.68, green: 0.79, blue: 0.92, alpha: 1) }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = NSAppearance(named: .darkAqua)
        control.bezelStyle = .push
        control.controlSize = .large
        control.imagePosition = .imageLeading
        control.imageHugsTitle = true
        measurement.textColor = .white
        measurement.alignment = .center
        measurement.setAccessibilityLabel("Content size")
        addSubview(measurement)
        addSubview(control)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard let window else { return }
        control.target = window
        for name in [LegacyFullscreenWindow.stateDidChange, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification] {
            center.addObserver(self, selector: #selector(refresh), name: name, object: window)
        }
        refresh()
    }

    @objc private func refresh() {
        control.title = isFullscreen ? "Exit Full Screen" : "Enter Full Screen"
        let symbol = isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let fontSize = min(58, max(30, bounds.width * 0.054))
        measurement.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
        measurement.stringValue = dimensions(bounds.size, unit: "pt")
        let height = measurement.intrinsicContentSize.height
        measurement.frame = CGRect(x: 0, y: (bounds.midY - 17 - height / 2).rounded(),
                                   width: bounds.width, height: height)
        control.sizeToFit()
        control.setFrameOrigin(NSPoint(x: (bounds.midX - control.frame.width / 2).rounded(),
                                       y: (bounds.midY + (bounds.height < 360 ? 44 : 62)).rounded()))
    }

    override func draw(_ dirtyRect: NSRect) {
        let surface = NSColor(srgbRed: 0.027, green: 0.058, blue: 0.12, alpha: 1)
        surface.setFill()
        bounds.fill()
        let glow = NSColor(srgbRed: 0.064, green: 0.19, blue: 0.35, alpha: 1)
        let center = CGPoint(x: bounds.midX, y: bounds.height * 0.30)
        NSGradient(starting: glow, ending: surface)?
            .draw(fromCenter: center, radius: 0, toCenter: center, radius: bounds.width * 0.60, options: [])
        grid()
        let inset = window?.screen?.safeAreaInsets.top ?? 0
        let band = max(inset, 24)
        topEdge(height: band)
        let area = convertToBacking(bounds)
        let labelY = bounds.midY - (bounds.height < 360 ? 58 : 74)
        text("LegacyFullscreen", center: CGPoint(x: bounds.midX, y: labelY),
             font: .systemFont(ofSize: 16, weight: .semibold), color: accent)
        text(dimensions(area.size, unit: "px"), center: CGPoint(x: bounds.midX, y: bounds.midY + (bounds.height < 360 ? 16 : 25)),
             font: .monospacedDigitSystemFont(ofSize: 16, weight: .regular), color: quiet)
        let infoFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let frameTop = window?.frame.maxY ?? 0
        let gap = (window?.screen?.frame.maxY ?? frameTop) - frameTop
        let info = isFullscreen ? "Top gap   \(Int(gap.rounded())) pt" : "Camera inset   \(Int(inset)) pt"
        let state: String
        if !isFullscreen { state = "Windowed" }
        else if (window as? LegacyFullscreenWindow)?.fullscreenState == .unavailable { state = "Extension unavailable" }
        else if gap > 0 { state = "System fullscreen" }
        else if safeAreaInsets.top > 0 { state = "Protected controls" }
        else { state = "Full panel" }
        let bottom = bounds.maxY - 31
        text(state, center: CGPoint(x: 38 + width(state, infoFont) / 2, y: bottom), font: infoFont, color: .white)
        text(info, center: CGPoint(x: bounds.maxX - 38 - width(info, infoFont) / 2, y: bottom), font: infoFont, color: quiet)
    }

    private func topEdge(height: CGFloat) {
        let strip = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        let colors = [accent, NSColor(srgbRed: 0.13, green: 0.49, blue: 1, alpha: 1),
                      NSColor(srgbRed: 0.54, green: 0.41, blue: 0.99, alpha: 1)]
        NSGradient(colors: colors)?.draw(in: strip, angle: 0)
        NSColor.white.withAlphaComponent(0.75).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        for x in stride(from: 0, to: Int(bounds.width), by: 8) {
            let length = x.isMultiple(of: 64) ? 12 : (x.isMultiple(of: 32) ? 7 : 4)
            NSRect(x: x, y: 0, width: 1, height: length).fill()
        }
    }

    private func grid() {
        let size: CGFloat = bounds.width > 1000 ? 64 : 48
        NSColor.white.withAlphaComponent(0.045).setFill()
        for x in stride(from: bounds.midX.truncatingRemainder(dividingBy: size), to: bounds.width, by: size) {
            CGRect(x: floor(x), y: 0, width: 1, height: bounds.height).fill()
        }
        for y in stride(from: bounds.midY.truncatingRemainder(dividingBy: size), to: bounds.height, by: size) {
            CGRect(x: 0, y: floor(y), width: bounds.width, height: 1).fill()
        }
        for side: CGFloat in [0, 1] {
            for y in stride(from: 48, to: Int(bounds.height) - 44, by: 8) {
                let length: CGFloat = y.isMultiple(of: 64) ? 14 : 5
                quiet.withAlphaComponent(y.isMultiple(of: 64) ? 0.6 : 0.25).setFill()
                CGRect(x: side * (bounds.width - length), y: CGFloat(y), width: length, height: 1).fill()
            }
        }
    }

    private func dimensions(_ size: CGSize, unit: String) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded())) \(unit)"
    }

    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        text.size(withAttributes: [.font: font]).width
    }

    private func text(_ text: String, center: CGPoint, font: NSFont, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: (center.x - size.width / 2).rounded(), y: (center.y - size.height / 2).rounded()),
                  withAttributes: attributes)
    }
}
