import Foundation
import XCTest
@testable import VUI

final class RBContentsMoveTests: XCTestCase {
    private func makeContext(bounds: CGRect = RBRect.infinite.cgRect) -> GraphicsContext {
        let list = RBDisplayList(viewport: bounds)
        var environment = EnvironmentValues()
        environment.locale = Locale(identifier: "en_US")
        return GraphicsContext(recording: list, environment: environment,
            inputs: .init(sceneResources: SceneResources(), viewport: bounds,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    func testMovingContentsResetsOnlyTheBorrowedRootState() throws {
        let unbounded = RBRect.infinite.cgRect
        for scenario in 0..<7 {
            var context = makeContext()
            let alias: GraphicsContext? = scenario == 6 ? context : nil
            let list = try XCTUnwrap(context.recording)
            if scenario > 0 && scenario != 4 {
                context.opacity = 0.375
                context.blendMode = .multiply
                context.environment.locale = Locale(identifier: "ko_KR")
                context.translateBy(x: 3, y: 4)
                if scenario == 1 || scenario == 3 || scenario == 6 {
                    context.clip(to: Path(CGRect(x: 1, y: 2, width: 8, height: 6)))
                }
                if scenario == 1 || scenario == 2 || scenario == 6 {
                    context.addFilter(.blur(radius: 2))
                }
            }
            if scenario < 2 {
                context.fill(Path(CGRect(x: 2, y: 3, width: 5, height: 4)), with: .color(.red))
            }
            let sourceTransform = context.transform
            let sourceBounds = context.clipBoundingRect
            let sourceStyle = context.storage.state.pointee.style
            let sourceClip = context.storage.state.pointee.clip
            let opacity = context.opacity
            let blend = context.blendMode
            let locale = context.environment.locale
            let first = list.moveContents()

            XCTAssertTrue(list.isEmpty, "case \(scenario)")
            XCTAssertNil(list.drawingState.pointee.style)
            XCTAssertNil(list.drawingState.pointee.clip)
            XCTAssertEqual(list.drawingState.pointee.layerIdentifier, 1)
            XCTAssertEqual(list.drawingState.pointee.transform, .identity)
            XCTAssertEqual(context.opacity, opacity)
            XCTAssertEqual(context.blendMode, blend)
            XCTAssertEqual(context.environment.locale, locale)
            if scenario == 6 {
                XCTAssertTrue(context.storage.ownsState)
                XCTAssertEqual(context.transform, sourceTransform)
                XCTAssertEqual(context.clipBoundingRect, sourceBounds)
                XCTAssertTrue(context.storage.state.pointee.style === sourceStyle)
                XCTAssertTrue(context.storage.state.pointee.clip === sourceClip)
            } else {
                XCTAssertFalse(context.storage.ownsState)
                XCTAssertEqual(context.transform, .identity)
                XCTAssertEqual(context.clipBoundingRect, unbounded)
                XCTAssertTrue(context.filters.isEmpty)
                XCTAssertTrue(context.recordedClips.isEmpty)
            }
            context.fill(Path(CGRect(x: 2, y: 3, width: 5, height: 4)), with: .color(.blue))
            let second = list.moveContents()
            let secondItem = try XCTUnwrap(second.items.first)
            XCTAssertEqual(secondItem.state.transform, scenario == 6 ? sourceTransform : .identity)
            XCTAssertEqual(secondItem.state.opacity, opacity)
            XCTAssertEqual(secondItem.state.blendMode, blend)
            XCTAssertTrue(secondItem.style === (scenario == 6 ? sourceStyle : nil))
            if scenario == 1 {
                let retained = try XCTUnwrap(first.items.first)
                XCTAssertEqual(retained.state.transform, sourceTransform)
                XCTAssertTrue(retained.style === sourceStyle)
                XCTAssertFalse(retained.state.filters.isEmpty)
            }
            withExtendedLifetime((context, alias, first, second)) {}
        }
    }

    func testFiniteViewportClipAdaptersAreClearedWhenMovingContents() throws {
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 24)
        var context = makeContext(bounds: bounds)
        let list = try XCTUnwrap(context.recording)
        context.translateBy(x: 3, y: 4)
        context.clip(to: Path(CGRect(x: 1, y: 2, width: 8, height: 6)))
        context.storage.state.pointee.maskCoverageRect = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        context.storage.state.pointee.clipScissorRect = CGRect(x: 1, y: 2, width: 8, height: 6)
        context.fill(Path(CGRect(x: 2, y: 3, width: 5, height: 4)), with: .color(.red))
        let first = list.moveContents()
        XCTAssertEqual(context.clipBoundingRect, bounds)
        XCTAssertNil(context.storage.state.pointee.maskCoverageRect)
        XCTAssertNil(context.storage.state.pointee.clipScissorRect)
        XCTAssertEqual(first.items.count, 1)
        XCTAssertEqual(first.items[0].state.transform, CGAffineTransform(translationX: 3, y: 4))
        XCTAssertFalse(first.items[0].state.clips.isEmpty)
    }
}
