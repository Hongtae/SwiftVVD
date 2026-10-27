import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderCapabilityTests: XCTestCase {
    @MainActor
    func testCommonResourcesRespectHalfStageIOCapability() async throws {
        // The restricted device rejects illegal module admission even when
        // the underlying GPU supports it, matching the Vulkan capability gate.
        try await withGraphicsTestDeviceContext { context in
            let device = GraphicsDeviceFeatureMask(context.device,
                features: context.device.features.subtracting(.float16InputOutput),
                enforceHalfStageIO: true)
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let resources = RenderDeviceResources.sharedInstance(commandQueue: queue)
            XCTAssertNotNil(resources)
            XCTAssertTrue(device.rejectedHalfStageIOShaders.isEmpty,
                          "Unsupported stage I/O: \(device.rejectedHalfStageIOShaders)")
            withExtendedLifetime(resources) {}
        }
    }
}
