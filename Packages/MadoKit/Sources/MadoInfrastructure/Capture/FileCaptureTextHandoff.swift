import Foundation
import Darwin
import MadoApplication
import os

/// One request, one reply, and withdrawal marks in the existing App Group container.
public final class FileCaptureTextHandoff: CaptureTextHandoffPort, @unchecked Sendable {
    public static let requestFileName = "captureTextRequest.json"
    public static let replyFileName = "captureTextReply.json"
    public static let requestLockFileName = "captureTextRequest.lock"
    public static let replyLockFileName = "captureTextReply.lock"
    private static let cancelledFileName = "captureTextWithdrawn.json"
    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")
    public static let systemLog: @Sendable (String) -> Void = { line in logger.notice("\(line, privacy: .public)") }
    private let directory: URL
    private let log: @Sendable (String) -> Void

    public init(directory: URL, log: @escaping @Sendable (String) -> Void = FileCaptureTextHandoff.systemLog) {
        self.directory = directory; self.log = log
    }
    public static func shared(container: URL? = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: CaptureBarIdentity.appGroupID)) -> FileCaptureTextHandoff? {
        container
            .map { FileCaptureTextHandoff(directory: $0) }
    }
    private var request: LockedCaptureFile { file(Self.requestFileName, Self.requestLockFileName) }
    private var reply: LockedCaptureFile { file(Self.replyFileName, Self.replyLockFileName) }
    private var cancelled: LockedCaptureFile { file(Self.cancelledFileName, Self.requestLockFileName) }
    private func file(_ name: String, _ lock: String) -> LockedCaptureFile {
        LockedCaptureFile(payloadURL: directory.appendingPathComponent(name), lockURL: directory.appendingPathComponent(lock))
    }
    private func prepare() -> Bool {
        (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
    }

    private struct RequestRecord: Codable {
        let version: Int
        let nonce: UUID
        let createdAt: Date
        let deadline: TimeInterval
        let png: Data
        let frontApp: CaptureTableRequest.FrontApp?
        init(_ request: CaptureTextRequest) {
            version = 2; nonce = request.nonce; createdAt = request.createdAt
            deadline = request.deadline; png = request.png; frontApp = request.frontApp
        }
        var request: CaptureTextRequest { CaptureTextRequest(nonce: nonce, createdAt: createdAt, deadline: deadline,
                                                            png: png, frontApp: frontApp) }
    }
    private struct ReplyRecord: Codable {
        let version: Int
        let nonce: UUID
        let createdAt: Date
        let deadline: TimeInterval
        let text: String?
        let failure: String?
        init(_ reply: CaptureTextReply) {
            version = 1; nonce = reply.nonce; createdAt = reply.createdAt; deadline = reply.deadline
            switch reply.outcome {
            case .text(let value): text = value; failure = nil
            case .failure(let reason): text = nil; failure = Self.name(reason)
            case .refused: text = nil; failure = "refused"
            }
        }
        var reply: CaptureTextReply? {
            let outcome: CaptureTextReplyOutcome
            if let text, failure == nil { outcome = .text(text) }
            else if text == nil, let failure {
                if failure == "refused" { outcome = .refused }
                else if let reason = Self.reason(failure) { outcome = .failure(reason) }
                else { return nil }
            } else { return nil }
            return CaptureTextReply(nonce: nonce, createdAt: createdAt, deadline: deadline,
                                    outcome: outcome)
        }
        static func name(_ value: CloudFallbackReason) -> String {
            switch value { case .quota: "quota"; case .auth: "auth"; case .offline: "offline"; case .timeout: "timeout"; case .failure: "other" }
        }
        static func reason(_ value: String) -> CloudFallbackReason? {
            switch value { case "quota": .quota; case "auth": .auth; case "offline": .offline; case "timeout": .timeout; case "other": .failure; default: nil }
        }
    }
    private struct Cancellation: Codable { let nonce: UUID; let at: Date }
    private struct CancellationRecord: Codable { let version: Int; let items: [Cancellation] }

    private func exactKeys(_ data: Data, _ expected: Set<String>) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return Set(object.keys) == expected
    }
    private func requestValue(_ data: Data) -> CaptureTextRequest? {
        let base: Set<String> = ["version", "nonce", "createdAt", "deadline", "png"]
        guard let record = try? JSONDecoder().decode(RequestRecord.self, from: data),
              (record.version == 1 && exactKeys(data, base)) ||
                (record.version == 2 && (exactKeys(data, base) || exactKeys(data, base.union(["frontApp"])))),
              !record.png.isEmpty else { return nil }
        return record.request
    }
    private func replyValue(_ data: Data) -> CaptureTextReply? {
        let base = ["version", "nonce", "createdAt", "deadline"]
        guard exactKeys(data, Set(base + ["text"])) || exactKeys(data, Set(base + ["failure"])),
              let record = try? JSONDecoder().decode(ReplyRecord.self, from: data), record.version == 1 else { return nil }
        return record.reply
    }
    private func cancellationsLocked() -> [Cancellation] {
        guard let data = cancelled.read(), let record = try? JSONDecoder().decode(CancellationRecord.self, from: data),
              record.version == 1 else { return [] }
        return record.items
    }
    private func isWithdrawnLocked(_ nonce: UUID) -> Bool { cancellationsLocked().contains { $0.nonce == nonce } }
    private func noticeNonceLocked() -> UUID? {
        notice.read().flatMap(readNotice)?.nonce
    }

    @discardableResult public func writeRequest(_ value: CaptureTextRequest) -> Bool {
        guard prepare(), let data = try? JSONEncoder().encode(RequestRecord(value)) else { return false }
        let wrote = request.claim { () -> Bool? in
            guard request.replace(data) else { return false }
            let cleared = reply.claim { reply.empty() } ?? false
            if !cleared { _ = request.empty() }
            return cleared
        } ?? false
        if !wrote { log("capture text handoff outcome=writeFailed reason=lockOrIO") }
        return wrote
    }
    public func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? {
        let value = request.claim { () -> CaptureTextRequest? in
            guard let data = request.read(), !data.isEmpty, request.empty() else { return nil }
            return requestValue(data)
        } ?? nil
        guard let value else { return nil }
        guard CaptureTextHandoff.isCurrent(createdAt: value.createdAt, deadline: value.deadline,
                                           now: now, continuousTime: continuousTime), !isWithdrawn(value.nonce) else {
            log("capture text handoff outcome=dropped reason=expiredOrWithdrawn"); return nil
        }
        return value
    }
    public func withdraw(_ nonce: UUID, now: Date) {
        guard prepare() else { return }
        _ = request.claim { () -> Bool? in
            if let data = request.read(), requestValue(data)?.nonce == nonce { _ = request.empty() }
            let noticeNonce = noticeNonceLocked()
            let kept = cancellationsLocked().filter {
                $0.nonce != nonce && ($0.nonce == noticeNonce ||
                    (now.timeIntervalSince($0.at) >= 0 && now.timeIntervalSince($0.at) <= CaptureTextHandoff.freshness))
            }
            let record = CancellationRecord(version: 1, items: Array(kept.suffix(31)) + [Cancellation(nonce: nonce, at: now)])
            if let data = try? JSONEncoder().encode(record) { _ = cancelled.replace(data) }
            return reply.claim { () -> Bool? in
                if let data = reply.read(), replyValue(data)?.nonce == nonce { return reply.empty() }
                return true
            }
        }
    }
    public func isWithdrawn(_ nonce: UUID) -> Bool { request.claim { isWithdrawnLocked(nonce) } ?? true }
    @discardableResult public func writeReply(_ value: CaptureTextReply, now: Date,
                                               continuousTime: TimeInterval) -> Bool {
        guard prepare(), CaptureTextHandoff.isCurrent(createdAt: value.createdAt, deadline: value.deadline,
                                                       now: now, continuousTime: continuousTime),
              let data = try? JSONEncoder().encode(ReplyRecord(value)) else { return false }
        let wrote = request.claim { () -> Bool? in
            guard !isWithdrawnLocked(value.nonce) else { return false }
            return reply.claim { reply.replace(data) }
        } ?? false
        if !wrote { log("capture text handoff outcome=writeFailed reason=withdrawnOrIO") }
        return wrote
    }
    public func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? {
        request.claim { () -> CaptureTextReply? in
            guard !isWithdrawnLocked(nonce) else { return nil }
            return reply.claim { () -> CaptureTextReply? in
                guard let data = reply.read(), !data.isEmpty, reply.empty(),
                      let value = replyValue(data), value.nonce == nonce,
                      CaptureTextHandoff.isCurrent(createdAt: value.createdAt, deadline: value.deadline,
                                                   now: now, continuousTime: continuousTime) else { return nil }
                return value
            }
        } ?? nil
    }
    public func sweep(now: Date) {
        guard prepare() else { return }
        LockedCaptureFile.sweepTemporaryFiles(in: directory, now: now)
        _ = request.claim { () -> Bool? in
            if let data = request.read(), !data.isEmpty {
                let value = requestValue(data)
                let age = value.map { now.timeIntervalSince($0.createdAt) }
                if age == nil || age! < 0 || age! > CaptureTextHandoff.freshness { _ = request.empty() }
            }
            let noticeNonce = noticeNonceLocked()
            let kept = cancellationsLocked().filter {
                $0.nonce == noticeNonce ||
                    (now.timeIntervalSince($0.at) >= 0 && now.timeIntervalSince($0.at) <= CaptureTextHandoff.freshness)
            }
            if let data = try? JSONEncoder().encode(CancellationRecord(version: 1, items: kept)) { _ = cancelled.replace(data) }
            return reply.claim { () -> Bool? in
                guard let data = reply.read(), !data.isEmpty else { return true }
                let age = replyValue(data).map { now.timeIntervalSince($0.createdAt) }
                if age == nil || age! < 0 || age! > CaptureTextHandoff.freshness { return reply.empty() }
                return true
            }
        }
    }
    public func clearOnHelperLaunch() {
        guard prepare() else { return }
        LockedCaptureFile.sweepTemporaryFiles(in: directory, now: Date())
        _ = request.claim { () -> Bool? in
            let noticeNonce = noticeNonceLocked()
            let kept = cancellationsLocked().filter {
                $0.nonce == noticeNonce || Date().timeIntervalSince($0.at) <= CaptureTextHandoff.freshness
            }
            guard let marks = try? JSONEncoder().encode(CancellationRecord(version: 1, items: kept)) else { return false }
            let cleared = request.empty() && cancelled.replace(marks)
            return reply.claim { reply.empty() } == true && cleared
        }
    }
}

