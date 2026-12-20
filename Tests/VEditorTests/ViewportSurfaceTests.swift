import Foundation
import Observation
import Synchronization
import XCTest
import VVD
@testable import VEditor

final class ViewportSurfaceTests: XCTestCase {
    @MainActor
    func testOnlyReplacementInvalidatesObservedImage() async throws {
        let context = try await makeViewportDevice()
        let surface = ViewportSurface(context: context)
        let grid = ViewportGroup { GridRenderer(10, 10) }
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 320, height: 240),
                                             displayScale: 1))
        var camera = ViewportCamera()
        let notifications = Mutex(0)
        func observe() {
            withObservationTracking {
                _ = surface.output
            } onChange: {
                notifications.withLock { $0 += 1 }
            }
        }
        enum WaitError: Error {
            case renderFailed(String)
            case timeout
        }
        func waitForImage(_ predicate: (Texture) -> Bool) async throws -> Texture {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(10))
            while clock.now < deadline {
                switch surface.output {
                case let .image(texture, _) where predicate(texture): return texture
                case let .failed(message): throw WaitError.renderFailed(message)
                default: try await Task.sleep(for: .milliseconds(2))
                }
            }
            throw WaitError.timeout
        }

        guard case .loading = surface.output else { return XCTFail("Expected a new viewport") }
        observe()
        surface.request(grid, camera: camera, size: size)
        let first = try await waitForImage { $0.width == 320 && notifications.withLock { $0 } == 1 }
        let revision = first.revision
        observe()
        surface.request(grid, camera: camera, size: size)
        camera.orbit(by: CGSize(width: 20, height: 16), in: size)
        surface.request(grid, camera: camera, size: size)
        let moved = try await waitForImage { $0.revision != revision }
        XCTAssertTrue(first === moved)
        XCTAssertEqual(moved.revision, revision.nextRevision())
        XCTAssertEqual(notifications.withLock { $0 }, 1)

        for _ in 0..<64 {
            surface.request(grid, camera: camera, size: size)
        }
        for width in 321...420 {
            let next = try XCTUnwrap(ViewportSize(points: CGSize(width: width, height: 240),
                                                 displayScale: 1))
            surface.request(grid, camera: camera, size: next)
        }
        let last = try await waitForImage { $0.width == 420 && notifications.withLock { $0 } == 2 }
        XCTAssertEqual(last.height, 240)
        XCTAssertFalse(first === last)
        XCTAssertEqual(first.revision, revision.nextRevision())

        let lastRevision = last.revision
        let lastSize = try XCTUnwrap(ViewportSize(points: CGSize(width: 420, height: 240),
                                                 displayScale: 1))
        let sameGrid = ViewportGroup { GridRenderer(10, 10) }
        let movedGrid = sameGrid.translate(1, 0, 0)
        surface.request(sameGrid, camera: camera, size: lastSize)
        surface.request(movedGrid, camera: camera, size: lastSize)
        let updated = try await waitForImage { $0.revision != lastRevision }
        XCTAssertTrue(last === updated)
        XCTAssertEqual(updated.revision, lastRevision.nextRevision())
    }
}
