import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }

// Nền đỏ - cam
let bg = [CGColor(red: 0.98, green: 0.22, blue: 0.30, alpha: 1),
          CGColor(red: 1.00, green: 0.52, blue: 0.26, alpha: 1)] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: bg, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ a: CGFloat) {
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: a))
    let r = min(w, h) / 2
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
    ctx.fillPath()
}
// Sóng âm phía trên
for (k, h) in [110.0, 230.0, 350.0, 190.0, 300.0, 150.0, 80.0].enumerated() {
    bar(212 + CGFloat(k) * 92, 640 - CGFloat(h) / 2, 48, CGFloat(h), 1)
}
// Dòng chữ phía dưới
bar(212, 340, 600, 48, 1)
bar(212, 240, 400, 48, 0.8)

guard let img = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL,
                                                 UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("Icon saved to \(out)")
