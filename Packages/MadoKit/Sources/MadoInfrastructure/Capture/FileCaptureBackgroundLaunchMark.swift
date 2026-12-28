import Foundation
import MadoApplication

public final class FileCaptureBackgroundLaunchMark: CaptureBackgroundLaunchMarkPort, @unchecked Sendable {
    public init(directory: URL) {}
    public static func shared(container: URL? = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: CaptureBarIdentity.appGroupID)) -> FileCaptureBackgroundLaunchMark? { nil }
    public func write(now: Date) -> Bool { false }
    public func take(now: Date) -> Bool { false }
    public func clear() {}
}
