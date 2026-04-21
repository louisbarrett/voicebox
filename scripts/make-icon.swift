#!/usr/bin/env swift
// Render the "speaking head" emoji 🗣️ into a 1024×1024 PNG at the repo
// root so `scripts/build-app.sh` can build `AppIcon.icns` from it via
// sips + iconutil.
//
// Usage: ./scripts/make-icon.swift [output.png]
// Default output is ../icon_1024.png relative to this script.

import AppKit
import Foundation

let args = CommandLine.arguments

let defaultOutput: URL = {
    let script = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath()
    let repoRoot = script.deletingLastPathComponent().deletingLastPathComponent()
    return repoRoot.appendingPathComponent("icon_1024.png")
}()

let outputURL: URL = (args.count >= 2)
    ? URL(fileURLWithPath: args[1])
    : defaultOutput

let pixelSize = 1024
let size = CGFloat(pixelSize)
let emoji = "🗣️"

// Draw directly into a bitmap rep via NSGraphicsContext — this is the
// reliable path for CLI-driven rendering (NSImage.lockFocus /
// tiffRepresentation can fail without a connected graphics session).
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
    bitsPerPixel: 32
) else {
    FileHandle.standardError.write(Data("error: failed to allocate bitmap\n".utf8))
    exit(1)
}

guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
    FileHandle.standardError.write(Data("error: failed to create graphics context\n".utf8))
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx

let rect = NSRect(x: 0, y: 0, width: size, height: size)
// macOS Big Sur+ "squircle" corner radius (≈22.37% of the side length).
let cornerRadius: CGFloat = size * 0.2237

// Rounded-square macOS-style background so the icon reads correctly in
// the Dock, Finder sidebar, and the Applications grid. The gradient is
// subtle on purpose — it's there to keep the emoji from floating in a
// flat void without distracting from the glyph.
let clipPath = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
clipPath.addClip()

let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.18, green: 0.22, blue: 0.32, alpha: 1.0),
    NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.16, alpha: 1.0),
])!
gradient.draw(in: rect, angle: -90)

// Draw the emoji roughly centered, sized to ~78% of the canvas so it
// fills the tile without clipping the speech-bubble tail.
let fontSize: CGFloat = size * 0.78
let font = NSFont(name: "Apple Color Emoji", size: fontSize)
    ?? NSFont.systemFont(ofSize: fontSize)

let paragraph = NSMutableParagraphStyle()
paragraph.alignment = .center

let attributes: [NSAttributedString.Key: Any] = [
    .font: font,
    .paragraphStyle: paragraph,
]

let attributed = NSAttributedString(string: emoji, attributes: attributes)
let textSize = attributed.size()

// Small optical nudge — the emoji's bounding box has a lot of bottom
// padding, so we lift it a hair to look visually centered.
let opticalLift: CGFloat = size * 0.02
let drawOrigin = NSPoint(
    x: (size - textSize.width) / 2.0,
    y: (size - textSize.height) / 2.0 + opticalLift
)
attributed.draw(at: drawOrigin)

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write(Data("error: failed to encode PNG\n".utf8))
    exit(1)
}

do {
    try png.write(to: outputURL)
    print("wrote \(outputURL.path) (\(png.count) bytes)")
} catch {
    FileHandle.standardError.write(
        Data("error: \(error.localizedDescription)\n".utf8)
    )
    exit(1)
}
