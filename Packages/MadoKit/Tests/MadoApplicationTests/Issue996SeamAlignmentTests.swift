import CoreGraphics
import Foundation
import Testing
@testable import MadoApplication

private extension SeamFixture {
    private static func remake(_ image: CGImage, _ edit: (inout [UInt8]) -> Void) -> CGImage {
        var bytes = [UInt8](image.dataProvider!.data! as Data)
        edit(&bytes)
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: image.width, height: image.height, bitsPerComponent: 8,
                       bitsPerPixel: 32, bytesPerRow: image.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func nearFar(nearShift: Int, farShift: Int) -> (CGImage, Range<Int>, Range<Int>, Range<Int>) {
        let (base, band, above, below) = image(shift: nearShift)
        let farTop = 0..<135, farBottom = (below.lowerBound + 135)..<base.height
        let changed = remake(base) { bytes in
            for rows in [farTop, farBottom] {
                for y in rows {
                    for x in 0..<base.width {
                        let p = (y * base.width + x) * 4
                        bytes[p] = 245; bytes[p + 1] = 245; bytes[p + 2] = 245
                    }
                    for x in [30, 82, 146, 228] {
                        let column = rows.lowerBound == 0 ? x : x - farShift
                        let p = (y * base.width + column) * 4
                        bytes[p] = 18; bytes[p + 1] = 18; bytes[p + 2] = 18
                    }
                }
            }
        }
        return (changed, band, above, below)
    }

    static func colouredBlankBandWithRails(shift: Int) -> (CGImage, Range<Int>, Range<Int>, Range<Int>) {
        let (base, band, above, below) = image(shift: shift)
        let changed = remake(base) { bytes in
            for y in band {
                for x in 0..<base.width {
                    let p = (y * base.width + x) * 4
                    bytes[p] = 80; bytes[p + 1] = 160; bytes[p + 2] = 80
                }
            }
            for y in 0..<base.height {
                for x in [40, 200] {
                    let p = (y * base.width + x) * 4
                    bytes[p] = 12; bytes[p + 1] = 12; bytes[p + 2] = 12
                }
            }
        }
        return (changed, band, above, below)
    }

    static let sweepFamilies = ["plain", "even", "missing-extra", "beyond", "near-far",
                                "thick", "rounded", "scrollbar", "colour-dark", "through"]

    static func sweep(family: String, index: Int) -> (CGImage, Range<Int>, Range<Int>, Range<Int>, Int, Bool) {
        let scale = index % 10 < 8 ? 1.0 : index % 10 == 8 ? 1.5 : 2.0
        func px(_ points: Int) -> Int { Int((Double(points) * scale).rounded()) }
        let width = px(84), part = px(family == "near-far" ? 270 : 242), gap = px(8)
        let height = part * 2 + gap
        let dark = family == "colour-dark" && index % 2 == 0
        let coloured = family == "colour-dark" && !dark
        let background: (UInt8, UInt8, UInt8) = dark ? (12, 24, 30) : coloured ? (80, 160, 80) : (245, 245, 245)
        let ink: (UInt8, UInt8, UInt8) = dark ? (238, 232, 220) : (18, 18, 18)
        func packed(_ colour: (UInt8, UInt8, UInt8)) -> UInt32 {
            UInt32(colour.0) | UInt32(colour.1) << 8 | UInt32(colour.2) << 16 | 255 << 24
        }
        let bg = packed(background), fg = packed(ink)
        var pixels = [UInt32](repeating: bg, count: width * height)
        func paint(_ x: Int, _ y: Int, _ value: UInt32 = fg) {
            if x >= 0 && x < width && y >= 0 && y < height { pixels[y * width + x] = value }
        }
        var seed = UInt32(truncatingIfNeeded: index * 1_664_525 + family.utf8.reduce(0) { $0 + Int($1) })
        seed = 1_664_525 &* seed &+ 1_013_904_223
        let shiftPoints = family == "through" ? 0 : family == "beyond" ? 54 + Int(seed % 7) : Int(seed % 13) - 6
        let shift = px(shiftPoints)
        let even = family == "even" || family == "beyond" || family == "missing-extra"
        let lines = family == "through" ? [24, 42, 59] : even ? [6, 28, 50, 72] : [7, 35, 79]
        var bottomLines = lines
        if family == "missing-extra" {
            if index % 2 == 0 { bottomLines.removeLast() } else { bottomLines.append(63) }
        }
        let thickness = family == "thick" ? max(2, px(2)) : max(1, px(1))
        func line(_ point: Int, y: Int, offset: Int) {
            let x = px(point) - offset
            for dx in 0..<thickness { paint(x + dx, y) }
        }
        for y in 0..<part {
            if family != "rounded" || y < part - px(3) {
                for x in lines { line(x, y: y, offset: 0) }
            }
        }
        for y in (part + gap)..<height {
            if family != "rounded" || y >= part + gap + px(3) {
                for x in bottomLines { line(x, y: y, offset: shift) }
            }
        }
        if family == "near-far" {
            for y in 0..<px(135) {
                for x in 0..<width { paint(x, y, bg) }
                for x in [10, 42, 80] { line(x, y: y, offset: 0) }
            }
            for y in (part + gap + px(135))..<height {
                for x in 0..<width { paint(x, y, bg) }
                for x in [10, 42, 80] { line(x, y: y, offset: -shift) }
            }
        }
        if family == "scrollbar" {
            for y in 0..<part { paint(px(3), y) }
            if index % 2 == 0 { for y in (part + gap)..<height { paint(px(3), y) } }
            if index % 3 == 0 { for y in part..<(part + gap) { paint(px(3), y) } }
        }
        if family == "rounded" {
            for y in (part - px(25))..<part { paint(px(23), y); paint(px(73), y) }
            for y in (part + gap)..<(part + gap + px(25)) { paint(px(23), y); paint(px(73), y) }
        }
        let shouldContinue = family == "through" && index % 2 == 0
        if family == "through" {
            for y in part..<(part + gap) { for x in lines { line(x, y: y, offset: 0) } }
            if shouldContinue {
                for x in px(7)..<px(77) { paint(x, part + gap / 2) }
            }
        }
        if family == "colour-dark" {
            for _ in 0..<px(60) {
                seed = 1_664_525 &* seed &+ 1_013_904_223
                let x = Int(seed % UInt32(width))
                seed = 1_664_525 &* seed &+ 1_013_904_223
                let y = Int(seed % UInt32(height))
                paint(x, y, dark ? packed((45, 55, 60)) : packed((205, 195, 205)))
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        let provider = CGDataProvider(data: data as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                            bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return (image, part..<(part + gap), 0..<part, (part + gap)..<height, shift, shouldContinue)
    }

}

@Test(.timeLimit(.minutes(2)), arguments: [1, 2], [-13, 0, 17])
func issue996KnownShift(scale: Int, points: Int) {
    let (image, band, above, below) = SeamFixture.image(scale: scale, shift: points * scale)
    #expect(CutoutSeamDetector.detect(in: image, band: band, above: above, below: below,
                                      backingScale: CGFloat(scale)) == .aligned(shift: points * scale))
}

@Test(.timeLimit(.minutes(2)))
func issue996RejectBorderlessAndFarOffset() {
    for fixture in [SeamFixture.image(lines: []), SeamFixture.image(shift: 70)] {
        #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                          above: fixture.2, below: fixture.3,
                                          backingScale: 1) == .notAligned)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue996ThroughBandRequiresContent() {
    let yes = SeamFixture.image(through: true, bandContent: true)
    #expect(CutoutSeamDetector.detect(in: yes.0, band: yes.1, above: yes.2,
                                      below: yes.3, backingScale: 1) == .noShiftNeeded)
    let no = SeamFixture.image(through: true)
    #expect(CutoutSeamDetector.detect(in: no.0, band: no.1, above: no.2,
                                      below: no.3, backingScale: 1) == .notAligned)
    let noisy = SeamFixture.image(through: true, noise: 5)
    #expect(CutoutSeamDetector.detect(in: noisy.0, band: noisy.1, above: noisy.2,
                                      below: noisy.3, backingScale: 1) != .noShiftNeeded)
}

