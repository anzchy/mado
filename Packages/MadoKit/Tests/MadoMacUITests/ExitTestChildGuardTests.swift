import Foundation
import Testing

// #1263: every exit test in MadoMacUITests ends its child through `endExitTestChild` (ExitTestChild.swift), so the
// child exits once, on the main thread, and its coverage profile is written whole. Matrix:
// .claude/tdd-guardian/tests-20261227-i1263.md (cases S-1…S-14, RT-1).

/// What `scanExitTests` found in one source: each exit test as `<file>:<line>` (the line of `processExitsWith:`), and
/// each offender as `<file>:<line>: <reason>`, sorted by line.
struct ExitTestScan: Equatable {
    var exitTests: [String]
    var offenders: [String]
}

/// Finds every `#expect(processExitsWith:` / `#require(processExitsWith:` exit test in `source` and checks its
/// trailing-closure body: the body's last statement is `await endExitTestChild { … }` or
/// `await endExitTestChild({ … })`, and the body calls no bare `exit(`, `_exit(` or `abort(`. Comments and string
/// literals (single-line, multi-line, raw, with interpolation) are not code.
func scanExitTests(_ source: String, file: String) -> ExitTestScan {
    let text = Array(source.utf8)
    let code = ExitTestLexer.codeOnly(text)
    var lineStarts = [0]
    for (index, byte) in text.enumerated() where byte == ExitTestLexer.newline { lineStarts.append(index + 1) }
    func line(_ index: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }
    var scan = ExitTestScan(exitTests: [], offenders: [])
    var found: [(line: Int, text: String)] = []
    let label = Array("processExitsWith:".utf8)
    var index = 0
    while let at = ExitTestLexer.find(label, in: code, from: index) {
        index = at + label.count
        guard let open = ExitTestLexer.macroOpenParen(before: at, in: code) else { continue }
        let labelLine = line(at)
        scan.exitTests.append("\(file):\(labelLine)")
        guard let close = ExitTestLexer.matching(open, in: code),
              let brace = ExitTestLexer.skipSpace(close + 1, in: code), code[brace] == UInt8(ascii: "{"),
              let end = ExitTestLexer.matching(brace, in: code) else {
            found.append((labelLine, "\(file):\(labelLine): last statement is not endExitTestChild"))
            continue
        }
        if !ExitTestLexer.lastStatementEndsChild(code, from: brace + 1, to: end) {
            found.append((labelLine, "\(file):\(labelLine): last statement is not endExitTestChild"))
        }
        for (call, name) in ExitTestLexer.bareExits(code, from: brace + 1, to: end) {
            found.append((line(call), "\(file):\(line(call)): bare \(name) in the body"))
        }
        index = end
    }
    scan.offenders = found.enumerated().sorted { ($0.element.line, $0.offset) < ($1.element.line, $1.offset) }
        .map(\.element.text)
    return scan
}

