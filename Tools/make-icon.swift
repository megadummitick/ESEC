// Draws the ESEC app icon: a macOS-style rounded square with a sunset gradient and three console faders.
// Everything is drawn from plain shapes (no SF Symbols: Apple's licence doesn't allow them in app icons).
// Usage: swift Tools/make-icon.swift <output.png>  (1024 x 1024, transparent outside the rounded square)
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(deviceRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func withShadow(_ color: NSColor, blur: CGFloat, dy: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: dy)
    shadow.set()
    draw()
    NSGraphicsContext.current?.restoreGraphicsState()
}

// Apple's icon grid: an 824 pt body centred in 1024.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

withShadow(.black.withAlphaComponent(0.35), blur: 28, dy: -10) {
    NSColor.black.setFill()
    shape.fill()
}

// Sunset: orange at the top, through pink, to violet at the bottom.
NSGradient(colors: [rgb(255, 150, 64), rgb(255, 64, 122), rgb(122, 48, 240)],
           atLocations: [0, 0.5, 1], colorSpace: .deviceRGB)!
    .draw(in: shape, angle: -80)

NSGraphicsContext.current?.saveGraphicsState()
shape.addClip()

// Soft light from the top and a little depth at the bottom.
NSGradient(starting: .white.withAlphaComponent(0.20), ending: .white.withAlphaComponent(0))!
    .draw(in: NSRect(x: 100, y: 560, width: 824, height: 364), angle: -90)
NSGradient(starting: .black.withAlphaComponent(0), ending: .black.withAlphaComponent(0.18))!
    .draw(in: NSRect(x: 100, y: 100, width: 824, height: 300), angle: -90)

// Three faders: a slot each, and a cap at a different level, like a mix in progress.
let columns: [(x: CGFloat, capY: CGFloat)] = [(332, 560), (512, 372), (692, 628)]
let slotTop: CGFloat = 780, slotBottom: CGFloat = 244
let slotWidth: CGFloat = 30
let capSize = NSSize(width: 168, height: 92)

for column in columns {
    // The slot: a dark groove with a lighter lit part below the cap (the "level").
    let slot = NSRect(x: column.x - slotWidth / 2, y: slotBottom, width: slotWidth, height: slotTop - slotBottom)
    rgb(40, 0, 60, 0.30).setFill()
    NSBezierPath(roundedRect: slot, xRadius: slotWidth / 2, yRadius: slotWidth / 2).fill()

    let lit = NSRect(x: slot.minX, y: slotBottom, width: slotWidth, height: column.capY - slotBottom)
    NSColor.white.withAlphaComponent(0.55).setFill()
    NSBezierPath(roundedRect: lit, xRadius: slotWidth / 2, yRadius: slotWidth / 2).fill()

    // The cap: white, with a soft shadow and a centre line.
    let cap = NSRect(x: column.x - capSize.width / 2, y: column.capY - capSize.height / 2,
                     width: capSize.width, height: capSize.height)
    let capPath = NSBezierPath(roundedRect: cap, xRadius: 30, yRadius: 30)
    withShadow(rgb(60, 0, 80, 0.45), blur: 22, dy: -8) {
        NSColor.white.setFill()
        capPath.fill()
    }
    NSGradient(starting: .white, ending: rgb(236, 230, 246))!.draw(in: capPath, angle: -90)

    let line = NSRect(x: cap.minX + 34, y: column.capY - 5, width: cap.width - 68, height: 10)
    rgb(255, 64, 122, 0.85).setFill()
    NSBezierPath(roundedRect: line, xRadius: 5, yRadius: 5).fill()
}

NSGraphicsContext.current?.restoreGraphicsState()

// A thin inner edge, like Apple's own icons.
NSColor.white.withAlphaComponent(0.18).setStroke()
let edge = NSBezierPath(roundedRect: body.insetBy(dx: 2, dy: 2), xRadius: 183, yRadius: 183)
edge.lineWidth = 4
edge.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("Wrote \(out)")
