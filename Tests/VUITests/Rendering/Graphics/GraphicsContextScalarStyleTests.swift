import Foundation
import XCTest
@testable import VUI

final class GraphicsContextScalarStyleTests: XCTestCase {
    private let kinds = ["Brightness", "Contrast", "Saturation", "HueRotation"]
    private let bits: [UInt32] = [
        0xff800000, 0xff7fffff, 0xc77ff000, 0xc77fe000, 0xc0000000, 0xbf800000,
        0x80800000, 0x80000001, 0x80000000, 0, 1, 0x00800000, 0x33000000,
        0x33800000, 0x3e800000, 0x3f000000, 0x3f7ffffe, 0x3f7fffff, 0x3f800000,
        0x3f800001, 0x3f800002, 0x40000000, 0x40c90fdb, 0x477fe000,
        0x477ff000, 0x7f7fffff, 0x7f800000, 0x7fc00000, 0xffc01234]

    private func filter(_ kind: Int, _ value: Double) -> GraphicsContext.Filter {
        switch kind {
        case 0: .brightness(value)
        case 1: .contrast(value)
        case 2: .saturation(value)
        default: .hueRotation(.radians(value))
        }
    }

    private func context() -> GraphicsContext {
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 24)
        return GraphicsContext(displayList: RBDisplayList(viewport: bounds),
            inputs: .init(sceneResources: SceneResources(), viewport: bounds,
                          contentScaleFactor: 1, resourceCommandQueue: nil),
            backend: nil, environment: .init())
    }

    func testFactoriesRetainScalarValuesUntilRecording() throws {
        let labels = ["brightness", "contrast", "saturate", "hueRotate"]
        let values: [Double] = [-.infinity, -.greatestFiniteMagnitude, -1, -0.0, 0,
            .leastNonzeroMagnitude, Double(1).nextUp, 1e12, .greatestFiniteMagnitude, .infinity, .nan]
        for kind in kinds.indices {
            for value in values {
                let child = try XCTUnwrap(Mirror(reflecting: filter(kind, value).style).children.first)
                XCTAssertEqual(child.label, labels[kind])
                if kind == 3 {
                    let angle = try XCTUnwrap(child.value as? Angle)
                    XCTAssertEqual(angle.radians.bitPattern, value.bitPattern)
                } else {
                    let amount = try XCTUnwrap(child.value as? Float)
                    XCTAssertEqual(amount.bitPattern, Float(value).bitPattern)
                }
            }
        }
    }

    func testTypedRecordingAndCopiesKeepScalarIdentity() throws {
        let receiving = VUI.CGAffineTransform(a: 0.75, b: 0.125, c: -0.25, d: 1.25, tx: 3, ty: -2)
        let captured = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for kind in kinds.indices {
            for input in bits {
                let value = Float(bitPattern: input)
                for options: GraphicsContext.FilterOptions in [[], .linearColor] {
                    var source = context()
                    source.transform = captured
                    source.addFilter(filter(kind, Double(value)), options: options)
                    let original = try XCTUnwrap(source.storage.state.pointee.style)
                    let expectedType = "ColorFilterStyle<VUI.RBColorStyle.\(kinds[kind])>"
                    XCTAssertTrue(String(reflecting: type(of: original)).hasSuffix(expectedType))
                    let expectedIdentity = value == (kind == 0 || kind == 3 ? 0 : 1)
                    XCTAssertEqual(original.isIdentityColorFilter, expectedIdentity,
                                   "\(kinds[kind]) bits=\(input)")
                    let originalFunction = try XCTUnwrap(original.colorMatrixFunction)
                    XCTAssertTrue(String(reflecting: type(of: originalFunction))
                        .hasSuffix("MatrixFn<VUI.RBColorStyle.\(kinds[kind])>"))
                    let builder = RBDisplayList.Builder()
                    let cache = RBDisplayList.CachedTransform(builder: builder, transform: receiving)
                    let copied = try XCTUnwrap(cache.transformStyle(original))
                    XCTAssertFalse(copied === original)
                    XCTAssertEqual(String(reflecting: type(of: copied)), String(reflecting: type(of: original)))
                    XCTAssertEqual(copied.isIdentityColorFilter, expectedIdentity)
                    XCTAssertEqual(copied.filterOptions, options)
                    XCTAssertEqual(copied.transform, captured.concatenating(receiving))
                    XCTAssertEqual(original.transform, captured)
                    XCTAssertTrue(cache.transformStyle(original) === copied)
                }
            }
        }
    }
}
