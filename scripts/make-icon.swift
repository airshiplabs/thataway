// Usage: swift scripts/make-icon.swift
// Draws the app icon and writes Resources/AppIcon.icns.
import AppKit
import SwiftUI

let canvas: CGFloat = 1024

func drawIcon(in context: CGContext) {
    context.translateBy(x: 0, y: canvas)
    context.scaleBy(x: 1, y: -1)

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = RoundedRectangle(cornerRadius: 186, style: .continuous).path(in: body).cgPath

    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -10),
        blur: 24,
        color: CGColor(gray: 0, alpha: 0.3)
    )
    context.addPath(bodyPath)
    context.setFillColor(CGColor(red: 1, green: 0.45, blue: 0.2, alpha: 1))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(bodyPath)
    context.clip()
    let colors = [
        CGColor(red: 1.0, green: 0.72, blue: 0.22, alpha: 1),
        CGColor(red: 1.0, green: 0.42, blue: 0.24, alpha: 1),
        CGColor(red: 0.93, green: 0.22, blue: 0.38, alpha: 1),
    ] as CFArray
    let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: colors,
        locations: [0, 0.55, 1]
    )!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: body.minX, y: body.minY),
        end: CGPoint(x: body.maxX, y: body.maxY),
        options: []
    )
    context.restoreGState()

    let white = CGColor(gray: 1, alpha: 1)
    let outline = CGRect(x: 284, y: 300, width: 420, height: 236)
    let pointerTip = CGPoint(x: 570, y: 432)
    let pointerSize: CGFloat = 330
    let pointerShape: [CGPoint] = [
        CGPoint(x: 0, y: 0),
        CGPoint(x: 0, y: 0.74),
        CGPoint(x: 0.2, y: 0.57),
        CGPoint(x: 0.33, y: 0.87),
        CGPoint(x: 0.46, y: 0.81),
        CGPoint(x: 0.33, y: 0.52),
        CGPoint(x: 0.58, y: 0.52),
    ]
    let pointer = CGMutablePath()
    pointer.addLines(between: pointerShape.map {
        CGPoint(x: pointerTip.x + $0.x * pointerSize, y: pointerTip.y + $0.y * pointerSize)
    })
    pointer.closeSubpath()

    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -8),
        blur: 20,
        color: CGColor(red: 0.5, green: 0.05, blue: 0.1, alpha: 0.35)
    )
    context.beginTransparencyLayer(auxiliaryInfo: nil)

    context.addPath(
        RoundedRectangle(cornerRadius: 56, style: .continuous).path(in: outline).cgPath
    )
    context.setStrokeColor(white)
    context.setLineWidth(36)
    context.strokePath()

    context.setLineJoin(.round)
    context.setBlendMode(.clear)
    context.addPath(pointer)
    context.setLineWidth(84)
    context.strokePath()

    context.setBlendMode(.normal)
    context.addPath(pointer)
    context.setFillColor(white)
    context.setStrokeColor(white)
    context.setLineWidth(30)
    context.drawPath(using: .fillStroke)

    context.endTransparencyLayer()
    context.restoreGState()
}

func renderPNG(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    context.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    drawIcon(in: context)
    return bitmap.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("Thataway-\(UUID().uuidString)")
    .appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for points in [16, 32, 128, 256, 512] {
    try renderPNG(pixels: points)
        .write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try renderPNG(pixels: points * 2)
        .write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let output = root.appendingPathComponent("Resources/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: iconset.deletingLastPathComponent())
guard iconutil.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(iconutil.terminationStatus)")
}
print(output.path)
