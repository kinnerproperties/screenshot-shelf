// Draws the app icon: swift icon.swift out.png
import AppKit
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor(red: 0.09, green: 0.18, blue: 0.33, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()
let config = NSImage.SymbolConfiguration(pointSize: 400, weight: .medium).applying(.init(paletteColors: [.white]))
let symbol = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
let w: CGFloat = 560, h = w * symbol.size.height / symbol.size.width
symbol.draw(in: NSRect(x: 512 - w / 2, y: 512 - h / 2, width: w, height: h))
NSGraphicsContext.current!.flushGraphics()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
