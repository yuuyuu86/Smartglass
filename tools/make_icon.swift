// アプリアイコンを生成する: swift tools/make_icon.swift
import AppKit
let out = "SmartGlasses/Resources/Assets.xcassets/AppIcon.appiconset"
for size in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    let px = size * scale, s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSColor(red: 0.2, green: 0.42, blue: 0.92, alpha: 1).setFill()
    NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18).fill()
    let conf = NSImage.SymbolConfiguration(pointSize: s * 0.34, weight: .medium).applying(.init(paletteColors: [.white]))
    let glyph = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: nil)!.withSymbolConfiguration(conf)!
    let w = s * 0.6, h = w * glyph.size.height / glyph.size.width
    glyph.draw(in: NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size)@\(scale)x.png"))
} }