@Test(.timeLimit(.minutes(2)))
func issue996FixNearSeamColumnsBeatDistantColumns() {
    let fixture = SeamFixture.nearFar(nearShift: 11, farShift: -7)
    #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                      above: fixture.2, below: fixture.3,
                                      backingScale: 1) == .aligned(shift: 11))
}

@Test(.timeLimit(.minutes(2)))
func issue996FixBeyondDmaxAliasRefuses() {
    for lower in [[28, 98, 168, 238], [28, 98, 168], [28, 98, 168, 238, 252]] {
        let fixture = SeamFixture.image(shift: 59, lines: [28, 98, 168, 238], lowerLines: lower)
        #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                          above: fixture.2, below: fixture.3,
                                          backingScale: 1) == .notAligned)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue996FixOutsideDmaxRivalVetoesCompleteAlias() {
    // The fourth lower column is an extra: -11 matches all visible columns, while
    // the true +59 shift has a rival outside Dmax. There is no unmatched in-image line.
    let fixture = SeamFixture.image(shift: 59, lines: [28, 98, 168],
                                    lowerLines: [28, 98, 168, 238])
    #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                      above: fixture.2, below: fixture.3,
                                      backingScale: 1) == .notAligned)
}

@Test(.timeLimit(.minutes(2)))
func issue996FixMissingVisiblePartnerRefuses() {
    let fixture = SeamFixture.image(shift: 11, lines: [28, 91, 157, 231],
                                    lowerLines: [28, 91, 157])
    #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                      above: fixture.2, below: fixture.3,
                                      backingScale: 1) == .notAligned)
}

