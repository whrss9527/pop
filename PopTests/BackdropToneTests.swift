import XCTest
@testable import Pop

final class BackdropToneTests: XCTestCase {
    private func image(white: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: white, green: white, blue: white, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return context.makeImage()!
    }

    func testBlackIsDarkAndWhiteIsLight() throws {
        let black = try XCTUnwrap(BackdropTone.luminance(of: image(white: 0)))
        let white = try XCTUnwrap(BackdropTone.luminance(of: image(white: 1)))
        XCTAssertEqual(black, 0, accuracy: 0.01)
        XCTAssertEqual(white, 1, accuracy: 0.01)
        XCTAssertLessThan(black, BackdropTone.darkThreshold)
        XCTAssertGreaterThan(white, BackdropTone.darkThreshold)
    }

    func testDarkGrayCountsAsDark() throws {
        XCTAssertLessThan(try XCTUnwrap(BackdropTone.luminance(of: image(white: 0.3))), BackdropTone.darkThreshold)
    }
}
