import Foundation
import XCTest
@testable import VUI

final class RBShapePreparationTests: XCTestCase {
    private let rect = CGRect(x: 4, y: 5, width: 16, height: 14)

    func testRectanglePathRetainsComponentsBeyondPrimitiveRange() {
        let source = RBShape()
        let limit = CGFloat(32767)
        let finite = CGRect(x: -limit, y: 0, width: limit, height: 24)
        XCTAssertTrue(source.setPath(Path(finite), style: .init(), shapeDistance: .nan))
        guard case .primitive = source.data else { return XCTFail("Expected an inclusive limit") }

        for rect in [
            CGRect(x: -limit.nextUp, y: 0, width: 1, height: 2),
            CGRect(x: 0, y: limit.nextUp, width: 1, height: 2),
            CGRect(x: 0, y: 0, width: limit.nextUp, height: 24),
            CGRect(x: 0, y: 0, width: 32, height: limit.nextUp),
            CGRect(x: -5e24, y: 0, width: 1e25, height: 32)
        ] {
            let style = FillStyle(eoFill: true, antialiased: false)
            XCTAssertTrue(source.setPath(Path(rect), style: style, shapeDistance: .nan))
            guard case let .path(coverage) = source.data else { return XCTFail("Expected a retained path") }
            XCTAssertTrue(source.eoFill)
            XCTAssertEqual(coverage.rule, 1)
            XCTAssertEqual(coverage.mode, 1)
            XCTAssertTrue(source.setPath(Path(finite), style: .init(), shapeDistance: .nan))
            guard case let .primitive(kind, values, matrix) = coverage.path.singleCommand else {
                return XCTFail("Expected the original rectangle after replacing the source")
            }
            XCTAssertEqual(kind, 5)
            XCTAssertEqual(values, [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height])
            XCTAssertNil(matrix)
        }
    }

    func testOriginalRoundedGeometryAndEmptyModeAcrossSharedModes() throws {
        for antialiased in [false, true] {
            let source = RBShape()
            XCTAssertEqual(source.data?.type, 0)
            source.setPath(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                           style: .init(antialiased: antialiased), shapeDistance: .nan)
            for geometry in 0..<9 {
                let radius: CGFloat = geometry == 2 ? 20 : geometry == 3 ? 0 : geometry == 4 ? -2 : 3
                let width: CGFloat = geometry == 5 ? 20 : geometry == 7 ? 0 : geometry == 8 ? -1 : 3
                let path = Path(roundedRect: rect, cornerRadius: radius,
                                style: geometry == 1 ? .circular : .continuous)
                XCTAssertTrue(source.setStrokedPath(path, style: .init(lineWidth: width,
                    dash: geometry == 6 ? [2, 3] : [], dashPhase: geometry == 6 ? 1 : 0)))
                XCTAssertEqual(source.renderingMode, antialiased ? 0 : 1)
                if geometry == 6 {
                    XCTAssertEqual(source.data?.type, 3)
                    guard case let .stroke(value) = source.data else { return XCTFail("Missing retained Stroke") }
                    XCTAssertEqual(Array(value.path.dash), [2, 3])
                    XCTAssertEqual(value.mode, antialiased ? 0 : 1)
                    XCTAssertEqual(value.path.phase, 1)
                    continue
                }
                guard case let .primitive(value) = source.data else { return XCTFail("Missing Primitive") }
                XCTAssertEqual(source.data?.type, 1)
                XCTAssertEqual(value.mode, geometry >= 7 ? 1 : antialiased ? 0 : 1)
                XCTAssertEqual(value.aspect, 1)
                XCTAssertEqual(value.flags, 0)
                XCTAssertEqual(value.blurDistance, 0)
                XCTAssertEqual(value.strokeWidth, geometry >= 7 ? 0 : Float(width))
                if geometry >= 7 {
                    XCTAssertEqual(value.kind, 0)
                    XCTAssertEqual(value.rect, RBRect(.zero))
                    XCTAssertEqual(value.cornerRadii, .zero)
                } else {
                    let corner: Float = geometry == 1 ? 3 : geometry == 3 ? 0 : geometry == 4 ? -2
                        : Float(min(Double(radius), 7) * Double(Float(1.275)))
                    XCTAssertEqual(value.kind, geometry == 3 || geometry == 4 ? 2 : geometry == 1 ? 3 : 4)
                    XCTAssertEqual(value.rect, RBRect(rect))
                    XCTAssertEqual(value.cornerRadii, SIMD4(repeating: corner))
                }
            }
            // Unprepared source families keep their existing executor. They
            // must not be published as either type zero or an empty Primitive.
            XCTAssertFalse(source.setPath(Path(rect).strokedPath(.init(lineWidth: 3)),
                style: .init(), shapeDistance: .nan))
            XCTAssertNil(source.data)
        }
    }

