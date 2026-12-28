import Foundation
import Testing

@Test func issue1253AboutCatalogDisclosesCaptureUploadInBothLanguages() throws {
    let english = try captureCatalog("en")
    let chinese = try captureCatalog("zh-Hans")
    let about = english.keys.first { $0.hasPrefix("A macOS image viewer for files on your disk. Mado collects no data.") }
    let key = try #require(about)
    #expect(english[key]?.contains("Capture Bar") == true)
    #expect(english[key]?.contains("asks once more") == true)
    #expect(chinese[key]?.contains("截图工具条") == true)
    #expect(chinese[key]?.contains("再告知一次") == true)
}
