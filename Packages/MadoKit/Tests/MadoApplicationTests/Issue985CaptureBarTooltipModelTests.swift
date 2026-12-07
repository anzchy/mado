import CoreGraphics
import Foundation
import Testing
import MadoApplication

// #985 (CAP-01): the Capture Bar draws its own tooltip, because AppKit shows no `toolTip` for the bar's non-activating
// panel in an accessory helper. This is the pure part: what the tooltip says, how long the pointer rests first, and
// where it goes (state 37, capture-bar.html `.tooltip`: left edge under the control's, 10 pt below it), kept on the
// control's display.

private let s = CGSize(width: 120, height: 22)
private let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
private let right = CGRect(x: 1440, y: -200, width: 1920, height: 1055)
private let left = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
private let top = CGRect(x: 0, y: 900, width: 1440, height: 875)

private func control(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 34, _ h: CGFloat = 32) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func origin(_ c: CGRect, _ frames: [CGRect], size: CGSize = s) -> CGPoint {
    CaptureBarTooltip.origin(size: size, control: c, visibleFrames: frames)
}

/// SplitMix64, seeded per test, so every generated case can be replayed from its seed and index.
private struct Issue985Random: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> CGFloat { CGFloat(Int.random(in: range, using: &self)) }
}

@Test(.timeLimit(.minutes(2))) func issue985ConstantsAreHalfSecondDelayAndTenPointGap() {
    #expect(CaptureBarTooltip.showDelay == 0.5)
    #expect(CaptureBarTooltip.gap == 10)
}

@Test(.timeLimit(.minutes(2))) func issue985ContentKeepsAShortcutAndDropsEmptyOrWhitespace() {
    #expect(CaptureBarTooltip.Content(name: "Region Capture", shortcut: "⌃⌥1").shortcut == "⌃⌥1")
    for blank in ["", " ", "\t\n", "\u{3000}", nil] as [String?] {
        let content = CaptureBarTooltip.Content(name: "Region Capture", shortcut: blank)
        #expect(content.shortcut == nil, "\(String(describing: blank))")
        #expect(content.name == "Region Capture")
    }
    #expect(CaptureBarTooltip.Content(name: "A", shortcut: "") == CaptureBarTooltip.Content(name: "A", shortcut: nil))
    #expect(CaptureBarTooltip.Content(name: "A", shortcut: "⌘1") != CaptureBarTooltip.Content(name: "B", shortcut: "⌘1"))
}

@Test(.timeLimit(.minutes(2))) func issue985ContentNormalizationIsIdempotentOverGeneratedShortcuts() {
    var random = Issue985Random(seed: 0x985_0004)
    let alphabet: [Character] = [" ", "\t", "\n", "\u{3000}", "⌃", "⌥", "⌘", "1", "A"]
    let names = ["Drag Capture Bar", "Region Capture", "Window Capture", "Full Screen Capture",
                 "Capture and Recognise Text", "Capture and Recognise Table", "Open Mado", "Collapse to Menu Bar", "More"]
    for index in 0..<200 {
        let name = names[Int.random(in: 0..<names.count, using: &random)]
        let length = Int.random(in: -1...6, using: &random)
        let shortcut: String? = length < 0 ? nil
            : String((0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &random)] })
        let content = CaptureBarTooltip.Content(name: name, shortcut: shortcut)
        let blank = shortcut.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true
        #expect((content.shortcut == nil) == blank, "seed 0x985_0004 index \(index) \(String(describing: shortcut))")
        #expect(content.shortcut == (blank ? nil : shortcut), "index \(index): a shortcut is kept verbatim")
        #expect(CaptureBarTooltip.Content(name: content.name, shortcut: content.shortcut) == content, "index \(index)")
        #expect(content.name == name)
    }
}

@Test(.timeLimit(.minutes(2))) func issue985OriginSitsTenPointsBelowTheControlWhenThereIsRoom() {
    #expect(origin(control(338, 600), [main]) == CGPoint(x: 338, y: 568))
    #expect(origin(control(338, 600), [main, right]) == CGPoint(x: 338, y: 568))
    #expect(origin(control(338, 600), [main], size: CGSize(width: 60, height: 40)) == CGPoint(x: 338, y: 550))
}

@Test(.timeLimit(.minutes(2))) func issue985OriginFlipsAboveOnlyWhenBelowWouldCrossTheFrameBottom() {
    #expect(origin(control(338, 32), [main]) == CGPoint(x: 338, y: 0))   // exactly at the bottom: no flip
    #expect(origin(control(338, 31), [main]) == CGPoint(x: 338, y: 73))  // 1 pt short: above, 10 pt over the top
    #expect(origin(control(338, 20), [main]) == CGPoint(x: 338, y: 62))
}

