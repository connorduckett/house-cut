// Draws an SVG at a pixel size: render-svg in.svg out.png 512
import AppKit
let a = CommandLine.arguments, n = Int(a[3])!, i = NSImage(contentsOfFile: a[1])!, w = n, h = Int((Double(n) * i.size.height / i.size.width).rounded())
let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); NSGraphicsContext.current!.imageInterpolation = .high; i.draw(in: NSRect(x: 0, y: 0, width: w, height: h)); NSGraphicsContext.current!.flushGraphics(); try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
