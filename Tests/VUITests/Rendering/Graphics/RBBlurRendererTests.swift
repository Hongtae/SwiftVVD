import Foundation
import XCTest
@testable import VUI

final class RBBlurRendererTests: XCTestCase {
    func testCapturedAxisStatesAndKernelCache() throws {
        // The fixed limiting kernel is returned without replacing the cache.
        let controls: [(Float, UInt32, UInt32, [SIMD2<Int>])] = [
            (1, 0x3f7fbe77, 0x3f7fbe77, [SIMD2(11, 17), SIMD2(30, 29)]),
            (2, 0x407fef9e, 0x407fef9e, [SIMD2(15, 19), SIMD2(15, 20),
                SIMD2(17, 19), SIMD2(17, 20), SIMD2(21, 18), SIMD2(21, 29),
                SIMD2(31, 32), SIMD2(33, 33), SIMD2(35, 33), SIMD2(57, 54)]),
            (4, 0x417ffbe7, 0x417ffbe7, [SIMD2(21, 26), SIMD2(28, 33),
                SIMD2(28, 35), SIMD2(31, 33), SIMD2(31, 35), SIMD2(35, 33),
                SIMD2(39, 31), SIMD2(58, 60), SIMD2(63, 62), SIMD2(66, 62)]),
            (5.25, 0xbf800000, 0x41dc8000, [SIMD2(28, 34), SIMD2(47, 45)])
        ]
        for (radius, marker, emittedVariance, sizes) in controls {
            for size in sizes {
                let renderer = RBFilter.BlurRenderer(radii: SIMD2(repeating: radius), size: size)
                XCTAssertEqual(renderer.variance, SIMD2(repeating: radius * radius))
                XCTAssertEqual(renderer.varianceLimit, 27.5625)
                XCTAssertEqual(renderer.remaining, 1)
                XCTAssertTrue(renderer.horizontal)
                XCTAssertEqual(renderer.kernel.variance, -1)
                for axis in 0..<2 {
                    let pass = try XCTUnwrap(renderer.nextPass())
                    XCTAssertEqual(pass.size, size)
                    XCTAssertEqual(pass.axis, axis)
                    XCTAssertEqual(pass.sampleScale, 1)
                    XCTAssertEqual(pass.resampling, 0)
                    XCTAssertEqual(pass.completes, axis == 1)
                    XCTAssertEqual(pass.kernel.variance.bitPattern, emittedVariance)
                    XCTAssertEqual(renderer.kernel.variance.bitPattern, marker)
                    XCTAssertEqual(renderer.remaining, 1 - axis)
                    XCTAssertEqual(renderer.horizontal, axis == 1)
                    XCTAssertEqual(renderer.sourceMinimum, .zero)
                    XCTAssertEqual(renderer.sourceMaximum, SIMD2(Float(size.x), Float(size.y)))
                    XCTAssertEqual(renderer.scale, SIMD2(repeating: 1))
                }
                XCTAssertNil(renderer.nextPass())
                XCTAssertNil(renderer.nextPass())
                XCTAssertEqual(renderer.remaining, 0)
            }
        }
    }

    func testIndependentRegionsCanAdvanceInReverseOrder() throws {
        let first = RBFilter.BlurRenderer(radii: SIMD2(repeating: 2), size: SIMD2(33, 33))
        let second = RBFilter.BlurRenderer(radii: SIMD2(repeating: 1), size: SIMD2(15, 20))
        let entries = [first, second]
        for axis in 0..<2 {
            for renderer in entries.reversed() {
                let pass = try XCTUnwrap(renderer.nextPass())
                XCTAssertEqual(pass.axis, axis)
                XCTAssertEqual(pass.completes, axis == 1)
            }
            XCTAssertEqual(first.kernel.variance.bitPattern, 0x407fef9e)
            XCTAssertEqual(second.kernel.variance.bitPattern, 0x3f7fbe77)
        }
        XCTAssertTrue(entries[0] === first)
        XCTAssertTrue(entries[1] === second)
        XCTAssertNil(first.nextPass())
        XCTAssertNil(second.nextPass())
    }

    func testRemainingCountAdvancesOnlyAfterBothAxes() throws {
        let renderer = RBFilter.BlurRenderer(radii: SIMD2(repeating: 6), size: SIMD2(33, 35))
        XCTAssertEqual(renderer.remaining, 2)
        for (axis, remaining, completes) in [(0, 2, false), (1, 1, false),
                                            (0, 1, false), (1, 0, true)] {
            let pass = try XCTUnwrap(renderer.nextPass())
            XCTAssertEqual(pass.axis, axis)
            XCTAssertEqual(renderer.remaining, remaining)
            XCTAssertEqual(pass.completes, completes)
            XCTAssertEqual(pass.size, SIMD2(33, 35))
        }
        XCTAssertNil(renderer.nextPass())
    }

    func testLegacyResamplingFinishesAtOriginalExtent() throws {
        // These preserve the existing adapter's reduction contract. They do
        // not admit other multipass renderer or RenderGroup configurations.
        for (radius, reducedSize, divisor, resampling) in [
            (Float(8), SIMD2(17, 18), Float(2), UInt32(1)),
            (Float(15), SIMD2(9, 9), Float(4), UInt32(2))
        ] {
            let renderer = RBFilter.BlurRenderer(radii: SIMD2(repeating: radius), size: SIMD2(33, 35))
            let reduction = try XCTUnwrap(renderer.nextPass())
            XCTAssertEqual(reduction.size, reducedSize)
            XCTAssertEqual(reduction.sampleScale, divisor)
            XCTAssertEqual(reduction.resampling, resampling)
            XCTAssertEqual(reduction.kernel.variance, -1)
            XCTAssertFalse(reduction.completes)
            for axis in 0..<2 {
                let pass = try XCTUnwrap(renderer.nextPass())
                XCTAssertEqual(pass.size, reducedSize)
                XCTAssertEqual(pass.axis, axis)
                XCTAssertFalse(pass.completes)
            }
            XCTAssertEqual(renderer.remaining, 0)
            let resolve = try XCTUnwrap(renderer.nextPass())
            XCTAssertEqual(resolve.size, SIMD2(33, 35))
            XCTAssertEqual(resolve.sampleScale, 1 / divisor)
            XCTAssertEqual(resolve.resampling, 1)
            XCTAssertTrue(resolve.completes)
            XCTAssertNil(renderer.nextPass())
        }
    }
}
