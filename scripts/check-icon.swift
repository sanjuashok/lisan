import CoreGraphics
import Foundation
import ImageIO

// Compare decoded pixels so PNG metadata and ICNS compression do not affect the check.
func pixels(in url: URL, size: Int) throws -> [UInt8] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == size, image.height == size else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
    }
    var rgba = [UInt8](repeating: 0, count: size * size * 4)
    try rgba.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(data: buffer.baseAddress, width: size, height: size,
                                      bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.coderInvalidValue)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    }
    return rgba
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: swift check-icon.swift original.iconset decoded.iconset\n", stderr)
    exit(2)
}
let original = URL(fileURLWithPath: CommandLine.arguments[1])
let decoded = URL(fileURLWithPath: CommandLine.arguments[2])
for points in [16, 32] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        do {
            let expected = try pixels(in: original.appendingPathComponent(name), size: points * scale)
            let actual = try pixels(in: decoded.appendingPathComponent(name), size: points * scale)
            let totalError = zip(expected, actual).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            // The small legacy ICNS representations can lighten translucent edge pixels.
            // Allow a small average difference while still detecting artwork corruption.
            guard totalError <= 6 * expected.count else {
                fputs("Packaged icon differs from its artwork at \(name).\n", stderr)
                exit(1)
            }
        } catch {
            fputs("Could not verify \(name): \(error)\n", stderr)
            exit(1)
        }
    }
}
