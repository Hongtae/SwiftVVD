import XCTest
@testable import VUI

final class ResolvedGradientConstantColorTests: XCTestCase {
    func testEmptyGradientIsClearWithoutHeadroom() throws {
        let gradient = ResolvedGradient(
            stops: [], colorSpace: .perceptual, headroom: 4)
        let color = try XCTUnwrap(gradient.constantColor)
        XCTAssertEqual(color.base,
            Color.Resolved(red: 0, green: 0, blue: 0, opacity: 0))
        XCTAssertNil(color.headroom)
    }

    func testConstantStopsKeepTheirColorAndHeadroom() throws {
        let red = Color.Resolved(
            colorSpace: .sRGBLinear, red: 1, green: 0, blue: 0)
        let stops: [ResolvedGradient.Stop] = [
            .init(color: red, location: -1, interpolation: nil),
            .init(color: red, location: 2, interpolation: nil)
        ]
        for space in [ResolvedGradient.ColorSpace.device, .linear, .perceptual] {
            let gradient = ResolvedGradient(
                stops: stops, colorSpace: space, headroom: 4)
            XCTAssertEqual(gradient.constantColor,
                Color.ResolvedHDR(red, headroom: 4))
        }
    }

    func testConstantSelectionComparesEveryFloatComponentExactly() {
        let red = Color.Resolved(
            colorSpace: .sRGBLinear, red: 1, green: 0, blue: 0)
        func constant(_ other: Color.Resolved) -> Color.ResolvedHDR? {
            ResolvedGradient(stops: [
                .init(color: red, location: 0, interpolation: nil),
                .init(color: other, location: 1, interpolation: nil)
            ], colorSpace: .perceptual, headroom: nil).constantColor
        }
        var other = red
        other.linearRed = other.linearRed.nextDown
        XCTAssertNil(constant(other))
        other = red
        other.linearGreen = 0.25
        XCTAssertNil(constant(other))
        other = red
        other.opacity = 0.5
        XCTAssertNil(constant(other))
        other = red
        other.linearBlue = .nan
        XCTAssertNil(constant(other))
        other = red
        other.linearBlue = -0.0
        XCTAssertNotNil(constant(other))
    }
}