@Test(.timeLimit(.minutes(2)))
func issue996FixStationaryScrollbarCannotBiasOnePixelShift() {
    for index in [22, 26, 40, 56, 74] {
        let fixture = SeamFixture.sweep(family: "scrollbar", index: index)
        #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                          above: fixture.2, below: fixture.3,
                                          backingScale: 1) == .aligned(shift: fixture.4))
    }
}

@Test(.timeLimit(.minutes(2)))
func issue996FixMidrangePeakWithOnlyClippedMissingLinesRefuses() {
    // Three of four lines pair at +45. Both unmatched lines are clipped, so
    // the absolute 0.85 peak guard is the deciding rule (score 0.75).
    let fixture = SeamFixture.image(shift: 45, lines: [5, 67, 143, 226],
                                    lowerLines: [67, 143, 226, 290])
    #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                      above: fixture.2, below: fixture.3,
                                      backingScale: 1) == .notAligned)
}

@Test(.timeLimit(.minutes(2)))
func issue996FixColouredBlankBandDoesNotCountAsInk() {
    let fixture = SeamFixture.colouredBlankBandWithRails(shift: 11)
    #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                      above: fixture.2, below: fixture.3,
                                      backingScale: 1) == .aligned(shift: 11))
}

@Test(.timeLimit(.minutes(2)))
func issue996ScaleEdgesRefuseAndFractionalScaleWorks() {
    let ordinary = SeamFixture.image(shift: 11, partHeight: 400)
    #expect(CutoutSeamDetector.detect(in: ordinary.0, band: ordinary.1,
                                      above: ordinary.2, below: ordinary.3,
                                      backingScale: 1.5) == .aligned(shift: 11))
    #expect(CutoutSeamDetector.detect(in: ordinary.0, band: ordinary.1,
                                      above: ordinary.2, below: ordinary.3,
                                      backingScale: CGFloat.leastNonzeroMagnitude) == .notAligned)
    #expect(CutoutSeamDetector.detect(in: ordinary.0, band: ordinary.1,
                                      above: ordinary.2, below: ordinary.3,
                                      backingScale: CGFloat.greatestFiniteMagnitude) == .notAligned)
}

@Test(.timeLimit(.minutes(2)))
func issue996FixShortBandRuleCrossingKeepsContinuation() {
    let fixture = SeamFixture.sweep(family: "through", index: 0)
    #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                      above: fixture.2, below: fixture.3,
                                      backingScale: 1) == .noShiftNeeded)
}

@Test(.timeLimit(.minutes(2)))
func issue996FixBandCrossesAnalysisStripBoundary() {
    let fixture = SeamFixture.image(bandHeight: 1200, through: true, bandContent: true)
    #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                      above: fixture.2, below: fixture.3,
                                      backingScale: 1) == .noShiftNeeded)
}

@Test(.timeLimit(.minutes(2)))
func issue996TwoAdjacentBandsKeepTheirOwnWindowsAndSigns() {
    let (image, bands, parts) = SeamFixture.twoBands(firstShift: 11, secondShift: -9)
    #expect(CutoutSeamDetector.detect(in: image, band: bands[0], above: parts[0], below: parts[1],
                                      backingScale: 1) == .aligned(shift: 11))
    #expect(CutoutSeamDetector.detect(in: image, band: bands[1], above: parts[1], below: parts[2],
                                      backingScale: 1) == .aligned(shift: -9))
}

@Test(.timeLimit(.minutes(2)))
func issue996AmbiguityAndWeakEvidenceRefuse() {
    let repeated = [24, 30, 45].flatMap { pitch in
        [0, 2, 5].map { noise in
            SeamFixture.image(lines: Array(stride(from: 28, through: 230, by: pitch)), noise: noise)
        }
    }
    let weak = [
        SeamFixture.image(lines: [28], lowerLines: [28]),
        SeamFixture.image(lines: [40, 60]),
        SeamFixture.image(lowerLines: []),
        SeamFixture.image(partHeight: 230),
        // Three of four lines agree: peak 0.75, between 0.6 and 0.85.
        SeamFixture.image(lowerLines: [28, 91, 157, 205])
    ]
    for fixture in repeated + weak {
        #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                          above: fixture.2, below: fixture.3,
                                          backingScale: 1) == .notAligned)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue996RuleFNeedsTwoInteriorLinesAndBandInk() {
    let one = SeamFixture.image(lines: [91], through: true, bandContent: true)
    #expect(CutoutSeamDetector.detect(in: one.0, band: one.1, above: one.2,
                                      below: one.3, backingScale: 1) == .notAligned)
    let outer = SeamFixture.image(lines: [24, 236], through: true, bandContent: true)
    #expect(CutoutSeamDetector.detect(in: outer.0, band: outer.1, above: outer.2,
                                      below: outer.3, backingScale: 1) == .noShiftNeeded)
    let text = SeamFixture.image(through: true, bandText: true)
    #expect(CutoutSeamDetector.detect(in: text.0, band: text.1, above: text.2,
                                      below: text.3, backingScale: 1) == .noShiftNeeded)
}

