import Foundation
import XCTest
@testable import VUI

final class RBCustomStrokeSourceTests: XCTestCase {
    private typealias StrokeItem = RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func curve() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 3, y: 4))
        path.addCurve(to: CGPoint(x: 21, y: 20), control1: CGPoint(x: 22, y: 1),
                      control2: CGPoint(x: 1, y: 23))
        return path
    }

    private func shader() -> Shader {
        // Recording does not compile or require a graphics device.
        Shader(function: ShaderFunction(library: ShaderLibrary(data: Data()), name: "source"),
               arguments: [.float4(0.375, 0.375, 0.375, 0.75)])
    }

    func testPrimitiveStorageKeepsTheSelectedStrokeAndRoundedPrimitiveOwners() throws {
        for rounded in [false, true] {
            let list = RBDisplayList(viewport: viewport)
            var drawing = context(list)
            drawing.clip(to: Path(viewport), style: .init(antialiased: false))
            let rect = CGRect(x: 4, y: 5, width: 16, height: 14)
            let path = rounded ? Path(roundedRect: rect, cornerRadius: 3) : Path(ellipseIn: rect)
            drawing.stroke(path, with: .shader(shader()), style: .init(lineWidth: 3))
            let contents = list.moveContents()
            if rounded {
                let source = try XCTUnwrap(contents.singleItem as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Custom>)
                XCTAssertEqual(source.coverage.kind, 4)
                XCTAssertEqual(source.coverage.mode, 1)
                XCTAssertEqual(source.coverage.rect, RBRect(rect))
                XCTAssertEqual(source.coverage.cornerRadii, SIMD4(repeating: Float(Double(Float(1.275))*3)))
                XCTAssertEqual(source.coverage.strokeWidth, 3)
            } else {
                let source = try XCTUnwrap(contents.singleItem as? StrokeItem)
                weak var owner = source.coverage.path.path.context
                XCTAssertTrue(owner is RBPath.SingleElementPath<RBPath.EllipseArgs>.Info)
                XCTAssertEqual(source.coverage.path.width, 3)
                XCTAssertEqual(source.coverage.mode, 1)
                XCTAssertNil(source.coverage.path.transform)
                let receiver = RBDisplayList.Builder()
                receiver.setProfile(.init(rawValue: 2))
                let copy = try XCTUnwrap(source.copy(using: receiver) as? StrokeItem)
                XCTAssertTrue(copy.coverage.path.path.context === owner)
                source.destroy()
                XCTAssertNotNil(owner)
                XCTAssertEqual(copy.bounds(flags: []), RBRect(rect.insetBy(dx: -1.5, dy: -1.5)))
                copy.destroy()
                // The live shared source is an independent context owner.
                XCTAssertNotNil(owner)
                drawing.fill(Path(rect), with: .color(.clear))
                XCTAssertNil(owner)
                withExtendedLifetime(receiver) {}
            }
            withExtendedLifetime(contents) {}
        }
    }

    func testPublicCurvesRecordStrokeAndCopyItsInitializedOwners() throws {
        for dashed in [false, true] {
            let list = RBDisplayList(viewport: viewport)
            var drawing = context(list)
            drawing.stroke(curve(), with: .shader(shader()), style: .init(
                lineWidth: 3, dash: dashed ? [2, 3] : [], dashPhase: dashed ? 1 : 0))
            let contents = list.moveContents()
            let source = try XCTUnwrap(contents.singleItem as? StrokeItem)
            XCTAssertEqual(source.headerFlags, 0)
            XCTAssertEqual(source.alpha, 1)
            XCTAssertEqual(source.transform, .identity)
            XCTAssertEqual(source.fill.transform, .identity)
            XCTAssertEqual(source.fill.bounds, RBRect(.zero))
            XCTAssertEqual(source.fill.flags, 0)
            XCTAssertNil(source.coverage.path.transform)
            XCTAssertEqual(source.coverage.path.width, 3)
            XCTAssertEqual(source.coverage.path.phase, dashed ? 1 : 0)
            XCTAssertEqual(Array(source.coverage.path.dash), dashed ? [2, 3] : [])
            XCTAssertEqual(source.coverage.mode, 0)
            XCTAssertEqual(source.coverage.flags, 15)
            XCTAssertEqual(source.coverage.miterLimit, 10)
            _ = source.bounds(flags: [])
            for profile: UInt8 in [0, 1, 2] {
                let receiver = RBDisplayList.Builder()
                receiver.setProfile(.init(rawValue: profile))
                let copy = try XCTUnwrap(source.copy(using: receiver) as? StrokeItem)
                XCTAssertFalse(copy === source)
                XCTAssertEqual(copy.headerFlags, profile == 0 ? 0 : 0x80)
                XCTAssertEqual(source.headerFlags, 0)
                XCTAssertTrue(copy.fill.closure === source.fill.closure)
                XCTAssertEqual(copy.fill.transform, source.fill.transform)
                XCTAssertEqual(copy.fill.bounds, source.fill.bounds)
                XCTAssertEqual(copy.fill.flags, source.fill.flags)
                XCTAssertEqual(copy.transform, source.transform)
                XCTAssertTrue(copy.coverage.path.path.context === source.coverage.path.path.context)
                XCTAssertNil(copy.coverage.path.transform)
                XCTAssertEqual(copy.coverage.cachedBounds, source.coverage.cachedBounds)
                XCTAssertEqual(Array(copy.coverage.path.dash), Array(source.coverage.path.dash))
                if dashed { XCTAssertNotEqual(copy.coverage.path.dash.baseAddress, source.coverage.path.dash.baseAddress) }
                copy.recording = nil
                XCTAssertNotNil(source.recording)
                withExtendedLifetime(receiver) {}
            }
            withExtendedLifetime(contents) {}
        }
    }

    func testPublicLineSourceSimplifiesWithoutSelectingANewModeAfterPruning() throws {
        for scene in 0..<6 {
            let list = RBDisplayList(viewport: viewport)
            var drawing = context(list)
            drawing.fill(Path(viewport), with: .color(.white), style: .init(antialiased: scene == 4))
            if [1, 2, 3, 5].contains(scene) {
                let dx: CGFloat = scene == 5 ? 0 : -40
                var clip = Path()
                clip.move(to: CGPoint(x: 3 + dx, y: 3))
                clip.addLine(to: CGPoint(x: 18 + dx, y: 4))
                clip.addLine(to: CGPoint(x: 6 + dx, y: 19))
                clip.closeSubpath()
                drawing.clip(to: clip, style: .init(antialiased: scene != 1),
                             options: scene == 3 ? [] : .inverse)
            }
            var line = Path()
            line.move(to: CGPoint(x: 1.75, y: 12))
            line.addLine(to: CGPoint(x: 22.25, y: 12))
            drawing.stroke(line, with: .shader(shader()), style: .init(lineWidth: 6, lineCap: .round))
            let contents = list.moveContents()
            let source = try XCTUnwrap(contents.rootLayer?.items.last as? StrokeItem)
            let mode: UInt8 = scene < 2 ? 1 : 0
            XCTAssertEqual(source.coverage.mode, mode)
            XCTAssertEqual(source.headerFlags, 0)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let copy = try XCTUnwrap(source.copy(using: receiver) as?
                RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Custom>)
            XCTAssertEqual(copy.coverage.kind, 7)
            XCTAssertEqual(copy.coverage.mode, mode)
            XCTAssertEqual(copy.coverage.rect, RBRect(CGRect(x: 1.75, y: 12, width: 20.5, height: 0)))
            XCTAssertEqual(copy.coverage.strokeWidth, 6)
            XCTAssertEqual(copy.headerFlags, 0x80)
            XCTAssertTrue(copy.fill.closure === source.fill.closure)
            XCTAssertEqual(copy.fill.bounds, source.fill.bounds)
            withExtendedLifetime((contents, receiver)) {}
        }
    }

    func testStrokeSourceVisitorCopiesSeparatePaintBasisAndHeaderOperands() throws {
        let sourceHeap = RBHeap.Storage.make(inlineCapacity: 0)
        let receiver = RBDisplayList.Builder()
        receiver.setProfile(.init(rawValue: 2))
        var line = Path()
        line.move(to: CGPoint(x: 1.75, y: 12))
        line.addLine(to: CGPoint(x: 22.25, y: 12))
        guard case let .path(box) = line.storage else { return XCTFail("Expected a buffered line") }
        let path: RBCoverage.StrokeablePath = .init(path: RBPath(box), transform: nil,
            width: 6, phase: 0, dash: .init(start: nil, count: 0), heap: sourceHeap)
        let paint = RBFill.Custom(closure: shader().makeRBShader(in: .init()).closure,
                                 bounds: RBRect(.zero))
        let source = StrokeItem(coverage: .init(path: path, cap: .round, join: .miter,
                                               mode: 0, miterLimit: 10),
                                fill: paint, transform: .identity, clip: nil)
        let copy = try XCTUnwrap(source.copy(using: receiver) as?
            RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Custom>)
        XCTAssertEqual(copy.coverage.kind, 7)
        XCTAssertTrue(copy.fill.closure === source.fill.closure)
        XCTAssertEqual(copy.fill.transform, source.fill.transform)
        XCTAssertEqual(copy.fill.bounds, source.fill.bounds)
        XCTAssertEqual(copy.transform, source.transform)
        XCTAssertEqual(copy.alpha, source.alpha)
        XCTAssertEqual(copy.headerFlags, 0x80)
        XCTAssertEqual(source.headerFlags, 0)
        withExtendedLifetime((sourceHeap, receiver)) {}
    }

    func testCustomCurveClipRetainsItsTypedItemUntilPayloadRetirement() throws {
        for mode: UInt8 in [0, 1] {
            let list = RBDisplayList(viewport: viewport)
            var drawing = context(list)
            drawing.stroke(curve(), with: .shader(shader()), style: .init(
                lineWidth: 3, dash: [2, 3], dashPhase: 1))
            let contents = list.moveContents()
            let source = try XCTUnwrap(contents.singleItem as? StrokeItem)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let copy = try XCTUnwrap(source.copy(using: receiver) as? StrokeItem)
            XCTAssertTrue(copy.canMakeClip)
            let clip = try XCTUnwrap(copy.registeredClip(using: receiver, alpha: 1, mode: mode)
                as? RBDisplayList.ItemClip)
            XCTAssertTrue(clip.item === copy)
            XCTAssertEqual(clip.mode, mode)
            XCTAssertNotNil(copy.recording)
            XCTAssertNotNil(copy.coverage.path.path.context)
            guard case let .item(owner) = clip.command.contents else { return XCTFail("Expected ItemClip command owner") }
            XCTAssertTrue(owner === clip)
            weak var heap = receiver.heap
            var received = receiver.moveContents()
            withExtendedLifetime(received) {}
            received = nil
            XCTAssertNil(heap)
            XCTAssertTrue(clip.isRetired)
            XCTAssertNil(clip.item)
            XCTAssertNil(copy.recording)
            XCTAssertNil(copy.coverage.path.path.context)
            XCTAssertNotNil(source.recording)
            XCTAssertNotNil(source.coverage.path.path.context)
            withExtendedLifetime((contents, receiver)) {}
        }
    }
}
