import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

@Test(.timeLimit(.minutes(2))) func issue1253WithdrawnNonceCannotBeginOrResumeNotice() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-notice-guard-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let first = UUID()
    let second = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    store.withdraw(first, now: now)
    #expect(store.beginAsking(nonce: first, remaining: 7) == nil)
    let lease = try #require(store.beginAsking(nonce: second, remaining: 7))
    defer { lease.end() }
    store.withdraw(second, now: now)
    #expect(!store.resume(nonce: second, createdAt: now, deadline: 107))
}

@Test func issue1253NoticeLeasePausesForFiveMinutesAndResumesRemainingTime() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-notice-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let notice: any CaptureTextNoticePort = store
    let nonce = UUID()
    let lease = try #require(notice.beginAsking(nonce: nonce, remaining: 7))
    #expect(notice.noticeState(nonce: nonce) == .asking(remaining: 7))
    #expect(notice.noticeOwnerAlive())
    let fiveMinutesLater = Date(timeIntervalSince1970: 1_800_000_300)
    #expect(notice.resume(nonce: nonce, createdAt: fiveMinutesLater, deadline: 407))
    #expect(notice.noticeState(nonce: nonce) == .resumed(createdAt: fiveMinutesLater, deadline: 407))
    lease.end()
    #expect(!notice.noticeOwnerAlive())
    notice.clearNotice(nonce: nonce)
    #expect(notice.noticeState(nonce: nonce) == nil)
}

@Test func issue1253UnknownNoticeContentFailsClosed() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-notice-bad-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let notice: any CaptureTextNoticePort = store
    let nonce = UUID()
    let lease = try #require(notice.beginAsking(nonce: nonce, remaining: 5))
    let file = directory.appendingPathComponent("captureTextNotice.json")
    try Data(#"{"version":99,"nonce":"00000000-0000-0000-0000-000000000000","state":"asking","remaining":5}"#.utf8).write(to: file)
    #expect(notice.noticeState(nonce: nonce) == nil)
    lease.end()
}

@Test func issue1253WithdrawalMarkSurvivesLongNoticeSweep() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-notice-withdraw-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let nonce = UUID()
    let old = Date(timeIntervalSince1970: 1_800_000_000)
    let lease = try #require(store.beginAsking(nonce: nonce, remaining: 7))
    defer { lease.end() }
    store.withdraw(nonce, now: old)
    store.sweep(now: old.addingTimeInterval(300))
    #expect(store.isWithdrawn(nonce))
    #expect(store.noticeState(nonce: nonce) == .asking(remaining: 7))
}

@Test func issue1253TwoMadoCopiesCanHoldOnlyOneNoticeLease() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-two-notices-\(UUID())")
    let first = FileCaptureTextHandoff(directory: directory)
    let second = FileCaptureTextHandoff(directory: directory)
    let lease = try #require(first.beginAsking(nonce: UUID(), remaining: 7))
    #expect(second.beginAsking(nonce: UUID(), remaining: 7) == nil)
    lease.end()
    let next = try #require(second.beginAsking(nonce: UUID(), remaining: 7))
    next.end()
}
