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
        // M2 tall ImageIO PNG probe: fewer crop draws avoid repeated full decode.
        static let bandStripRows = 1024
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

    /// Streams every band row in bounded strips. Rule F needs those rows.
    private static func bandEvidence(_ image: CGImage, band: Range<Int>,
                                     candidates: [Int], scale: Double) -> BandEvidence? {
        let xs = Set(candidates)
        var ignored = [Bool](repeating: false, count: image.width)
        for x in xs {
            for column in max(0, x - 2)...min(image.width - 1, x + 2) { ignored[column] = true }
        }
        var counts: [Int: Int] = [:]
        var inkRows = 0, horizontalRows = 0
        for start in stride(from: band.lowerBound, to: band.upperBound, by: Rule.bandStripRows) {
            guard let pixels = read(image, start..<min(start + Rule.bandStripRows, band.upperBound)) else { return nil }
            // A band can change colour within a strip. Sample each row independently;
            // an edge rail cannot control the median of sixteen spread-out pixels.
            var backgrounds: [[Int]] = []
            for y in 0..<pixels.height {
                var samples = [[UInt8]](repeating: [], count: 3)
                for sample in 0..<16 {
                    let x = (2 * sample + 1) * pixels.width / 32
                    let p = (y * pixels.width + x) * 4
                    for channel in 0..<3 { samples[channel].append(pixels.rgba[p + channel]) }
                }
                backgrounds.append(samples.map { values in
                    let sorted = values.sorted()
                    return Int(sorted[sorted.count / 2])
                })
            }
            for y in 0..<pixels.height {
                let background = backgrounds[y]
                var extraInk = 0, consecutive = 0, longest = 0
                for x in 1..<pixels.width {
                    if ignored[x] { consecutive = 0; continue }
                    let p = (y * pixels.width + x) * 4
                    if (0..<3).contains(where: { channel in
                        abs(Int(pixels.rgba[p + channel]) - background[channel]) >= 12
                    }) {
                        extraInk += 1; consecutive += 1; longest = max(longest, consecutive)
                    } else { consecutive = 0 }
                }
                if longest >= 3 { inkRows += 1 }
                // A full-width rule becomes the row median. It counts as content
                // only if both neighbouring rows agree with each other, unlike a
                // two-colour boundary or a smooth vertical gradient.
                var uniformRule = false
                if y > 0 && y + 1 < pixels.height {
                    let before = backgrounds[y - 1], after = backgrounds[y + 1]
                    let adjacentAgree = (0..<3).allSatisfy { abs(before[$0] - after[$0]) < 12 }
                    let rowDiffers = (0..<3).contains { abs(background[$0] - before[$0]) >= 12 }
                    uniformRule = adjacentAgree && rowDiffers
                }
                var horizontalRule = uniformRule
                if Double(extraInk) >= Rule.spanFraction * Double(pixels.width) {
                    if longest >= 3 { horizontalRule = true }
                }
                if horizontalRule { horizontalRows += 1 }
                for x in xs {
                    guard x > 0 && x < pixels.width else { continue }
                    if horizontalRule || (-1...1).contains(where: { dx in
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
        let maximumRead = Double(Rule.window + Rule.skip) * scale
        guard maximumRead.isFinite, maximumRead >= 1,
              maximumRead < Double(Int.max / 4) else { return .notAligned }
        let window = Int((Double(Rule.window) * scale).rounded())
        guard window > 0, above.count >= window, below.count >= window else { return .notAligned }
        let skip = Int((Double(Rule.skip) * scale).rounded())
        let topCount = min(above.count, window + skip)
        let bottomCount = min(below.count, window + skip)
        guard let top = read(image, (above.upperBound - topCount)..<above.upperBound),
              let bottom = read(image, below.lowerBound..<(below.lowerBound + bottomCount))
        else { return .notAligned }
        // Bitmap row zero is the bottom of the crop. The upper side starts at its
        // last row (the seam), while the lower side starts at its first row.
        let a0 = borders(top, fromLastRow: true, window: window, skip: skip, scale: scale)
        let b0 = borders(bottom, fromLastRow: false, window: window, skip: skip, scale: scale)
        guard a0.count >= Rule.minimumLines, b0.count >= Rule.minimumLines,
              let band = bandEvidence(image, band: band, candidates: a0 + b0, scale: scale)
        else { return .notAligned }
        let margin = Int((Double(Rule.chromeMargin) * scale).rounded())
        let throughInterior = a0.filter { x in
            x >= margin && x <= image.width - margin + 1 &&
            b0.contains(x) && band.through.contains(x)
        }
        // Continuing rails alone do not prove one table. Every reliable side line
        // must have an exact zero-offset partner before rule F can return early.
        let zeroMatches = a0.allSatisfy { b0.contains($0) } && b0.allSatisfy { a0.contains($0) }
        if throughInterior.count >= Rule.minimumLines && band.content && zeroMatches {
            return .noShiftNeeded
        }
        // Rule F failed: rule C always discards through-band columns as chrome.
        let a = a0.filter { !band.through.contains($0) }
        let b = b0.filter { !band.through.contains($0) }
        guard a.count >= Rule.minimumLines, b.count >= Rule.minimumLines else { return .notAligned }
        let radius = max(Int((Double(Rule.minRadius) * scale).rounded()),
                         Int((Double(image.width) * 0.05).rounded()))
        // Score every geometrically possible offset. Dmax limits acceptance, not
        // rival discovery: an out-of-range pitch alias must veto a plausible shift.
        let deltas = Set(a.flatMap { x in b.map { x - $0 } })
        let scores = deltas.map { delta -> (Int, Double, Int, Int, Bool, Int) in
            var used = Set<Int>(), matched = 0, residual = 0, leftmost = Int.max, rightmost = Int.min
            for x in a {
                if let i = b.indices.first(where: { !used.contains($0) && abs(x - b[$0] - delta) <= 1 }) {
                    used.insert(i); matched += 1
                    residual += abs(x - b[i] - delta)
                    leftmost = min(leftmost, x); rightmost = max(rightmost, x)
                }
            }
            // A missing line is admissible only if this shift would move it out
            // of the image. Two sides alone cannot distinguish a removed border
            // from a clipped one, so an in-image missing partner is a refusal.
            let missingAbove = a.contains { x in
                let predicted = x - delta
                return predicted >= 0 && predicted < image.width &&
                    !b.contains { abs($0 - predicted) <= 1 }
            }
            let missingBelow = b.contains { x in
                let predicted = x + delta
                return predicted >= 0 && predicted < image.width &&
                    !a.contains { abs($0 - predicted) <= 1 }
            }
            let score = Double(matched) / sqrt(Double(a.count * b.count))
            return (delta, score, matched, matched == 0 ? 0 : rightmost - leftmost,
                    missingAbove || missingBelow, residual)
        }.sorted {
            // The 1 px matching tolerance can tie neighbouring integer shifts;
            // prefer the one whose matched borders have the least residual.
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            if $0.5 != $1.5 { return $0.5 < $1.5 }
            return abs($0.0) < abs($1.0)
        }
        guard let best = scores.first(where: { abs($0.0) <= radius }), best.1 >= Rule.peak,
              best.2 >= Rule.minimumLines,
              !best.4,
              Double(best.2) >= Rule.matchFraction * Double(max(a.count, b.count)),
              Double(best.3) >= Rule.spanFraction * Double(image.width)
        else { return .notAligned }
        let exclusion = Int((Double(Rule.runnerExclusion) * scale).rounded())
        var rival = 0.0
        for score in scores {
            if abs(score.0 - best.0) > exclusion { rival = score.1; break }
        }
        guard rival <= Rule.runnerRatio * best.1 else { return .notAligned }
        return .aligned(shift: best.0)
    }
}
