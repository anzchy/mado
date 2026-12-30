import Foundation
import MadoCore

/// The one clipboard write Copy Table makes: an HTML table (bordered, for Word) and tab-separated text (Excel,
/// Numbers, plain-text editors) on the same item (spec #866 decision 9). False when the write failed.
@MainActor public protocol TableClipboardWriting: AnyObject {
    func writeTable(html: String, tabSeparated: String) -> Bool
    /// One plain-text write: Copy Markdown, or Copy for Spreadsheet (tab-separated text only) (#875). False when the
    /// write failed.
    func writeText(_ text: String) -> Bool
}

extension TableClipboardWriting {
    /// A writer that only knows Copy Table writes no plain text.
    public func writeText(_ text: String) -> Bool { false }
}

/// A recognised table as the result panel shows it (state 41 `result`).
public struct RecognisedTableResult: Equatable, Sendable {
    /// The recognised cells with the user's edits over them (#875).
    public internal(set) var edits: EditedRecognisedTable
    /// The table as edited: what the panel shows and every copy format reads.
    public var table: RecognisedTable { edits.table }
    /// 「DeepSeek」 for the preset; a custom service is named by its host.
    public let serviceName: String
    /// Copy Table succeeded; 「表格已拷贝」 shows only then (story 45).
    public var copied: Bool

    public init(table: RecognisedTable, serviceName: String, copied: Bool = false) {
        edits = EditedRecognisedTable(table); self.serviceName = serviceName; self.copied = copied
    }

    /// Cells whose text differs from the recognised text (state 41 `edited`: 「已改 1 处。」).
    public var changedCellCount: Int { edits.changedCellCount }
    public var canUndo: Bool { edits.canUndo }
}

/// What Edit Markdown… did with the text the user confirmed (#875).
public enum TableMarkdownEdit: Equatable, Sendable {
    /// The Markdown had the same rows and columns and different cells: they replaced the table's (one undo step).
    case replaced
    /// The Markdown reads back as the table already is.
    case unchanged
    /// Not a table with the same rows and columns: the table is kept.
    case notTheSameShape
}

/// What has to be set up before Recognise Table can send anything (state 41 `setup`, `off`; #877). The capture
/// shortcut path asks the same question before its region selection (#878).
public enum TableRecognitionSetupStep: Equatable, Sendable {
    /// No usable address or no access key (state 41 `setup`): Set Up opens Settings › 截图 › 表格识别.
    case connectService
    /// The global Allow Cloud Recognition switch is off (state 41 `off`): Open Settings opens the 云识别 group.
    case turnOnCloudRecognition
}

/// Where one Recognise Table run is (spec #866 testing decisions: setup needed, consent needed, working, result,
/// failure, cancelled). Only `working` has sent, or may be sending, anything; `preparing` has sent nothing.
public enum RecogniseTableState: Equatable, Sendable {
    case idle
    /// No usable address or no access key: nothing was sent, the image waits (state 41 `setup`, #877).
    case setupNeeded
    /// The global Allow Cloud Recognition switch is off: nothing was sent, the image waits (state 41 `off`, #877).
    case cloudOff
    /// Set Up or Open Settings was clicked: the image waits in memory, nothing was sent, and only Continue
    /// Recognition goes on (#877).
    case awaitingSetup(TableRecognitionSetupStep)
    /// Waiting for the answer to the consent dialog that names `host` (state 41 `consent`).
    case consent(host: String)
    /// The run is reading the image and checking again before it sends to `host`: nothing has been sent yet. The
    /// working sheet shows without its "was sent" line; Cancel stops it (#874 fix1 WI-2).
    case preparing(host: String)
    /// The transport reported the first positive request-body progress for `host`: from here the image is with it;
    /// Cancel stops it (state 41 `working`, #937).
    case working(host: String)
    case result(RecognisedTableResult)
    /// Refused before sending (format, size, settings changed meanwhile); #876 draws these.
    case notSent(TableRecognitionBlock)
    /// Sent, and the service's answer was not a table (#876 draws these).
    case failed(TableRecognitionFailure)
    /// Cancel was clicked while working. Never retried.
    case cancelled
}

/// Recognise Table from the viewer (#874): the switch, setup and per-host consent checks before anything is sent,
/// one request with Cancel, the result, and Copy Table. Nothing is copied or dismissed by itself.
@MainActor public final class RecogniseTableFlow {
    public private(set) var state: RecogniseTableState = .idle {
        didSet { if state != oldValue { onChange() } }
    }

