import AppKit
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSImage(size: NSSize(width: pixels, height: pixels))
        image.lockFocus()
        let p = CGFloat(pixels)
        let tile = NSBezierPath(roundedRect: NSRect(x: p * 0.07, y: p * 0.07, width: p * 0.86, height: p * 0.86), xRadius: p * 0.2, yRadius: p * 0.2)
        NSGradient(starting: NSColor(calibratedRed: 0.08, green: 0.24, blue: 0.28, alpha: 1), ending: NSColor(calibratedRed: 0.02, green: 0.12, blue: 0.16, alpha: 1))!.draw(in: tile, angle: 270)
        let drive = NSBezierPath(roundedRect: NSRect(x: p * 0.23, y: p * 0.23, width: p * 0.54, height: p * 0.56), xRadius: p * 0.08, yRadius: p * 0.08)
        NSColor(calibratedWhite: 0.89, alpha: 1).setFill(); drive.fill()
        let slot = NSBezierPath(roundedRect: NSRect(x: p * 0.31, y: p * 0.36, width: p * 0.38, height: p * 0.045), xRadius: p * 0.02, yRadius: p * 0.02)
        NSColor(calibratedWhite: 0.62, alpha: 1).setFill(); slot.fill()
        NSColor(calibratedRed: 0.12, green: 0.7, blue: 0.61, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: p * 0.61, y: p * 0.275, width: p * 0.05, height: p * 0.05)).fill()
        image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name))
    }
}
