import Foundation

/// The built-in sample the Baidu Test sends instead of the user's image (#1185, spec #1183).
enum BaiduTextRecognitionSample {
    static let text = "Mado OCR Test 123"
    static let png = Data()  // Stub-For: i1185-WI-2
}
