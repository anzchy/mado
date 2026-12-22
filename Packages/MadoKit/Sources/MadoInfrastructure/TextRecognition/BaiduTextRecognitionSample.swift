import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// The built-in sample the Baidu Test sends instead of the user's image (#1185, spec #1183 「Built-in sample」): one
/// line of plain ASCII words drawn here, large and black on white, so Baidu reads at least one word whenever the
/// keys and the service work. It holds no user data and is far below Baidu's upload limits, so it is never resized.
enum BaiduTextRecognitionSample {
    static let text = "Mado OCR Test 123"

    /// Rendered once; every Test sends the same bytes.
    static let png: Data = render()

    private static let width = 640, height = 160

    private static func render() -> Data {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return Data() }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 56, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)]
            as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return Data() }
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        // Centred on the typographic box (baseline + descent … ascent).
        context.textPosition = CGPoint(x: (CGFloat(width) - textWidth) / 2,
                                       y: (CGFloat(height) - ascent - descent) / 2 + descent)
        CTLineDraw(line, context)
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }
}
