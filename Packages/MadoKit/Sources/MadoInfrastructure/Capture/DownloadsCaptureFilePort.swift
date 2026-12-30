import Foundation
import MadoApplication

/// Writes Captures into a fixed folder or, with `folder:`, into the Capture Folder resolved before each write (#685).
public struct DownloadsCaptureFilePort: CaptureFilePort {
    /// How the bytes reach a file and how a written file takes its final name (#1290 fix1).
    typealias Writing = NewFileWriting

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

    /// Never half written under its final name (#1290 fix1): see `NewFileWriting`. On a volume without an exclusive
    /// rename the file is written straight to its final name, as before.
    public func writeNewPNG(_ data: Data, named: String) async throws -> URL {
        let url = await directory().appendingPathComponent(named, isDirectory: false)
        try writing.create(data, at: url)
        return url
    }
}
