import Foundation
import MadoApplication
import os

private let textRecognitionLogger = Logger(subsystem: "io.github.anzchy.mado", category: "text-recognition")

public extension OnDeviceTextRecognitionProvider {
    /// On-device Recognition as the App and the Capture helper build it (#1107, ADR-0024): in process first; after a
    /// `.recognitionFailed`, once more in the bundled service, which runs in its own process. Its two log lines are public and carry
    /// no text, image data, size or path.
    static func recoveringInFreshProcess() -> FreshProcessRetryingTextRecognition {
        recoveringInFreshProcess(inProcess: OnDeviceTextRecognitionProvider(),
                                 freshProcess: XPCFreshProcessTextRecognition())
    }

    internal static func recoveringInFreshProcess(inProcess: any OnDeviceTextRecognitionProviding,
                                                  freshProcess: any FreshProcessTextRecognising)
        -> FreshProcessRetryingTextRecognition {
        FreshProcessRetryingTextRecognition(inProcess: inProcess, freshProcess: freshProcess,
                                            log: { textRecognitionLogger.notice("\($0, privacy: .public)") })
    }
}