    private let settings: any TableRecognitionSettings
    private let credentials: any TableRecognitionCredentialStore
    private let service: TableRecognitionService
    private let clipboard: any TableClipboardWriting
    private let recordConsent: @Sendable (String) async -> Void
    private let onChange: @MainActor () -> Void
    /// Moves on with every start, cancel and close, so a superseded run cannot change the state.
    private var run = UUID()
    private var request: Task<TableRecognitionResult, Never>?
    private var pendingImage: (@Sendable () async throws -> Data)?
    private var pendingValidation: (@Sendable () async -> Bool)?
    private var pendingService = ""
    /// The checks before consent are running: a second start is ignored until they end.
    private var checking = false

    public init(settings: any TableRecognitionSettings, credentials: any TableRecognitionCredentialStore,
                transport: any HTTPTransport, clipboard: any TableClipboardWriting,
                recordConsent: @escaping @Sendable (String) async -> Void,
                report: @escaping @Sendable (TableRecognitionDiagnostic) -> Void = TableRecognitionDiagnostic.record,
                onChange: @escaping @MainActor () -> Void = {}) {
        self.settings = settings
        self.credentials = credentials
        service = TableRecognitionService(settings: settings, credentials: credentials, transport: transport,
                                          report: report)
        self.clipboard = clipboard
        self.recordConsent = recordConsent
        self.onChange = onChange
    }

    /// A first-use dialog, consent, preparing or working: a new run cannot start.
    public var isBusy: Bool {
        if checking { return true }
        switch state {
        case .setupNeeded, .cloudOff, .awaitingSetup, .consent, .preparing, .working: return true
        default: return false
        }
    }

    /// Checks the switch, the address and key, and the consent for the host, in that order, reading each fresh;
    /// asks for consent when the host has none, otherwise sends. Ignored while a run is busy.
    @discardableResult
    public func start(image: @escaping @Sendable () async throws -> Data,
                      isCurrent: @escaping @Sendable () async -> Bool = { true }) -> Task<Void, Never> {
        guard !isBusy else { return Task {} }
        run = UUID()
        let thisRun = run
        checking = true
        state = .idle
        return Task { [weak self] in
            guard let self else { return }
            let readiness = await Self.readiness(settings: settings, credentials: credentials)
            guard thisRun == run else { return }
            checking = false
            let options: TableRecognitionOptions, endpoint: TableRecognitionEndpoint, rawHost: String
            switch readiness {
            case .needsSetup(let step):
                // The image waits in memory for Continue Recognition; it is not read or sent (#877).
                pendingImage = image
                pendingValidation = isCurrent
                state = step == .connectService ? .setupNeeded : .cloudOff
                return
            case .ready(let ready, let readyEndpoint, let readyHost):
                (options, endpoint, rawHost) = (ready, readyEndpoint, readyHost)
            }
            let host = TableRecognitionGuards.normalisedHost(rawHost)
            let serviceName = endpoint.preset == .deepSeek ? "DeepSeek" : host
            if TableRecognitionGuards.consentBlock(options.consent, host: host) != nil {
                pendingImage = image
                pendingValidation = isCurrent
                pendingService = serviceName
                state = .consent(host: host)
                return
            }
            await send(image, isCurrent: isCurrent, host: host, serviceName: serviceName, run: thisRun)
        }
    }

    /// What has to be set up before anything can be sent, read fresh; nil when the switch is on and the service has
    /// an address and a key. Consent is not part of setup: it is asked when the image is about to go (#878 reuses
    /// this before its region selection).
    public static func setupStep(settings: any TableRecognitionSettings,
                                 credentials: any TableRecognitionCredentialStore) async -> TableRecognitionSetupStep? {
        if case .needsSetup(let step) = await readiness(settings: settings, credentials: credentials) { return step }
        return nil
    }

    private enum Readiness {
        case needsSetup(TableRecognitionSetupStep)
        case ready(TableRecognitionOptions, TableRecognitionEndpoint, host: String)
    }

    /// The switch, then a usable address with a key that is not blank; each read fresh. With the switch off the
    /// keychain is not read.
    private static func readiness(settings: any TableRecognitionSettings,
                                  credentials: any TableRecognitionCredentialStore) async -> Readiness {
        let options = await settings.options()
        guard options.cloudEnabled else { return .needsSetup(.turnOnCloudRecognition) }
        let target = options.endpoint.flatMap { endpoint in
            TableRecognitionGuards.validURL(for: endpoint).map { (endpoint, $0.host) }
        }
        var key: String?
        if let target { key = await credentials.accessKey(for: target.0) }
        guard let target, !(key ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsSetup(.connectService)
        }
        return .ready(options, target.0, host: target.1)
    }

