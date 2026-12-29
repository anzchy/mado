import Foundation
import MadoApplication

public final class FileCaptureBackgroundLaunchMark: CaptureBackgroundLaunchMarkPort, @unchecked Sendable {
    public static let fileName = "captureBackgroundLaunch.json"
    private static let lockName = "captureBackgroundLaunch.lock"
    private let directory: URL
    private var file: LockedCaptureFile {
        LockedCaptureFile(payloadURL: directory.appendingPathComponent(Self.fileName),
                          lockURL: directory.appendingPathComponent(Self.lockName))
    }
    private struct Record: Codable {
        let version: Int
        let createdAt: Date
    }

    public init(directory: URL) { self.directory = directory }
    public static func shared(container: URL?) -> FileCaptureBackgroundLaunchMark? {
        container.map(FileCaptureBackgroundLaunchMark.init(directory:))
    }
    private func prepare() -> Bool {
        (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
    }
    public func write(now: Date) -> Bool {
        guard prepare(), let data = try? JSONEncoder().encode(Record(version: 1, createdAt: now)) else { return false }
        return file.claim { file.replace(data) } == true
    }
    public func take(now: Date) -> Bool {
        guard prepare() else { return false }
        return file.claim { () -> Bool? in
            guard let data = file.read(), !data.isEmpty, file.empty(),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys) == ["version", "createdAt"],
                  let record = try? JSONDecoder().decode(Record.self, from: data), record.version == 1 else { return false }
            let age = now.timeIntervalSince(record.createdAt)
            return age >= 0 && age <= CaptureTextHandoff.freshness
        } == true
    }
    public func clear() {
        guard prepare() else { return }
        _ = file.claim { file.empty() }
    }
    /// #1273 fix1 F2: the write's time is its identity, so the record keeps the key set a 0.0.4 Mado accepts.
    public func clear(writtenAt: Date) {
        guard prepare() else { return }
        _ = file.claim { () -> Bool? in
            guard let data = file.read(), let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.createdAt == writtenAt else { return false }
            return file.empty()
        }
    }
}
