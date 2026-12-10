import AppKit
import Darwin
import Foundation
import Testing
import MadoCore
import MadoInfrastructure

private actor Issue1060Leases: AccessLeasing {
    func acquire(_ request: AccessRequest) async throws -> AccessLease {
        fatalError("No lease is requested for a Save panel destination")
    }
    func release(_ lease: AccessLease) async {}
}

@MainActor private func issue1060Fixture() throws -> (folder: URL, source: URL, target: URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issue1060-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = folder.appendingPathComponent("source.png")
    let target = folder.appendingPathComponent("existing.png")
    try Data("source-1060".utf8).write(to: source)
    try Data("existing-1060".utf8).write(to: target)
    return (folder, source, target)
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct Issue1060ExportSavePanelTests {

@Test @MainActor func issue1060NormalizedNewNameCarriesExclusiveCreateIntoWriter() async throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let new = f.folder.appendingPathComponent("typed-name.png")
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("typed-name.png", confirmed: true, displayedURL: new)
    try binding.validate(new)
    let selected = try #require(try binding.complete(response: .OK, selectedURL: new))
    #expect(selected.url == new)
    #expect(selected.intent == .create)
    try await ExportWriter(leases: Issue1060Leases()).write(Data("exported".utf8), to: selected.url,
                                                                source: f.source, intent: selected.intent, access: nil)
    #expect(try Data(contentsOf: new) == Data("exported".utf8))
    #expect(try Data(contentsOf: f.source) == Data("source-1060".utf8))
}

@Test @MainActor func issue1060ConfirmedExistingTargetKeepsEarlierIdentity() async throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try binding.validate(f.target)
    let selected = try #require(try binding.complete(response: .OK, selectedURL: f.target))
    #expect(selected.intent == (try ExportWriteIntent.replacing(f.target)))
    try await ExportWriter(leases: Issue1060Leases()).write(Data("replacement".utf8), to: selected.url,
                                                                source: f.source, intent: selected.intent, access: nil)
    #expect(try Data(contentsOf: f.target) == Data("replacement".utf8))
    #expect(try Data(contentsOf: f.source) == Data("source-1060".utf8))
}

@Test @MainActor func issue1060WrongInodeDuringNativeReplaceIsRejectedBeforeAcceptance() throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let held = f.folder.appendingPathComponent("held.png")
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try FileManager.default.moveItem(at: f.target, to: held)
    try Data("intruder".utf8).write(to: f.target)
    #expect(throws: ExportSavePanelBindingError.targetChanged) { try binding.validate(f.target) }
    #expect(throws: ExportSavePanelBindingError.selectionUnavailable) {
        try binding.complete(response: .OK, selectedURL: f.target)
    }
    #expect(try Data(contentsOf: held) == Data("existing-1060".utf8))
    #expect(try Data(contentsOf: f.target) == Data("intruder".utf8))
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try binding.validate(f.target)
    let retry = try #require(try binding.complete(response: .OK, selectedURL: f.target))
    #expect(retry.intent == (try ExportWriteIntent.replacing(f.target)))
}

@Test @MainActor func issue1060TargetChangedAfterCompletionIsRefusedByWriter() async throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let held = f.folder.appendingPathComponent("held.png")
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try binding.validate(f.target)
    let selected = try #require(try binding.complete(response: .OK, selectedURL: f.target))
    try FileManager.default.moveItem(at: f.target, to: held)
    try Data("intruder".utf8).write(to: f.target)
    await #expect(throws: ExportWriteError.targetChanged) {
        try await ExportWriter(leases: Issue1060Leases()).write(Data("replacement".utf8), to: selected.url,
                                                                    source: f.source, intent: selected.intent, access: nil)
    }
    #expect(try Data(contentsOf: held) == Data("existing-1060".utf8))
    #expect(try Data(contentsOf: f.target) == Data("intruder".utf8))
}

@Test @MainActor func issue1060CancelledReplaceAndLaterSameNameNeedFreshSubmission() throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    #expect(try binding.complete(response: .cancel, selectedURL: nil) == nil)
    #expect(throws: ExportSavePanelBindingError.selectionUnavailable) {
        try binding.complete(response: .OK, selectedURL: f.target)
    }
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try binding.validate(f.target)
    let selected = try #require(try binding.complete(response: .OK, selectedURL: f.target))
    #expect(selected.intent == (try ExportWriteIntent.replacing(f.target)))
    #expect(try Data(contentsOf: f.target) == Data("existing-1060".utf8))
}