enum ExitTestLexer {
    static let newline = UInt8(ascii: "\n")
    private static let slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), quote = UInt8(ascii: "\"")
    private static let hash = UInt8(ascii: "#"), backslash = UInt8(ascii: "\\"), space = UInt8(ascii: " ")

    /// `text` with every comment and string literal byte replaced by a space (newlines kept).
    static func codeOnly(_ text: [UInt8]) -> [UInt8] {
        var out = text
        var index = 0
        while index < text.count {
            let end = literalOrCommentEnd(text, at: index)
            if end > index {
                for k in index..<end where out[k] != newline { out[k] = space }
                index = end
            } else {
                index += 1
            }
        }
        return out
    }

    /// The end of the comment or string literal starting at `index`, or `index` when none starts there.
    private static func literalOrCommentEnd(_ text: [UInt8], at index: Int) -> Int {
        let n = text.count
        func at(_ k: Int) -> UInt8? { k < n ? text[k] : nil }
        if text[index] == slash, at(index + 1) == slash {
            var k = index
            while k < n, text[k] != newline { k += 1 }
            return k
        }
        if text[index] == slash, at(index + 1) == star {
            var k = index + 2, depth = 1
            while k < n, depth > 0 {
                if text[k] == slash, at(k + 1) == star { depth += 1; k += 2 }
                else if text[k] == star, at(k + 1) == slash { depth -= 1; k += 2 }
                else { k += 1 }
            }
            return k
        }
        var hashes = 0
        while at(index + hashes) == hash { hashes += 1 }
        guard at(index + hashes) == quote else { return index }
        return stringEnd(text, quoteAt: index + hashes, hashes: hashes)
    }

    /// The index after the string literal whose opening quote is at `start`, preceded by `hashes` `#`s.
    private static func stringEnd(_ text: [UInt8], quoteAt start: Int, hashes: Int) -> Int {
        let n = text.count
        let multiLine = start + 2 < n && text[start + 1] == quote && text[start + 2] == quote
        var k = start + (multiLine ? 3 : 1)
        func closes(_ k: Int) -> Int? {
            let quotes = multiLine ? 3 : 1
            guard k + quotes + hashes <= n else { return nil }
            for q in 0..<quotes where text[k + q] != quote { return nil }
            for h in 0..<hashes where text[k + quotes + h] != hash { return nil }
            return k + quotes + hashes
        }
        while k < n {
            if !multiLine, text[k] == newline { return k }
            if let end = closes(k) { return end }
            if text[k] == backslash {
                var h = 0
                while h < hashes, k + 1 + h < n, text[k + 1 + h] == hash { h += 1 }
                let after = k + 1 + h
                if h == hashes, after < n, text[after] == UInt8(ascii: "(") {
                    k = interpolationEnd(text, openAt: after)
                    continue
                }
                k = h == hashes ? after + 1 : k + 1
                continue
            }
            k += 1
        }
        return n
    }

    /// The index after the `)` that closes the interpolation opened at `open`, skipping nested literals.
    private static func interpolationEnd(_ text: [UInt8], openAt open: Int) -> Int {
        var k = open + 1, depth = 1
        while k < text.count, depth > 0 {
            let end = literalOrCommentEnd(text, at: k)
            if end > k { k = end; continue }
            if text[k] == UInt8(ascii: "(") { depth += 1 }
            if text[k] == UInt8(ascii: ")") { depth -= 1 }
            k += 1
        }
        return k
    }

    static func find(_ needle: [UInt8], in code: [UInt8], from start: Int) -> Int? {
        guard needle.count <= code.count else { return nil }
        var k = start
        while k + needle.count <= code.count {
            if code[k] == needle[0], Array(code[k..<k + needle.count]) == needle { return k }
            k += 1
        }
        return nil
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == space || byte == newline || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r")
    }

    static func skipSpace(_ start: Int, in code: [UInt8]) -> Int? {
        var k = start
        while k < code.count, isSpace(code[k]) { k += 1 }
        return k < code.count ? k : nil
    }

    /// The `(` of `#expect(` or `#require(` directly before the `processExitsWith:` label at `label`.
    static func macroOpenParen(before label: Int, in code: [UInt8]) -> Int? {
        var k = label - 1
        while k >= 0, isSpace(code[k]) { k -= 1 }
        guard k >= 0, code[k] == UInt8(ascii: "(") else { return nil }
        for macro in ["#expect", "#require"] {
            let name = Array(macro.utf8)
            if k >= name.count, Array(code[k - name.count..<k]) == name { return k }
        }
        return nil
    }

    /// The index of the bracket that closes the one at `open` (`(`, `[` or `{`), counting all three kinds.
    static func matching(_ open: Int, in code: [UInt8]) -> Int? {
        var depth = 0
        for k in open..<code.count {
            switch code[k] {
            case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 { return k }
            default: break
            }
        }
        return nil
    }

    /// Whether the last top-level statement in `code[from..<to]` is exactly `await endExitTestChild { … }` or
    /// `await endExitTestChild({ … })`.
    static func lastStatementEndsChild(_ code: [UInt8], from: Int, to: Int) -> Bool {
        var depth = 0, start = from, last: Range<Int>?
        func close(_ end: Int) {
            if code[start..<end].contains(where: { !isSpace($0) }) { last = start..<end }
            start = end + 1
        }
        for k in from..<to {
            switch code[k] {
            case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
            case newline, UInt8(ascii: ";"): if depth == 0 { close(k) }
            default: break
            }
        }
        close(to)
        guard let last, var k = skipSpace(last.lowerBound, in: code) else { return false }
        for word in ["await", "endExitTestChild"] {
            let bytes = Array(word.utf8)
            guard k + bytes.count <= last.upperBound, Array(code[k..<k + bytes.count]) == bytes else { return false }
            k += bytes.count
            guard let next = skipSpace(k, in: code), next < last.upperBound else { return false }
            if word == "await", next == k { return false }
            k = next
        }
        guard code[k] == UInt8(ascii: "{") || code[k] == UInt8(ascii: "("),
              let end = matching(k, in: code), end < last.upperBound else { return false }
        if code[k] == UInt8(ascii: "("),
           !(skipSpace(k + 1, in: code).map { code[$0] == UInt8(ascii: "{") } ?? false) { return false }
        return !code[(end + 1)..<last.upperBound].contains(where: { !isSpace($0) })
    }

    private static func isIdentifier(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "_") || byte >= 0x80 || (byte >= 0x30 && byte <= 0x39)
            || (byte | 0x20 >= 0x61 && byte | 0x20 <= 0x7A)
    }

    /// Whether the `.` at `dot` follows exactly `Darwin`, `Foundation`, `Glibc` or `Musl` (the C library's own exit).
    private static func libcQualified(_ code: [UInt8], dotAt dot: Int) -> Bool {
        var start = dot
        while start > 0, isIdentifier(code[start - 1]) { start -= 1 }
        if start > 0, code[start - 1] == UInt8(ascii: ".") { return false }
        return ["Darwin", "Foundation", "Glibc", "Musl"].contains(String(decoding: code[start..<dot], as: UTF8.self))
    }

    /// Every bare `exit(`, `_exit(` or `abort(` call in `code[from..<to]`: the name not preceded by an identifier
    /// character, nor by `.` unless the qualifier is `Darwin`, `Foundation`, `Glibc` or `Musl`, and followed by `(`.
    static func bareExits(_ code: [UInt8], from: Int, to: Int) -> [(Int, String)] {
        var calls: [(Int, String)] = []
        for k in from..<to {
            if k > 0, isIdentifier(code[k - 1]) { continue }
            if k > 0, code[k - 1] == UInt8(ascii: "."), !libcQualified(code, dotAt: k - 1) { continue }
            for name in ["_exit", "exit", "abort"] {
                let bytes = Array(name.utf8)
                guard k + bytes.count <= to, Array(code[k..<k + bytes.count]) == bytes else { continue }
                let after = k + bytes.count
                if after < to, isIdentifier(code[after]) { continue }
                if let paren = skipSpace(after, in: code), paren < to, code[paren] == UInt8(ascii: "(") {
                    calls.append((k, name))
                }
            }
        }
        return calls
    }
}