extension FileCaptureTextHandoff: CaptureTextNoticePort {
    private static var noticeFileName: String { "captureTextNotice.json" }
    private static var noticeLockFileName: String { "captureTextNotice.lock" }
    private var notice: LockedCaptureFile { file(Self.noticeFileName, Self.requestLockFileName) }
    private var noticeLockURL: URL { directory.appendingPathComponent(Self.noticeLockFileName) }

    private struct NoticeRecord: Codable {
        let version: Int
        let nonce: UUID
        let state: String
        let remaining: TimeInterval?
        let createdAt: Date?
        let deadline: TimeInterval?
        let beat: UInt64?
        init(nonce: UUID, remaining: TimeInterval) {
            version = 2; self.nonce = nonce; state = "asking"
            self.remaining = remaining; createdAt = nil; deadline = nil; beat = 0
        }
        init(nonce: UUID, remaining: TimeInterval, beat: UInt64) {
            version = 2; self.nonce = nonce; state = "asking"
            self.remaining = remaining; createdAt = nil; deadline = nil; self.beat = beat
        }
        init(nonce: UUID, createdAt: Date, deadline: TimeInterval) {
            version = 2; self.nonce = nonce; state = "resumed"
            remaining = nil; self.createdAt = createdAt; self.deadline = deadline; beat = nil
        }
        var value: CaptureTextNoticeState? {
            switch state {
            case "asking":
                guard let remaining, remaining.isFinite, remaining > 0,
                      remaining <= CaptureTextHandoff.timeout,
                      createdAt == nil, deadline == nil, beat != nil else { return nil }
                return .asking(remaining: remaining)
            case "resumed":
                guard let createdAt, let deadline, deadline.isFinite,
                      remaining == nil, beat == nil else { return nil }
                return .resumed(createdAt: createdAt, deadline: deadline)
            default: return nil
            }
        }
    }

