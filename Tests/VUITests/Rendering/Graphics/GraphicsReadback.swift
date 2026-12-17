import Foundation
@testable import VVD
@testable import VUI
import XCTest

func makeGraphicsTestDeviceContext() throws -> GraphicsDeviceContext {
    func configured(_ context: GraphicsDeviceContext) -> GraphicsDeviceContext {
        if ProcessInfo.processInfo.environment["VUI_GRAPHICS_TEST_DISABLE_HALF_IO"] == "1" {
            return GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(context.device,
                features: context.device.features.subtracting(.float16InputOutput)))
        }
        return context
    }
    let api: GraphicsAPI
    switch ProcessInfo.processInfo.environment["VUI_GRAPHICS_TEST_API"] {
    case nil, "auto": api = .auto
    case "metal": api = .metal
    case "vulkan":
        #if ENABLE_VULKAN && os(macOS)
            // A portability driver requires explicit enumeration on this host.
            let instance = try XCTUnwrap(
                VulkanInstance(
                    requiredExtensions: ["VK_KHR_portability_enumeration"],
                    enableValidation: true, enableDebugUtils: true))
            let physical = try XCTUnwrap(instance.physicalDevices.first)
            let device = try XCTUnwrap(
                VulkanGraphicsDevice(
                    instance: instance, physicalDevice: physical,
                    requiredExtensions: [], optionalExtensions: []))
            return configured(GraphicsDeviceContext(device: device))
        #else
            api = .vulkan
        #endif
    default:
        XCTFail("Unknown VUI_GRAPHICS_TEST_API value")
        throw NSError(domain: "GraphicsTestDevice", code: 1)
    }
    return configured(try XCTUnwrap(makeGraphicsDeviceContext(api: api)))
}

@MainActor
final class GraphicsTestDeviceServiceScope {
    private let existingTasks = Set(detachedServiceTasks.keys)
    private var taskIDs: Set<UUID> = []

    func register(_ context: GraphicsDeviceContext) async throws {
        let expectsService: Bool
        #if DEBUG
            expectsService = true
        #elseif os(Windows) || os(Linux) || os(Android)
            expectsService = {
                var backend = context.device
                while let wrapper = backend as? GraphicsDeviceFeatureMask { backend = wrapper.base }
                return backend is VulkanGraphicsDevice
            }()
        #else
            expectsService = false
        #endif
        guard expectsService else { return }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        taskIDs = Set(detachedServiceTasks.keys).subtracting(existingTasks)
        XCTAssertFalse(taskIDs.isEmpty, "This test's device service must register before rendering")
    }

    func finish() async throws {
        RBDevice.purgeSharedDevices()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs),
                      "This test's graphics device services must finish before returning")
    }
}

extension XCTestCase {
    // Suites mixing GPU and CPU tests should start a device only for a case
    // that needs one. The teardown block retains the service IDs, not the GPU.
    @MainActor
    func makeScopedGraphicsDevice() async throws -> GraphicsDeviceContext {
        let services = GraphicsTestDeviceServiceScope()
        let device = try makeGraphicsTestDeviceContext()
        addTeardownBlock { try await services.finish() }
        try await services.register(device)
        return device
    }
}

// Synchronous drawing helpers can use an asynchronously managed device.
// Drain only the services registered by this test before XCTest exits.
class GraphicsDeviceTestCase: XCTestCase {
    private(set) var device: GraphicsDeviceContext!
    private var services: GraphicsTestDeviceServiceScope?

    override func setUp() async throws {
        let scope = await GraphicsTestDeviceServiceScope()
        services = scope
        device = try makeGraphicsTestDeviceContext()
        try await scope.register(device)
    }

    override func tearDown() async throws {
        device = nil
        try await services?.finish()
        services = nil
    }
}

@MainActor
func withGraphicsTestDeviceContext(
    makeDevice: () throws -> GraphicsDeviceContext = makeGraphicsTestDeviceContext,
    _ body: (GraphicsDeviceContext) throws -> Void
) async throws {
    let services = GraphicsTestDeviceServiceScope()
    var context: GraphicsDeviceContext? = try makeDevice()
    try await services.register(try XCTUnwrap(context))
    let result = Result { try body(try XCTUnwrap(context)) }
    context = nil
    // XCTest exits without running the application's device finalizer.
    try await services.finish()
    try result.get()
}

func readableMask(_ mask: Texture, in context: GraphicsContext) throws -> Texture {
    // Production masks support sampling. Read back a test-owned attachment
    // after sampling the original mask at its texel centers with linear filtering.
    let target = try XCTUnwrap(context.commandBuffer.device.makeTexture(descriptor: .init(
        textureType: .type2D, pixelFormat: mask.pixelFormat, width: mask.width,
        height: mask.height, usage: [.renderTarget, .copySource])))
    let bounds = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
    XCTAssertTrue(context.drawingBackend.copyTexture(mask, to: target, viewport: bounds,
        frame: bounds, transform: context.viewTransform, textureFrame: bounds))
    return target
}

// Normalize the final premultiplied image to the SDR RGBA8 comparison surface.
// Working textures can retain extended colors for subsequent composition.
func readGraphicsRGBA8(_ texture: Texture, device: GraphicsDeviceContext,
                       clampsRGBToAlpha: Bool = true) throws
    -> [UInt8]
{
    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
    let data = try XCTUnwrap(staging.contents())
    let count = texture.width * texture.height
    if texture.pixelFormat == .rgba16Float {
        let values = data.assumingMemoryBound(to: Float16.self)
        return (0..<count).flatMap { pixel -> [UInt8] in
            let alpha = min(max(Float(values[pixel * 4 + 3]), 0), 1)
            return (0..<4).map { channel in
                let value =
                    channel == 3
                    ? alpha
                    : min(max(Float(values[pixel * 4 + channel]), 0), clampsRGBToAlpha ? alpha : 1)
                return UInt8((value * 255).rounded())
            }
        }
    }
    if texture.pixelFormat == .bgra8Unorm {
        let bytes = UnsafeRawBufferPointer(start: data, count: count * 4)
        return (0..<count).flatMap { pixel -> [UInt8] in
            let offset = pixel * 4
            return [bytes[offset + 2], bytes[offset + 1], bytes[offset], bytes[offset + 3]]
        }
    }
    XCTAssertEqual(texture.pixelFormat, .rgba8Unorm)
    return Array(UnsafeRawBufferPointer(start: data, count: count * 4))
}
