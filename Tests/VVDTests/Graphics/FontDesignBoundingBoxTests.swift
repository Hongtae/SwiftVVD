import Foundation
import XCTest
import VVD

final class FontDesignBoundingBoxTests: XCTestCase {
    func testDesignBoundingBoxPreservesFaceUnitsAcrossSizeAndDPICopies() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let url = root.appendingPathComponent("Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
        let data = try Data(contentsOf: url)
        let expected = CGRect(x: -621, y: -508, width: 3421, height: 1575)
        for font in [try XCTUnwrap(Font(path: url.path)), try XCTUnwrap(Font(data: data))] {
            for size: CGFloat in [12, 31.375] {
                font.setPointSize(size, dpi: (96, 144))
                XCTAssertEqual(font.designBoundingBox, expected)
                let copy = try XCTUnwrap(font.copy(pointSize: 47))
                XCTAssertEqual(copy.designBoundingBox, expected)
            }
        }
    }
}