    private func readNotice(_ data: Data) -> NoticeRecord? {
        let base = ["version", "nonce", "state"]
        guard exactKeys(data, Set(base + ["remaining", "beat"])) ||
                exactKeys(data, Set(base + ["createdAt", "deadline"])),
              let value = try? JSONDecoder().decode(NoticeRecord.self, from: data),
              value.version == 2, value.value != nil else { return nil }
        return value
    }

    public func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? {
        guard remaining.isFinite, remaining > 0, remaining <= CaptureTextHandoff.timeout,
              prepare(), let lease = NoticeFileLease.acquire(noticeLockURL) else { return nil }
        let saved = request.claim { () -> Bool? in
            guard !isWithdrawnLocked(nonce),
                  let data = try? JSONEncoder().encode(NoticeRecord(nonce: nonce, remaining: remaining)) else { return false }
            return notice.replace(data)
        } ?? false
        if !saved { lease.end(); return nil }
        return lease
    }

    public func noticeState(nonce: UUID) -> CaptureTextNoticeState? {
        request.claim { () -> CaptureTextNoticeState? in
            guard let data = notice.read(), !data.isEmpty else { return nil }
            guard let record = readNotice(data) else { _ = notice.empty(); return nil }
            return record.nonce == nonce ? record.value : nil
        } ?? nil
    }