@Test(.timeLimit(.minutes(2))) func issue985OriginClampsAtTheRightEdgeOfTheControlsDisplay() {
    // Overlaps main by 20×32 and right by 14×32: main is its display, even listed second.
    #expect(origin(control(1420, 600), [right, main]) == CGPoint(x: 1320, y: 568))
    #expect(origin(control(1320, 600), [main]) == CGPoint(x: 1320, y: 568))
    #expect(origin(control(1321, 600), [main]) == CGPoint(x: 1320, y: 568))
}

@Test(.timeLimit(.minutes(2))) func issue985OriginUsesTheNegativeXDisplayTheControlIsOn() {
    #expect(origin(control(-60, 600), [main, left]) == CGPoint(x: -120, y: 568))
    #expect(origin(control(-1930, 600), [main, left]) == CGPoint(x: -1920, y: 568))
}

@Test(.timeLimit(.minutes(2))) func issue985OriginFlipsOnTheUpperOfTwoStackedDisplays() {
    #expect(origin(control(300, 905), [main, top]) == CGPoint(x: 300, y: 947))
}

@Test(.timeLimit(.minutes(2))) func issue985OriginClampsTheTopAfterAFlipAndPinsOversizeToMinXMinY() {
    #expect(origin(control(338, 20), [CGRect(x: 0, y: 0, width: 1440, height: 60)]) == CGPoint(x: 338, y: 38))
    #expect(origin(control(20, 2, 34, 10), [CGRect(x: 10, y: 0, width: 100, height: 15)]) == CGPoint(x: 10, y: 0))
}

@Test(.timeLimit(.minutes(2))) func issue985FrameChoiceLargestIntersectionThenNearestNotFirst() {
    #expect(CaptureBarTooltip.visibleFrame(containing: control(1420, 600), in: [right, main]) == main)
    #expect(CaptureBarTooltip.visibleFrame(containing: control(5000, 300), in: [main, right]) == right)
    #expect(origin(control(5000, 300), [main, right]) == CGPoint(x: 3240, y: 268))
}

@Test(.timeLimit(.minutes(2))) func issue985FrameChoiceTiesGoToTheEarlierFrame() {
    let a = CGRect(x: 0, y: 0, width: 100, height: 100)
    let b = CGRect(x: 300, y: 0, width: 100, height: 100)
    let adjacent = CGRect(x: 100, y: 0, width: 100, height: 100)
    let between = control(183, 40, 34, 20)    // centre (200, 50): 100 from both
    let straddling = control(83, 40, 34, 20)  // 17×20 in each
    #expect(CaptureBarTooltip.visibleFrame(containing: between, in: [a, b]) == a)
    #expect(CaptureBarTooltip.visibleFrame(containing: between, in: [b, a]) == b)
    #expect(CaptureBarTooltip.visibleFrame(containing: straddling, in: [a, adjacent]) == a)
    #expect(CaptureBarTooltip.visibleFrame(containing: straddling, in: [adjacent, a]) == adjacent)
}

@Test(.timeLimit(.minutes(2))) func issue985FrameChoiceUsesAreaAndTwoDimensionalDistance() {
    // Same width in both, 10 pt tall in the lower and 22 in the upper.
    #expect(CaptureBarTooltip.visibleFrame(containing: control(300, 890),
                                           in: [CGRect(x: 0, y: 0, width: 1440, height: 900),
                                                CGRect(x: 0, y: 900, width: 1440, height: 900)])
            == CGRect(x: 0, y: 900, width: 1440, height: 900))
    // No overlap; centre (50, 260): 160 above the lower, 40 below the upper.
    #expect(CaptureBarTooltip.visibleFrame(containing: control(33, 244),
                                           in: [CGRect(x: 0, y: 0, width: 100, height: 100),
                                                CGRect(x: 0, y: 300, width: 100, height: 100)])
            == CGRect(x: 0, y: 300, width: 100, height: 100))
    // Centre (990, 150): 50 from the wide frame, about 54 from the narrow one; centre to centre would pick the narrow.
    #expect(CaptureBarTooltip.visibleFrame(containing: control(973, 134),
                                           in: [CGRect(x: 0, y: 0, width: 1000, height: 100),
                                                CGRect(x: 1010, y: 0, width: 20, height: 100)])
            == CGRect(x: 0, y: 0, width: 1000, height: 100))
}

