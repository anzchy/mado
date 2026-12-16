import Testing
import MadoApplication

/// #1066 WI-7: no dirty window quits at once; one dirty window shows its own alert; two or more show the summary.
@Test func issue1066QuitStartsByDirtyCount() {
    var none = EditQuitReview<Int>(dirty: [])
    #expect(none.start() == .terminate)
    var one = EditQuitReview(dirty: [7])
    #expect(one.start() == .review(7))
    #expect(one.answerWindow(7, .saved) == .terminate)
    var two = EditQuitReview(dirty: [1, 2])
    #expect(two.start() == .showSummary(count: 2))
}

/// 审查更改… reviews each window in order; saved and discarded both move on; the last one quits.
@Test func issue1066ReviewChangesGoesThroughEachWindow() {
    var review = EditQuitReview(dirty: [1, 2, 3])
    #expect(review.start() == .showSummary(count: 3))
    #expect(review.answerSummary(.reviewChanges) == .review(1))
    #expect(review.answerWindow(1, .saved) == .review(2))
    #expect(review.answerWindow(2, .discarded) == .review(3))
    #expect(review.answerWindow(3, .saved) == .terminate)
}

/// 取消 anywhere, or a failed save, stops the quit and skips the rest; copies saved before it are not undone.
@Test(arguments: [EditQuitWindowOutcome.cancelled, .saveFailed])
func issue1066CancelOrFailureInTheMiddleStopsTheQuit(_ outcome: EditQuitWindowOutcome) {
    var review = EditQuitReview(dirty: [1, 2, 3])
    _ = review.start()
    _ = review.answerSummary(.reviewChanges)
    #expect(review.answerWindow(1, .saved) == .review(2))
    #expect(review.answerWindow(2, outcome) == .cancelQuit)
    #expect(review.answerWindow(3, .saved) == .ignored, "the rest is never asked")
    var single = EditQuitReview(dirty: [9])
    _ = single.start()
    #expect(single.answerWindow(9, outcome) == .cancelQuit)
}

/// 全部放弃 quits without asking each window; 取消 on the summary stops the quit.
@Test func issue1066SummaryDiscardAllAndCancel() {
    var discard = EditQuitReview(dirty: [1, 2])
    _ = discard.start()
    #expect(discard.answerSummary(.discardAll) == .terminate)
    var cancel = EditQuitReview(dirty: [1, 2])
    _ = cancel.start()
    #expect(cancel.answerSummary(.cancel) == .cancelQuit)
    #expect(cancel.answerSummary(.reviewChanges) == .ignored)
}

/// Answers that do not belong to the step in progress change nothing: a second start, a summary answer while
/// reviewing, another window's answer, a repeated answer.
@Test func issue1066StaleAnswersAreIgnored() {
    var review = EditQuitReview(dirty: [1, 2])
    #expect(review.answerSummary(.reviewChanges) == .ignored, "not started")
    #expect(review.start() == .showSummary(count: 2))
    #expect(review.start() == .ignored, "one quit at a time")
    #expect(review.answerWindow(1, .saved) == .ignored, "the summary is still up")
    #expect(review.answerSummary(.reviewChanges) == .review(1))
    #expect(review.answerSummary(.discardAll) == .ignored)
    #expect(review.answerWindow(2, .saved) == .ignored, "window 1 is being asked")
    #expect(review.answerWindow(1, .saved) == .review(2))
    #expect(review.answerWindow(1, .saved) == .ignored, "already answered")
    #expect(review.answerWindow(2, .discarded) == .terminate)
    #expect(review.answerWindow(2, .discarded) == .ignored, "finished")
}
