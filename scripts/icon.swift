// SPDX-License-Identifier: Apache-2.0
import AppKit

let artwork = NSImage(contentsOfFile: "Assets/SuperagentOS.svg")!
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let side = CGFloat(n)
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let bounds = NSRect(x: 0, y: 0, width: side, height: side)
    let box = bounds.insetBy(dx: 0.10 * side, dy: 0.10 * side)
    let path = NSBezierPath(roundedRect: box, xRadius: 0.18 * side, yRadius: 0.18 * side)
    NSColor(srgbRed: 11 / 255, green: 9 / 255, blue: 19 / 255, alpha: 1).setFill()
    path.fill()
    NSColor.white.withAlphaComponent(0.16).setStroke()
    path.lineWidth = side / 450
    path.stroke()
    artwork.draw(in: bounds.insetBy(dx: 0.18 * side, dy: 0.18 * side))
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: ".build/SuperagentOS.iconset/" + name))
  }
}