@Test(.timeLimit(.minutes(2))) func issue985GuardsEmptyZeroAreaAndNullFramesReturnTheUnclampedDefault() {
    for frames in [[], [.zero], [CGRect(x: 0, y: 0, width: 0, height: 875)], [.null]] as [[CGRect]] {
        #expect(CaptureBarTooltip.visibleFrame(containing: control(338, 600), in: frames) == nil, "\(frames)")
    }
    #expect(origin(control(338, 600), []) == CGPoint(x: 338, y: 568))
    #expect(origin(control(338, 20), []) == CGPoint(x: 338, y: -12))
    #expect(origin(control(338, 20), [.zero]) == CGPoint(x: 338, y: -12))
}

@Test(.timeLimit(.minutes(2))) func issue985GuardsZeroAreaFramesAreIgnoredAndZeroWidthControlsStillPick() {
    let point = CGRect(x: 5017, y: 316, width: 0, height: 0)
    #expect(CaptureBarTooltip.visibleFrame(containing: control(5000, 300), in: [point, main]) == main)
    #expect(origin(control(5000, 300), [point, main]) == CGPoint(x: 1320, y: 268))
    #expect(CaptureBarTooltip.visibleFrame(containing: control(338, 600, 0, 32), in: [main, right]) == main)
    #expect(origin(control(338, 600, 0, 32), [main, right]) == CGPoint(x: 338, y: 568))
}

/// A frame, a control inside it, a tooltip size (sometimes larger than the frame) and frames to its right.
private func generatedCase(_ random: inout Issue985Random, oversize: Bool)
    -> (frame: CGRect, control: CGRect, size: CGSize, frames: [CGRect]) {
    let frame = CGRect(x: random.int(-3000...3000), y: random.int(-1500...1500),
                       width: random.int(200...4000), height: random.int(100...2500))
    var size = CGSize(width: random.int(1...400), height: random.int(1...60))
    if oversize, Int.random(in: 0..<5, using: &random) == 0 {
        switch Int.random(in: 0..<3, using: &random) {
        case 0: size.width = frame.width + random.int(1...100)
        case 1: size.height = frame.height + random.int(1...50)
        default:
            size.width = frame.width + random.int(1...100)
            size.height = frame.height + random.int(1...50)
        }
    }
    let side = random.int(1...60)
    let control = CGRect(x: frame.minX + random.int(0...Int(frame.width - side)),
                         y: frame.minY + random.int(0...Int(frame.height - side)), width: side, height: side)
    var frames = [frame]
    var x = frame.maxX
    for _ in 0..<Int.random(in: 0...2, using: &random) {
        x += random.int(1...300)
        let other = CGRect(x: x, y: random.int(-1500...1500), width: random.int(100...2000), height: random.int(100...2000))
        frames.insert(other, at: Int.random(in: 0...frames.count, using: &random))
        x = other.maxX
    }
    return (frame, control, size, frames)
}

