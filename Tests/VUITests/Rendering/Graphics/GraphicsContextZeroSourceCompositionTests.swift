import XCTest
import VVD
@testable import VUI

final class GraphicsContextZeroSourceCompositionTests: GraphicsDeviceTestCase {
    private enum Route {
        case reference, direct, recorded, moved
    }

    private func pixels(width: Int, height: Int, seed: Int) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                // Each alpha row covers every byte of each color channel,
                // including nonzero hidden RGB and RGB greater than alpha.
                bytes.append(UInt8(truncatingIfNeeded: x + seed * 17))
                bytes.append(UInt8(truncatingIfNeeded: x * 73 + y * 17 + seed * 41))
                bytes.append(UInt8(truncatingIfNeeded: x * 151 + y * 31 + seed * 71))
                bytes.append(UInt8(truncatingIfNeeded: y))
            }
        }
        return bytes
    }

    private func makeContext(_ buffer: RenderPassCountingCommandBuffer,
                             width: Int, height: Int, scale: CGFloat,
                             msaa: Bool, seed: Int) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        let resolution = CGSize(width: width, height: height)
        let context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: buffer))
        let texture = try XCTUnwrap(buffer.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm,
            width: width, height: height,
            usage: [.renderTarget, .sampled, .copySource, .copyDestination])))
        let bytes = pixels(width: width, height: height, seed: seed)
        let upload = try XCTUnwrap(buffer.device.makeBuffer(
            length: bytes.count, storageMode: .shared, cpuCacheMode: .writeCombined))
        let pointer = try XCTUnwrap(upload.contents())
        bytes.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        upload.flush()
        let copy = try XCTUnwrap(buffer.makeCopyCommandEncoder())
        copy.copy(from: upload,
                  sourceOffset: BufferImageOrigin(offset: 0, imageWidth: width, imageHeight: height),
                  to: texture,
                  destinationOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
                  size: TextureSize(width: width, height: height, depth: 1))
        copy.endEncoding()
        context.renderTargets.backdrop = texture
        return context
    }

    private func referenceComposition(_ context: GraphicsContext, bounds: CGRect) throws {
        // Keep the original two-sample normal shader as the independent oracle.
        let pass = try XCTUnwrap(context.beginRenderPassCompositionTarget())
        let encoded = context.drawingBackend.encodeBlendTexturesCommand(
            renderPass: pass, source: context.backdrop, backdrop: context.backdrop,
            textureFrame: context.viewport, blendMode: .normal, color: .clear)
        pass.end()
        XCTAssertTrue(encoded)
        context.renderTargets.switchCompositedToBackdrop()
        context.recordContentBounds(bounds)
    }

    private func render(_ device: GraphicsDeviceContext, route: Route,
                        width: Int, height: Int, scale: CGFloat, msaa: Bool,
                        repetitions: Int, seed: Int = 0,
                        followingDraw: Bool = false) throws -> ([UInt8], CGRect) {
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let context = try makeContext(buffer, width: width, height: height,
                                      scale: scale, msaa: msaa, seed: seed)
        // Keep the source/composition exchange under test. A prepared
        // root can discard a transparent primitive before any composition.
        context.drawingBackend.copiesLayerContents = true
        context.storage.destinationList.builder.setProfile(.init(rawValue: 0))
        let path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
                        cornerRadius: 3.5)
        let recording = context.recordingContext(
            size: CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale))
        recording.fill(path, with: .color(.red.opacity(0)))
        let list = try XCTUnwrap(recording.recording)
        XCTAssertEqual(list.items.count, 1)
        let moved = route == .moved ? list.moveContents() : nil
        func compose() throws {
            let oldBackdrop = context.backdrop
            let nextBackdrop = context.renderTargets.composited
            let passCount = buffer.descriptors.count
            switch route {
            case .reference: try referenceComposition(context, bounds: path.boundingBoxOfPath)
            case .direct: context.fill(path, with: .color(.red.opacity(0)))
            case .recorded: list.draw(in: context)
            case .moved: try XCTUnwrap(moved).draw(in: context)
            }
            // The reference starts directly at composition. Public primitive
            // drawing first emits its analytic source, including zero paint.
            let expectedPasses = route == .reference ? 1 : 2
            XCTAssertEqual(buffer.descriptors.count, passCount + expectedPasses, "\(route)")
            XCTAssertTrue(context.backdrop === nextBackdrop)
            XCTAssertTrue(context.renderTargets.composited === oldBackdrop)
            let descriptor = try XCTUnwrap(buffer.descriptors.last, "\(route)")
            XCTAssertNil(descriptor.depthStencilAttachment.renderTarget)
            XCTAssertNil(descriptor.colorAttachments.first?.resolveTarget)
            XCTAssertTrue(descriptor.colorAttachments.first?.renderTarget === nextBackdrop)
            XCTAssertEqual(buffer.encoders.last?.drawScissors.map {
                [$0.x, $0.y, $0.width, $0.height]
            }, [[0, 0, width, height]])
        }
        for _ in 0..<repetitions { try compose() }
        if followingDraw {
            context.fill(Path(ellipseIn: CGRect(x: 11.25, y: 7.5, width: 30.5, height: 26.75)),
                         with: .color(.green.opacity(0.37)))
            try compose()
        }
        // Binding sets remain mutable until commit. Previously encoded draws
        // must use their captured backdrop, not this later binding state.
        context.bindingSet2.setTexture(context.sourceTexture, binding: 0)
        context.bindingSet2.setTexture(context.sourceTexture, binding: 1)
        let done = expectation(description: "GPU completed")
        buffer.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try buffer.commit())
        wait(for: [done], timeout: 10)
        let readback = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        let bytes = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(readback.contents()),
                                               count: width * height * 4))
        return (bytes, context.contentBoundingRect)
    }

    func testTransparentCompositionPreservesEveryAlphaAndColorByte() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for (width, height) in [(256, 256), (257, 259)] {
            for scale: CGFloat in [1, 2] {
                for msaa in [false, true] {
                    for repetitions in [1, 3, 54] {
                        let expected = try render(device, route: .reference,
                            width: width, height: height, scale: scale,
                            msaa: msaa, repetitions: repetitions)
                        if width == 256 {
                            XCTAssertTrue(expected.0.prefix(width * 4).allSatisfy { $0 == 0 })
                        }
                        XCTAssertEqual(Set(stride(from: 3, to: expected.0.count, by: 4)
                            .map { expected.0[$0] }), Set(UInt8.min...UInt8.max))
                        for route in [Route.direct, .recorded, .moved] {
                            let actual = try render(device, route: route,
                                width: width, height: height, scale: scale,
                                msaa: msaa, repetitions: repetitions)
                            XCTAssertEqual(actual.0.count, expected.0.count)
                            XCTAssertEqual(zip(actual.0, expected.0).filter { $0 != $1 }.count, 0,
                                "\(width)x\(height), scale \(scale), MSAA \(msaa), count \(repetitions), \(route)")
                            XCTAssertEqual(actual.1, expected.1)
                        }
                    }
                }
            }
        }
    }

    func testTransparentCompositionPreservesDeferredBindingsAndFollowingDraws() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for seed in [0, 53] {
            let expected = try render(device, route: .reference,
                width: 257, height: 259, scale: 2, msaa: true,
                repetitions: 3, seed: seed, followingDraw: true)
            for route in [Route.direct, .recorded, .moved] {
                let actual = try render(device, route: route,
                    width: 257, height: 259, scale: 2, msaa: true,
                    repetitions: 3, seed: seed, followingDraw: true)
                XCTAssertEqual(actual.0.count, expected.0.count)
                XCTAssertEqual(zip(actual.0, expected.0).filter { $0 != $1 }.count, 0,
                    "seed \(seed), \(route)")
                XCTAssertEqual(actual.1, expected.1)
            }
        }
    }
}
