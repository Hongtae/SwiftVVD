import Foundation
import XCTest
import VUI


private struct PublicScaledMetricProbe {
    @ScaledMetric var implicit = 10.26
    @ScaledMetric(relativeTo: .caption) var explicit = 10.26
    @ScaledMetric var float: Float = 10.26
}

final class ScaledMetricTests: XCTestCase {
    func testOutsideViewUsesDefaultEnvironmentAndPixelRounding() {
        XCTAssertEqual(
            [10.13, 10.26, 10.5, -10.26, -10.5, 0].map {
                ScaledMetric<Double>(wrappedValue: $0).wrappedValue
            },
            [10, 10, 11, -10, -11, 0]
        )

        let values = PublicScaledMetricProbe()
        XCTAssertEqual(values.implicit, 10)
        XCTAssertEqual(values.explicit, 10)
        XCTAssertEqual(values.float, 10)
    }

    func testPixelLengthTracksDisplayScale() {
        var environment = EnvironmentValues()
        XCTAssertEqual(environment.pixelLength, 1)
        environment.displayScale = 2
        XCTAssertEqual(environment.pixelLength, 0.5)
        environment.displayScale = 3
        XCTAssertEqual(environment.pixelLength, 1 / 3, accuracy: 0.000_001)
        environment.displayScale = 4
        XCTAssertEqual(environment.pixelLength, 0.25)
    }
}
