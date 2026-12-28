import Testing
import MadoApplication

@Test(.timeLimit(.minutes(2))) func issue1253MissingHelperStateNeverStartsMado() {
    #expect(!CaptureCloudAvailability.shouldHandoff(nil))
    #expect(!CaptureCloudAvailability.shouldHandoff(.off))
    #expect(CaptureCloudAvailability.shouldHandoff(.ask))
    #expect(CaptureCloudAvailability.shouldHandoff(.allowed))
}
