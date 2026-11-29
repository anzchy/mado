import Darwin
import Foundation
import os
import MadoApplication

/// #878: the 截图并识别表格 request in the App Group container the capture helper and Mado share (ADR-0022's group;
/// no new entitlement). One file holds the request with its PNG inside, so an image can never pair with another
/// request (fix1 WI-1). Every write and take holds an exclusive `flock` on a lock file next to it, so one request
/// is taken once even by two Mado copies (a dev and a release build share the group). The image stays there only
/// until Mado takes it (ADR-0022 amendment, 2026-11-29).
public final class FileCaptureTableHandoff: CaptureTableHandoffPort, @unchecked Sendable {
    public static let requestFileName = "captureTableRequest.json"
    public static let lockFileName = "captureTableRequest.lock"
    public let directory: URL
    /// One public line per failure (#878 fix1 WI-5): the outcome and a reason, never a path, a nonce or image data.
    private let log: @Sendable (String) -> Void

    public init(directory: URL, log: @escaping @Sendable (String) -> Void = FileCaptureTableHandoff.systemLog) {
        self.directory = directory
        self.log = log
    }

    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")
    public static let systemLog: @Sendable (String) -> Void = { line in logger.notice("\(line, privacy: .public)") }

    /// The App Group container; nil when the system gives none for the group.
    public static func shared(fileManager: FileManager = .default) -> FileCaptureTableHandoff? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: CaptureBarIdentity.appGroupID)
            .map { FileCaptureTableHandoff(directory: $0) }
    }

    public var requestURL: URL { directory.appendingPathComponent(Self.requestFileName) }
    /// The claim every writer and taker holds while it touches the request.
    public var lockURL: URL { directory.appendingPathComponent(Self.lockFileName) }

    /// The file's record: the request and, for an `image` request, its PNG.
    private struct Record: Codable {
        let request: CaptureTableRequest
        let image: Data?
    }

    /// Replaces any earlier request in one atomic write, under the claim. False when nothing was written (no
    /// container, no space); the earlier file is then as it was.
    @discardableResult public func write(_ request: CaptureTableRequest, image: Data?) -> Bool {
        // A kind, a date, a UUID and bytes always encode; if they did not, nothing is written (reason=io).
        let data = try? JSONEncoder().encode(Record(request: request, image: image))
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = requestURL
        guard let wrote = claimed({ () -> Bool? in (try? data?.write(to: url, options: .atomic)) != nil }) else {
            log("capture table handoff outcome=writeFailed reason=lock")
            return false
        }
        if !wrote { log("capture table handoff outcome=writeFailed reason=io") }
        return wrote
    }

    /// Empties the request in place if it is still the one with this nonce; a newer request stays.
    public func discard(nonce: UUID) {
        emptying { $0?.request.nonce == nonce }
    }

    /// Empties a request Mado would drop anyway: older than `CaptureTableHandoff.freshness`, from the future, or
    /// unreadable.
    public func sweep(now: Date) {
        emptying { record in
            guard let record else { return true }
            let age = now.timeIntervalSince(record.request.createdAt)
            return !(age >= 0 && age <= CaptureTableHandoff.freshness)
        }
    }

    /// Under the claim, empties a nonempty request when `shouldEmpty` says so; nil means it does not decode.
    private func emptying(_ shouldEmpty: (Record?) -> Bool) {
        _ = claimed { () -> Bool? in
            guard let data = try? Data(contentsOf: requestURL), !data.isEmpty,
                  shouldEmpty(try? JSONDecoder().decode(Record.self, from: data)) else { return nil }
            return (try? Data().write(to: requestURL, options: .atomic)) != nil
        }
    }

    /// Reads and empties the request in place under the claim (Capture modules never delete files, #684); a request
    /// that does not decode is emptied and ignored.
    public func take() -> (request: CaptureTableRequest, image: Data?)? {
        let data: Data? = claimed {
            guard let data = try? Data(contentsOf: requestURL), !data.isEmpty else { return nil }
            try? Data().write(to: requestURL, options: .atomic)
            return data
        }
        guard let data else { return nil }
        guard let record = try? JSONDecoder().decode(Record.self, from: data) else {
            log("capture table handoff outcome=dropped reason=unreadable")
            return nil
        }
        return (record.request, record.image?.isEmpty == false ? record.image : nil)
    }

    /// Runs `body` holding the exclusive claim; nil, touching nothing, when the lock file cannot be opened or locked.
    private func claimed<T>(_ body: () -> T?) -> T? {
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 { guard errno == EINTR else { return nil } }
        defer { flock(fd, LOCK_UN) }
        return body()
    }
}