    /// Set Up (state 41 `setup`) or Open Settings (`off`) was clicked: the run waits for Continue Recognition with
    /// its image in memory. Returns what the caller opens Settings for; nil in any other state.
    @discardableResult public func beginSetup() -> TableRecognitionSetupStep? {
        let step: TableRecognitionSetupStep
        switch state {
        case .setupNeeded: step = .connectService
        case .cloudOff: step = .turnOnCloudRecognition
        default: return nil
        }
        guard pendingImage != nil else { return nil }
        state = .awaitingSetup(step)
        return step
    }

    /// Continue Recognition after setup: the checks run again on the waiting image, fresh, and consent is still asked
    /// for a host without it. Nothing is sent before this click. Nil unless the run is awaiting setup.
    @discardableResult public func continueRecognition() -> Task<Void, Never>? {
        guard case .awaitingSetup = state, let image = pendingImage,
              let isCurrent = pendingValidation else { return nil }
        pendingImage = nil
        pendingValidation = nil
        state = .idle
        return start(image: image, isCurrent: isCurrent)
    }

    /// The consent dialog's answer. Agreeing records consent for that host, then sends; declining sends and records
    /// nothing (story 27).
    @discardableResult
    public func answerConsent(_ granted: Bool) -> Task<Void, Never>? {
        guard case .consent(let host) = state, let image = pendingImage,
              let isCurrent = pendingValidation else { return nil }
        pendingImage = nil
        pendingValidation = nil
        guard granted else { state = .idle; return nil }
        let thisRun = run
        let serviceName = pendingService
        state = .preparing(host: host)
        return Task { [weak self] in
            guard let self else { return }
            await recordConsent(host)
            guard thisRun == run else { return }
            await send(image, isCurrent: isCurrent, host: host, serviceName: serviceName, run: thisRun)
        }
    }

    /// One request, never retried. The service checks the switch, consent and key again before it sends; only the
    /// first positive request-body progress makes the run `working`.
    private func send(_ image: @escaping @Sendable () async throws -> Data,
                      isCurrent: @escaping @Sendable () async -> Bool, host: String, serviceName: String,
                      run thisRun: UUID) async {
        state = .preparing(host: host)
        let service = self.service
        let request = Task { () -> TableRecognitionResult in
            let data: Data
            do { data = try await image() } catch {
                return Task.isCancelled || error is CancellationError ? .cancelled : .notSent(.unsupportedImage)
            }
            guard await isCurrent() else { return .cancelled }
            // The sent line comes from request-body progress (#937). A cancel before bytes leave keeps the run
            // preparing or cancelled, even when URLSession has already started the load.
            return await service.recognise(data, willSend: {}, loading: { [weak self] in
                Task { @MainActor [weak self] in self?.markSent(thisRun, host: host) }
            }, validBeforeSend: isCurrent)
        }
        self.request = request
        let result = await request.value
        guard thisRun == run else { return }
        self.request = nil
        switch result {
        case .table(let rows):
            state = .result(RecognisedTableResult(table: RecognisedTable(rows: rows), serviceName: serviceName))
        case .notSent(.cloudOff):
            pendingImage = image
            pendingValidation = isCurrent
            state = .cloudOff
        case .notSent(.noAccessKey), .notSent(.invalidEndpoint):
            pendingImage = image
            pendingValidation = isCurrent
            state = .setupNeeded
        case .notSent(let block): state = .notSent(block)
        case .failed(let failure): state = .failed(failure)
        case .cancelled: state = .cancelled
        }
    }

    /// The transport reported the first request-body bytes for this run. The reply may already have been handled:
    /// only a run still preparing becomes `working`.
    private func markSent(_ thisRun: UUID, host: String) {
        guard thisRun == run, case .preparing = state else { return }
        state = .working(host: host)
    }

    /// Cancel in the working sheet: the request is cancelled where it is (the image read, the checks or the
    /// transport call) and its answer, whatever it is, is ignored. At the consent dialog it is the same as declining;
    /// at a first-use dialog the waiting image is dropped.
    public func cancel() {
        switch state {
        case .consent: answerConsent(false)
        case .setupNeeded, .cloudOff, .awaitingSetup:
            pendingImage = nil
            pendingValidation = nil
            state = .idle
        case .preparing, .working:
            run = UUID()
            request?.cancel()
            request = nil
            state = .cancelled
        default: break
        }
    }