// MARK: - Scanner cases

private let s1 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        await endExitTestChild { () -> String? in
            if 1 + 1 != 2 { return "math" }
            return nil
        }
    }
}
"""#
private let s2 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        await endExitTestChild({ nil })
    }
}
"""#
private let s3 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        await endExitTestChild { nil }
        print("after")
    }
}
"""#
private let s4 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        if Bool.random() {
            await endExitTestChild { nil }
        }
    }
}
"""#
private let s5 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        let failure = await MainActor.run { () -> String? in nil }
        if let failure {
            FileHandle.standardError.write(Data("x: \(failure)\n".utf8))
            exit(1)
        }
    }
}
"""#
private let s6 = #"""
@Test func a() async {
    await #expect(processExitsWith: .failure) {
        if ProcessInfo.processInfo.environment["X"] == nil { _exit(3) }
        abort()
        await endExitTestChild { nil }
    }
}
"""#
private let s7 = #"""
@Test func a() async throws {
    try await #require(processExitsWith: .exitCode(3), observing: [\.standardErrorContent]) {
        await endExitTestChild { "boom" }
    }
}
"""#
private let s8 = #"""
@Test func a() async throws {
    try await #require(processExitsWith: .failure) {
        exit(EXIT_FAILURE)
    }
}
"""#
private let s9 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        let open = "{", close = "}"
        // a stray } in a comment, and exit(1) here is prose
        /* exit(2) } */
        let text = "exit(1) \(open + close) }"
        await endExitTestChild { text.isEmpty ? "empty }" : nil }
    }
}
"""#
private let s10 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        let s = "}"
        exit(s.isEmpty ? 0 : 1)
    }
}
"""#
private let s11 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        let exitCode = EXIT_SUCCESS
        host.exit(); atexit(cleanup); myabort()
        await endExitTestChild { exitCode == 0 ? nil : "code \(exitCode)" }
    }
}
"""#
private let s12 = #"""
@Test func good() async {
    await #expect(processExitsWith: .success) {
        await endExitTestChild { nil }
    }
}

