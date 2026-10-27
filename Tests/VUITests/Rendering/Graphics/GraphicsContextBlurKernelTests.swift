import Foundation
import XCTest
@testable import VUI

final class GraphicsContextBlurKernelTests: XCTestCase {
    func testPassCountClampsBeforeConvertingLargeVariance() {
        let size = SIMD2<Int>(32, 32)
        let overflowed = RBFilter.BlurRenderer(
            radii: SIMD2(repeating: Float.greatestFiniteMagnitude), size: size)
        XCTAssertEqual(overflowed.remaining, 32)
        for _ in 0..<66 { XCTAssertNotNil(overflowed.nextPass()) }
        XCTAssertNil(overflowed.nextPass(), "Nonfinite legacy input must finish its bounded schedule")
        XCTAssertEqual(
            RBFilter.BlurRenderer(radii: SIMD2(Float.nan, 6), size: size)
                .remaining, 2)
        XCTAssertEqual(
            RBFilter.BlurRenderer(
                radii: SIMD2(repeating: Float.nan), size: size
            ).remaining, 1)
    }

    func testCapturedNarrowKernelsPreserveFloatBits() {
        for expected in capturedKernels {
            var cache = RBFilter.NarrowBlurKernel()
            let kernel = cache.get(Float(bitPattern: expected[0]))
            let actual =
                [kernel.variance.bitPattern]
                + (0..<8).map { kernel.weights[$0].bitPattern }
                + (0..<8).map { kernel.offsets[$0].bitPattern } + [
                    kernel.width, kernel.kind
                ]
            XCTAssertEqual(actual, expected, "Variance \(kernel.variance)")
            XCTAssertEqual(cache.get(kernel.variance).weights, kernel.weights)
        }
    }
}

private let capturedKernels: [[UInt32]] = [
    [
        0x3f7fbe77, 0x3ee22358, 0x3d6ee53c, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0,
        0x3f0c4a99, 0x4004d7fd, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x7, 0x4
    ],
    [
        0x407fef9e, 0x3e8d3f32, 0x3e3e3110, 0x3d12680c, 0x3b2da22d, 0x0, 0x0,
        0x0, 0x0, 0x3f23697c, 0x40164f9f, 0x4087d74f, 0x40c54343, 0x0, 0x0, 0x0,
        0x0, 0xf, 0x5
    ],
    [
        0x3d7be76d, 0x3f000000, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x3a1a55cb,
        0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x7, 0x4
    ],
    [
        0x3e7ef9db, 0x3f000000, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x3e58c02b,
        0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x7, 0x4
    ],
    [
        0x41440000, 0x3e3a8e8d, 0x3e33f993, 0x3dcda317, 0x3d2a9952, 0x0, 0x0,
        0x0, 0x0, 0x3f28543f, 0x401cbef8, 0x408d1805, 0x40cbda1b, 0x0, 0x0, 0x0,
        0x0, 0xf, 0x5
    ],
    [
        0x417ffbe7, 0x3e1809ef, 0x3e273d7c, 0x3dd96d0a, 0x3d5cfc57, 0x3caf935d,
        0x3bda11db, 0x0, 0x0, 0x3f28e12f, 0x401d8142, 0x408dc3bb, 0x40cccb35,
        0x4105ec69, 0x41257716, 0x0, 0x0, 0x17, 0x6
    ],
    [
        0x41dc8000, 0x3e0097c0, 0x3e0ae3bd, 0x3dd7f960, 0x3d916d46, 0x3d299c70,
        0x3cab50a0, 0x0, 0x0, 0x3f29a1ae, 0x401e8cbc, 0x408eb260, 0x40ce1f40,
        0x4106c6b0, 0x41267e8e, 0x0, 0x0, 0x17, 0x6
    ],
    [
        0x41d65df4, 0x3e013baa, 0x3e0c5716, 0x3dd8adc3, 0x3d904665, 0x3d25b704,
        0x3ca42b55, 0x0, 0x0, 0x3f299a14, 0x401e8221, 0x408ea8df, 0x40ce11a1,
        0x4106bddf, 0x412673cd, 0x0, 0x0, 0x17, 0x6
    ]
]
