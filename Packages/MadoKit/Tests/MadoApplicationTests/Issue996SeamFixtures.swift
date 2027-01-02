import CoreGraphics
import Foundation

enum SeamFixture {
    static func image(
        scale: Int = 1, shift: Int = 0, lines: [Int] = [28, 91, 157, 231],
        bandHeight: Int = 35, partHeight: Int = 270, dark: Bool = false,
        transparent: Bool = false, through: Bool = false, bandContent: Bool = false,
        bandText: Bool = false,
        lowerLines: [Int]? = nil, noise: Int = 0, blankNearSeam: Int = 0
    ) -> (CGImage, Range<Int>, Range<Int>, Range<Int>) {
        let width = 260 * scale
        let part = partHeight * scale
        let band = bandHeight * scale
        let height = part * 2 + band
        let bg: UInt8 = dark ? 16 : 245
        let ink: UInt8 = dark ? 235 : 18
        var bytes = [UInt8](repeating: bg, count: width * height * 4)
        for p in stride(from: 3, to: bytes.count, by: 4) { bytes[p] = transparent ? 0 : 255 }
        func paint(_ x: Int, _ y: Int, _ value: UInt8 = ink) {
            guard x >= 0, x < width, y >= 0, y < height else { return }
            let p = (y * width + x) * 4
            bytes[p] = value; bytes[p + 1] = value; bytes[p + 2] = value; bytes[p + 3] = 255
        }
        let topXs = lines.map { $0 * scale }
        let bottomXs = (lowerLines ?? lines).map { $0 * scale - shift }
        for y in 0..<max(0, part - blankNearSeam * scale) {
            for x in topXs { for dx in 0..<scale { paint(x + dx, y) } }
        }
        for y in min(height, part + band + blankNearSeam * scale)..<height {
            for x in bottomXs { for dx in 0..<scale { paint(x + dx, y) } }
        }
        if through {
            for y in part..<(part + band) {
                for x in topXs { for dx in 0..<scale { paint(x + dx, y) } }
            }
        }
        if bandContent {
            let y = part + band / 2
            for x in 8 * scale..<(252 * scale) { paint(x, y) }
        }
        if bandText {
            for y in part + 3 * scale..<part + 13 * scale {
                for x in 70 * scale..<82 * scale { paint(x, y) }
            }
        }
        if noise > 0 {
            var state: UInt32 = 0x996
            for y in 0..<height {
                for x in 0..<width {
                    state = 1_664_525 &* state &+ 1_013_904_223
                    let p = (y * width + x) * 4
                    if bytes[p] == bg && state % 100 < UInt32(noise) {
                        let value: UInt8 = dark ? 42 : 218
                        bytes[p] = value; bytes[p + 1] = value; bytes[p + 2] = value
                    }
                }
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                            bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return (image, part..<(part + band), 0..<part, (part + band)..<height)
    }

    static func twoBands(firstShift: Int, secondShift: Int) -> (CGImage, [Range<Int>], [Range<Int>]) {
        let width = 260, part = 270, gap = 35
        let height = part * 3 + gap * 2
        var bytes = [UInt8](repeating: 245, count: width * height * 4)
        for p in stride(from: 3, to: bytes.count, by: 4) { bytes[p] = 255 }
        let parts = [0..<part, (part + gap)..<(2 * part + gap),
                     (2 * part + 2 * gap)..<height]
        let offsets = [0, firstShift, firstShift + secondShift]
        for (index, rows) in parts.enumerated() {
            for y in rows {
                for base in [28, 91, 157, 231] {
                    let x = base - offsets[index]
                    let p = (y * width + x) * 4
                    bytes[p] = 18; bytes[p + 1] = 18; bytes[p + 2] = 18
                }
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                            bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return (image, [part..<(part + gap), (2 * part + gap)..<(2 * part + 2 * gap)], parts)
    }
}
