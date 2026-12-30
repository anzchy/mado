import Foundation
import MadoApplication

/// Writes Captures into a fixed folder or, with `folder:`, into the Capture Folder resolved before each write (#685).
public struct DownloadsCaptureFilePort: CaptureFilePort {
    /// How the bytes reach a file and how a written file takes its final name (#1290 fix1).
    struct Writing: Sendable {
        /// Creates `url` with `data`; an existing file throws `CaptureFileError.alreadyExists`.
        var write: @Sendable (Data, URL) throws -> Void
        /// Gives `from` the name `to` in one step, never replacing a file: an existing `to` throws
        /// `CaptureFileError.alreadyExists`; a volume without that kind of rename throws something else.
        var move: @Sendable (URL, URL) throws -> Void

        static let system = Writing(write: { data, url in
            do {
                try data.write(to: url, options: .withoutOverwriting)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                throw CaptureFileError.alreadyExists
            }
        }, move: { _, _ in throw CocoaError(.featureUnsupported) })
    }

    private let directory: @Sendable () async -> URL
    private let display: (@Sendable () async -> String)?
    private let writing: Writing

    public init(directory: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) {
        self.directory = { directory }
        self.display = nil
        writing = .system
    }

    public init(folder: @escaping @Sendable () async -> URL, display: @escaping @Sendable () async -> String) {
        self.init(folder: folder, display: display, writing: .system)
    }

    init(folder: @escaping @Sendable () async -> URL, display: @escaping @Sendable () async -> String,
         writing: Writing) {
        self.directory = folder
        self.display = display
        self.writing = writing
    }

    public func folderDisplay() async -> String? { await display?() }

    public func writeNewPNG(_ data: Data, named: String) async throws -> URL {
        let url = await directory().appendingPathComponent(named, isDirectory: false)
        do {
            try data.write(to: url, options: .withoutOverwriting)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw CaptureFileError.alreadyExists
        }
        return url
    }
}
