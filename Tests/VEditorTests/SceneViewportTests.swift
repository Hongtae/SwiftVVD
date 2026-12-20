import Foundation
import Observation
import XCTest
@testable import VEditor
@testable import VUI
@testable import VVD

final class SceneViewportTests: XCTestCase {
    @MainActor
    func testMeasuredSceneRespondsToInputAndReplacesOnlyResizedTargets() async throws {
        let context = try await makeViewportDevice()
        let queue = try XCTUnwrap(context.renderQueue())
        var environment = EnvironmentValues()
        environment.graphicsDeviceContext = context
        let placement = GridPlacement()
        let controller = WindowController(
            content: GridPreview(placement: placement),
            environment: environment,
            scene: WindowKey(namespace: .app, sceneID: SceneID(SceneViewport.self))
        )
        controller.baseConfiguration.drawEveryFrames = false
        var bounds = CGRect(x: 0, y: 0, width: 480, height: 360)
        var tick: UInt64 = 0

        func image(in list: DisplayList) -> Texture? {
            for item in list.items {
                if case let .content(content) = item.value,
                   case let .image(value) = content.value, let texture = value.image.texture {
                    return texture
                }
            }
            for effect in list.effects {
                if let texture = image(in: effect.contents) { return texture }
            }
            return nil
        }

        func advance() -> Texture? {
            let inputs = GraphicsContext.DrawingInputs(sceneResources: controller.sceneResources,
                                                       viewport: bounds,
                                                       contentScaleFactor: 1,
                                                       resourceCommandQueue: queue)
            controller.updateFrame(tick: tick,
                                   delta: 1 / 60,
                                   date: controller.date.addingTimeInterval(1 / 60),
                                   contentSize: bounds.size,
                                   shouldDrawFrame: tick == 0) { request, draw in
                if case .resources = request {
                    draw(GraphicsContext(recording: RBDisplayList(viewport: bounds),
                                         environment: environment, inputs: inputs))
                }
            }
            tick += 1
            return controller.viewGraph.data.withCurrent {
                controller.viewGraph.rootDisplayList.flatMap { image(in: $0.value) }
            }
        }

        func waitForFrame(_ check: (Texture) -> Bool) async throws -> Texture {
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while ContinuousClock.now < deadline {
                if let texture = advance(), check(texture) { return texture }
                try await Task.sleep(for: .milliseconds(5))
            }
            return try XCTUnwrap(advance().flatMap { check($0) ? $0 : nil })
        }

        let initial = try await waitForFrame { $0.width == 480 }
        let revision = initial.revision
        XCTAssertTrue(initial.device as AnyObject === context.device as AnyObject)
        XCTAssertLessThan(initial.height, 360)
        for _ in 0..<10 {
            XCTAssertEqual(advance()?.revision, revision)
        }

        for (index, type) in [MouseEventType.buttonDown, .move, .buttonUp].enumerated() {
            let time = Double(index) + 1
            let event = VVD.MouseEvent(type: type, device: .genericMouse,
                                       deviceID: 0, buttonID: 1,
                                       location: CGPoint(x: index == 0 ? 150 : 255, y: 140),
                                       timestamp: time)
            controller.onMouseEvent(event: event, at: Time(seconds: time))
        }
        let moved = try await waitForFrame { $0.revision != revision }
        XCTAssertTrue(initial === moved)
        XCTAssertEqual(moved.revision, revision.nextRevision())

        bounds.size.width = 560
        let resized = try await waitForFrame { $0.width == 560 }
        XCTAssertFalse(initial === resized)
        XCTAssertEqual(resized.height, initial.height)
        XCTAssertEqual(initial.revision, revision.nextRevision())

        let before = resized.revision
        let pixels = try readViewport(resized, context: context)
        placement.offset = 1.5
        let translated = try await waitForFrame { $0.revision != before }
        XCTAssertTrue(resized === translated)
        XCTAssertEqual(translated.revision, before.nextRevision())
        XCTAssertNotEqual(try readViewport(translated, context: context), pixels)
        placement.offset = 0
        let restored = try await waitForFrame { $0.revision != before.nextRevision() }
        XCTAssertTrue(restored === translated)
        XCTAssertEqual(try readViewport(restored, context: context), pixels)
    }
}

@Observable
private final class GridPlacement {
    var offset = 0.0
}

private struct GridPreview: View {
    let placement: GridPlacement

    var body: some View {
        SceneViewport {
            GridRenderer(10, 10).translate(placement.offset, 0, 0)
        }
    }
}
