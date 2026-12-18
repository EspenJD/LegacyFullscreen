#!/usr/bin/env swift
import AppKit

// Regenerate the macOS AppIcon set from the project root.
let catalog = URL(fileURLWithPath: "Resources/Assets.xcassets")
let icons = catalog.appending(path: "AppIcon.appiconset")
try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)

func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

func render(size: Int) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let scale = CGFloat(size) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let small = size <= 32
    let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let border = NSBezierPath(roundedRect: rect, xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
    shadow.shadowBlurRadius = 24 * scale
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.set()
    color(0x0B2447).setFill()
    border.fill()
    NSGraphicsContext.restoreGraphicsState()
    border.addClip()
    NSGradient(colors: [color(0x77FAED), color(0x1683FD), color(0x3233BC), color(0x28145B)])?
        .draw(from: CGPoint(x: 810, y: 925), to: CGPoint(x: 185, y: 65), options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    let gleam = NSBezierPath()
    gleam.move(to: CGPoint(x: 40, y: 240))
    gleam.curve(to: CGPoint(x: 968, y: 845), controlPoint1: CGPoint(x: 230, y: 665),
                controlPoint2: CGPoint(x: 620, y: 365))
    gleam.line(to: CGPoint(x: 968, y: 0))
    gleam.line(to: CGPoint(x: 40, y: 0))
    gleam.close()
    NSGradient(starting: color(0x142067).withAlphaComponent(0.12), ending: color(0x26DFFF).withAlphaComponent(0.55))?
        .draw(in: gleam, angle: 48)
    let lip = NSBezierPath(roundedRect: rect.insetBy(dx: 5, dy: 5), xRadius: 181, yRadius: 181)
    NSColor.white.withAlphaComponent(0.38).setStroke()
    lip.lineWidth = 9
    lip.stroke()
    let camera = NSBezierPath(roundedRect: CGRect(x: 383, y: 835, width: 258, height: 144), xRadius: 39, yRadius: 39)
    color(0x0C1831).setFill()
    camera.fill()
    if !small {
        color(0x293E5C).setFill()
        NSBezierPath(ovalIn: CGRect(x: 500, y: 868, width: 24, height: 24)).fill()
    }
    let arrows = NSBezierPath()
    arrows.lineCapStyle = .round
    arrows.lineJoinStyle = .round
    arrows.lineWidth = small ? 95 : 76
    for flipped in [false, true] {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            flipped ? CGPoint(x: 1024 - x, y: 1024 - y) : CGPoint(x: x, y: y)
        }
        arrows.move(to: point(303, 507))
        arrows.line(to: point(303, 721))
        arrows.line(to: point(517, 721))
        arrows.move(to: point(310, 714))
        arrows.line(to: point(453, 571))
    }
    shadow.shadowOffset = NSSize(width: 0, height: -8 * scale)
    shadow.shadowBlurRadius = 12 * scale
    shadow.shadowColor = color(0x020833).withAlphaComponent(0.42)
    shadow.set()
    NSColor.white.setStroke()
    arrows.stroke()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return png
}

let info: [String: Any] = ["author": "xcode", "version": 1]
let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
var images = [[String: String]]()
var written = Set<Int>()
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let width = points * scale
        let name = "Icon-\(width).png"
        if written.insert(width).inserted {
            try render(size: width).write(to: icons.appending(path: name), options: .atomic)
        }
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
try JSONSerialization.data(withJSONObject: ["info": info], options: options)
    .write(to: catalog.appending(path: "Contents.json"))
try JSONSerialization.data(withJSONObject: ["images": images, "info": info], options: options)
    .write(to: icons.appending(path: "Contents.json"))
