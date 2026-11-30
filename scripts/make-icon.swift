// Draws the app icon and writes every size the asset catalog needs.
// Usage: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

func draw(size: CGFloat) -> NSBitmapImageRep {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let context = NSGraphicsContext.current!.cgContext
  let unit = size / 1024

  // macOS icon grid: an 824 pt rounded square centred on a 1024 pt canvas.
  let tile = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
  let shape = CGPath(roundedRect: tile, cornerWidth: 185 * unit, cornerHeight: 185 * unit, transform: nil)

  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: -10 * unit), blur: 24 * unit, color: CGColor(gray: 0, alpha: 0.3))
  context.addPath(shape)
  context.setFillColor(CGColor(red: 0, green: 0.4, blue: 0.4, alpha: 1))
  context.fillPath()
  context.restoreGState()

  context.saveGState()
  context.addPath(shape)
  context.clip()
  let space = CGColorSpaceCreateDeviceRGB()
  let background = CGGradient(
    colorsSpace: space,
    colors: [
      CGColor(red: 0.10, green: 0.80, blue: 0.72, alpha: 1),
      CGColor(red: 0.00, green: 0.45, blue: 0.50, alpha: 1),
      CGColor(red: 0.02, green: 0.22, blue: 0.33, alpha: 1),
    ] as CFArray, locations: [0, 0.55, 1])!
  context.drawLinearGradient(
    background, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY),
    options: [])

  // The platter: concentric rings read as a disk at any size.
  let centre = CGPoint(x: 512 * unit, y: 500 * unit)
  for (radius, alpha, width) in [(300.0, 0.95, 0.0), (300.0, 0.0, 0.0)] where alpha > 0 {
    _ = width
    context.setFillColor(CGColor(gray: 1, alpha: alpha))
    context.addEllipse(
      in: CGRect(
        x: centre.x - radius * unit, y: centre.y - radius * unit, width: 2 * radius * unit,
        height: 2 * radius * unit))
    context.fillPath()
  }
  for radius in [245.0, 190.0, 135.0] {
    context.setStrokeColor(CGColor(red: 0, green: 0.45, blue: 0.48, alpha: 0.22))
    context.setLineWidth(10 * unit)
    context.addEllipse(
      in: CGRect(
        x: centre.x - radius * unit, y: centre.y - radius * unit, width: 2 * radius * unit,
        height: 2 * radius * unit))
    context.strokePath()
  }
  // A recovered sector: one bright wedge sweeping the platter.
  context.setFillColor(CGColor(red: 0.0, green: 0.62, blue: 0.60, alpha: 0.9))
  context.move(to: centre)
  context.addArc(
    center: centre, radius: 300 * unit, startAngle: .pi * 0.08, endAngle: .pi * 0.42, clockwise: false)
  context.closePath()
  context.fillPath()
  // Hub.
  context.setFillColor(CGColor(red: 0.02, green: 0.30, blue: 0.38, alpha: 1))
  context.addEllipse(
    in: CGRect(x: centre.x - 62 * unit, y: centre.y - 62 * unit, width: 124 * unit, height: 124 * unit))
  context.fillPath()
  context.setFillColor(CGColor(gray: 1, alpha: 1))
  context.addEllipse(
    in: CGRect(x: centre.x - 22 * unit, y: centre.y - 22 * unit, width: 44 * unit, height: 44 * unit))
  context.fillPath()

  // The sparkle: a four-point star for the moment a lost file turns up.
  func star(at point: CGPoint, radius: CGFloat) {
    let path = CGMutablePath()
    for index in 0..<8 {
      let angle = CGFloat(index) * .pi / 4 + .pi / 2
      let reach = index % 2 == 0 ? radius : radius * 0.26
      let vertex = CGPoint(x: point.x + cos(angle) * reach, y: point.y + sin(angle) * reach)
      if index == 0 { path.move(to: vertex) } else { path.addLine(to: vertex) }
    }
    path.closeSubpath()
    context.saveGState()
    context.setShadow(
      offset: .zero, blur: 18 * unit, color: CGColor(red: 0, green: 0.2, blue: 0.25, alpha: 0.45))
    context.addPath(path)
    context.setFillColor(CGColor(red: 1, green: 0.93, blue: 0.62, alpha: 1))
    context.fillPath()
    context.restoreGState()
  }
  star(at: CGPoint(x: 742 * unit, y: 742 * unit), radius: 118 * unit)
  star(at: CGPoint(x: 846 * unit, y: 600 * unit), radius: 46 * unit)
  context.restoreGState()

  NSGraphicsContext.restoreGraphicsState()
  return rep
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
var images: [[String: String]] = []
for (points, scale) in [
  (16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2),
] {
  let name = "icon_\(points)x\(points)@\(scale)x.png"
  let data = draw(size: CGFloat(points * scale)).representation(using: .png, properties: [:])!
  try data.write(to: folder.appendingPathComponent(name))
  images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
  .write(to: folder.appendingPathComponent("Contents.json"))
