import XCTest
@testable import VUI

final class AffineTransformTests: XCTestCase {
    private func assertComponents(
        _ actual: [CGFloat], _ expected: [CGFloat],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (value, reference) in zip(actual, expected) {
            if reference.isNaN {
                XCTAssertTrue(value.isNaN, file: file, line: line)
            } else {
                XCTAssertEqual(
                    Double(value).bitPattern, Double(reference).bitPattern,
                    file: file, line: line)
            }
        }
    }

    private func components(_ rect: CGRect) -> [CGFloat] {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
    }

    private func components(_ transform: VUI.AffineTransform) -> [CGFloat] {
        [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
    }

    func testConcatenationRetainsFusedBasisAndTranslationResiduals() {
        let delta: CGFloat = 0x1p-27
        let lhs = VUI.AffineTransform(a: 1 + delta, b: -1, c: 0, d: 1,
                                      tx: 1 + delta, ty: -1)
        let rhs = VUI.AffineTransform(a: 1 - delta, b: 0, c: 1, d: 1, tx: 0, ty: 0)
        assertComponents(components(lhs.concatenating(rhs)),
                         [-0x1p-54, -1, 1, 1, -0x1p-54, -1])
    }

    func testScalingPreservesIndependentBasisSignsAndTranslation() {
        let translated = VUI.AffineTransform(translationX: 0.1, y: -8.3)
        assertComponents(components(translated.scaledBy(x: 1.25, y: -0.75)),
                         [1.25, 0, -0.0, -0.75, 0.1, -8.3])
        let mixed = VUI.AffineTransform(a: -.infinity, b: -0.0, c: 3, d: -4,
                                        tx: -0.0, ty: 2)
        assertComponents(components(mixed.scaledBy(x: -2, y: 0)),
                         [.infinity, 0, 0, -0.0, -0.0, 2])
        let scaled = mixed.scaledBy(x: 0, y: -1)
        assertComponents(components(scaled), [.nan, -0.0, -3, 4, -0.0, 2])
    }

    func testInversionUsesTheFusedDeterminantAndAnExactZeroCheck() {
        let delta: CGFloat = 0x1p-27
        let small = VUI.AffineTransform(a: 0x1p-53, b: 0, c: 0, d: 2, tx: 3, ty: 4)
        assertComponents(components(small.inverted()),
                         [0x1p53, -0.0, -0.0, 0.5, -3 * 0x1p53, -2])

        let cancelling = VUI.AffineTransform(a: 1 + delta, b: 1, c: 1, d: 1 - delta,
                                             tx: 0, ty: 0)
        assertComponents(components(cancelling.inverted()),
                         [-0x1p54 + 0x1p27, 0x1p54, 0x1p54, -0x1p54 - 0x1p27, 0, 0])

        let singular = VUI.AffineTransform(a: 1, b: 2, c: 2, d: 4, tx: 7, ty: -11)
        assertComponents(components(singular.inverted()), components(singular))
    }

    func testInverseTranslationRetainsFusedResidualAndSignedZeros() {
        let delta: CGFloat = 0x1p-27
        let affine = VUI.AffineTransform(a: 1, b: 0, c: 1 + delta, d: 1, tx: 1, ty: 1 - delta)
        assertComponents(components(affine.inverted()),
                         [1, -0.0, -1 - delta, 1, -0x1p-54, -1 + delta])
        assertComponents(components(VUI.AffineTransform.identity.inverted()),
                         [1, -0.0, -0.0, 1, 0, 0])
    }

    func testInverseEvaluatesAnUnorderedDeterminant() {
        let affine = VUI.AffineTransform(a: .nan, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        assertComponents(components(affine.inverted()), [.nan, .nan, .nan, .nan, .nan, .nan])
    }

    func testIdentityTransformPreservesNonSquareRectangleBounds() {
        let rect = CGRect(x: 2, y: 10, width: 3, height: 7)

        let transformed = rect.applying(VUI.AffineTransform.identity)

        XCTAssertEqual(transformed, rect)
    }

    func testSentinelRectanglesPreserveOriginalComponents() {
        let rectangles: [CGRect] = [
            .null, .infinite,
            CGRect(x: CGFloat.infinity, y: 3, width: 4, height: 5),
            CGRect(x: CGFloat.nan, y: CGFloat.infinity, width: 4, height: 5),
            CGRect(x: CGFloat.infinity, y: CGFloat.infinity,
                   width: CGFloat.nan, height: -5)
        ]
        let transforms: [VUI.AffineTransform] = [
            .identity,
            .init(translationX: 7, y: -11),
            .init(scaleX: 0, y: 0),
            .init(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0),
            .init(a: .nan, b: .nan, c: .nan, d: .nan, tx: .nan, ty: .nan),
            .init(a: .infinity, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        ]
        for rect in rectangles {
            for transform in transforms {
                assertComponents(
                    components(rect.applying(transform)), components(rect))
            }
        }
    }

    func testNullBlurBoundsSurvivePixelIntersection() {
        let viewport = CGRect(x: 0, y: 0, width: 640, height: 480)
        let clipToPixels = VUI.AffineTransform(
            a: 320, b: 0, c: 0, d: -240, tx: 320, ty: 240)
        let pixels = CGRect.null.applying(clipToPixels)
        XCTAssertTrue(pixels.isNull)
        // Avoid terminating the entire suite on a regressed non-Apple build.
        guard pixels.isNull else { return }
        XCTAssertTrue(pixels.integral.intersection(viewport).isNull)
    }

    func testReversedInfiniteExtentsAreTransformedAsOrdinaryRectangles() {
        let limit = CGFloat.greatestFiniteMagnitude
        let rectangles = [
            CGRect(x: limit / 2, y: limit / 2, width: -limit, height: -limit),
            CGRect(x: limit / 2, y: -limit / 2, width: -limit, height: limit)
        ]
        for rect in rectangles {
            let output = rect.applying(VUI.AffineTransform(scaleX: 0, y: 0))
            assertComponents(components(output), [0, 0, 0, 0])
        }
    }

    func testNonfiniteDiagonalCornersUseOrderedComparisons() {
        let rectangles: [CGRect] = [
            CGRect(x: 2, y: 3, width: CGFloat.nan, height: 5),
            CGRect(x: 2, y: 3,
                   width: CGFloat.infinity, height: CGFloat.infinity)
        ]
        for rect in rectangles {
            assertComponents(
                components(rect.applying(VUI.AffineTransform.identity)),
                [2, 3, 0, 0])
        }
        let nanOrigin = CGRect(x: CGFloat.nan, y: 3, width: 4, height: 5)
        assertComponents(
            components(nanOrigin.applying(VUI.AffineTransform.identity)),
            [.nan, .nan, .nan, .nan])
    }

    func testNegativeExtentsAreStandardizedBeforeTransformation() {
        let rect = CGRect(x: 2, y: 3, width: -4, height: -5)
        assertComponents(
            components(rect.applying(VUI.AffineTransform.identity)),
            [-2, -2, 4, 5])
        let shear = VUI.AffineTransform(
            a: 1, b: 0.5, c: -0.25, d: 1, tx: 7, ty: -11)
        assertComponents(components(rect.applying(shear)), [4.25, -14, 5.25, 7])
    }

    func testNonfinitePointsAndSizesDoNotHaveRectangleSentinels() {
        let inputs: [(CGFloat, CGFloat, [CGFloat])] = [
            (.infinity, 2, [.infinity, .nan]),
            (.infinity, .infinity, [.nan, .nan]),
            (.nan, 2, [.nan, .nan])
        ]
        for (x, y, expected) in inputs {
            let point = CGPoint(x: x, y: y)
                .applying(VUI.AffineTransform.identity)
            let size = CGSize(width: x, height: y)
                .applying(VUI.AffineTransform.identity)
            assertComponents([point.x, point.y], expected)
            assertComponents([size.width, size.height], expected)
        }
    }

    func testFusedApplicationAvoidsIntermediateOverflow() {
        let transform = VUI.AffineTransform(
            a: 1, b: 2, c: 2, d: 4, tx: 7, ty: -11)
        let point = CGPoint(
            x: CGFloat.greatestFiniteMagnitude, y: -CGFloat.infinity
        ).applying(transform)
        let size = CGSize(
            width: CGFloat.greatestFiniteMagnitude, height: -CGFloat.infinity
        ).applying(transform)
        assertComponents([point.x, point.y], [-.infinity, -.infinity])
        assertComponents([size.width, size.height], [-.infinity, -.infinity])
    }

    func testFusedApplicationPreservesCancellationResidual() {
        let transform = VUI.AffineTransform(
            a: CGFloat(Double(bitPattern: 0x3fe6_a09e_667f_3bcd)),
            b: CGFloat(Double(bitPattern: 0x3fe6_a09e_667f_3bcc)),
            c: -CGFloat(Double(bitPattern: 0x3fe6_a09e_667f_3bcc)),
            d: CGFloat(Double(bitPattern: 0x3fe6_a09e_667f_3bcd)),
            tx: 0, ty: 0)
        let expected = [
            CGFloat(Double(bitPattern: 0xbcb8_0000_0000_0000)),
            CGFloat(Double(bitPattern: 0xc010_f876_ccdf_6cda))
        ]
        let point = CGPoint(x: -3, y: -3).applying(transform)
        let size = CGSize(width: -3, height: -3).applying(transform)
        assertComponents([point.x, point.y], expected)
        assertComponents([size.width, size.height], expected)
    }
}
