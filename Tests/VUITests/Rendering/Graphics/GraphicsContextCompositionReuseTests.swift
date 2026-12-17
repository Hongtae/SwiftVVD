import XCTest
import VVD
@testable import VUI

final class GraphicsContextCompositionReuseTests: GraphicsDeviceTestCase {
    private enum Encoder: CaseIterable {
        case reference, normal, zeroSource
    }

    private enum Pattern: CaseIterable {
        case colorAlphaPairs, sparseAlpha, premultiplied
    }

    private func pixels(width: Int, height: Int, pattern: Pattern,
                        hiddenColor: Bool = false) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let alpha: UInt8 = pattern == .sparseAlpha
                    ? [0, 1, 2, 127, 254, 255][(x * 13 + y * 17) % 6]
                    : UInt8(truncatingIfNeeded: y)
                let colors = [UInt8(truncatingIfNeeded: x),
                              UInt8(truncatingIfNeeded: x * 73 + y * 17),
                              UInt8(truncatingIfNeeded: x * 151 + y * 31)]
                for channel in 0..<3 {
                    if pattern == .premultiplied {
                        bytes[offset + channel] = UInt8(Int(colors[channel]) * Int(alpha) / 255)
                    } else if hiddenColor || alpha != 0 {
                        bytes[offset + channel] = colors[channel]
                    }
                }
                bytes[offset + 3] = alpha
            }
        }
        return bytes
    }

    private func makeTexture(_ commands: CommandBuffer, width: Int, height: Int) throws -> Texture {
        try XCTUnwrap(commands.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm, width: width, height: height,
            usage: [.renderTarget, .sampled, .copySource, .copyDestination])))
    }

    private func upload(_ bytes: [UInt8], width: Int, height: Int,
                        commands: CommandBuffer) throws -> Texture {
        let texture = try makeTexture(commands, width: width, height: height)
        let buffer = try XCTUnwrap(commands.device.makeBuffer(length: bytes.count,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        let pointer = try XCTUnwrap(buffer.contents())
        bytes.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: buffer,
            sourceOffset: BufferImageOrigin(offset: 0, imageWidth: width, imageHeight: height),
            to: texture, destinationOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: TextureSize(width: width, height: height, depth: 1))
        copy.endEncoding()
        return texture
    }

    private func render(_ device: GraphicsDeviceContext, bytes: [UInt8],
                        width: Int, height: Int, encoder: Encoder,
                        repetitions: Int = 1, frame: CGRect? = nil,
                        firstSource: [UInt8]? = nil) throws -> [[UInt8]] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let size = CGSize(width: width, height: height)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let source = try upload([UInt8](repeating: 0, count: bytes.count),
                                width: width, height: height, commands: commands)
        let initialSource = try firstSource.map {
            try upload($0, width: width, height: height, commands: commands)
        }
        context.renderTargets.backdrop = try upload(bytes, width: width, height: height, commands: commands)
        var outputs: [Texture] = []
        for iteration in 0..<repetitions {
            // Preserve every intermediate image instead of reading a texture
            // after a later exchange has overwritten its earlier contents.
            context.renderTargets.composited = try makeTexture(commands, width: width, height: height)
            let pass = try XCTUnwrap(context.beginRenderPassCompositionTarget())
            let textureFrame = frame ?? context.viewport
            let currentSource = iteration == 0 ? initialSource ?? source : source
            let encoded: Bool
            switch encoder {
            case .reference:
                // A full-size copy addresses exactly one texel. Sampling the
                // identity quad linearly can mix neighbors on long, odd rows.
                let sampler = frame == nil ? context.deviceResources.nearestSampler :
                    context.deviceResources.defaultSampler
                context.bindingSet2.setSamplerState(sampler, binding: 0)
                context.bindingSet2.setSamplerState(sampler, binding: 1)
                encoded = context.referenceBlendTexturesCommand(renderPass: pass, source: currentSource,
                    backdrop: context.backdrop, textureFrame: textureFrame, blendMode: .normal, color: .white)
            case .normal:
                encoded = context.drawingBackend.encodeBlendTexturesCommand(renderPass: pass, source: currentSource,
                    backdrop: context.backdrop, textureFrame: textureFrame, blendMode: .normal, color: .white)
            case .zeroSource:
                encoded = context.drawingBackend.encodeZeroSourceCompositionCommand(renderPass: pass,
                    backdrop: context.backdrop, textureFrame: textureFrame)
            }
            XCTAssertTrue(encoded)
            pass.end()
            context.renderTargets.switchCompositedToBackdrop()
            outputs.append(context.backdrop)
        }
        XCTAssertEqual(commands.descriptors.count, repetitions)
        let done = expectation(description: "GPU completed")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try outputs.map { texture in
            let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
            return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()), count: bytes.count))
        }
    }

    private func assertPixelsEqual(_ actual: [UInt8], _ expected: [UInt8], width: Int,
                                   _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, label, file: file, line: line)
        let mismatch = zip(actual, expected).enumerated().first { $0.element.0 != $0.element.1 }
        if let mismatch {
            let pixel = mismatch.offset / 4
            XCTFail("\(label): (\(pixel % width), \(pixel / width)) channel \(mismatch.offset % 4), " +
                    "actual \(mismatch.element.0), expected \(mismatch.element.1)", file: file, line: line)
        }
    }

    func testTransparentCompositionNormalizesHiddenColorBeforeReuse() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let width = 256, height = 256
        let bytes = pixels(width: width, height: height, pattern: .colorAlphaPairs, hiddenColor: true)
        let expected = pixels(width: width, height: height, pattern: .colorAlphaPairs)
        XCTAssertNotEqual(bytes, expected)
        for encoder in Encoder.allCases {
            let outputs = try render(device, bytes: bytes, width: width, height: height, encoder: encoder)
            assertPixelsEqual(try XCTUnwrap(outputs.first), expected, width: width, "\(encoder)")
        }
    }

    func testNormalizedBackdropIsStableAcrossFullFrameComposition() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for (width, height) in [(256, 256), (257, 259), (1720, 1536)] {
            for pattern in Pattern.allCases {
                let bytes = pixels(width: width, height: height, pattern: pattern)
                for encoder in Encoder.allCases {
                    let outputs = try render(device, bytes: bytes, width: width, height: height,
                                             encoder: encoder, repetitions: 3)
                    for (iteration, output) in outputs.enumerated() {
                        assertPixelsEqual(output, bytes, width: width,
                            "\(width)x\(height), \(pattern), \(encoder), iteration \(iteration + 1)")
                    }
                }
            }
        }
    }

    func testFractionalSamplingCannotPreserveTheOldBackdrop() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let width = 257, height = 259
        let bytes = pixels(width: width, height: height, pattern: .premultiplied)
        let frame = CGRect(x: 0.25, y: 0.5, width: Double(width) - 0.5, height: Double(height) - 1)
        let expected = try XCTUnwrap(render(device, bytes: bytes, width: width, height: height,
            encoder: .reference, frame: frame).first)
        XCTAssertNotEqual(expected, bytes)
        for encoder in [Encoder.normal, .zeroSource] {
            let actual = try XCTUnwrap(render(device, bytes: bytes, width: width, height: height,
                encoder: encoder, frame: frame).first)
            assertPixelsEqual(actual, expected, width: width, "\(encoder)")
        }
    }

    func testFullCompositionEstablishesStableExteriorForFollowingComposition() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for (width, height) in [(256, 256), (257, 259), (1720, 1536)] {
            for pattern in [Pattern.colorAlphaPairs, .sparseAlpha] {
                let bytes = pixels(width: width, height: height, pattern: pattern, hiddenColor: true)
                var firstSource = pixels(width: width, height: height, pattern: .sparseAlpha, hiddenColor: true)
                // Only a bounded part of the source contributes alpha. The
                // exterior still includes every color/alpha pair and hidden RGB.
                for y in 0..<height {
                    for x in 0..<width where x >= width / 3 || y >= height / 3 {
                        firstSource[(y * width + x) * 4 + 3] = 0
                    }
                }
                let expected = try render(device, bytes: bytes, width: width, height: height,
                    encoder: .reference, repetitions: 3, firstSource: firstSource)
                let actual = try render(device, bytes: bytes, width: width, height: height,
                    encoder: .normal, repetitions: 3, firstSource: firstSource)
                for iteration in expected.indices {
                    let label = "\(width)x\(height), \(pattern), iteration \(iteration + 1)"
                    assertPixelsEqual(actual[iteration], expected[iteration], width: width, label)
                    if iteration > 0 {
                        assertPixelsEqual(expected[iteration], expected[0], width: width, label + " exterior identity")
                    }
                }
            }
        }
    }

    func testNormalizedBackdropIdentityAtLargeOddDimensions() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for (width, height) in [(4093, 257), (8191, 257), (16381, 257), (257, 16381)] {
            let bytes = pixels(width: width, height: height, pattern: .sparseAlpha)
            for encoder in [Encoder.reference, .normal] {
                let outputs = try render(device, bytes: bytes, width: width, height: height, encoder: encoder)
                assertPixelsEqual(try XCTUnwrap(outputs.first), bytes, width: width,
                                  "\(width)x\(height), \(encoder)")
            }
        }
    }

    private enum RegionRoute {
        case full, reuse, sourceOnly
    }

    private func renderRegions(_ device: GraphicsDeviceContext, width: Int, height: Int,
                               route: RegionRoute) throws -> [[UInt8]] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        commands.captureVertices = true
        let size = CGSize(width: width, height: height)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let initial = pixels(width: width, height: height, pattern: .premultiplied)
        context.renderTargets.backdrop = try upload(initial, width: width, height: height, commands: commands)
        // A defined but unrelated old target makes an uninitialized difference
        // record observable. The first composition must reconstruct the full image.
        context.renderTargets.composited = try upload(initial.map { 255 - $0 },
            width: width, height: height, commands: commands)
        let regions = [CGRect(x: 5, y: 7, width: 21, height: 23),
                       CGRect(x: width - 29, y: height - 31, width: 19, height: 17),
                       CGRect(x: width / 2, y: height / 2, width: 13, height: 15),
                       CGRect(x: 3, y: height / 2, width: 11, height: 19)]
        var difference = context.viewport
        var snapshots: [GPUBuffer] = []
        for iteration in 0..<8 {
            let region = regions[iteration % regions.count]
            var bytes = [UInt8](repeating: 0, count: initial.count)
            for y in Int(region.minY)..<Int(region.maxY) {
                for x in Int(region.minX)..<Int(region.maxX) {
                    let offset = (y * width + x) * 4
                    let alpha = UInt8(truncatingIfNeeded: x * 13 + y * 17 + iteration * 31)
                    bytes[offset] = alpha
                    bytes[offset + 1] = alpha / 2
                    bytes[offset + 2] = alpha / 3
                    bytes[offset + 3] = alpha
                }
            }
            let source = try upload(bytes, width: width, height: height, commands: commands)
            // Bound actual uploaded texels and include the linear sampler's
            // immediate neighbors. No public layout or path bounds are used.
            let influence = region.insetBy(dx: -1, dy: -1).intersection(context.viewport)
            let redraw: CGRect
            if route == .full || iteration == 0 {
                redraw = context.viewport
            } else if route == .sourceOnly {
                redraw = influence
            } else {
                redraw = difference.union(influence)
            }
            let old = context.backdrop
            let next = context.renderTargets.composited
            let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                renderTarget: next, loadAction: redraw == context.viewport ? .dontCare : .load,
                clearColor: .clear, useStencil: false, useMSAA: false))
            pass.encoder.setScissorRect(ScissorRect(x: Int(redraw.minX), y: Int(redraw.minY),
                width: Int(redraw.width), height: Int(redraw.height)))
            let encoded = route == .full
                ? context.referenceBlendTexturesCommand(renderPass: pass, source: source,
                    backdrop: old, textureFrame: context.viewport, blendMode: .normal, color: .white)
                : context.drawingBackend.encodeBlendTexturesCommand(renderPass: pass, source: source,
                    backdrop: old, textureFrame: context.viewport, blendMode: .normal, color: .white)
            XCTAssertTrue(encoded)
            pass.end()
            context.renderTargets.switchCompositedToBackdrop()
            XCTAssertTrue(context.backdrop === next)
            XCTAssertTrue(context.renderTargets.composited === old)
            difference = influence
            let snapshot = try XCTUnwrap(commands.device.makeBuffer(length: initial.count,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.copy(from: context.backdrop,
                sourceOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0), to: snapshot,
                destinationOffset: BufferImageOrigin(offset: 0, imageWidth: width, imageHeight: height),
                size: TextureSize(width: width, height: height, depth: 1))
            copy.endEncoding()
            snapshots.append(snapshot)
        }
        XCTAssertEqual(commands.descriptors.count, 8)
        XCTAssertTrue(commands.encoders.allSatisfy { $0.vertexDraws.map(\.count) == [6] })
        if route == .reuse {
            XCTAssertTrue(commands.encoders.dropFirst().contains {
                $0.drawScissors.contains { $0.width * $0.height < width * height }
            })
        }
        let done = expectation(description: "GPU completed")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try snapshots.map { buffer in
            Array(UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()), count: initial.count))
        }
    }

    func testDifferenceAndSourceRegionsPreserveEveryIntermediateTarget() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for (width, height) in [(65, 67), (257, 259), (1720, 1536)] {
            let expected = try renderRegions(device, width: width, height: height, route: .full)
            let actual = try renderRegions(device, width: width, height: height, route: .reuse)
            for iteration in expected.indices {
                assertPixelsEqual(actual[iteration], expected[iteration], width: width,
                                  "\(width)x\(height), iteration \(iteration + 1)")
            }
        }
    }

    func testSourceRegionAloneLeavesThePreviousTargetContents() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let expected = try renderRegions(device, width: 65, height: 67, route: .full)
        let sourceOnly = try renderRegions(device, width: 65, height: 67, route: .sourceOnly)
        assertPixelsEqual(sourceOnly[0], expected[0], width: 65, "first full reconstruction")
        XCTAssertNotEqual(sourceOnly[1], expected[1], "Disjoint consecutive sources must repair the old target")
    }

}