@Test(.timeLimit(.minutes(2)))
func issue996NoisyRepeatedGridWithMidrangePeakRefuses() {
    // Three of five regularly spaced lines survive below: ideal binary peak is 3/sqrt(15) ≈ 0.775.
    for noise in [0, 2, 5] {
        for (all, surviving, shift) in [([28, 76, 124, 172, 220], [28, 76, 124], 5),
                                        ([20, 72, 124, 176, 228], [20, 124, 228], 0)] {
            let fixture = SeamFixture.image(shift: shift, lines: all,
                                            lowerLines: surviving, noise: noise)
            #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                              above: fixture.2, below: fixture.3,
                                              backingScale: 1) == .notAligned)
        }
    }
}

@Test(.timeLimit(.minutes(2)))
func issue996DarkTransparentAndSloppyOneXBand() {
    for fixture in [SeamFixture.image(shift: 11, dark: true),
                    SeamFixture.image(shift: 11, transparent: true),
                    SeamFixture.image(shift: 11, partHeight: 350, blankNearSeam: 110)] {
        #expect(CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                          above: fixture.2, below: fixture.3,
                                          backingScale: 1) == .aligned(shift: 11))
    }
}

@Test(.timeLimit(.minutes(2)))
func issue996P3AndSixteenBitInputsKeepDecision() throws {
    let (source, band, above, below) = SeamFixture.image(shift: -11)
    let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    for bits in [8, 16] {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                                (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0))
        let context = try #require(CGContext(data: nil, width: source.width, height: source.height,
                                             bitsPerComponent: bits,
                                             bytesPerRow: source.width * 4 * bits / 8,
                                             space: p3, bitmapInfo: info.rawValue))
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        let image = try #require(context.makeImage())
        #expect(CutoutSeamDetector.detect(in: image, band: band, above: above, below: below,
                                          backingScale: 1) == .aligned(shift: -11))
    }
}

@Test(.timeLimit(.minutes(2)))
func issue996SeededSweepHasNoWrongShifts() {
    var accepted = 0, refused = 0, wrong = 0
    var seed: UInt32 = 996
    for _ in 0..<24 {
        seed = 1_664_525 &* seed &+ 1_013_904_223
        let shift = Int(seed % 41) - 20
        let pitch = [37, 49, 63][Int(seed % 3)]
        let lines = Array(stride(from: 28, through: 230, by: pitch))
        let fixture = SeamFixture.image(shift: shift, lines: lines, noise: Int(seed % 5))
        let result = CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                                above: fixture.2, below: fixture.3, backingScale: 1)
        switch result {
        case .aligned(let found): accepted += 1; if found != shift { wrong += 1 }
        case .notAligned: refused += 1
        case .noShiftNeeded: wrong += 1
        }
    }
    print("#996 synthetic sweep: accepted=\(accepted) refused=\(refused) wrong=\(wrong)")
    #expect(wrong == 0)
}

@Test(.timeLimit(.minutes(2)))
func issue996FixSeededMixedSweep() {
    let started = Date()
    var wrong = 0
    for family in SeamFixture.sweepFamilies {
        var accepted = 0, refused = 0, continued = 0
        for index in 0..<100 {
            let fixture = SeamFixture.sweep(family: family, index: index)
            let scale = index % 10 < 8 ? 1.0 : index % 10 == 8 ? 1.5 : 2.0
            let result = CutoutSeamDetector.detect(in: fixture.0, band: fixture.1,
                                                    above: fixture.2, below: fixture.3,
                                                    backingScale: CGFloat(scale))
            switch result {
            case .aligned(let shift):
                accepted += 1
                if family == "beyond" || fixture.5 || shift != fixture.4 {
                    wrong += 1; print("#996 wrong family=\(family) index=\(index) shift=\(shift) expected=\(fixture.4)")
                }
            case .notAligned: refused += 1
            case .noShiftNeeded:
                continued += 1
                if !fixture.5 { wrong += 1; print("#996 wrong continuation family=\(family) index=\(index)") }
            }
        }
        print("#996 synthetic family=\(family) accepted=\(accepted) refused=\(refused) continued=\(continued)")
    }
    print("#996 synthetic mixed sweep seconds=\(Date().timeIntervalSince(started)) wrong=\(wrong)")
    #expect(wrong == 0)
}
