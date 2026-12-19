import Foundation
import XCTest
@testable import VVD

extension XCTestCase {
    // A test process has no application finalizer to wait for the graphics
    // backend. Check the services started by this device before returning.
    @MainActor
    func makeViewportDevice() async throws -> GraphicsDeviceContext {
        let existing = Set(detachedServiceTasks.keys)
        guard let context = GraphicsDeviceContext.makeDefault() else {
            throw XCTSkip("A graphics device is required to render the viewport.")
        }
        #if DEBUG || os(Windows) || os(Linux) || os(Android)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while Set(detachedServiceTasks.keys).isSubset(of: existing),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let services = Set(detachedServiceTasks.keys).subtracting(existing)
        XCTAssertFalse(services.isEmpty)
        addTeardownBlock {
            try await Self.waitForRelease(services)
        }
        #endif
        return context
    }

    @MainActor
    private static func waitForRelease(_ services: Set<Foundation.UUID>) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !Set(detachedServiceTasks.keys).isDisjoint(with: services),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: services),
                      "Viewport resources still retain the graphics device")
    }
}
