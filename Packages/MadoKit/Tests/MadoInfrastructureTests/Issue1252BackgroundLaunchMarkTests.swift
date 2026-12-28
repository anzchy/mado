import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

@Test(.timeLimit(.minutes(2))) func issue1252Fix2LaunchMarkIsFreshOneShotAndIndependentOfRequest() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-launch-\(UUID())", isDirectory: true)
    let mark = FileCaptureBackgroundLaunchMark(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(FileCaptureBackgroundLaunchMark.shared(container: nil) == nil)
    #expect(FileCaptureBackgroundLaunchMark.shared(container: directory) != nil)
    #expect(!CaptureBackgroundLaunch.shouldDeferViewer(tableHandoff: false, mark: mark, now: now))
    #expect(mark.write(now: now))
    #expect(CaptureBackgroundLaunch.shouldDeferViewer(tableHandoff: false, mark: mark, now: now.addingTimeInterval(1)))
    #expect(!CaptureBackgroundLaunch.shouldDeferViewer(tableHandoff: false, mark: mark, now: now.addingTimeInterval(1)))
    #expect(mark.write(now: now))
    #expect(!CaptureBackgroundLaunch.shouldDeferViewer(tableHandoff: false, mark: mark, now: now.addingTimeInterval(61)))
    #expect(mark.write(now: now))
    mark.clear()
    #expect(!mark.take(now: now))
    #expect(CaptureBackgroundLaunch.shouldDeferViewer(tableHandoff: true, mark: mark, now: now))
}
