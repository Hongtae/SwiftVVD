import Foundation
import XCTest
import VVD
@testable import VUI

final class GraphicsContextMaskGeometryTests: XCTestCase {
    private func makeDevice() throws -> GraphicsDeviceContext {
        guard let device = makeGraphicsDeviceContext() else {
            throw XCTSkip("Graphics device unavailable")
        }
        return device
    }

    private func makeContext(_ device: GraphicsDeviceContext, width: Int, height: Int)
        throws -> (GraphicsContext, RenderPassCountingCommandBuffer) {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        commands.captureVertices = true
        let size = CGSize(width: width, height: height)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: 1, resolution: size,
            commandBuffer: commands))
        return (context, commands)
    }

    // Keep the original adapter independent of the production vertex preparation.
    private func referenceVertices(opacity: Double) -> [_Vertex] {
        let color = BackendColor(white: 1, opacity: opacity).float4
        let vertex = { (x: Scalar, y: Scalar, u: Scalar, v: Scalar) in
            _Vertex(position: Vector2(x, y).float2, texcoord: Vector2(u, v).float2,
                    color: color)
        }
        return [vertex(-1, -1, 0, 1), vertex(-1, 1, 0, 0), vertex(1, -1, 1, 1),
                vertex(1, -1, 1, 1), vertex(-1, 1, 0, 0), vertex(1, 1, 1, 0)]
    }

    private func words(_ vertices: [_Vertex]) -> [UInt32] {
        XCTAssertEqual(vertices.count, 6)
        XCTAssertEqual(MemoryLayout<_Vertex>.stride, 32)
        return vertices.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    func testMaskConsumersPreserveUploadedBitsAndPassContracts() throws {
        let device = try makeDevice()
        let (initialContext, commands) = try makeContext(device, width: 9, height: 7)
        var context = initialContext
        let initialPasses = commands.encoders.count
        XCTAssertTrue(context.applyMaskToSource())
        XCTAssertEqual(commands.encoders.count, initialPasses)
        let opacities: [Double] = [
            -0.0, 0, .leastNonzeroMagnitude, 0.125, 0.375, 0.5,
            Double(1).nextDown, 1, Double(1).nextUp, -0.25, 1.5,
            .infinity, -.infinity, Double(bitPattern: 0x7FF8_0000_0000_0001)
        ]
        // This buffer is never committed: nonfinite colors are CPU upload checks only.
        for opacity in opacities {
            for inverse in [false, true] {
                let count = commands.encoders.count
                let result = try XCTUnwrap(context._resolveMaskTexture(
                    context.deviceResources.defaultMaskTexture, context.sourceTexture,
                    opacity: opacity, inverse: inverse))
                XCTAssertEqual(commands.encoders.count, count + 1)
                let encoder = try XCTUnwrap(commands.encoders.last)
                XCTAssertTrue(encoder.isCompleted)
                XCTAssertEqual(encoder.vertexDraws.count, 2)
                XCTAssertEqual(words(encoder.vertexDraws[0]), words(referenceVertices(opacity: 1)))
                XCTAssertEqual(words(encoder.vertexDraws[1]), words(referenceVertices(opacity: opacity)))
                let attachment = try XCTUnwrap(commands.descriptors.last?.colorAttachments.first)
                XCTAssertTrue(attachment.renderTarget === result)
                XCTAssertEqual(attachment.loadAction, .clear)
                XCTAssertEqual(attachment.storeAction, .store)
                XCTAssertNil(attachment.resolveTarget)
            }
        }
        let r8 = try XCTUnwrap(context._resolveR8MaskTexture(
            context.deviceResources.defaultMaskTexture, context.deviceResources.defaultMaskTexture))
        let resolved = try XCTUnwrap(commands.encoders.last)
        XCTAssertEqual(resolved.vertexDraws.count, 2)
        for vertices in resolved.vertexDraws {
            XCTAssertEqual(words(vertices), words(referenceVertices(opacity: 1)))
        }
        let source = context.sourceTexture
        let backdrop = context.backdrop
        context.maskTexture = r8
        let count = commands.encoders.count
        XCTAssertTrue(context.applyMaskToSource())
        XCTAssertEqual(commands.encoders.count, count + 1)
        let applied = try XCTUnwrap(commands.encoders.last)
        XCTAssertTrue(applied.isCompleted)
        XCTAssertEqual(applied.vertexDraws.count, 1)
        XCTAssertEqual(words(try XCTUnwrap(applied.vertexDraws.first)), words(referenceVertices(opacity: 1)))
        let attachment = try XCTUnwrap(commands.descriptors.last?.colorAttachments.first)
        XCTAssertTrue(attachment.renderTarget === source)
        XCTAssertEqual(attachment.loadAction, .load)
        XCTAssertEqual(attachment.storeAction, .store)
        XCTAssertTrue(context.sourceTexture === source)
        XCTAssertTrue(context.backdrop === backdrop)
    }

    private func patternTexture(_ device: GraphicsDeviceContext, commands: CommandBuffer,
                                format: PixelFormat, width: Int, height: Int, seed: Int) throws -> Texture {
        let levels: [UInt8] = [0, 1, 2, 63, 127, 128, 191, 254, 255]
        let bytes = (0..<(width * height)).flatMap { pixel -> [UInt8] in
            let alpha = levels[(pixel + pixel / width + seed) % levels.count]
            if format == .r8Unorm { return [alpha] }
            return [UInt8((pixel * 37 + seed * 11) % 256),
                    UInt8((pixel * 19 + seed * 53) % 256),
                    UInt8((pixel * 61 + seed * 7) % 256), alpha]
        }
        let texture = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: format, width: width, height: height,
            usage: [.sampled, .renderTarget, .copySource, .copyDestination])))
        let buffer = try XCTUnwrap(device.device.makeBuffer(
            length: bytes.count, storageMode: .shared, cpuCacheMode: .writeCombined))
        let pointer = try XCTUnwrap(buffer.contents())
        bytes.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: width, imageHeight: height),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: width, height: height, depth: 1))
        encoder.endEncoding()
        return texture
    }

    private func intersection(inverse: Bool) -> BlendState {
        let factor: BlendFactor = inverse ? .oneMinusSourceAlpha : .sourceAlpha
        return BlendState(sourceRGBBlendFactor: .zero, sourceAlphaBlendFactor: .zero,
            destinationRGBBlendFactor: factor, destinationAlphaBlendFactor: factor,
            rgbBlendOperation: .add, alphaBlendOperation: .add)
    }

    private func referenceResolve(_ context: GraphicsContext, first: Texture, second: Texture,
                                  shader: _Shader, opacity: Double, inverse: Bool) throws -> Texture {
        let result = try XCTUnwrap(context.commandBuffer.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .r8Unorm,
            width: context.renderTargets.width, height: context.renderTargets.height,
            usage: [.sampled, .renderTarget])))
        let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
            renderTarget: result, loadAction: .clear, clearColor: .clear,
            useStencil: false, useMSAA: false))
        context.encodeDrawCommand(renderPass: pass, shader: .image, stencil: .ignore,
            vertices: referenceVertices(opacity: 1), texture: first, blendState: .opaque)
        context.encodeDrawCommand(renderPass: pass, shader: shader, stencil: .ignore,
            vertices: referenceVertices(opacity: opacity), texture: second,
            blendState: intersection(inverse: inverse))
        pass.end()
        return result
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Mask commands complete")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    private func read(_ texture: Texture, device: GraphicsDeviceContext) throws -> [UInt8] {
        let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        let pointer = try XCTUnwrap(buffer.contents())
        return Array(UnsafeRawBufferPointer(start: pointer,
            count: texture.width * texture.height * texture.pixelFormat.bytesPerPixel))
    }

    func testMaskResolutionPreservesR8RGBAAndRecordedInputsOnGPU() throws {
        let device = try makeDevice()
        for size in [(8, 8), (19, 11)] {
            let (context, commands) = try makeContext(device, width: size.0, height: size.1)
            let first = try patternTexture(device, commands: commands, format: .r8Unorm,
                width: 7, height: 5, seed: 1)
            let r8 = try patternTexture(device, commands: commands, format: .r8Unorm,
                width: 11, height: 3, seed: 3)
            let rgba = try patternTexture(device, commands: commands, format: .rgba8Unorm,
                width: 11, height: 3, seed: 3)
            var comparisons: [(Texture, Texture, Bool)] = []
            comparisons.append((try XCTUnwrap(context._resolveR8MaskTexture(first, r8)),
                try referenceResolve(context, first: first, second: r8,
                    shader: .rcImage, opacity: 1, inverse: false), true))
            for opacity in [0.0, 1.0 / 255.0, 0.125, 0.5, Double(1).nextDown, 1.0] {
                for inverse in [false, true] {
                    let actual = try XCTUnwrap(context._resolveMaskTexture(
                        first, rgba, opacity: opacity, inverse: inverse))
                    let expected = try referenceResolve(context, first: first, second: rgba,
                        shader: .resolveMask, opacity: opacity, inverse: inverse)
                    comparisons.append((actual, expected, opacity == 0.5))
                }
            }
            comparisons = try comparisons.map { actual, expected, varied in
                (try readableMask(actual, in: context), try readableMask(expected, in: context), varied)
            }
            // Already recorded draws must keep each input despite later binding mutation.
            context.bindingSet1.setTexture(context.deviceResources.defaultMaskTexture, binding: 0)
            complete(commands)
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            for (actual, expected, varied) in comparisons {
                let bytes = try read(actual, device: device)
                XCTAssertEqual(bytes, try read(expected, device: device))
                XCTAssertEqual(bytes.count, size.0 * size.1)
                if varied { XCTAssertGreaterThan(Set(bytes).count, 4) }
            }
        }
    }

    func testRepeatedSourceMasksPreserveWholeRGBAAndLoadedTargetsOnGPU() throws {
        let device = try makeDevice()
        for size in [(8, 8), (19, 11)] {
            var previous: [UInt8]?
            for count in 1...3 {
                let (initialContext, commands) = try makeContext(device, width: size.0, height: size.1)
                var context = initialContext
                let actual = try patternTexture(device, commands: commands, format: .rgba8Unorm,
                    width: size.0, height: size.1, seed: 5)
                let expected = try patternTexture(device, commands: commands, format: .rgba8Unorm,
                    width: size.0, height: size.1, seed: 5)
                context.renderTargets.source = actual
                let backdrop = context.backdrop
                for index in 0..<count {
                    let mask = try patternTexture(device, commands: commands, format: .r8Unorm,
                        width: 7 + index * 2, height: 5, seed: index + 1)
                    context.maskTexture = mask
                    XCTAssertTrue(context.applyMaskToSource())
                    let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                        renderTarget: expected, loadAction: .load, clearColor: .clear,
                        useStencil: false, useMSAA: false))
                    context.encodeDrawCommand(renderPass: pass, shader: .rcImage, stencil: .ignore,
                        vertices: referenceVertices(opacity: 1), texture: mask,
                        blendState: intersection(inverse: false))
                    pass.end()
                }
                context.bindingSet1.setTexture(context.deviceResources.defaultMaskTexture, binding: 0)
                XCTAssertTrue(context.sourceTexture === actual)
                XCTAssertTrue(context.backdrop === backdrop)
                XCTAssertEqual(commands.encoders.count, count * 2)
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                XCTAssertTrue(commands.descriptors.allSatisfy {
                    $0.colorAttachments.first?.loadAction == .load
                })
                complete(commands)
                let bytes = try read(actual, device: device)
                XCTAssertEqual(bytes, try read(expected, device: device))
                XCTAssertEqual(bytes.count, size.0 * size.1 * 4)
                XCTAssertGreaterThan(Set(bytes).count, 4)
                if let previous { XCTAssertNotEqual(bytes, previous) }
                previous = bytes
            }
        }
    }

    private func referencePathVertices() -> [_Vertex] {
        let vertex = { (x: Scalar, y: Scalar) in
            _Vertex(position: Vector2(x, y).float2, texcoord: Vector2.zero.float2,
                    color: BackendColor.white.float4)
        }
        return [vertex(-1, -1), vertex(-1, 1), vertex(1, -1),
                vertex(1, -1), vertex(-1, 1), vertex(1, 1)]
    }

    private func referencePathMask(_ context: GraphicsContext, path: Path,
                                   evenOdd: Bool, inverse: Bool) throws -> Texture {
        let result = try XCTUnwrap(context.commandBuffer.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .r8Unorm,
            width: context.renderTargets.width, height: context.renderTargets.height,
            usage: [.sampled, .renderTarget])))
        let pass = try XCTUnwrap(context.beginRenderPass(
            viewport: CGRect(origin: .zero, size: context.resolution),
            renderTarget: result, loadAction: .clear, clearColor: .clear,
            useStencil: true, useMSAA: false))
        XCTAssertTrue(context.encodeStencilPathFillCommand(renderPass: pass, path: path))
        let stencil: _Stencil = inverse
            ? (evenOdd ? .testOdd : .testZero)
            : (evenOdd ? .testEven : .testNonZero)
        context.encodeDrawCommand(renderPass: pass, shader: .vertexColor, stencil: stencil,
            vertices: referencePathVertices(), texture: nil, blendState: .alphaBlend)
        pass.end()
        return result
    }

    func testPathMaskFillPreservesVerticesRulesCopiesAndWholeOutputsOnGPU() throws {
        // Preserve the original binary-mask byte contract. Antialiased path
        // clipping is checked independently against fractional edge coverage.
        let device = try makeDevice()
        for size in [(24, 20), (31, 23)] {
            let width = CGFloat(size.0)
            let height = CGFloat(size.1)
            var nested = Path()
            nested.addRect(CGRect(x: 1.5, y: 1.5, width: width - 3, height: height - 3))
            nested.addRect(CGRect(x: width / 3, y: height / 3,
                                  width: width / 3, height: height / 3))
            let paths = [nested, Path(ellipseIn: CGRect(x: 2.25, y: 1.75,
                width: width - 5.5, height: height - 4.5))]
            let transforms: [CGAffineTransform] = [.identity,
                .init(a: 0.85, b: 0.125, c: -0.25, d: 1.05, tx: 3, ty: -1.25)]
            var controls: [String: [UInt8]] = [:]
            for (pathIndex, path) in paths.enumerated() {
                for (transformIndex, transform) in transforms.enumerated() {
                    for previous in [false, true] {
                        for evenOdd in [false, true] {
                            for inverse in [false, true] {
                                let (initialContext, commands) = try makeContext(
                                    device, width: size.0, height: size.1)
                                var context = initialContext
                                // Keep a real admitted rectangular clip across later path masks.
                                context.clip(to: Path(CGRect(x: 1, y: 1,
                                    width: width - 2, height: height - 2)))
                                context.transform = transform
                                var expectedPrevious: Texture?
                                if previous {
                                    let priorPath = Path(ellipseIn: CGRect(x: 0.25, y: 0.75,
                                        width: width * 0.92, height: height * 0.83))
                                    expectedPrevious = try referencePathMask(context, path: priorPath,
                                        evenOdd: false, inverse: false)
                                    context.clip(to: priorPath, style: .init(antialiased: false))
                                }
                                let parent = context
                                let parentMask = parent.maskTexture
                                let parentBounds = parent.clipBoundingRect
                                let parentCoverage = parent.storage.state.pointee.maskCoverageRect
                                let parentScissor = parent.storage.state.pointee.clipScissorRect
                                let firstEncoder = commands.encoders.count
                                context.clip(to: path, style: .init(eoFill: evenOdd, antialiased: false),
                                    options: inverse ? .inverse : [])
                                XCTAssertEqual(commands.encoders.count,
                                    firstEncoder + (previous ? 2 : 1))
                                let fill = commands.encoders[firstEncoder]
                                XCTAssertTrue(fill.isCompleted)
                                XCTAssertEqual(fill.vertexDraws.count, 1)
                                XCTAssertEqual(words(try XCTUnwrap(fill.vertexDraws.last)),
                                               words(referencePathVertices()))
                                let descriptor = commands.descriptors[firstEncoder]
                                XCTAssertEqual(descriptor.colorAttachments.first?.loadAction, .clear)
                                XCTAssertEqual(descriptor.colorAttachments.first?.storeAction, .store)
                                XCTAssertNotNil(descriptor.depthStencilAttachment.renderTarget)
                                XCTAssertTrue(parent.maskTexture === parentMask)
                                XCTAssertEqual(parent.clipBoundingRect, parentBounds)
                                XCTAssertEqual(parent.storage.state.pointee.maskCoverageRect, parentCoverage)
                                XCTAssertEqual(parent.storage.state.pointee.clipScissorRect, parentScissor)
                                XCTAssertEqual(context.storage.state.pointee.clipScissorRect, parentScissor)
                                XCTAssertEqual(context.clipBoundingRect,
                                    inverse ? parentBounds : parent.deviceClipBoundingRect
                                        .intersection(path.boundingBoxOfPath.applying(transform))
                                        .applying(transform.inverted()))
                                let coverage = path.boundingBoxOfPath
                                    .applying(transform.concatenating(context.viewTransform))
                                    .insetBy(dx: -2 / context.resolution.width,
                                             dy: -2 / context.resolution.height)
                                let expectedCoverage = inverse ? parentCoverage
                                    : parentCoverage.map { $0.intersection(coverage) } ?? coverage
                                XCTAssertEqual(context.storage.state.pointee.maskCoverageRect, expectedCoverage)
                                let actualMask = context.maskTexture
                                var expectedMask = try referencePathMask(parent, path: path,
                                    evenOdd: evenOdd, inverse: inverse)
                                if let expectedPrevious {
                                    expectedMask = try referenceResolve(parent, first: expectedPrevious,
                                        second: expectedMask, shader: .rcImage, opacity: 1, inverse: false)
                                }
                                let actualSource = try patternTexture(device, commands: commands,
                                    format: .rgba8Unorm, width: size.0, height: size.1, seed: 7)
                                let expectedSource = try patternTexture(device, commands: commands,
                                    format: .rgba8Unorm, width: size.0, height: size.1, seed: 7)
                                context.renderTargets.source = actualSource
                                let backdrop = context.backdrop
                                XCTAssertTrue(context.applyMaskToSource())
                                XCTAssertTrue(context.sourceTexture === actualSource)
                                XCTAssertTrue(context.backdrop === backdrop)
                                let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                                    renderTarget: expectedSource, loadAction: .load, clearColor: .clear,
                                    useStencil: false, useMSAA: false))
                                context.encodeDrawCommand(renderPass: pass, shader: .rcImage, stencil: .ignore,
                                    vertices: referenceVertices(opacity: 1), texture: expectedMask,
                                    blendState: intersection(inverse: false))
                                pass.end()
                                let readableActual = try readableMask(actualMask, in: context)
                                let readableExpected = try readableMask(expectedMask, in: context)
                                context.bindingSet1.setTexture(context.deviceResources.defaultMaskTexture, binding: 0)
                                complete(commands)
                                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                                let bytes = try read(readableActual, device: device)
                                XCTAssertEqual(bytes, try read(readableExpected, device: device))
                                XCTAssertGreaterThan(Set(bytes).count, 1)
                                let rgba = try read(actualSource, device: device)
                                XCTAssertEqual(rgba, try read(expectedSource, device: device))
                                XCTAssertGreaterThan(Set(rgba).count, 4)
                                if pathIndex == 0, transformIndex == 0, !previous {
                                    controls["\(evenOdd)-\(inverse)"] = bytes
                                }
                            }
                        }
                    }
                }
            }
            // Same-winding nested contours must distinguish the two rules.
            XCTAssertNotEqual(controls["false-false"], controls["true-false"])
            for evenOdd in [false, true] {
                let normal = try XCTUnwrap(controls["\(evenOdd)-false"])
                let inverse = try XCTUnwrap(controls["\(evenOdd)-true"])
                XCTAssertEqual(zip(normal, inverse).map { Int($0) + Int($1) },
                               Array(repeating: 255, count: size.0 * size.1))
            }
        }
    }

    func testLayerMaskKeepsPriorClipBoundsUntilMaskReplacement() throws {
        let device = try makeDevice()
        let (initial, commands) = try makeContext(device, width: 32, height: 24)
        var parent = initial
        parent.clip(to: Path(CGRect(x: 1, y: 2, width: 30, height: 20)))
        parent.clip(to: Path(ellipseIn: CGRect(x: 4, y: 3, width: 20, height: 16)))
        let mask = parent.maskTexture
        let coverage = try XCTUnwrap(parent.storage.state.pointee.maskCoverageRect)
        let scissor = try XCTUnwrap(parent.storage.state.pointee.clipScissorRect)

        var child = parent
        child.clipToLayer(opacity: 0.75, options: .inverse) { layer in
            layer.fill(Path(CGRect(x: 0, y: 0, width: 28, height: 12)), with: .color(.white))
            layer.fill(Path(CGRect(x: 0, y: 9, width: 12, height: 15)), with: .color(.white))
        }
        XCTAssertFalse(child.maskTexture === mask)
        XCTAssertEqual(child.storage.state.pointee.maskCoverageRect, coverage)
        XCTAssertEqual(child.storage.state.pointee.clipScissorRect, scissor)

        var replacement = child
        replacement.maskTexture = initial.maskTexture
        XCTAssertNil(replacement.storage.state.pointee.maskCoverageRect)
        XCTAssertNil(replacement.storage.state.pointee.clipScissorRect)
        XCTAssertEqual(child.storage.state.pointee.maskCoverageRect, coverage)
        XCTAssertEqual(child.storage.state.pointee.clipScissorRect, scissor)
        XCTAssertTrue(parent.maskTexture === mask)
        XCTAssertEqual(parent.storage.state.pointee.maskCoverageRect, coverage)
        XCTAssertEqual(parent.storage.state.pointee.clipScissorRect, scissor)
        complete(commands)
    }

    func testEmptyPathClipsSuppressDrawingAndKeepCopiesIsolated() throws {
        let device = try makeDevice()
        var moveOnly = Path()
        moveOnly.move(to: CGPoint(x: 4, y: 4))
        for path in [Path(), moveOnly, Path(CGRect(x: 4, y: 4, width: 0, height: 12))] {
            for inverse in [false, true] {
                for recorded in [false, true] {
                    let (root, commands) = try makeContext(device, width: 32, height: 32)
                    var context = recorded ? root.recordingContext(size: CGSize(width: 32, height: 32)) : root
                    let sibling = context
                    context.clip(to: path, options: inverse ? .inverse : [])
                    if inverse {
                        XCTAssertEqual(context.clipBoundingRect, sibling.clipBoundingRect)
                    } else {
                        XCTAssertTrue(context.clipBoundingRect.isNull)
                    }
                    XCTAssertEqual(sibling.clipBoundingRect, CGRect(x: 0, y: 0, width: 32, height: 32))
                    root.clear(with: .clear)
                    context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)), with: .color(.red))
                    if recorded { try XCTUnwrap(context.recording).moveContents().draw(in: root) }
                    complete(commands)
                    let rgba = try read(root.backdrop, device: device)
                    let alpha = stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] }
                    XCTAssertEqual(alpha, Array(repeating: inverse ? UInt8(255) : UInt8(0), count: 1024))
                    XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                }
            }
        }
    }

    func testPathMaskEmptyAndRecordingBranchesPreserveEncoderLifetime() throws {
        let device = try makeDevice()
        let (initialContext, commands) = try makeContext(device, width: 24, height: 20)
        var context = initialContext
        let mask = context.maskTexture
        let bounds = context.clipBoundingRect
        context.clip(to: Path(), options: .inverse)
        XCTAssertTrue(commands.encoders.isEmpty)
        XCTAssertEqual(context.clipBoundingRect, bounds)
        context.clip(to: Path())
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertTrue(try XCTUnwrap(commands.encoders.last).isCompleted)
        XCTAssertTrue(try XCTUnwrap(commands.encoders.last).vertexDraws.isEmpty)
        XCTAssertFalse(context.maskTexture === mask)
        XCTAssertTrue(context.clipBoundingRect.isNull)
        context.clip(to: Path(CGRect(x: 2, y: 2, width: 18, height: 14)))
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        XCTAssertTrue(context.clipBoundingRect.isNull)
        let passCount = commands.encoders.count
        let clippedMask = context.maskTexture
        var recording = context.recordingContext(size: CGSize(width: 24, height: 20))
        recording.translateBy(x: 1.25, y: -0.75)
        let transform = recording.transform
        recording.clip(to: Path(ellipseIn: CGRect(x: 2, y: 3, width: 12, height: 10)),
            style: .init(eoFill: true), options: .inverse)
        XCTAssertEqual(commands.encoders.count, passCount)
        XCTAssertEqual(recording.recordedClips.count, 1)
        XCTAssertEqual(recording.recordedClips.first?.transform, transform)
        XCTAssertTrue(context.maskTexture === clippedMask)
        complete(commands)
    }
}
