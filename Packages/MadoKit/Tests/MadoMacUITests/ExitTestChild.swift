import Foundation
import Testing

/// #1263: ends an exit-test child with exactly one `exit`, on the main thread.
///
/// Left to itself, an exit-test child that has run AppKit exits twice at once: Swift Testing calls
/// `exit(EXIT_SUCCESS)` on a cooperative thread after the body, while the main thread's run loop returns and the
/// Swift runtime calls `exit(0)` there as well. Whichever reaches `_exit` first ends the process while the other is
/// still writing the coverage profile in its atexit handler; `llvm-profdata merge` then rejects the truncated
/// `.profraw` and `swift test` fails after every test passed.
///
/// Here `body` runs on the main actor and the child exits from inside that same main-actor job: the main thread is
/// busy exiting, so its run loop never returns, and the cooperative thread stays suspended in the `await`, so Swift
/// Testing never reaches its own `exit`. The child's profile is written once, completely.
///
/// `body` returns `nil` for success or a failure message, which goes to stderr before `exit(EXIT_FAILURE)`. Record
/// failures that way, not with `#expect`: an expectation recorded in the child would be lost, as the child ends here.
func endExitTestChild(_ body: @MainActor @Sendable () -> String?) async -> Never {
    await MainActor.run { () -> Never in
        guard let failure = body() else { exit(EXIT_SUCCESS) }
        FileHandle.standardError.write(Data("\(failure)\n".utf8))
        exit(EXIT_FAILURE)
    }
}

/// #1263 D1: a failure the body returns reaches the parent as EXIT_FAILURE, with the message on stderr.
@Test(.timeLimit(.minutes(2))) func issue1263ExitTestChildReportsAFailureOnStderr() async {
    let result = await #expect(processExitsWith: .exitCode(EXIT_FAILURE), observing: [\.standardErrorContent]) {
        await endExitTestChild { "i1263 helper probe" }
    }
    #expect(result.map { String(decoding: $0.standardErrorContent, as: UTF8.self) } == "i1263 helper probe\n")
}
