import XCTest
import VVD
@testable import VUI

final class GraphicsContextNormalCompositionTests: GraphicsDeviceTestCase {
    private enum Pattern: CaseIterable {
        case alphaPairs, transparent, sparse, opaque
    }
    private enum Route { case reference, direct, recorded, moved }

    private func pixels(width: Int, height: Int, source: Bool, pattern: Pattern) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                // Source/destination alpha pairs cover the complete byte range.
                // Colors also retain hidden RGB and values above alpha.
                let seed = source ? 53 : 0
                bytes.append(UInt8(truncatingIfNeeded: (source ? y : x) + seed))
                bytes.append(UInt8(truncatingIfNeeded: x * 73 + y * 17 + seed))
                bytes.append(UInt8(truncatingIfNeeded: x * 151 + y * 31 + seed))
                let alpha: Int
                if !source { alpha = y }
                else {
                    switch pattern {
                    case .alphaPairs: alpha = x
                    case .transparent: alpha = 0
                    case .sparse: alpha = (x / 7 + y / 11).isMultiple(of: 5) ? x + y : 0
                    case .opaque: alpha = 255
                    }
                }
                bytes.append(UInt8(truncatingIfNeeded: alpha))
            }
        }
        return bytes
    }

    private func upload(_ bytes: [UInt8], width: Int, height: Int,
                        commands: CommandBuffer) throws -> Texture {
        let texture = try XCTUnwrap(commands.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm, width: width, height: height,
            usage: [.renderTarget, .sampled, .copySource, .copyDestination])))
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

    private func context(_ commands: CommandBuffer, width: Int, height: Int,
                         scale: CGFloat, msaa: Bool = true) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        let size = CGSize(width: width, height: height)
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: environment, viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: scale, resolution: size,
            commandBuffer: commands))
    }

    private func readback(_ context: GraphicsContext, device: GraphicsDeviceContext) throws -> [UInt8] {
        // Later binding mutations must not affect already encoded resource snapshots.
        context.bindingSet2.setTexture(context.sourceTexture, binding: 0)
        context.bindingSet2.setTexture(context.sourceTexture, binding: 1)
        let done = expectation(description: "GPU completed")
        context.commandBuffer.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try context.commandBuffer.commit())
        wait(for: [done], timeout: 10)
        let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()),
            count: context.backdrop.width * context.backdrop.height * 4))
    }

    private func assertPixelsEqual(_ actual: [UInt8], _ expected: [UInt8], _ label: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, label, file: file, line: line)
        let first = zip(actual, expected).enumerated().first { $0.element.0 != $0.element.1 }
        XCTAssertNil(first, "\(label), first differing channel: \(String(describing: first))",
                     file: file, line: line)
    }

    private func renderPattern(_ device: GraphicsDeviceContext, width: Int, height: Int,
                               scale: CGFloat, pattern: Pattern, frame: CGRect,
                               repetitions: Int, reference: Bool) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let context = try context(commands, width: width, height: height, scale: scale)
        let source = try upload(pixels(width: width, height: height, source: true, pattern: pattern),
            width: width, height: height, commands: commands)
        context.renderTargets.backdrop = try upload(
            pixels(width: width, height: height, source: false, pattern: pattern),
            width: width, height: height, commands: commands)
        for _ in 0..<repetitions {
            let old = context.backdrop
            let next = context.renderTargets.composited
            let pass = try XCTUnwrap(context.beginRenderPassCompositionTarget())
            let encoded = reference
                ? context.referenceBlendTexturesCommand(renderPass: pass, source: source,
                    backdrop: old, textureFrame: frame, blendMode: .normal, color: .white)
                : context.drawingBackend.encodeBlendTexturesCommand(renderPass: pass, source: source,
                    backdrop: old, textureFrame: frame, blendMode: .normal, color: .white)
            XCTAssertTrue(encoded)
            pass.end()
            context.renderTargets.switchCompositedToBackdrop()
            XCTAssertTrue(context.backdrop === next)
            XCTAssertTrue(context.renderTargets.composited === old)
            XCTAssertEqual(commands.encoders.last?.drawScissors.map {
                [$0.x, $0.y, $0.width, $0.height]
            }, [[0, 0, width, height]])
        }
        XCTAssertEqual(commands.descriptors.count, repetitions)
        return try readback(context, device: device)
    }

    func testNormalCompositionPreservesWholeRGBAAcrossAlphaSamplingAndTargetReuse() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for (width, height) in [(256, 256), (257, 259)] {
            let frames = [CGRect(x: 0, y: 0, width: width, height: height),
                          CGRect(x: 0.25, y: 0.5, width: Double(width) - 0.5, height: Double(height) - 1),
                          CGRect(x: width + 1, y: -2, width: -width - 2, height: height + 4)]
            for scale: CGFloat in [1, 2] {
                for pattern in Pattern.allCases {
                    for frame in frames {
                        for repetitions in [1, 5] {
                            let expected = try renderPattern(device, width: width, height: height,
                                scale: scale, pattern: pattern, frame: frame,
                                repetitions: repetitions, reference: true)
                            let actual = try renderPattern(device, width: width, height: height,
                                scale: scale, pattern: pattern, frame: frame,
                                repetitions: repetitions, reference: false)
                            assertPixelsEqual(actual, expected,
                                "\(width)x\(height), scale \(scale), \(pattern), \(frame), count \(repetitions)")
                        }
                    }
                }
            }
        }
    }

    private func renderDrawing(_ device: GraphicsDeviceContext, route: Route,
                               scale: CGFloat, msaa: Bool, repetitions: Int,
                               opaqueBackdrop: Bool = false, layer: Bool = true) throws -> ([UInt8], CGRect) {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let context = try context(commands, width: 65, height: 67, scale: scale, msaa: msaa)
        // A layer receiver uses the separate source and blend passes. The
        // prepared root writes directly to its destination.
        context.drawingBackend.copiesLayerContents = layer
        var backdrop = pixels(width: 65, height: 67, source: false, pattern: .alphaPairs)
        if opaqueBackdrop {
            for offset in stride(from: 3, to: backdrop.count, by: 4) {
                backdrop[offset] = 255
            }
        }
        context.renderTargets.backdrop = try upload(backdrop,
            width: 65, height: 67, commands: commands)
        let paths = [
            Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5),
            Path(ellipseIn: CGRect(x: 11.25, y: 7.5, width: 18.5, height: 21.75))
        ]
        for iteration in 0..<repetitions {
            for (index, path) in paths.enumerated() {
                let shading = GraphicsContext.Shading.color(index == 0 ? .red.opacity(0.37) : .green.opacity(0.51))
                let before = context.backdrop
                let next = context.renderTargets.composited
                let count = commands.descriptors.count
                switch route {
                case .reference, .direct: context.fill(path, with: shading)
                case .recorded, .moved:
                    let recording = context.recordingContext(size: CGSize(width: 65 / scale, height: 67 / scale))
                    recording.fill(path, with: shading)
                    let list = try XCTUnwrap(recording.recording)
                    XCTAssertEqual(list.items.count, 1)
                    if route == .moved { list.moveContents().draw(in: context) }
                    else { list.draw(in: context) }
                }
                context.finish()
                XCTAssertEqual(commands.descriptors.count, count + (layer ? 2 : 1))
                XCTAssertTrue(context.backdrop === (layer ? next : before))
                XCTAssertTrue(context.renderTargets.composited === (layer ? before : next))
                let attachment = try XCTUnwrap(commands.descriptors.dropFirst(count).first?.colorAttachments.first)
                // Analytic distance coverage uses one source sample under
                // either backend preference, before the independent blend.
                XCTAssertEqual(attachment.renderTarget?.sampleCount, 1)
                XCTAssertNil(attachment.resolveTarget)
                if route == .reference {
                    // Recompose the unchanged source and pre-draw destination with
                    // the original shader. The production composition's output is
                    // overwritten, never consumed by this independent oracle.
                    let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                        renderTarget: next, loadAction: .dontCare, clearColor: .clear,
                        useStencil: false, useMSAA: false))
                    XCTAssertTrue(context.referenceBlendTexturesCommand(renderPass: pass,
                        source: context.sourceTexture, backdrop: before,
                        textureFrame: context.viewport, blendMode: .normal, color: .white))
                    pass.end()
                }
                XCTAssertFalse(context.contentBoundingRect.isEmpty, "iteration \(iteration)")
            }
        }
        return (try readback(context, device: device), context.contentBoundingRect)
    }

    func testPreparedPrimitivesKeepTheirDestinationAcrossReplay() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for scale: CGFloat in [1, 2] {
            for msaa in [false, true] {
                let expected = try renderDrawing(device, route: .direct,
                    scale: scale, msaa: msaa, repetitions: 3, layer: false)
                let original = pixels(width: 65, height: 67, source: false, pattern: .alphaPairs)
                XCTAssertNotEqual(expected.0, original)
                XCTAssertEqual(Array(expected.0.suffix(4)), Array(original.suffix(4)))
                for route in [Route.recorded, .moved] {
                    let actual = try renderDrawing(device, route: route,
                        scale: scale, msaa: msaa, repetitions: 3, layer: false)
                    assertPixelsEqual(actual.0, expected.0, "scale \(scale), MSAA \(msaa), \(route)")
                    XCTAssertEqual(actual.1, expected.1)
                }
            }
        }
    }

    func testNormalCompositionPreservesMSAARecordedOwnershipAndFollowingDraws() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for scale: CGFloat in [1, 2] {
            for msaa in [false, true] {
                for repetitions in [1, 3] {
                    let expected = try renderDrawing(device, route: .reference,
                        scale: scale, msaa: msaa, repetitions: repetitions)
                    for route in [Route.direct, .recorded, .moved] {
                        let actual = try renderDrawing(device, route: route,
                            scale: scale, msaa: msaa, repetitions: repetitions)
                        assertPixelsEqual(actual.0, expected.0,
                            "scale \(scale), MSAA \(msaa), count \(repetitions), \(route)")
                        XCTAssertEqual(actual.1, expected.1)
                    }
                }
            }
        }
    }

    func testNormalCompositionPreservesUnitBackdropAcrossRecordedDraws() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for scale: CGFloat in [1, 2] {
            for msaa in [false, true] {
                let expected = try renderDrawing(device, route: .reference,
                    scale: scale, msaa: msaa, repetitions: 3, opaqueBackdrop: true)
                for route in [Route.direct, .recorded, .moved] {
                    let actual = try renderDrawing(device, route: route,
                        scale: scale, msaa: msaa, repetitions: 3, opaqueBackdrop: true)
                    assertPixelsEqual(actual.0, expected.0,
                        "opaque backdrop, scale \(scale), MSAA \(msaa), \(route)")
                    XCTAssertEqual(actual.1, expected.1)
                }
            }
        }
    }
}
