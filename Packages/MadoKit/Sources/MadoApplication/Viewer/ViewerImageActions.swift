import MadoCore

extension ViewerSession {
    public func cancelImageOpening() { supersedePendingInput(); endFolderScan(); closeImage() }
    /// A load that ended as cancelled without the user is cleaned up like Cancel, but is no choice: an open the user
    /// chose meanwhile stays (#1239).
    public func dismissCancelledImageFailure(_ error: any Error) -> Bool {
        guard (error as? ImageLoadError)?.kind == .cancelled || error is CancellationError else { return false }
        endFolderScan(); closeImage()
        return true
    }
}
