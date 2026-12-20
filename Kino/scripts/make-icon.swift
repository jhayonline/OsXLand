import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
let sunset = [color(0.10, 0.42, 0.62), color(0.47, 0.27, 0.58), color(0.93, 0.45, 0.45), color(0.99, 0.74, 0.38)]

func draw(_ pixels: Int) -> CGImage {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    c.addPath(CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil))
    c.clip()
    c.setFillColor(color(0.05, 0.06, 0.11))
    c.fill(body)
    let gradient = CGGradient(colorsSpace: space, colors: sunset as CFArray, locations: [0, 0.35, 0.7, 1])!
    let screen = CGRect(x: 100, y: 280, width: 824, height: 464)
    func light(_ alpha: CGFloat) {
        c.setAlpha(alpha)
        c.drawLinearGradient(gradient, start: CGPoint(x: 100, y: 640), end: CGPoint(x: 924, y: 384), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.setAlpha(1)
    }
    c.saveGState(); light(0.62); c.restoreGState()
    let shade = CGGradient(colorsSpace: space, colors: [color(0.05, 0.06, 0.11, 0.1), color(0.05, 0.06, 0.11, 0.95)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(shade, start: CGPoint(x: 0, y: screen.maxY), end: CGPoint(x: 0, y: body.maxY), options: [])
    c.drawLinearGradient(shade, start: CGPoint(x: 0, y: screen.minY), end: CGPoint(x: 0, y: body.minY), options: [])
    c.saveGState(); c.clip(to: screen); light(1); c.restoreGState()
    let play = CGMutablePath()
    play.addLines(between: [CGPoint(x: 440, y: 636), CGPoint(x: 440, y: 388), CGPoint(x: 648, y: 512)])
    play.closeSubpath()
    c.setFillColor(color(1, 1, 1)); c.setStrokeColor(color(1, 1, 1))
    c.setLineWidth(44); c.setLineJoin(.round)
    c.addPath(play); c.drawPath(using: .fillStroke)
    return c.makeImage()!
}
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon-\(size)@\(scale)x.png"
        try NSBitmapImageRep(cgImage: draw(size * scale)).representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
try JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appending(path: "Contents.json"))
