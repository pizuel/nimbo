#!/usr/bin/env swift
// Draws the Nimbo app icon (navy rounded plate with a centred orange square) with AppKit and
// writes Packaging/AppIcon.icns via sips + iconutil.   Usage: swift Scripts/make-icon.swift
import AppKit
import Foundation

let scriptPath = CommandLine.arguments.first ?? "Scripts/make-icon.swift"
let root = URL(fileURLWithPath: scriptPath, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    .standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let fm = FileManager.default
let work = fm.temporaryDirectory.appending(path: "nimbo-icon-\(UUID().uuidString)")
let iconset = work.appending(path: "AppIcon.iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

let S: CGFloat = 1024
let image = NSImage(size: NSSize(width: S, height: S), flipped: false) { _ in
    guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
    // macOS icon grid: 824x824 plate centred in the 1024 canvas, with a soft drop shadow.
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let radius: CGFloat = 185
    let platePath = NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); platePath.fill()
    ctx.restoreGState()

    // Flat navy plate with a centred orange square (client-supplied artwork: #102A48 / #EF6C4A, square = 31.25 % of the plate).
    ctx.saveGState()
    platePath.addClip()
    NSColor(srgbRed: 0x10 / 255, green: 0x2A / 255, blue: 0x48 / 255, alpha: 1).setFill()
    plate.fill()
    ctx.restoreGState()
    let side = plate.width * 40 / 128
    NSColor(srgbRed: 0xEF / 255, green: 0x6C / 255, blue: 0x4A / 255, alpha: 1).setFill()
    CGRect(x: plate.midX - side / 2, y: plate.midY - side / 2, width: side, height: side).fill()
    return true
}

func png(_ img: NSImage, pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    img.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let master = work.appending(path: "icon_1024.png")
try png(image, pixels: 1024).write(to: master)

func run(_ exe: String, _ args: [String]) throws {
    let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    if p.terminationStatus != 0 { fatalError("\(exe) failed") }
}
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try run("/usr/bin/sips", ["-z", "\(px)", "\(px)", master.path, "--out", iconset.appending(path: name).path])
    }
}
let out = root.appending(path: "Packaging/AppIcon.icns")
try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", out.path])
let preview = root.appending(path: "Packaging/AppIcon-1024.png")
try? fm.removeItem(at: preview)
try? fm.copyItem(at: master, to: preview)
print("Wrote \(out.path)")
try? fm.removeItem(at: work)