    /// Copy Table: one write of HTML and tab-separated text from the table shown. Only a successful write says
    /// 「表格已拷贝」.
    @discardableResult public func copyTable() -> Bool {
        guard case .result(var result) = state,
              let payload = try? TableClipboardPayload.build(from: result.table),
              clipboard.writeTable(html: payload.html, tabSeparated: payload.tabSeparated) else { return false }
        result.copied = true
        state = .result(result)
        return true
    }

    // MARK: - Editing the result (#875; state 41 `edited`, `more`)

    /// A cell's committed text. False outside a result, for a cell outside the table, or for the text it already
    /// has. An edit clears 「表格已拷贝」: the clipboard holds the text from before it.
    @discardableResult public func editCell(row: Int, column: Int, to text: String) -> Bool {
        changeResult { $0.setCell(row: row, column: column, to: text) }
    }

    /// Undo: the previous committed change (a cell, or one Edit Markdown… replacement) is taken back.
    @discardableResult public func undoEdit() -> Bool { changeResult { $0.undo() } }

    /// More › Copy Markdown: the edited table as Markdown, as plain text (spec #866 decision 9: only on request).
    @discardableResult public func copyMarkdown() -> Bool { copyText(\.markdown) }

    /// More › Copy for Spreadsheet: the edited table as tab-separated text only, no HTML.
    @discardableResult public func copyForSpreadsheet() -> Bool { copyText(\.tabSeparated) }

    /// The Markdown Edit Markdown… starts from: the table as edited.
    public var markdownForEditing: String? {
        guard case .result(let result) = state else { return nil }
        return (try? TableClipboardPayload.build(from: result.table))?.markdown
    }

    /// Edit Markdown…'s confirmed text replaces the cells only when it reads back as a table with the same rows and
    /// columns (and the same header row) and keeps the header separator the sheet was given; anything else keeps the
    /// table as it is.
    ///
    /// The separator is unchanged (#875 fix1, the sheet asks for it to be left as it is) when the separator row of
    /// the text — its second non-blank line, outer `|` dropped, split on `|` — has the same cells as the one
    /// `markdownForEditing` supplies, each cell compared as exact text with the spaces around it trimmed. So
    /// `|---|---|` is the same as `| --- | --- |`, but an alignment colon (`| :--- |`) or another dash count is a
    /// change and is refused, though it is still a valid Markdown delimiter.
    public func replaceCells(fromMarkdown text: String) -> TableMarkdownEdit {
        guard case .result(let result) = state,
              let parsed = try? RecognisedTable.parseMarkdown(text),
              let supplied = markdownForEditing,
              Self.separatorCells(text) == Self.separatorCells(supplied),
              parsed.firstRowIsHeader == result.table.firstRowIsHeader,
              parsed.rowCount == result.table.rowCount,
              parsed.rows.allSatisfy({ $0.count == result.table.columnCount }) else { return .notTheSameShape }
        return changeResult { $0.replaceCells(with: parsed.rows) } ? .replaced : .unchanged
    }

    /// The trimmed cells of a Markdown table's separator row (its second non-blank line), as `replaceCells` compares
    /// them; nil without one.
    private static func separatorCells(_ markdown: String) -> [String]? {
        let lines = markdown.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return nil }
        var row = Substring(lines[1].trimmingCharacters(in: .whitespaces))
        if row.first == "|" { row.removeFirst() }
        if row.last == "|" { row.removeLast() }
        return row.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func changeResult(_ change: (inout EditedRecognisedTable) -> Bool) -> Bool {
        guard case .result(var result) = state, change(&result.edits) else { return false }
        result.copied = false
        state = .result(result)
        return true
    }

    /// One plain-text write of one form of the edited table; only a successful write says 「表格已拷贝」.
    private func copyText(_ form: KeyPath<TableClipboardPayload, String>) -> Bool {
        guard case .result(var result) = state,
              let payload = try? TableClipboardPayload.build(from: result.table),
              clipboard.writeText(payload[keyPath: form]) else { return false }
        result.copied = true
        state = .result(result)
        return true
    }

    /// The panel or the window closed: whatever is running stops, and nothing is left pending.
    public func close() {
        run = UUID()
        request?.cancel()
        request = nil
        pendingImage = nil
        pendingValidation = nil
        checking = false
        state = .idle
    }
}
