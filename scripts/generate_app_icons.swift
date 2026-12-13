#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let rootDir = URL(fileURLWithPath: CommandLine.arguments[1])

func renderMasterIcon(size: Int, circularClip: Bool = false) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let s = CGFloat(size)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    if circularClip {
        let clipPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: s, height: s), transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()
    }

    // Warm Keep Amber/Gold gradient background
    let bgColors = [
        CGColor(red: 0.996, green: 0.827, blue: 0.235, alpha: 1.0), // #FED33C
        CGColor(red: 0.965, green: 0.675, blue: 0.082, alpha: 1.0), // #F6AC15
    ] as CFArray
    let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: s),
        end: CGPoint(x: s, y: 0),
        options: []
    )

    // White rounded note sheet
    let pad = s * 0.175
    let noteRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerRadius = s * 0.105

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.05, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.18))
    let sheetPath = CGPath(roundedRect: noteRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.setFillColor(CGColor(red: 0.99, green: 0.99, blue: 1.0, alpha: 1.0))
    ctx.addPath(sheetPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle lines representing checklist / notes
    ctx.setFillColor(CGColor(red: 0.78, green: 0.82, blue: 0.89, alpha: 1.0))
    let lineX = noteRect.minX + noteRect.width * 0.14
    let lineH = s * 0.036
    let widths: [CGFloat] = [0.56, 0.70, 0.42]
    let yPositions: [CGFloat] = [0.64, 0.54, 0.44]
    for (idx, wFrac) in widths.enumerated() {
        let r = CGRect(x: lineX, y: s * yPositions[idx], width: noteRect.width * wFrac, height: lineH)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
        ctx.fillPath()
    }

    // Vibrant blue local LAN-Sync badge in bottom-right of the note
    let badgeSize = s * 0.26
    let badgeRect = CGRect(
        x: noteRect.maxX - badgeSize * 0.78,
        y: noteRect.minY - badgeSize * 0.14,
        width: badgeSize,
        height: badgeSize
    )
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: CGColor(red: 0.08, green: 0.25, blue: 0.65, alpha: 0.35))
    ctx.setFillColor(CGColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1.0)) // #2563EB
    ctx.fillEllipse(in: badgeRect)
    ctx.restoreGState()

    // Two opposing curved sync arrows inside blue badge
    let cx = badgeRect.midX
    let cy = badgeRect.midY
    let rArc = badgeSize * 0.25
    let strokeW = s * 0.028
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Top arc
    ctx.beginPath()
    ctx.addArc(center: CGPoint(x: cx, y: cy), radius: rArc, startAngle: 0.35, endAngle: .pi - 0.15, clockwise: false)
    ctx.strokePath()
    // Bottom arc
    ctx.beginPath()
    ctx.addArc(center: CGPoint(x: cx, y: cy), radius: rArc, startAngle: .pi + 0.35, endAngle: 2 * .pi - 0.15, clockwise: false)
    ctx.strokePath()

    // Arrowheads
    let headLen = badgeSize * 0.105
    let topTip = CGPoint(x: cx + cos(0.35) * rArc, y: cy + sin(0.35) * rArc)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: topTip.x - headLen * 0.7, y: topTip.y + headLen * 0.85))
    ctx.addLine(to: topTip)
    ctx.addLine(to: CGPoint(x: topTip.x + headLen * 0.85, y: topTip.y + headLen * 0.1))
    ctx.strokePath()

    let botTip = CGPoint(x: cx + cos(.pi + 0.35) * rArc, y: cy + sin(.pi + 0.35) * rArc)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: botTip.x + headLen * 0.7, y: botTip.y - headLen * 0.85))
    ctx.addLine(to: botTip)
    ctx.addLine(to: CGPoint(x: botTip.x - headLen * 0.85, y: botTip.y - headLen * 0.1))
    ctx.strokePath()

    return ctx.makeImage()!
}

func savePng(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Could not create PNG destination at \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        fatalError("Failed to write PNG to \(url.path)")
    }
}

// 1. Apple Assets.xcassets
let assetsDir = rootDir.appendingPathComponent("apple/Resources/Assets.xcassets")
let appIconSet = assetsDir.appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: appIconSet, withIntermediateDirectories: true)

let rootContents = """
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try rootContents.write(to: assetsDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

let macSizes: [(Int, String, String, String)] = [
    (16, "16x16", "1x", "icon_mac_16.png"),
    (32, "16x16", "2x", "icon_mac_32.png"),
    (32, "32x32", "1x", "icon_mac_32x1.png"),
    (64, "32x32", "2x", "icon_mac_64.png"),
    (128, "128x128", "1x", "icon_mac_128.png"),
    (256, "128x128", "2x", "icon_mac_256.png"),
    (256, "256x256", "1x", "icon_mac_256x1.png"),
    (512, "256x256", "2x", "icon_mac_512.png"),
    (512, "512x512", "1x", "icon_mac_512x1.png"),
    (1024, "512x512", "2x", "icon_mac_1024.png"),
]

try savePng(renderMasterIcon(size: 1024), to: appIconSet.appendingPathComponent("icon_ios_1024.png"))

var imagesJson: [[String: String]] = [
    [
        "filename": "icon_ios_1024.png",
        "idiom": "universal",
        "platform": "ios",
        "size": "1024x1024"
    ]
]
for (px, pt, scale, filename) in macSizes {
    try savePng(renderMasterIcon(size: px), to: appIconSet.appendingPathComponent(filename))
    imagesJson.append([
        "filename": filename,
        "idiom": "mac",
        "scale": scale,
        "size": pt
    ])
}

let appIconContents: [String: Any] = [
    "images": imagesJson,
    "info": ["author": "xcode", "version": 1]
]
let jsonData = try JSONSerialization.data(withJSONObject: appIconContents, options: [.prettyPrinted, .sortedKeys])
try jsonData.write(to: appIconSet.appendingPathComponent("Contents.json"))

// 2. Temporary .iconset for iconutil -> AppIcon.icns
let tmpIconset = rootDir.appendingPathComponent("apple/Resources/AppIcon.iconset")
try? FileManager.default.removeItem(at: tmpIconset)
try FileManager.default.createDirectory(at: tmpIconset, withIntermediateDirectories: true)
let iconsetPairs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]
for (px, name) in iconsetPairs {
    try savePng(renderMasterIcon(size: px), to: tmpIconset.appendingPathComponent(name))
}

// 3. Android mipmaps
let androidRes = rootDir.appendingPathComponent("android/app/src/main/res")
let densities: [(String, Int)] = [
    ("mdpi", 48),
    ("hdpi", 72),
    ("xhdpi", 96),
    ("xxhdpi", 144),
    ("xxxhdpi", 192),
]
for (density, px) in densities {
    let dir = androidRes.appendingPathComponent("mipmap-\(density)")
    try savePng(renderMasterIcon(size: px, circularClip: false), to: dir.appendingPathComponent("ic_launcher.png"))
    try savePng(renderMasterIcon(size: px, circularClip: true), to: dir.appendingPathComponent("ic_launcher_round.png"))
}

print("Generated App Icons successfully.")
