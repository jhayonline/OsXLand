import AppKit
import VideoToolbox

struct Ambient {
    let image: CGImage
    let tint: NSColor
}

final class AmbientSampler {
    static let width = 64
    static let height = 36

    private var session: VTPixelTransferSession?
    private var small: CVPixelBuffer?

    init() {
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &small)
        if let session {
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        }
    }

    func sample(_ pixels: CVPixelBuffer, rotation: Int = 0) -> Ambient? {
        guard let session, let small, VTPixelTransferSessionTransferImage(session, from: pixels, to: small) == noErr else { return nil }
        CVPixelBufferLockBaseAddress(small, [])
        defer { CVPixelBufferUnlockBaseAddress(small, []) }
        guard let base = CVPixelBufferGetBaseAddress(small) else { return nil }
        guard let light = Self.finish(base, stride: CVPixelBufferGetBytesPerRow(small)) else { return nil }
        return turned(light.image, by: rotation).map { Ambient(image: $0, tint: light.tint) }
    }

    static func sample(_ image: CGImage) -> Ambient? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return finish(raw.baseAddress!, stride: width * 4)
        }
    }

    private static func finish(_ base: UnsafeMutableRawPointer, stride: Int) -> Ambient? {
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let tint = tint(bytes, stride: stride)
        kino_blur(bytes, Int32(stride), Int32(width), Int32(height), 3, 3)
        return makeImage(base, width: width, height: height, stride: stride).map { Ambient(image: $0, tint: tint) }
    }

    private static func tint(_ bytes: UnsafeMutablePointer<UInt8>, stride: Int) -> NSColor {
        var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let pixel = bytes + y * stride + x * 4
                let b = Double(pixel[0]) / 255, g = Double(pixel[1]) / 255, r = Double(pixel[2]) / 255
                let strength = pow(max(r, g, b) - min(r, g, b), 2) + 0.0001
                red += r * strength; green += g * strength; blue += b * strength; weight += strength
            }
        }
        return readable(NSColor(srgbRed: red / weight, green: green / weight, blue: blue / weight, alpha: 1))
    }

    static func readable(_ color: NSColor) -> NSColor {
        NSColor(hue: color.hueComponent, saturation: min(color.saturationComponent, 0.38), brightness: 1, alpha: 1)
    }
}
