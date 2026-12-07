#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 4 else {
    fputs("Usage: make_icons.swift <source.png> <out_AppIcon.icns> <out_menubar_64.png> [out_readme_512.png]\n", stderr)
    exit(1)
}

let sourcePath = CommandLine.arguments[1]
let icnsPath = CommandLine.arguments[2]
let menuBarPath = CommandLine.arguments[3]
let readmePath = CommandLine.arguments.count >= 5 ? CommandLine.arguments[4] : nil

guard let source = NSImage(contentsOfFile: sourcePath) else {
    fputs("Failed to load image at \(sourcePath)\n", stderr)
    exit(1)
}

func renderPNGData(_ image: NSImage, size: Int) -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fputs("Failed to create bitmap rep\n", stderr)
        exit(1)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG\n", stderr)
        exit(1)
    }
    return data
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

// 1. macOS squircle icon with standard ~10% padding and subtle shadow
let canvasSize: CGFloat = 1024
let inset: CGFloat = 100
let iconRect = NSRect(x: inset, y: inset, width: canvasSize - inset * 2, height: canvasSize - inset * 2)
let radius: CGFloat = iconRect.width * 0.2237

let squircle = NSImage(size: NSSize(width: canvasSize, height: canvasSize), flipped: false) { _ in
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowOffset = NSSize(width: 0, height: -18)
    shadow.shadowBlurRadius = 28
    shadow.set()

    let bgPath = NSBezierPath(roundedRect: iconRect, xRadius: radius, yRadius: radius)
    NSColor.white.setFill()
    bgPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    let clipPath = NSBezierPath(roundedRect: iconRect, xRadius: radius, yRadius: radius)
    clipPath.addClip()
    source.draw(in: iconRect, from: NSRect(origin: .zero, size: source.size), operation: .sourceOver, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()

    let strokePath = NSBezierPath(roundedRect: iconRect.insetBy(dx: 1.5, dy: 1.5), xRadius: radius - 1.5, yRadius: radius - 1.5)
    NSColor.white.withAlphaComponent(0.18).setStroke()
    strokePath.lineWidth = 3
    strokePath.stroke()

    return true
}

// Build valid Apple ICNS container with PNG-encoded representations
let icnsEntries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512),
]

var pngCache: [Int: Data] = [:]
var body = Data()
for (fourCC, px) in icnsEntries {
    let png = pngCache[px] ?? {
        let d = renderPNGData(squircle, size: px)
        pngCache[px] = d
        return d
    }()
    body.append(fourCC.data(using: .ascii)!)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icnsData = Data()
icnsData.append("icns".data(using: .ascii)!)
appendUInt32BE(UInt32(8 + body.count), to: &icnsData)
icnsData.append(body)
try! icnsData.write(to: URL(fileURLWithPath: icnsPath))

if let readmePath {
    let readmePNG = pngCache[512] ?? renderPNGData(squircle, size: 512)
    try! readmePNG.write(to: URL(fileURLWithPath: readmePath))
}

// 2. Menu bar crisp 64x64 icon
let menuBarPNG = renderPNGData(source, size: 64)
try! menuBarPNG.write(to: URL(fileURLWithPath: menuBarPath))
