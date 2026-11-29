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
    /// The claim every writer and taker holds (#878 fix1); stub.
    public var lockURL: URL { directory.appendingPathComponent(Self.lockFileName) }
    public static let lockFileName = "captureTableRequest.lock"

    /// The image first, then the request, so a request never names an image not yet written. Failures (no container,
    /// no space) leave no request and are not reported.
    public func write(_ request: CaptureTableRequest, image: Data?) {
        guard let data = try? JSONEncoder().encode(request) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? (image ?? Data()).write(to: imageURL, options: .atomic)) != nil else { return }
        try? data.write(to: requestURL, options: .atomic)
    }

    /// Reads and empties both files in place (Capture modules never delete files, #684); a request that does not
    /// decode is emptied and ignored.
    public func take() -> (request: CaptureTableRequest, image: Data?)? {
        guard let data = try? Data(contentsOf: requestURL), !data.isEmpty else { return nil }
        let image = try? Data(contentsOf: imageURL)
        for url in [requestURL, imageURL] {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            try? Data().write(to: url, options: .atomic)
        }
        guard let request = try? JSONDecoder().decode(CaptureTableRequest.self, from: data) else { return nil }
        return (request, image?.isEmpty == false ? image : nil)
    }
}
