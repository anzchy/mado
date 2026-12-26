import Foundation
import Testing
import MadoInfrastructure

// #1107 (ADR-0024): the Debug build's own check that Mado.app, and the Capture helper inside it, embed the text
// recognition service. The release build checks the same with check-package and check-entitlements. This reads the
// Mado.app that the same build placed beside this test bundle.

private final class BundleToken {}

private func builtApp() -> URL {
    Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Mado.app")
}

private let servicePaths = [
    "Contents/XPCServices/MadoTextRecognitionService.xpc",
    "Contents/Library/LoginItems/MadoCaptureHelper.app/Contents/XPCServices/MadoTextRecognitionService.xpc",
]

@Test(arguments: servicePaths)
func issue1107BuiltAppEmbedsTheTextRecognitionService(path: String) throws {
    let app = try #require(Bundle(url: builtApp()), "the build placed Mado.app beside the App tests")
    let service = try #require(Bundle(url: builtApp().appendingPathComponent(path)), "the service is embedded at \(path)")
    #expect(service.bundleIdentifier == TextRecognitionServiceName.bundled)
    #expect(service.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "XPC!")
    #expect(service.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "MadoTextRecognitionService")
    #expect(FileManager.default.isExecutableFile(atPath: service.bundleURL
        .appendingPathComponent("Contents/MacOS/MadoTextRecognitionService").path), "its executable is built")
    for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
        let version = service.object(forInfoDictionaryKey: key) as? String
        #expect(version != nil && version == app.object(forInfoDictionaryKey: key) as? String, "\(key) is the App's")
    }
    let serviceType = (service.object(forInfoDictionaryKey: "XPCService") as? [String: Any])?["ServiceType"] as? String
    #expect(serviceType == "Application", "one service instance per client process")
}
