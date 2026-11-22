// Renders the SiliconScope app icon (1024×1024 PNG) with CoreGraphics.
// Usage: swift Tools/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.dropFirst().first ?? "icon.png"
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// Background: macOS squircle-ish rounded rect with a deep gradient.
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let bg = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.addPath(bg); ctx.clip()
let colors = [NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.16, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.13, green: 0.19, blue: 0.34, alpha: 1).cgColor] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
ctx.restoreGState()

// Chip: rounded square with pins.
let chip = CGRect(x: 332, y: 332, width: 360, height: 360)
ctx.setStrokeColor(NSColor(calibratedWhite: 1, alpha: 0.9).cgColor)
ctx.setLineWidth(22)
ctx.addPath(CGPath(roundedRect: chip, cornerWidth: 56, cornerHeight: 56, transform: nil))
ctx.strokePath()
ctx.setLineCap(.round)
for i in 0..<4 {
    let offset = chip.minX + 70 + CGFloat(i) * 73
    for (a, b) in [(CGPoint(x: offset, y: chip.maxY + 18), CGPoint(x: offset, y: chip.maxY + 70)),
                   (CGPoint(x: offset, y: chip.minY - 18), CGPoint(x: offset, y: chip.minY - 70)),
                   (CGPoint(x: chip.minX - 18, y: offset), CGPoint(x: chip.minX - 70, y: offset)),
                   (CGPoint(x: chip.maxX + 18, y: offset), CGPoint(x: chip.maxX + 70, y: offset))] {
        ctx.move(to: a); ctx.addLine(to: b)
    }
}
ctx.strokePath()

// Pulse line across the chip: the "scope".
let pulse = CGMutablePath()
let midY = chip.midY
pulse.move(to: CGPoint(x: chip.minX + 40, y: midY))
pulse.addLine(to: CGPoint(x: chip.minX + 120, y: midY))
pulse.addLine(to: CGPoint(x: chip.minX + 160, y: midY + 95))
pulse.addLine(to: CGPoint(x: chip.minX + 210, y: midY - 105))
pulse.addLine(to: CGPoint(x: chip.minX + 250, y: midY + 30))
pulse.addLine(to: CGPoint(x: chip.maxX - 40, y: midY + 30))
ctx.setStrokeColor(NSColor(calibratedRed: 0.35, green: 0.85, blue: 1.0, alpha: 1).cgColor)
ctx.setLineWidth(26)
ctx.setLineJoin(.round)
ctx.addPath(pulse)
ctx.strokePath()

image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
