import AppKit

// Draws the app icon as a 1024 x 1024 PNG in the standard macOS shape (an 824-point rounded square with a soft
// shadow).
//
//   MakeIcon <output.png>                                  a line-art watchtower on slate
//   MakeIcon <output.png> <picture> [x y size]             a square part of a picture (pixels from its top left)
//
// Without x, y and size, the picture's largest centred square is used.
let args = Array(CommandLine.arguments.dropFirst())
guard let out = args.first else {
  print("Usage: MakeIcon <output.png> [picture [x y size]]")
  exit(2)
}
let side = 1024
let tileRect = NSRect(x: 100, y: 100, width: 824, height: 824)

guard let rep = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
else { fatalError("could not make a bitmap") }

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
ctx.imageInterpolation = .high
NSGraphicsContext.current = ctx

let tile = NSBezierPath(roundedRect: tileRect, xRadius: 185, yRadius: 185)

// Soft shadow under the tile.
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(calibratedRed: 0.02, green: 0.05, blue: 0.12, alpha: 0.45)
shadow.shadowOffset = NSSize(width: 0, height: -14)
shadow.shadowBlurRadius = 30
shadow.set()
NSColor(calibratedRed: 0.05, green: 0.09, blue: 0.20, alpha: 1).setFill()
tile.fill()
NSGraphicsContext.restoreGraphicsState()

if args.count >= 2 {
  // A picture, cropped to a square and clipped to the tile.
  guard let picture = NSImage(contentsOfFile: args[1]),
    let cg = picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
  else { fatalError("could not read \(args[1])") }
  let w = Double(cg.width), h = Double(cg.height)
  var crop: CGRect
  if args.count >= 5, let x = Double(args[2]), let y = Double(args[3]), let s = Double(args[4]) {
    crop = CGRect(x: x, y: y, width: s, height: s)
  } else {
    let s = min(w, h)
    crop = CGRect(x: (w - s) / 2, y: (h - s) / 2, width: s, height: s)
  }
  crop = crop.intersection(CGRect(x: 0, y: 0, width: w, height: h))
  guard let part = cg.cropping(to: crop) else { fatalError("the crop is outside the picture") }
  NSGraphicsContext.saveGraphicsState()
  tile.addClip()
  NSImage(cgImage: part, size: NSSize(width: part.width, height: part.height)).draw(in: tileRect)
  // A faint dark edge at the bottom and light at the top, so the tile reads as an object.
  NSGradient(colors: [
    NSColor(calibratedWhite: 1, alpha: 0.10), NSColor(calibratedWhite: 1, alpha: 0),
    NSColor(calibratedWhite: 0, alpha: 0), NSColor(calibratedWhite: 0, alpha: 0.18),
  ], atLocations: [0, 0.25, 0.75, 1], colorSpace: .deviceRGB)?.draw(in: tileRect, angle: -90)
  NSGraphicsContext.restoreGraphicsState()
} else {
  // The default: a watchtower in line art, warm off-white on a solid slate tile, no gradients. Two legs narrowing
  // upward with a cross-brace, a lookout box with a slit, and a pitched roof. Even strokes, square ends, mitred
  // corners.
  NSColor(calibratedRed: 0.161, green: 0.212, blue: 0.282, alpha: 1).setFill() // #293648
  tile.fill()
  NSColor(calibratedRed: 0.957, green: 0.937, blue: 0.902, alpha: 1).setStroke() // #F4EFE6
  let c = NSPoint(x: 512, y: 512)
  func line(_ points: [NSPoint], closed: Bool = false) {
    let p = NSBezierPath()
    p.move(to: points[0])
    points.dropFirst().forEach { p.line(to: $0) }
    if closed { p.close() }
    p.lineWidth = 44
    p.lineJoinStyle = .miter
    p.lineCapStyle = .square
    p.stroke()
  }
  func pt(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint { NSPoint(x: c.x + dx, y: c.y + dy) }
  line([pt(-190, -300), pt(-110, 60)])                            // legs
  line([pt(190, -300), pt(110, 60)])
  line([pt(-172, -220), pt(145, -60)])                             // cross-brace
  line([pt(172, -220), pt(-145, -60)])
  line([pt(-160, 60), pt(160, 60), pt(160, 230), pt(-160, 230)], closed: true) // lookout
  line([pt(-70, 145), pt(70, 145)])                                // its slit
  line([pt(-210, 230), pt(0, 330), pt(210, 230)])                  // roof
}

// A thin light rim, as on Apple's own icons.
NSColor(calibratedWhite: 1, alpha: 0.14).setStroke()
let rim = NSBezierPath(roundedRect: tileRect.insetBy(dx: 1.5, dy: 1.5), xRadius: 183.5, yRadius: 183.5)
rim.lineWidth = 3
rim.stroke()
NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("could not encode the PNG") }
do {
  try png.write(to: URL(fileURLWithPath: out))
} catch {
  fatalError("could not write \(out): \(error)")
}