@Test(.timeLimit(.minutes(2))) func issue985PropertyTooltipStaysInsideAFrameThatCanHoldIt() {
    var random = Issue985Random(seed: 0x985_0001)
    for index in 0..<500 {
        let c = generatedCase(&random, oversize: true)
        let at = origin(c.control, c.frames, size: c.size)
        let tip = CGRect(origin: at, size: c.size)
        let message = Comment(rawValue: "seed 0x985_0001 index \(index): \(c)")
        if c.frame.width >= c.size.width, c.frame.height >= c.size.height {
            #expect(c.frame.contains(tip), message)
        }
        if c.size.width > c.frame.width { #expect(at.x == c.frame.minX, message) }
        if c.size.height > c.frame.height { #expect(at.y == c.frame.minY, message) }
        if c.size.width <= c.frame.width {
            let expected = c.control.minX + c.size.width <= c.frame.maxX ? c.control.minX : c.frame.maxX - c.size.width
            #expect(at.x == expected, message)
        }
    }
}

@Test(.timeLimit(.minutes(2))) func issue985PropertyTooltipNeverCoversTheControlWhenThereIsRoom() {
    var random = Issue985Random(seed: 0x985_0005)
    var checked = 0
    for index in 0..<500 {
        let c = generatedCase(&random, oversize: false)
        let at = origin(c.control, c.frames, size: c.size)
        let tip = CGRect(origin: at, size: c.size)
        let message = Comment(rawValue: "seed 0x985_0005 index \(index): \(c)")
        let below = c.control.minY - CaptureBarTooltip.gap - c.size.height
        if below >= c.frame.minY {
            #expect(at.y == below, message)
        } else if c.control.maxY + CaptureBarTooltip.gap + c.size.height <= c.frame.maxY {
            #expect(at.y == c.control.maxY + CaptureBarTooltip.gap, message)
        } else {
            continue
        }
        checked += 1
        let shared = tip.intersection(c.control)
        #expect(shared.isNull || shared.width * shared.height == 0, message)
    }
    #expect(checked > 400)
}

@Test(.timeLimit(.minutes(2))) func issue985MetamorphicTranslationCommutesWithPlacement() {
    var random = Issue985Random(seed: 0x985_0002)
    for index in 0..<300 {
        let frames = (0..<Int.random(in: 1...3, using: &random)).map { _ in
            CGRect(x: random.int(-3000...3000), y: random.int(-1500...1500),
                   width: random.int(0...2000), height: random.int(0...1500))
        }
        let c = CGRect(x: random.int(-4000...4000), y: random.int(-2000...2000),
                       width: random.int(0...60), height: random.int(0...60))
        let size = CGSize(width: random.int(1...400), height: random.int(1...60))
        let dx = random.int(-5000...5000), dy = random.int(-5000...5000)
        let moved = frames.map { $0.offsetBy(dx: dx, dy: dy) }
        let before = origin(c, frames, size: size)
        let after = origin(c.offsetBy(dx: dx, dy: dy), moved, size: size)
        let message = Comment(rawValue: "seed 0x985_0002 index \(index)")
        #expect(after == CGPoint(x: before.x + dx, y: before.y + dy), message)
        let chosen = CaptureBarTooltip.visibleFrame(containing: c, in: frames)
        #expect(CaptureBarTooltip.visibleFrame(containing: c.offsetBy(dx: dx, dy: dy), in: moved)
                == chosen?.offsetBy(dx: dx, dy: dy), message)
    }
}

@Test(.timeLimit(.minutes(2))) func issue985MetamorphicFrameOrderDoesNotChangeTheChoice() {
    var random = Issue985Random(seed: 0x985_0003)
    var checked = 0
    for index in 0..<300 {
        // A row of tiles, and (half the time) a second row above it, offset sideways: choices depend on both axes.
        let rowHeight = random.int(100...800)
        var tiles: [CGRect] = []
        for row in 0..<(Bool.random(using: &random) ? 2 : 1) {
            var x = random.int(-2000...2000)
            let y = CGFloat(row) * (rowHeight + random.int(0...50))
            for _ in 0..<Int.random(in: 2...4, using: &random) {
                let tile = CGRect(x: x, y: y, width: random.int(100...600), height: rowHeight)
                tiles.append(tile)
                x = tile.maxX + random.int(0...50)
            }
        }
        let bounds = tiles.reduce(CGRect.null) { $0.union($1) }
        let c = CGRect(x: random.int(Int(bounds.minX) - 300...Int(bounds.maxX) + 300),
                       y: random.int(Int(bounds.minY) - 300...Int(bounds.maxY) + 300),
                       width: random.int(10...200), height: random.int(10...60))
        // The expected tile from the definition, written out independently: largest area, else nearest centre.
        let areas = tiles.map { tile -> CGFloat in
            let shared = tile.intersection(c)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        let expected: CGRect
        if let best = areas.max(), best > 0 {
            guard areas.filter({ $0 == best }).count == 1 else { continue }
            expected = tiles[areas.firstIndex(of: best)!]
        } else {
            let distances = tiles.map { tile -> CGFloat in
                let dx = max(tile.minX - c.midX, 0, c.midX - tile.maxX)
                let dy = max(tile.minY - c.midY, 0, c.midY - tile.maxY)
                return dx * dx + dy * dy
            }
            let best = distances.min()!
            guard distances.filter({ $0 == best }).count == 1 else { continue }
            expected = tiles[distances.firstIndex(of: best)!]
        }
        checked += 1
        let size = CGSize(width: random.int(1...300), height: random.int(1...40))
        let first = origin(c, tiles, size: size)
        for order in [tiles, Array(tiles.reversed()), tiles.shuffled(using: &random), tiles.shuffled(using: &random)] {
            let message = Comment(rawValue: "seed 0x985_0003 index \(index) order \(order)")
            #expect(CaptureBarTooltip.visibleFrame(containing: c, in: order) == expected, message)
            #expect(origin(c, order, size: size) == first, message)
        }
    }
    #expect(checked > 200)
}

// MARK: - Fix round 1, M2: the bar's display, not the hovered control's

private let displayA = CGRect(x: 0, y: 0, width: 1000, height: 900)
private let displayB = CGRect(x: 1000, y: 0, width: 1000, height: 900)
/// 333 × 40 at (800, 600): 200 pt on A, 133 on B, so the bar is on A.
private let straddling = CGRect(x: 800, y: 600, width: 333, height: 40)

@Test(.timeLimit(.minutes(2))) func issue985Fix1StraddlingBarClampsEveryControlToTheBarsDisplay() {
    let size = CGSize(width: 100, height: 22)
    // The audit's case: More at (1095, 604) is on B, the bar is on A; the tooltip is clamped to A's right edge.
    let more = CGRect(x: 1095, y: 604, width: 34, height: 32)
    #expect(CaptureBarTooltip.origin(size: size, control: more, bar: straddling, visibleFrames: [displayA, displayB])
            == CGPoint(x: 900, y: 572))
    #expect(CaptureBarTooltip.origin(size: size, control: more, bar: straddling, visibleFrames: [displayB, displayA])
            == CGPoint(x: 900, y: 572))
    // Without the bar, the control's own display (B) would be used: the difference this fix is about.
    #expect(CaptureBarTooltip.origin(size: size, control: more, visibleFrames: [displayA, displayB])
            == CGPoint(x: 1095, y: 572))
    // Every control along the bar, on either side of the seam: one display, A.
    for x in stride(from: CGFloat(804), through: 1095, by: 1) {
        let at = CaptureBarTooltip.origin(size: size, control: CGRect(x: x, y: 604, width: 34, height: 32),
                                          bar: straddling, visibleFrames: [displayA, displayB])
        #expect(at == CGPoint(x: min(x, 900), y: 572), "control at x \(x)")
    }
    // The same bar moved 150 pt right is mostly on B (50 on A, 283 on B): every control clamps to B.
    let onB = straddling.offsetBy(dx: 150, dy: 0)
    #expect(CaptureBarTooltip.origin(size: size, control: CGRect(x: 1104, y: 604, width: 34, height: 32), bar: onB,
                                     visibleFrames: [displayA, displayB]) == CGPoint(x: 1104, y: 572))
    #expect(CaptureBarTooltip.origin(size: size, control: CGRect(x: 954, y: 604, width: 34, height: 32), bar: onB,
                                     visibleFrames: [displayA, displayB]) == CGPoint(x: 1000, y: 572))
}

