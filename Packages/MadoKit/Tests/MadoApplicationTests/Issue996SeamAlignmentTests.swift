import CoreGraphics
import Testing
@testable import MadoApplication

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
                                      below: no.3, backingScale: 1) == .aligned(shift: 0))
    let noisy = SeamFixture.image(through: true, noise: 5)
    #expect(CutoutSeamDetector.detect(in: noisy.0, band: noisy.1, above: noisy.2,
                                      below: noisy.3, backingScale: 1) != .noShiftNeeded)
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