@Test @MainActor func issue1060SourceAndHardLinkAreRefusedButNewChoiceWorks() throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let hardLink = f.folder.appendingPathComponent("source-hardlink.png")
    try FileManager.default.linkItem(at: f.source, to: hardLink)
    let binding = ExportSavePanelBinding(source: f.source)
    for candidate in [f.source, hardLink] {
        binding.filename(candidate.lastPathComponent, confirmed: true, displayedURL: candidate)
        #expect(throws: ExportSavePanelBindingError.sourceIsTarget) { try binding.validate(candidate) }
    }
    let new = f.folder.appendingPathComponent("unrelated.png")
    binding.filename("unrelated.png", confirmed: true, displayedURL: new)
    try binding.validate(new)
    #expect(try binding.complete(response: .OK, selectedURL: new)?.intent == .create)
    #expect(try Data(contentsOf: f.source) == Data("source-1060".utf8))
    #expect(try Data(contentsOf: hardLink) == Data("source-1060".utf8))
}

@Test @MainActor func issue1060MissingOrChangedEarlyURLCannotAuthorizeLaterSelection() throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("existing.png", confirmed: true, displayedURL: nil)
    #expect(throws: ExportSavePanelBindingError.selectionUnavailable) { try binding.validate(f.target) }
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    let changedURL = f.folder.appendingPathComponent("normalized.png")
    #expect(throws: ExportSavePanelBindingError.targetChanged) { try binding.validate(changedURL) }
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try binding.validate(f.target)
    #expect(throws: ExportSavePanelBindingError.targetChanged) {
        try binding.complete(response: .OK, selectedURL: changedURL)
    }
    let nonDirectory = f.source.appendingPathComponent("child.png")
    binding.filename("child.png", confirmed: true, displayedURL: nonDirectory)
    #expect(throws: ExportSavePanelBindingError.lookupFailed(ENOTDIR)) { try binding.validate(nonDirectory) }
    let missingParent = f.folder.appendingPathComponent("missing-folder/child.png")
    binding.filename("child.png", confirmed: true, displayedURL: missingParent)
    #expect(throws: ExportSavePanelBindingError.lookupFailed(ENOENT)) { try binding.validate(missingParent) }
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try binding.validate(f.target)
    #expect(try binding.complete(response: .OK, selectedURL: f.target)?.intent == (try ExportWriteIntent.replacing(f.target)))
}

@Test @MainActor func issue1060FileAppearingAfterNewNameCannotBecomeConfirmedReplacement() throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let new = f.folder.appendingPathComponent("new.png")
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("new.png", confirmed: true, displayedURL: new)
    try Data("late-arrival".utf8).write(to: new)
    #expect(throws: ExportSavePanelBindingError.targetChanged) { try binding.validate(new) }
    #expect(try Data(contentsOf: new) == Data("late-arrival".utf8))
    binding.filename("new.png", confirmed: true, displayedURL: new)
    try binding.validate(new)
    #expect(try binding.complete(response: .OK, selectedURL: new)?.intent == (try ExportWriteIntent.replacing(new)))
}

@Test @MainActor func issue1060SameNameRetryWithinPanelBindsSecondInode() throws {
    let f = try issue1060Fixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let binding = ExportSavePanelBinding(source: f.source)
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    let oldIntent = try ExportWriteIntent.replacing(f.target)
    // The native Replace was canceled: no URL validation or primary completion followed.
    let held = f.folder.appendingPathComponent("held.png")
    try FileManager.default.moveItem(at: f.target, to: held)
    try Data("second-inode".utf8).write(to: f.target)
    binding.filename("existing.png", confirmed: true, displayedURL: f.target)
    try binding.validate(f.target)
    let selected = try #require(try binding.complete(response: .OK, selectedURL: f.target))
    #expect(selected.intent != oldIntent)
    #expect(selected.intent == (try ExportWriteIntent.replacing(f.target)))
    #expect(try Data(contentsOf: held) == Data("existing-1060".utf8))
    #expect(try Data(contentsOf: f.target) == Data("second-inode".utf8))
}
}