@Test(.timeLimit(.minutes(2))) func issue985Fix1BarOriginKeepsFlipAboveNegativeOriginAndNoDisplay() {
    // Flip above on the bar's display: the bar sits 4 pt off A's bottom, the control 8 pt.
    let low = CGRect(x: 800, y: 4, width: 333, height: 40)
    #expect(CaptureBarTooltip.origin(size: s, control: CGRect(x: 1095, y: 8, width: 34, height: 32), bar: low,
                                     visibleFrames: [displayA, displayB]) == CGPoint(x: 880, y: 50))
    // A display left of the main one, negative x: the bar is on it.
    let bar = CGRect(x: -400, y: 600, width: 333, height: 40)
    #expect(CaptureBarTooltip.origin(size: s, control: CGRect(x: -105, y: 604, width: 34, height: 32), bar: bar,
                                     visibleFrames: [main, left]) == CGPoint(x: -120, y: 572))
    // No display at all: the unclamped place under the control.
    #expect(CaptureBarTooltip.origin(size: s, control: control(338, 20), bar: CGRect(x: 300, y: 16, width: 333, height: 40),
                                     visibleFrames: []) == CGPoint(x: 338, y: -12))
}

@Test(.timeLimit(.minutes(2))) func issue985Fix1PropertyBarOriginIsTheControlOriginOnTheBarsDisplayAlone() {
    var random = Issue985Random(seed: 0x985_F102)
    for index in 0..<400 {
        let frames = (0..<Int.random(in: 1...3, using: &random)).map { _ in
            CGRect(x: random.int(-3000...3000), y: random.int(-1500...1500),
                   width: random.int(0...2000), height: random.int(0...1500))
        }
        let bar = CGRect(x: random.int(-4000...4000), y: random.int(-2000...2000), width: 333, height: 40)
        let c = CGRect(x: bar.minX + random.int(4...295), y: bar.minY + 4, width: 34, height: 32)
        let size = CGSize(width: random.int(1...400), height: random.int(1...60))
        let message = Comment(rawValue: "seed 0x985_F102 index \(index)")
        let at = CaptureBarTooltip.origin(size: size, control: c, bar: bar, visibleFrames: frames)
        let display = CaptureBarTooltip.visibleFrame(containing: bar, in: frames)
        #expect(at == origin(c, display.map { [$0] } ?? [], size: size), message)
    }
}
