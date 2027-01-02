import CoreGraphics
import Foundation

/// Whole oriented-image pixels; a positive shift moves the lower part right.
enum CutoutSeamAlignment: Equatable {
    case aligned(shift: Int)
    case noShiftNeeded
    case notAligned
}

enum CutoutSeamDetector {
    private enum Rule {
        // #996 and round-2 spike §3: point distances, multiplied by backing scale.
        static let window = 240, gap = 5, skip = 144, minRadius = 48, runnerExclusion = 3
        // #996 and round-2 spike §4: 24 pt excludes page chrome, not a 5% outer margin.
        static let chromeMargin = 24, thinRule = 6
        // #996 and round-2 spike §§3–4: dimensionless thresholds and 8-bit gradient.
        static let gradientFloor = 6, minimumLines = 2
        static let noiseFactor = 2.5, coverage = 0.55, peak = 0.85
        static let runnerRatio = 0.6, matchFraction = 0.6, spanFraction = 0.2
        static let throughFraction = 0.9, bandInkRows = 0.2
    }

    private struct Pixels {
        let width: Int
        let height: Int
        let rgba: [UInt8]
        func gradient(_ x: Int, _ y: Int) -> Int {
            let p = (y * width + x) * 4
            let red = abs(Int(rgba[p]) - Int(rgba[p - 4]))
            let green = abs(Int(rgba[p + 1]) - Int(rgba[p - 3]))
            let blue = abs(Int(rgba[p + 2]) - Int(rgba[p - 2]))
            return max(red, green, blue)
        }
    }