@Test func bad() async {
    await #expect(processExitsWith: .success) {
        await MainActor.run { _ = NSApplication.shared }
    }
}
"""#
private let s13 = #"""
func helper() -> Never {
    exit(1)
}
let note = "await #expect(processExitsWith: .success) { exit(1) }"
@Test func a() { #expect(1 == 1) }
"""#
private let s15 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        await endExitTestChild {
            if Bool.random() { exit(2) }
            return nil
        }
    }
}
"""#
private let s16 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        Darwin.exit(1)
        Foundation._exit(2)
        Darwin.abort()
        host.exit()
        await endExitTestChild { nil }
    }
}
"""#
private let s17 = #"""
@Test func a() async {
    await #expect(
        processExitsWith: .failure,
        observing: [\.standardErrorContent]
    ) {
        print("x")
        exit(1)
    }
}
"""#
private let s18 = #"""
@Test func a() async {
    await #expect(processExitsWith: .success) {
        await endExitTestChild { nil }; print("after")
    }
}
"""#

private let notLast = "last statement is not endExitTestChild"
/// Case id, fixture, expected exit tests and offenders (with `F.swift`).
private let scannerCases: [(String, String, [String], [String])] = [
    ("S-1", s1, ["F.swift:2"], []),
    ("S-2", s2, ["F.swift:2"], []),
    ("S-3", s3, ["F.swift:2"], ["F.swift:2: \(notLast)"]),
    ("S-4", s4, ["F.swift:2"], ["F.swift:2: \(notLast)"]),
    ("S-5", s5, ["F.swift:2"], ["F.swift:2: \(notLast)", "F.swift:6: bare exit in the body"]),
    ("S-6", s6, ["F.swift:2"], ["F.swift:3: bare _exit in the body", "F.swift:4: bare abort in the body"]),
    ("S-7", s7, ["F.swift:2"], []),
    ("S-8", s8, ["F.swift:2"], ["F.swift:2: \(notLast)", "F.swift:3: bare exit in the body"]),
    ("S-9", s9, ["F.swift:2"], []),
    ("S-10", s10, ["F.swift:2"], ["F.swift:2: \(notLast)", "F.swift:4: bare exit in the body"]),
    ("S-11", s11, ["F.swift:2"], []),
    ("S-12", s12, ["F.swift:2", "F.swift:8"], ["F.swift:8: \(notLast)"]),
    ("S-13", s13, [], []),
    ("S-15", s15, ["F.swift:2"], ["F.swift:4: bare exit in the body"]),
    ("S-16", s16, ["F.swift:2"], ["F.swift:3: bare exit in the body", "F.swift:4: bare _exit in the body",
                                  "F.swift:5: bare abort in the body"]),
    ("S-17", s17, ["F.swift:3"], ["F.swift:3: \(notLast)", "F.swift:7: bare exit in the body"]),
    ("S-18", s18, ["F.swift:2"], ["F.swift:2: \(notLast)"]),
]

/// `entries` with the line number after the first `:` moved by `k`.
private func shift(_ entries: [String], by k: Int) -> [String] {
    entries.map { entry in
        let parts = entry.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        let moved = "\(parts[0]):\(Int(parts[1])! + k)"
        return parts.count == 3 ? "\(moved):\(parts[2])" : moved
    }
}

@Suite struct Issue1263ExitTestChildGuardTests {
    @Test func issue1263ScannerCasesMatchTheMatrix() {
        for (id, source, exitTests, offenders) in scannerCases {
            #expect(scanExitTests(source, file: "F.swift") == ExitTestScan(exitTests: exitTests, offenders: offenders), "\(id)")
        }
    }

    /// S-14: moving a source down moves every line; joining two sources joins their results.
    @Test func issue1263ScannerLinesFollowTheSource() {
        for (id, source, exitTests, offenders) in scannerCases {
            for k in [1, 7] {
                let moved = scanExitTests(String(repeating: "\n", count: k) + source, file: "F.swift")
                #expect(moved == ExitTestScan(exitTests: shift(exitTests, by: k), offenders: shift(offenders, by: k)),
                        "\(id) moved by \(k)")
            }
        }
        let joinable = scannerCases.filter { ["S-3", "S-5", "S-12"].contains($0.0) }
        for first in joinable {
            for second in joinable {
                let lines = first.1.split(separator: "\n", omittingEmptySubsequences: false).count
                let joined = scanExitTests(first.1 + "\n" + second.1, file: "F.swift")
                let want = ExitTestScan(exitTests: first.2 + shift(second.2, by: lines),
                                        offenders: first.3 + shift(second.3, by: lines))
                #expect(joined == want, "\(first.0) + \(second.0)")
            }
        }
    }

    /// RT-1: the real MadoMacUITests tree has exit tests, the scanner finds each one, and none is an offender.
    @Test func issue1263EveryMacUIExitTestEndsThroughTheHelper() throws {
        let here = URL(fileURLWithPath: #filePath)
        let directory = here.deletingLastPathComponent()
        // RT-1(d): every Swift file below the directory, found recursively, except this one.
        let enumerator = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        let files = enumerator.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.standardizedFileURL != here.standardizedFileURL }
            .sorted { $0.path < $1.path }
        #expect(files.count >= 2 && files.contains { $0.lastPathComponent == "ExitTestChild.swift" },
                "the scan must read the whole MadoMacUITests tree: \(files.map(\.lastPathComponent))")
        var scan = ExitTestScan(exitTests: [], offenders: [])
        var callSites = 0
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let result = scanExitTests(source, file: file.lastPathComponent)
            scan.exitTests += result.exitTests
            scan.offenders += result.offenders
            for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
                let code = line.components(separatedBy: "//")[0]
                if code.contains("processExitsWith:") { callSites += 1 }
            }
        }
        #expect(scan.exitTests.count >= 1, "no exit test found under MadoMacUITests")
        #expect(scan.exitTests.count == callSites, "scanner found \(scan.exitTests) but the text has \(callSites) call sites")
        #expect(scan.offenders == [], "exit tests that do not end through endExitTestChild:\n\(scan.offenders.joined(separator: "\n"))")
    }
}
