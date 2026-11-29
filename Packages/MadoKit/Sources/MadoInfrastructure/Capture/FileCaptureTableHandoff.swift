import Foundation
import MadoApplication

/// #878: the 截图并识别表格 request and its PNG as two files in the App Group container the capture helper and Mado
/// share (ADR-0022's group; no new entitlement). The image stays there only until Mado takes it.
public final class FileCaptureTableHandoff: CaptureTableHandoffPort, @unchecked Sendable {
    public static let requestFileName = "captureTableRequest.json"
    public static let imageFileName = "captureTableImage.png"
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// The App Group container; nil when the system gives none for the group.
    public static func shared(fileManager: FileManager = .default) -> FileCaptureTableHandoff? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: CaptureBarIdentity.appGroupID)
            .map(FileCaptureTableHandoff.init(directory:))
    }

    public var requestURL: URL { directory.appendingPathComponent(Self.requestFileName) }
    public var imageURL: URL { directory.appendingPathComponent(Self.imageFileName) }

    public func write(_ request: CaptureTableRequest, image: Data?) {}  // #878 WI-3 stub

    public func take() -> (request: CaptureTableRequest, image: Data?)? { nil }  // #878 WI-3 stub
}