    func testSourceReplacementRetainsHeapAndIndependentReceivingGeometry() throws {
        for count in [2, 80] {
            var source: RBShape? = RBShape()
            let itemHeap = RBHeap.Storage.make(inlineCapacity: 256)
            let frameHeap = RBHeap.Storage.make(inlineCapacity: 256)
            let pattern = Array(repeating: [CGFloat(2), CGFloat(3)], count: count / 2).flatMap { $0 }
            weak var context: AnyObject?
            var item: RBCoverage.Stroke<RBCoverage.StrokeablePath>
            do {
                XCTAssertTrue(source!.setStrokedPath(Path(roundedRect: rect, cornerRadius: 3),
                    style: .init(lineWidth: 3, dash: pattern, dashPhase: 1)))
                guard case let .stroke(value) = source!.data else { return XCTFail("Missing source Stroke") }
                context = value.path.path.context
                item = value.copy(in: itemHeap)
                XCTAssertNotEqual(item.path.dash.baseAddress, value.path.dash.baseAddress)
            }
            let entries = source!.heap.header.entryCount
            XCTAssertEqual(entries, count == 2 ? 0 : 1)
            source!.setPath(Path(CGRect(x: 32, y: 32, width: 2, height: 2)),
                            style: .init(antialiased: true), shapeDistance: .nan)
            XCTAssertEqual(source!.heap.header.entryCount, entries)
            guard case let .primitive(replacement) = source!.data else { return XCTFail("Missing replacement") }
            XCTAssertEqual(replacement.rect, RBRect(CGRect(x: 32, y: 32, width: 2, height: 2)))
            XCTAssertEqual(replacement.mode, 0)
            source = nil
            XCTAssertNotNil(context)
            XCTAssertEqual(Array(item.path.dash), pattern.map(Float.init))
            var frame = item.copy(in: frameHeap)
            XCTAssertTrue(frame.path.path.context === context)
            XCTAssertNotEqual(frame.path.dash.baseAddress, item.path.dash.baseAddress)
            item.destroy()
            XCTAssertEqual(Array(frame.path.dash), pattern.map(Float.init))
            frame.destroy()
            XCTAssertNil(context)
        }
    }

    func testWideRectangleUsesTheOriginalMaximumExtentAndFilledGeometry() throws {
        for antialiased in [false, true] {
            let source = RBShape()
            source.setRenderingMode(style: .init(antialiased: antialiased), shapeDistance: .nan)
            for (rect, width) in [
                (CGRect(x: 4, y: 5, width: 4, height: 4), CGFloat(6)),
                (CGRect(x: 4, y: 5, width: 16, height: 14), CGFloat(14)),
                (CGRect(x: 4, y: 5, width: 16, height: 14), CGFloat(16))
            ] {
                XCTAssertTrue(source.setStrokedPath(Path(rect), style: .init(lineWidth: width)))
                guard case let .primitive(value) = source.data else { return XCTFail("Missing rectangle") }
                let filled = width >= max(rect.width, rect.height)
                let expected = filled ? rect.insetBy(dx: width * -0.5, dy: width * -0.5) : rect
                XCTAssertEqual(value.rect, RBRect(expected))
                XCTAssertEqual(value.strokeWidth, filled ? 0 : Float(width))
                XCTAssertEqual(value.kind, 2)
                XCTAssertEqual(value.mode, antialiased ? 0 : 1)
                XCTAssertEqual(value.cornerRadii, .zero)
            }
        }
    }

    func testPublicPaintsSharePreparedGeometryAndKeepRecordedItemsAfterClipReplacement() throws {
        for paint in 0..<3 {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 24, height: 24))
            var drawing = GraphicsContext(recording: list, environment: .init(), inputs: .init(
                sceneResources: SceneResources(), viewport: CGRect(x: 0, y: 0, width: 24, height: 24),
                contentScaleFactor: 1, resourceCommandQueue: nil))
            drawing.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)), style: .init(antialiased: false))
            let shading: GraphicsContext.Shading
            switch paint {
            case 0: shading = .color(.red)
            case 1: shading = .linearGradient(Gradient(colors: [.red, .blue]), startPoint: .zero,
                                              endPoint: CGPoint(x: 24, y: 24))
            default:
                shading = .shader(Shader(function: ShaderFunction(library: ShaderLibrary(data: Data()), name: "source"),
                                         arguments: []))
            }
            drawing.stroke(Path(roundedRect: rect, cornerRadius: -2), with: shading, lineWidth: 3)
            guard case let .primitive(source) = drawing.storage.shared.shape.data else { return XCTFail("Missing source") }
            XCTAssertEqual(source.cornerRadii, SIMD4(repeating: -2))
            XCTAssertEqual(source.mode, 1)
            let contents = list.moveContents()
            let item = try XCTUnwrap(contents.singleItem)
            drawing.clip(to: Path(CGRect(x: 32, y: 32, width: 2, height: 2)),
                         style: .init(antialiased: true), options: .inverse)
            guard case let .primitive(replacement) = drawing.storage.shared.shape.data else { return XCTFail("Missing clip source") }
            XCTAssertEqual(replacement.mode, 0)
            XCTAssertEqual(replacement.strokeWidth, 0)
            let copied: RBCoverage.Primitive
            if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                copied = value.coverage
            } else if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> {
                copied = value.coverage
            } else if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> {
                copied = value.coverage
            } else { return XCTFail("Missing prepared Item") }
            XCTAssertEqual(copied, source)
            withExtendedLifetime(contents) {}
        }
    }
}
