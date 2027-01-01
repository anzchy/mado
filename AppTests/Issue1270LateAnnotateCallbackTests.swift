import AppKit
import Testing
import MadoApplication
import MadoMacUI

// #1270 (P7-11): the Annotate feedback helpers (`Issue1221Window`, `Issue1222Window`, `Issue1223Window`) give the window
// controller hooks that outlive the helper: a save or copy that ends after the test returned still announces its HUD,
// writes the clipboard or reveals in Finder. A late call must be ignored, not read a destroyed helper. Before the fix
// such a call ends the whole process ("Attempted to read an unowned reference but object … was already destroyed"),
// so every case runs in an exit-test child; the parent sees a crash as a non-success exit.

/// Ends an exit-test child with one `exit`, on the main thread (#1263: two exits at once truncate the coverage
/// profile). `body` returns nil for success or a failure message, which goes to stderr; a thrown error is a failure.
func issue1270EndChild(_ body: @MainActor @Sendable () async throws -> String?) async -> Never {
    let failure: String?
    do { failure = try await body() } catch { failure = "threw: \(error)" }
    await MainActor.run { () -> Never in
        guard let failure else { exit(EXIT_SUCCESS) }
        FileHandle.standardError.write(Data("\(failure)\n".utf8))
        exit(EXIT_FAILURE)
    }
}

/// A few turns of the main queue, so work a late result started has run.
@MainActor func issue1270Turns(_ count: Int = 10) async {
    for _ in 0..<count { await Task.yield(); try? await Task.sleep(for: .milliseconds(2)) }
}

@MainActor @Suite(.serialized) struct Issue1270LateAnnotateCallbackTests {

    /// L1: #1221's helper is released; its announcement and clipboard hooks, called afterwards, do nothing.
    @Test(.timeLimit(.minutes(2))) func issue1270CopyHelperHooksAfterRelease() async {
        await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            await issue1270EndChild {
                _ = NSApplication.shared
                var w: Issue1221Window? = try await Issue1221Window()
                weak var released = w
                let controller = try #require(w?.controller), context = try #require(w?.context)
                defer { context.close() }
                let pasteboard = context.pasteboard
                pasteboard.clearContents()
                pasteboard.setString("before", forType: .string)
                w = nil
                guard released == nil else { return "the helper was not released" }
                controller.annotateAnnounce("late", controller.window)
                let wrote = controller.annotateClipboardWrite(pasteboard, [NSImage(size: CGSize(width: 1, height: 1))])
                guard !wrote, pasteboard.string(forType: .string) == "before" else { return "a late write reached the clipboard" }
                return nil
            }
        }
    }

    /// L2: #1222's helper is released; its announcement and Finder hooks, called afterwards, do nothing.
    @Test(.timeLimit(.minutes(2))) func issue1270SaveHelperHooksAfterRelease() async {
        await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            await issue1270EndChild {
                _ = NSApplication.shared
                var w: Issue1222Window? = try await Issue1222Window()
                weak var released = w
                let controller = try #require(w?.controller), context = try #require(w?.context)
                defer { context.close() }
                w = nil
                guard released == nil else { return "the helper was not released" }
                controller.annotateAnnounce("late", controller.window)
                controller.annotateRevealInFinder(URL(fileURLWithPath: "/late.png"))
                return nil
            }
        }
    }

    /// L3: #1223's helper is released; its announcement hook, called afterwards, does nothing.
    @Test(.timeLimit(.minutes(2))) func issue1270TitleHelperHooksAfterRelease() async {
        await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            await issue1270EndChild {
                _ = NSApplication.shared
                var w: Issue1223Window? = try await Issue1223Window(access: .answer(.accessRoot))
                weak var released = w
                let controller = try #require(w?.controller), context = try #require(w?.context)
                defer { context.close() }
                w = nil
                guard released == nil else { return "the helper was not released" }
                controller.annotateAnnounce("late", controller.window)
                return nil
            }
        }
    }

    /// L4 (the main CI crash, run 52097143796): a save held past the test's end succeeds after the helper is gone. The
    /// window still shows its saved HUD, and the HUD's announcement is ignored.
    @Test(.timeLimit(.minutes(2))) func issue1270SaveEndingAfterReleaseShowsItsHUDQuietly() async {
        await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            await issue1270EndChild {
                _ = NSApplication.shared
                var w: Issue1223Window? = try await Issue1223Window(access: .answer(.accessRoot))
                weak var released = w
                // No strong local to the helper may outlive `w = nil`.
                try await w!.access.waitForAsk(1)
                try await w!.startSave()
                let controller = w!.controller, saves = w!.saves, context = w!.context
                defer { context.close() }
                let url = context.file("a-annotated.png")
                try Data([0]).write(to: url)
                w = nil
                guard released == nil else { return "the helper was not released" }
                saves.finish(.saved(url))
                try await issue1221Bounded("saved HUD shown") { controller.annotateViews.resultHUD?.kind == .saved }
                await issue1270Turns()
                return nil
            }
        }
    }

    /// L5: a copy held past the test's end succeeds after the helper is gone: the late clipboard write and
    /// announcement are ignored, so the copy reports its failure instead of crashing.
    @Test(.timeLimit(.minutes(2))) func issue1270CopyEndingAfterReleaseIsIgnored() async {
        await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            await issue1270EndChild {
                _ = NSApplication.shared
                var w: Issue1221Window? = try await Issue1221Window()
                weak var released = w
                // No strong local to the helper may outlive `w = nil`.
                try w!.clickCopy()
                try await w!.waitForRender()
                let render = w!.render, context = w!.context, pasteboard = context.pasteboard
                let controller = w!.controller
                defer { context.close() }
                w = nil
                guard released == nil else { return "the helper was not released" }
                let before = render.handled
                render.finish(.success(try issue1221Image()))
                try await issue1221Bounded("late result handled") { render.handled > before }
                await issue1270Turns()
                guard pasteboard.string(forType: .string) == "before" else { return "a late write reached the clipboard" }
                guard controller.annotateViews.busy == nil else { return "the late copy did not end" }
                return nil
            }
        }
    }
}