    /// Reads only the requested crop into 8-bit sRGB, compositing transparency over white.
    /// This also handles 16-bit and wide-colour images without copying the whole image.
    private static func read(_ image: CGImage, _ rows: Range<Int>) -> Pixels? {
        guard !rows.isEmpty, let crop = image.cropping(to: CGRect(x: 0, y: rows.lowerBound,
                                                                   width: image.width, height: rows.count)),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 255, count: image.width * rows.count * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: rows.count,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: image.width, height: rows.count))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: image.width, height: rows.count))
            return true
        }
        return ok ? Pixels(width: image.width, height: rows.count, rgba: bytes) : nil
    }

    private static func borders(_ pixels: Pixels, fromLastRow: Bool,
                                window: Int, skip: Int, scale: Double) -> [Int] {
        let width = pixels.width
        guard width >= 3 else { return [] }
        var histogram = [Int](repeating: 0, count: 256)
        for y in 0..<pixels.height { for x in 1..<width { histogram[pixels.gradient(x, y)] += 1 } }
        var cumulative = 0, median = 0
        for i in histogram.indices {
            cumulative += histogram[i]
            if cumulative >= (width - 1) * pixels.height / 2 { median = i; break }
        }
        let floor = max(Rule.gradientFloor, Int((Double(median) * Rule.noiseFactor).rounded(.up)))
        func row(_ distance: Int) -> Int { fromLastRow ? pixels.height - 1 - distance : distance }
        var first: Int?
        for distance in 0..<min(skip, pixels.height - 2) {
            var persistent = 0
            for x in 1..<width {
                if (0..<3).allSatisfy({ pixels.gradient(x, row(distance + $0)) >= floor }) {
                    persistent += 1
                }
            }
            if persistent >= 2 { first = distance; break }
        }
        guard let first, first + window <= pixels.height else { return [] }
        let gap = Int((Double(Rule.gap) * scale).rounded())
        var active: [Int] = []
        for x in 1..<width {
            var longest = 0, run = 0, misses = 0
            for distance in first..<(first + window) {
                if pixels.gradient(x, row(distance)) >= floor {
                    run += 1 + misses; misses = 0; longest = max(longest, run)
                } else if run > 0 && misses < gap { misses += 1 }
                else { run = 0; misses = 0 }
            }
            if Double(longest) / Double(window) >= Rule.coverage { active.append(x) }
        }
        var groups: [[Int]] = []
        for x in active {
            if let last = groups.indices.last, x - groups[last].last! <= max(2, Int(scale)) {
                groups[last].append(x)
            } else { groups.append([x]) }
        }
        return groups.compactMap { group in
            guard group.count <= max(8, Int(8 * scale)) else { return nil }
            return Int((Double(group.reduce(0, +)) / Double(group.count)).rounded())
        }
    }

    private struct BandEvidence {
        let through: Set<Int>
        let content: Bool
    }

    /// Streams every band row in strips of at most 32 rows. Rule F needs those rows.
    private static func bandEvidence(_ image: CGImage, band: Range<Int>,
                                     candidates: [Int], scale: Double) -> BandEvidence? {
        let xs = Set(candidates)
        var ignored = [Bool](repeating: false, count: image.width)
        for x in xs {
            for column in max(0, x - 2)...min(image.width - 1, x + 2) { ignored[column] = true }
        }
        var counts: [Int: Int] = [:]
        var inkRows = 0, horizontalRows = 0
        for start in stride(from: band.lowerBound, to: band.upperBound, by: 32) {
            guard let pixels = read(image, start..<min(start + 32, band.upperBound)) else { return nil }
            for y in 0..<pixels.height {
                var extraInk = 0, consecutive = 0, longest = 0
                let background = Int(pixels.rgba[y * pixels.width * 4])
                for x in 1..<pixels.width {
                    if ignored[x] { consecutive = 0; continue }
                    let p = (y * pixels.width + x) * 4
                    if (0..<3).contains(where: { abs(Int(pixels.rgba[p + $0]) - background) >= 12 }) {
                        extraInk += 1; consecutive += 1; longest = max(longest, consecutive)
                    } else { consecutive = 0 }
                }
                if longest >= 3 { inkRows += 1 }
                if Double(extraInk) >= Rule.spanFraction * Double(pixels.width) && longest >= 3 {
                    horizontalRows += 1
                }
                for x in xs where x > 0 && x < pixels.width {
                    if (-1...1).contains(where: { dx in
                        x + dx > 0 && x + dx < pixels.width &&
                            pixels.gradient(x + dx, y) >= Rule.gradientFloor
                    }) { counts[x, default: 0] += 1 }
                }
            }
        }
        let through = Set(counts.compactMap { x, count in
            Double(count) >= Rule.throughFraction * Double(band.count) ? x : nil
        })
        let content = Double(inkRows) >= Rule.bandInkRows * Double(band.count) ||
            (horizontalRows > 0 && horizontalRows <= Int((Double(Rule.thinRule) * scale).rounded()))
        return BandEvidence(through: through, content: content)
    }

    /// The ranges are the two kept parts adjacent to the removed band, in oriented-image rows.
    static func detect(in image: CGImage, band: Range<Int>, above: Range<Int>,
                       below: Range<Int>, backingScale: CGFloat) -> CutoutSeamAlignment {
        guard backingScale.isFinite, backingScale > 0, above.upperBound == band.lowerBound,
              band.upperBound == below.lowerBound, above.lowerBound >= 0,
              below.upperBound <= image.height, !band.isEmpty, !above.isEmpty, !below.isEmpty
        else { return .notAligned }
        let scale = Double(backingScale)
        let window = Int((Double(Rule.window) * scale).rounded())
        guard above.count >= window, below.count >= window else { return .notAligned }
        let skip = Int((Double(Rule.skip) * scale).rounded())
        let topCount = min(above.count, window + skip)
        let bottomCount = min(below.count, window + skip)
        guard let top = read(image, (above.upperBound - topCount)..<above.upperBound),
              let bottom = read(image, below.lowerBound..<(below.lowerBound + bottomCount))
        else { return .notAligned }
        let a0 = borders(top, fromLastRow: false, window: window, skip: skip, scale: scale)
        let b0 = borders(bottom, fromLastRow: true, window: window, skip: skip, scale: scale)
        guard a0.count >= Rule.minimumLines, b0.count >= Rule.minimumLines,
              let band = bandEvidence(image, band: band, candidates: a0 + b0, scale: scale)
        else { return .notAligned }
        let margin = Int((Double(Rule.chromeMargin) * scale).rounded())
        let throughInterior = a0.filter { x in
            x >= margin && x <= image.width - margin + 1 &&
            b0.contains { abs($0 - x) <= 1 } && band.through.contains(x)
        }
        if throughInterior.count >= Rule.minimumLines && band.content { return .noShiftNeeded }
        // Through-lines without band content still enter rule C; the alternative is a safe refusal.
        let keepThrough = throughInterior.count >= Rule.minimumLines && !band.content
        let a = keepThrough ? a0 : a0.filter { !band.through.contains($0) }
        let b = keepThrough ? b0 : b0.filter { !band.through.contains($0) }
        guard a.count >= Rule.minimumLines, b.count >= Rule.minimumLines else { return .notAligned }
        let radius = max(Int((Double(Rule.minRadius) * scale).rounded()),
                         Int((Double(image.width) * 0.05).rounded()))
        let deltas = Set(a.flatMap { x in b.map { x - $0 } }.filter { abs($0) <= radius })
        let scores = deltas.map { delta -> (Int, Double, Int, Int) in
            var used = Set<Int>(), matched = 0, leftmost = Int.max, rightmost = Int.min
            for x in a {
                if let i = b.indices.first(where: { !used.contains($0) && abs(x - b[$0] - delta) <= 1 }) {
                    used.insert(i); matched += 1
                    leftmost = min(leftmost, x); rightmost = max(rightmost, x)
                }
            }
            let score = Double(matched) / sqrt(Double(a.count * b.count))
            return (delta, score, matched, matched == 0 ? 0 : rightmost - leftmost)
        }.sorted { $0.1 == $1.1 ? abs($0.0) < abs($1.0) : $0.1 > $1.1 }
        guard let best = scores.first, best.1 >= Rule.peak,
              best.2 >= Rule.minimumLines,
              Double(best.2) >= Rule.matchFraction * Double(max(a.count, b.count)),
              Double(best.3) >= Rule.spanFraction * Double(image.width),
              (scores.first { abs($0.0 - best.0) > Int((Double(Rule.runnerExclusion) * scale).rounded()) }?.1 ?? 0)
                <= Rule.runnerRatio * best.1
        else { return .notAligned }
        return .aligned(shift: best.0)
    }
}
