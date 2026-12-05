// #1011 fix2 #5: the 1-argument whileCapturing lives in the test target only, so no helper code can start a Capture
// without admitting it. It admits the Capture as the helper's entry points do; with Quit pending it stops the test.
extension CaptureBarCollapseController {
    func whileCapturing<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        guard let admission = admitCapture() else {
            preconditionFailure("Quit is pending: no Capture is admitted")
        }
        return try await whileCapturing(admission, body)
    }
}
