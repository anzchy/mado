import AppKit
import Testing
@testable import MadoMacUI

// #1221 (P7-11, EDIT-07, EDIT-08): the defaults of the Result HUD and the busy spinner that the main suites inject
// away — the default title, the default display settings and the views that cannot come from a coder.
@MainActor @Suite("#1221 Result HUD and spinner defaults") struct Issue1221DefaultsTests {
    /// Without a title the HUD reads 「Copied」 (localised by the App's strings) and announces it.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDDefaultTitleIsCopied() {
        let hud = AnnotateResultHUD(kind: .copied)
        var heard: [String] = []
        hud.announce = { heard.append($0) }
        hud.present(animated: false)
        #expect(hud.title == "Copied")
        #expect(hud.titleField?.stringValue == "Copied")
        #expect(heard == ["Copied"])
    }

    /// A strip that is not given display settings follows the system's.
    @Test(.timeLimit(.minutes(2))) func issue1221StripFollowsSystemDisplayOptionsByDefault() {
        let strip = AnnotateStripView(frame: .zero)
        #expect(strip.displayOptions() == AnnotateDisplayOptions.system)
    }

    /// A busy button outside a strip turns its spinner: motion is allowed unless someone says otherwise.
    @Test(.timeLimit(.minutes(2))) func issue1221BusyButtonOutsideAStripTurns() throws {
        let button = AnnotateButton(style: .text)
        button.frame = NSRect(x: 0, y: 0, width: 40, height: 26)
        button.busyLabel = "Copying"
        let spinner = try #require(button.spinner)
        #expect(spinner.layer?.animation(forKey: "annotate.spin") != nil)
        // The spinner never takes the click from its button.
        #expect(spinner.hitTest(NSPoint(x: 6, y: 6)) == nil)
    }

    /// Neither view can be decoded.
    @Test(.timeLimit(.minutes(2))) func issue1221ViewsCannotComeFromACoder() {
        #expect(AnnotateResultHUD(coder: NSCoder()) == nil)
        #expect(AnnotateSpinnerView(coder: NSCoder()) == nil)
    }
}
