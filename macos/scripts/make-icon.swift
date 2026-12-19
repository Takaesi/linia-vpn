import AppKit
import CoreGraphics

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [red, green, blue, alpha])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let ratio = CGFloat(pixels) / 1024
        image.scaleBy(x: ratio, y: ratio)
        let bounds = CGRect(x: 86, y: 86, width: 852, height: 852)
        let shape = CGPath(roundedRect: bounds, cornerWidth: 195, cornerHeight: 195, transform: nil)
        image.saveGState()
        image.addPath(shape)
        image.clip()
        let gradient = CGGradient(colorsSpace: space,
                                  colors: [color(0.10, 0.21, 0.16), color(0.25, 0.43, 0.33)] as CFArray,
                                  locations: [0, 1])!
        image.drawLinearGradient(gradient, start: CGPoint(x: 690, y: 115), end: CGPoint(x: 335, y: 939), options: [])
        image.restoreGState()

        image.saveGState()
        image.translateBy(x: 512, y: 512)
        image.rotate(by: .pi / 6)
        image.setStrokeColor(color(0.72, 0.87, 0.75, 0.47))
        image.setLineWidth(size <= 32 ? 16 : 9)
        for width in [590.0, 498.0, 406.0] {
            image.strokeEllipse(in: CGRect(x: -width / 2, y: -width * 0.27, width: width, height: width * 0.54))
        }
        image.restoreGState()

        let plate = CGPath(roundedRect: CGRect(x: 385, y: 385, width: 254, height: 254),
                           cornerWidth: 74, cornerHeight: 74, transform: nil)
        image.addPath(plate)
        image.setFillColor(color(0.90, 0.96, 0.88))
        image.fillPath()
        image.setStrokeColor(color(0.18, 0.34, 0.25))
        image.setLineWidth(20)
        image.setLineCap(.round)
        image.move(to: CGPoint(x: 456, y: 494))
        image.addLine(to: CGPoint(x: 500, y: 454))
        image.addLine(to: CGPoint(x: 569, y: 550))
        image.strokePath()
        image.setFillColor(color(0.79, 0.94, 0.79))
        image.fillEllipse(in: CGRect(x: 690, y: 667, width: 30, height: 30))

        let bitmap = NSBitmapImageRep(cgImage: image.makeImage()!)
        let png = bitmap.representation(using: .png, properties: [:])!
        let suffix = scale == 1 ? "" : "@2x"
        try png.write(to: destination.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