    public func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool {
        guard deadline.isFinite, createdAt.timeIntervalSince1970.isFinite else { return false }
        return request.claim { () -> Bool? in
            guard !isWithdrawnLocked(nonce),
                  let data = notice.read(), let record = readNotice(data), record.nonce == nonce,
                  case .asking = record.value,
                  let encoded = try? JSONEncoder().encode(NoticeRecord(nonce: nonce, createdAt: createdAt,
                                                                          deadline: deadline)) else { return false }
            return notice.replace(encoded)
        } ?? false
    }

    public func noticeOwnerAlive() -> Bool {
        let fd = Darwin.open(noticeLockURL.path, O_RDWR | O_CREAT, mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    public func noticeBeat(nonce: UUID) -> UInt64? {
        request.claim { () -> UInt64? in
            guard let data = notice.read(), !data.isEmpty else { return nil }
            guard let record = readNotice(data) else { _ = notice.empty(); return nil }
            return record.nonce == nonce && record.state == "asking" ? record.beat : nil
        } ?? nil
    }

    @discardableResult public func advanceNoticeBeat(nonce: UUID) -> Bool {
        request.claim { () -> Bool? in
            guard !isWithdrawnLocked(nonce), let data = notice.read(), let record = readNotice(data),
                  record.nonce == nonce, case .asking(let remaining) = record.value,
                  let beat = record.beat, beat < UInt64.max,
                  let next = try? JSONEncoder().encode(NoticeRecord(nonce: nonce, remaining: remaining,
                                                                     beat: beat + 1)) else { return false }
            return notice.replace(next)
        } ?? false
    }

    public func clearNotice(nonce: UUID) {
        _ = request.claim { () -> Bool? in
            guard let data = notice.read(), !data.isEmpty else { return true }
            guard readNotice(data)?.nonce == nonce else { return false }
            return notice.empty()
        }
    }
}

private final class NoticeFileLease: CaptureTextNoticeLease, @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32
    private init(fd: Int32) { self.fd = fd }
    static func acquire(_ url: URL) -> NoticeFileLease? {
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT, mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(fd); return nil }
        return NoticeFileLease(fd: fd)
    }
    func end() {
        let held = lock.withLock { () -> Int32 in let old = fd; fd = -1; return old }
        if held >= 0 { _ = flock(held, LOCK_UN); Darwin.close(held) }
    }
    deinit { end() }
}
