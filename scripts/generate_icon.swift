#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(
    at: outputICNS.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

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
    ("ic14", 512)
]

func renderPNGData(pixelSize: Int) -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fputs("Failed to create bitmap for size \(pixelSize)\n", stderr)
        exit(1)
    }

    rep.size = NSSize(width: pixelSize, height: pixelSize)
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        fputs("Failed to create graphics context for size \(pixelSize)\n", stderr)
        exit(1)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context

    let s = CGFloat(pixelSize)
    let rect = NSRect(x: 0, y: 0, width: s, height: s)
    let inset = s * 0.06
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = s * 0.22

    // Dark studio rounded square background
    let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.13, green: 0.15, blue: 0.19, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 1.0)
    )
    gradient?.draw(in: bgPath, angle: -90)

    // Subtle rim highlight
    NSColor.white.withAlphaComponent(0.14).setStroke()
    bgPath.lineWidth = max(1, s * 0.012)
    bgPath.stroke()

    // 3 Vertical LUFS LED Meter Bars (M, S, I)
    let barCount = 3
    let barAreaWidth = cardRect.width * 0.56
    let barAreaHeight = cardRect.height * 0.52
    let barSpacing = barAreaWidth * 0.14
    let barWidth = (barAreaWidth - barSpacing * CGFloat(barCount - 1)) / CGFloat(barCount)
    let startX = cardRect.midX - barAreaWidth / 2.0
    let startY = cardRect.minY + cardRect.height * 0.28

    let fills: [CGFloat] = [0.84, 0.68, 0.56]
    let segmentCount = 8
    let segGap = barAreaHeight * 0.032
    let segHeight = (barAreaHeight - segGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount)

    for b in 0..<barCount {
        let bx = startX + CGFloat(b) * (barWidth + barSpacing)
        let activeSegments = Int((fills[b] * CGFloat(segmentCount)).rounded())

        for seg in 0..<segmentCount {
            let sy = startY + CGFloat(seg) * (segHeight + segGap)
            let segRect = NSRect(x: bx, y: sy, width: barWidth, height: segHeight)
            let segPath = NSBezierPath(roundedRect: segRect, xRadius: barWidth * 0.22, yRadius: barWidth * 0.22)

            let color: NSColor
            if seg < activeSegments {
                if seg >= 7 {
                    color = NSColor(calibratedRed: 0.98, green: 0.28, blue: 0.25, alpha: 1.0)
                } else if seg >= 5 {
                    color = NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.15, alpha: 1.0)
                } else if seg >= 3 {
                    color = NSColor(calibratedRed: 0.18, green: 0.86, blue: 0.50, alpha: 1.0)
                } else {
                    color = NSColor(calibratedRed: 0.22, green: 0.72, blue: 0.98, alpha: 1.0)
                }
            } else {
                color = NSColor.white.withAlphaComponent(0.10)
            }
            color.setFill()
            segPath.fill()
        }
    }

    // Target reference horizontal line
    let targetY = startY + barAreaHeight * 0.66
    NSColor.white.withAlphaComponent(0.85).setFill()
    NSBezierPath(rect: NSRect(
        x: startX - s * 0.04,
        y: targetY,
        width: barAreaWidth + s * 0.08,
        height: max(1, s * 0.012)
    )).fill()

    // "LUFS" label at bottom
    if pixelSize >= 64 {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: s * 0.115, weight: .heavy),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92)
        ]
        let label = "LUFS" as NSString
        let labelSize = label.size(withAttributes: attrs)
        label.draw(
            at: NSPoint(x: cardRect.midX - labelSize.width / 2.0, y: cardRect.minY + cardRect.height * 0.10),
            withAttributes: attrs
        )
    }

    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for size \(pixelSize)\n", stderr)
        exit(1)
    }
    return png
}

var cache: [Int: Data] = [:]
var body = Data()

for (chunkType, px) in icnsEntries {
    let png = cache[px] ?? {
        let data = renderPNGData(pixelSize: px)
        cache[px] = data
        return data
    }()
    let chunkLength = UInt32(8 + png.count).bigEndian
    body.append(contentsOf: chunkType.utf8)
    withUnsafeBytes(of: chunkLength) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data()
let totalLength = UInt32(8 + body.count).bigEndian
icns.append(contentsOf: "icns".utf8)
withUnsafeBytes(of: totalLength) { icns.append(contentsOf: $0) }
icns.append(body)

try icns.write(to: outputICNS)
print("Generated \(outputICNS.path) (\(icns.count) bytes)")
