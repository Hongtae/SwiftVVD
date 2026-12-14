import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPaintOutcomeTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)

    @MainActor
    private func withDevice(_ body: (GraphicsDeviceContext, CommandQueue) throws -> Void) async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            try withExtendedLifetime(resources) { try body(device, queue) }
        }
    }

    private func makeContext(_ commands: CommandBuffer, viewport: CGRect? = nil,
                             resolution: CGSize? = nil) throws -> GraphicsContext {
        let rect = viewport ?? self.viewport
        return try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: rect, contentOffset: .zero, contentScaleFactor: 1,
            resolution: resolution ?? rect.size, commandBuffer: commands))
    }

    @discardableResult
    private func read(_ context: GraphicsContext, device: GraphicsDeviceContext) throws -> [UInt8] {
        context.finish()
        let done = DispatchSemaphore(value: 0)
        context.commandBuffer.addCompletedHandler { _ in done.signal() }
        try context.commandBuffer.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
        return try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop),
                                 device: device)
    }

    private func image(_ color: BackendColor, device: GraphicsDeviceContext) throws -> VUI.Image {
        let context = try makeContext(XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        context.clear(with: color)
        try read(context, device: device)
        return VUI.Image(decorative: context.backdrop, scale: 1, orientation: .up)
    }

    @MainActor
    func testImageClipOutsideTheTargetIsEmptyWithoutInvalidatingTheFrame() async throws {
        try await withDevice { device, queue in
            let source = try image(.white, device: device)
            for replay in [false, true] {
                for inverse in [false, true] {
                    for x in [4, 64] {
                        let target = try makeContext(XCTUnwrap(queue.makeCommandBuffer()))
                        target.clear(with: .clear)
                        var drawing = replay ? target.recordingContext(size: viewport.size) : target
                        drawing.clipToLayer(options: inverse ? .inverse : []) { layer in
                            layer.draw(source, in: CGRect(x: x, y: 4, width: 8, height: 8))
                        }
                        drawing.fill(Path(viewport), with: .color(.red))
                        if replay { try XCTUnwrap(drawing.recording).moveContents().draw(in: target) }
                        let pixels = try read(target, device: device)
                        let count = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 0 }.count
                        let covered = x == 4 ? 64 : 0
                        XCTAssertEqual(count, inverse ? 1024 - covered : covered,
                                       "replay \(replay), inverse \(inverse), x \(x)")
                        XCTAssertFalse(target.drawingBackend.renderFrame.hasInvalidResults)
                    }
                }
            }
        }
    }

    @MainActor
    func testFailedImageClipDoesNotExposeUnclippedPaint() async throws {
        try await withDevice { device, queue in
            let source = try image(.white, device: device)
            for inverse in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var context = try makeContext(commands)
                context.clear(with: .clear)
                commands.rejectNextRenderEncoder = true
                context.clipToLayer(options: inverse ? .inverse : []) { layer in
                    layer.draw(source, in: viewport.insetBy(dx: 4, dy: 4))
                }
                XCTAssertFalse(commands.rejectNextRenderEncoder)
                XCTAssertTrue(context.drawingBackend.renderFrame.hasInvalidResults)
                context.fill(Path(viewport), with: .color(.red))
                XCTAssertTrue(try read(context, device: device).allSatisfy { $0 == 0 })
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
            }
        }
    }

    @MainActor
    func testImageShadowBlendInOffsetViewport() async throws {
        try await withDevice { device, queue in
            let source = try image(.white, device: device).interpolation(.low)
            for offset in [0, 8] {
                let rect = CGRect(x: offset, y: offset, width: 64, height: 48)
                let size = CGSize(width: 64 + 2 * offset, height: 48 + 2 * offset)
                for mode: GraphicsContext.BlendMode in [.normal, .multiply] {
                    var context = try makeContext(XCTUnwrap(queue.makeCommandBuffer()),
                                                  viewport: rect, resolution: size)
                    context.clear(with: .white)
                    context.addFilter(.shadow(color: .black, radius: 2, blendMode: mode,
                                              options: .shadowOnly))
                    context.draw(source, in: CGRect(x: 12, y: 12, width: 16, height: 16))
                    let pixels = try read(context, device: device)
                    let i = ((20 + offset) * Int(size.width) + 20 + offset) * 4
                    XCTAssertLessThanOrEqual(pixels[i], 2, "offset \(offset), mode \(mode)")
                    XCTAssertEqual(pixels[i + 3], 255)
                    XCTAssertTrue(context.contentBoundsState.hasCompositableContent)
                    XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults)
                }
            }
        }
    }

    @MainActor
    func testRejectedBlurBlendDoesNotPublishContentBounds() async throws {
        try await withDevice { device, queue in
            for reject in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var context = try makeContext(commands)
                context.clear(with: .blue)
                let source = context.renderTargets.source
                var copied = false
                commands.onDidEndRenderEncoding = { [weak commands] _, descriptor in
                    if descriptor.colorAttachments.first?.renderTarget === source {
                        copied = true
                        commands?.rejectNextRenderEncoder = reject
                    }
                }
                context.addFilter(.blur(radius: 2))
                let rect = viewport.insetBy(dx: 8, dy: 8)
                let style = try XCTUnwrap(context.storage.state.pointee.style
                    as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)
                let handled = context.drawWithBlurInput(bounds: rect, style: style,
                                                        minimumScale: 1, requiresInputLayer: true) {
                    $0.fill(Path(rect), with: .color(VUI.Color(red: 1, green: 0, blue: 0)))
                }
                commands.onDidEndRenderEncoding = nil
                XCTAssertTrue(handled)
                XCTAssertTrue(copied)
                XCTAssertFalse(commands.rejectNextRenderEncoder)
                let pixels = try read(context, device: device)
                let i = (16 * 32 + 16) * 4
                XCTAssertEqual(Array(pixels[i..<(i + 4)]), reject ? [0, 0, 255, 255] : [255, 0, 0, 255])
                XCTAssertEqual(context.contentBoundsState.hasCompositableContent, !reject)
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
            }
        }
    }

    @MainActor
    func testMissingImagePaintPreservesDestinationAndAllowsFollowingWork() async throws {
        try await withDevice { device, queue in
            let paint = GraphicsContext.Shading.tiledImage(VUI.Image("__missing_path_paint__"))
            let rect = viewport.insetBy(dx: 4, dy: 4)
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.closeSubpath()
            for operation in 0..<3 {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var context = try makeContext(commands)
                context.clear(with: .blue)
                context.blendMode = .copy
                switch operation {
                case 0: context.draw(shading: paint, bounds: viewport)
                case 1: context.fill(path, with: paint)
                default: context.stroke(path, with: paint, lineWidth: 3)
                }
                XCTAssertFalse(context.contentBoundsState.hasCompositableContent, "operation \(operation)")
                context.blendMode = .normal
                context.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 2)),
                             with: .color(.white))
                let pixels = try read(context, device: device)
                XCTAssertEqual(Array(pixels.prefix(4)), [255, 255, 255, 255])
                XCTAssertTrue(stride(from: 3 * 32 * 4, to: pixels.count, by: 4).allSatisfy {
                    pixels[$0] == 0 && pixels[$0 + 1] == 0 && pixels[$0 + 2] == 255 && pixels[$0 + 3] == 255
                }, "operation \(operation)")
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
            }
        }
    }

    @MainActor
    func testRejectedChildClearDoesNotHandOutUninitializedTexture() async throws {
        try await withDevice { device, queue in
            for sized in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let context = try makeContext(commands)
                context.clear(with: .blue)
                commands.rejectNextRenderEncoder = true
                let rejected = sized ? context.makeLayerContext(viewport.size) : context.makeLayerContext()
                XCTAssertNil(rejected)
                XCTAssertFalse(commands.rejectNextRenderEncoder)
                let following = try XCTUnwrap(context.makeLayerContext())
                let pixels = try read(context, device: device)
                XCTAssertEqual(Array(pixels.prefix(4)), [0, 0, 255, 255])
                let child = try readGraphicsRGBA8(following.backdrop, device: device)
                XCTAssertTrue(child.allSatisfy { $0 == 0 })
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
            }
        }
    }

    @MainActor
    func testClearFilterInputRemainsValidForCopyAndAlphaInversion() async throws {
        try await withDevice { device, queue in
            let source = try image(.clear, device: device).interpolation(.low)
            for inverse in [false, true] {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                var context = try makeContext(commands)
                context.clear(with: .blue)
                let rect = viewport.insetBy(dx: 2, dy: 2)
                if inverse {
                    context.addFilter(.shadow(color: .black, radius: 2,
                                              options: [.invertsAlpha, .shadowOnly]))
                    context.draw(source, in: rect)
                } else {
                    context.blendMode = .copy
                    context.addFilter(.blur(radius: 6))
                    let style = try XCTUnwrap(context.storage.state.pointee.style
                        as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)
                    XCTAssertTrue(context.drawWithBlurInput(bounds: rect, style: style,
                        minimumScale: 1, requiresInputLayer: true) {
                        $0.draw(source, in: rect)
                    })
                }
                let pixels = try read(context, device: device)
                let index = (16 * 32 + 16) * 4
                XCTAssertEqual(Array(pixels[index..<(index + 4)]),
                               inverse ? [0, 0, 0, 255] : [0, 0, 0, 0])
            }
        }
    }

    @MainActor
    func testMissingFilterPaintDoesNotReplaceBackdropOrCreateInvertedShadow() async throws {
        try await withDevice { device, queue in
            let paint = GraphicsContext.Shading.tiledImage(VUI.Image("__missing_filtered_paint__"))
            let rect = viewport.insetBy(dx: 2, dy: 2)
            enum Stage: CaseIterable {
                case blur, sampledBlur, zeroRadius, direct, shadowOnly, inverse, grouped
            }
            for stage in Stage.allCases {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var context = try makeContext(commands)
                context.clear(with: .blue)
                func draw(_ input: GraphicsContext) {
                    input.draw(shading: paint, bounds: rect)
                }
                switch stage {
                case .blur, .sampledBlur:
                    context.blendMode = .copy
                    context.addFilter(.blur(radius: 6))
                    if stage == .blur {
                        context.fill(Path(rect), with: paint)
                    } else {
                        let style = try XCTUnwrap(context.storage.state.pointee.style
                            as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)
                        XCTAssertTrue(context.drawWithBlurInput(bounds: rect, style: style,
                            minimumScale: 1, requiresInputLayer: true, content: draw))
                    }
                default:
                    let options: GraphicsContext.ShadowOptions = stage == .inverse
                        ? [.invertsAlpha, .shadowOnly] : (stage == .grouped ? [] : .shadowOnly)
                    let radius: CGFloat = stage == .zeroRadius || stage == .direct ? 0 : 2
                    context.addFilter(.shadow(color: .black, radius: radius, x: 2,
                                              blendMode: stage == .direct ? .colorDodge : .normal,
                                              options: options))
                    XCTAssertTrue(context.drawWithSampledShadowInput(bounds: rect,
                        minimumScale: 1, content: draw))
                }
                let pixels = try read(context, device: device)
                let changed = stride(from: 0, to: pixels.count, by: 4).filter {
                    pixels[$0] != 0 || pixels[$0 + 1] != 0 || pixels[$0 + 2] != 255 || pixels[$0 + 3] != 255
                }
                XCTAssertEqual(changed.count, 0, "\(stage)")
                XCTAssertFalse(context.contentBoundsState.hasCompositableContent, "\(stage)")
                XCTAssertTrue(context.contentBoundsState.compositableBounds.isNull, "\(stage)")
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
            }
        }
    }

    @MainActor
    func testLayerConsumesPendingThresholdBoundsAndPixelsTogether() async throws {
        try await withDevice { device, queue in
            let rect = CGRect(x: 5, y: 5, width: 8, height: 8)
            for mode: GraphicsContext.BlendMode in [.normal, .copy] {
                for recorded in [false, true] {
                    var context = try makeContext(XCTUnwrap(queue.makeCommandBuffer()))
                    context.clear(with: .blue)
                    context.blendMode = mode
                    func layer(_ drawing: GraphicsContext) {
                        drawing.drawLayer { child in
                            child.addFilter(.alphaThreshold(min: 0.5, color: Color(.sRGB, red: 1, green: 0, blue: 0)))
                            for offset: CGFloat in [0, 12] {
                                child.fill(Path(rect.offsetBy(dx: offset, dy: 0)), with: .color(.white),
                                           style: .init(antialiased: false))
                            }
                        }
                    }
                    if recorded {
                        var recorder = context.recordingContext(size: viewport.size)
                        recorder.blendMode = mode
                        layer(recorder)
                        context.blendMode = .normal
                        recorder.recording!.moveContents().draw(in: context)
                    } else {
                        layer(context)
                    }
                    let pixels = try read(context, device: device)
                    let label = "\(mode), recorded \(recorded)"
                    for x in [8, 20] {
                        let start = (8 * 32 + x) * 4
                        XCTAssertEqual(Array(pixels[start..<(start + 4)]), [255, 0, 0, 255], label)
                    }
                    XCTAssertTrue(context.contentBoundsState.hasCompositableContent, label)
                }
            }
        }
    }

    @MainActor
    func testLayerCannotCopyAnImageFromAnotherDevice() async throws {
        try await withDevice { device, queue in
            let source = try image(.white, device: device).interpolation(.low)
            let receiver = GraphicsDeviceFeatureMask(device.device, features: device.device.features)
            let receivingQueue = receiver.wrapping(queue)
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: receivingQueue))
            defer { withExtendedLifetime(resources) {} }
            for mode: GraphicsContext.BlendMode in [.normal, .multiply] {
                var context = try makeContext(XCTUnwrap(receivingQueue.makeCommandBuffer()))
                context.clear(with: .blue)
                context.blendMode = .copy
                context.rasterizeLayer(in: viewport) { layer, _ in
                    layer.drawingBackend.copiesLayerContents = true
                    layer.blendMode = mode
                    layer.draw(source, in: viewport.insetBy(dx: 4, dy: 4))
                }
                let pixels = try read(context, device: device)
                let start = (16 * 32 + 16) * 4
                XCTAssertEqual(Array(pixels[start..<(start + 4)]), [0, 0, 255, 255])
                XCTAssertFalse(context.contentBoundsState.hasCompositableContent)
            }
        }
    }

    @MainActor
    func testLayerCannotCopyAnUnavailablePaint() async throws {
        try await withDevice { device, queue in
            let rect = viewport.insetBy(dx: 4, dy: 4)
            let missing = GraphicsContext.Shading.tiledImage(VUI.Image("__missing_layer_paint__"))
            for sized in [false, true] {
                var context = try makeContext(XCTUnwrap(queue.makeCommandBuffer()))
                context.clear(with: .blue)
                context.blendMode = .copy
                if sized {
                    context.drawLayer(in: viewport) { layer, _ in
                        layer.fill(Path(rect), with: missing)
                    }
                } else {
                    context.drawLayer { layer in
                        layer.fill(Path(rect), with: missing)
                    }
                }
                let pixels = try read(context, device: device)
                let start = (16 * 32 + 16) * 4
                XCTAssertEqual(Array(pixels[start..<(start + 4)]), [0, 0, 255, 255], "sized \(sized)")
                XCTAssertFalse(context.contentBoundsState.hasCompositableContent, "sized \(sized)")
            }
        }
    }

    @MainActor
    func testLayerDoesNotReplaceDestinationAfterARejectedEncoder() async throws {
        try await withDevice { device, queue in
            let rect = viewport.insetBy(dx: 4, dy: 4)
            for path in 0..<4 {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var context = try makeContext(commands)
                context.clear(with: .blue)
                context.blendMode = .copy
                context.rasterizeLayer(in: viewport) { layer, _ in
                    if path != 0 { layer.drawingBackend.copiesLayerContents = true }
                    if path == 2 { layer.addFilter(.blur(radius: 12)) }
                    if path == 3 { layer.blendMode = .multiply }
                    commands.rejectNextRenderEncoder = true
                    layer.fill(Path(rect), with: .color(.white))
                    layer.finish()
                }
                XCTAssertFalse(commands.rejectNextRenderEncoder)
                let pixels = try read(context, device: device)
                let start = (16 * 32 + 16) * 4
                XCTAssertEqual(Array(pixels[start..<(start + 4)]), [0, 0, 255, 255], "draw \(path)")
                XCTAssertFalse(context.contentBoundsState.hasCompositableContent, "draw \(path)")
            }
        }
    }

    @MainActor
    func testRejectedLayerPropagatesThroughEmptyParentsButKeepsCompletedSiblings() async throws {
        try await withDevice { device, queue in
            let rect = viewport.insetBy(dx: 4, dy: 4)
            let missing = GraphicsContext.Shading.tiledImage(VUI.Image("__missing_parent_paint__"))
            for sibling in 0...2 {
                var context = try makeContext(XCTUnwrap(queue.makeCommandBuffer()))
                context.clear(with: .blue)
                context.blendMode = .copy
                context.drawLayer { parent in
                    if sibling == 1 { parent.fill(Path(rect), with: .color(.white)) }
                    parent.drawLayer { $0.fill(Path(rect), with: missing) }
                    if sibling == 2 { parent.fill(Path(rect), with: .color(.white)) }
                }
                let pixels = try read(context, device: device)
                let start = (16 * 32 + 16) * 4
                let center: [UInt8] = sibling == 0 ? [0, 0, 255, 255] : [255, 255, 255, 255]
                XCTAssertEqual(Array(pixels[start..<(start + 4)]), center, "sibling \(sibling)")
                XCTAssertEqual(Array(pixels.prefix(4)), sibling == 0 ? center : [0, 0, 0, 0])
                XCTAssertEqual(context.contentBoundsState.hasCompositableContent, sibling != 0)
            }
        }
    }

    @MainActor
    func testDroppedThresholdPassPreservesEarlierInkAndAllowsNewDraws() async throws {
        try await withDevice { device, queue in
            for reject in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let context = try makeContext(commands)
                context.clear(with: .blue)
                let prior = CGRect(x: 2, y: 2, width: 4, height: 4)
                context.fill(Path(prior), with: .color(.white))
                context.finish()
                let earlier = context.contentBoundsState.compositableBounds
                XCTAssertEqual(earlier, prior)
                var filtered = context
                filtered.addFilter(.alphaThreshold(min: 0.5, color: Color(.sRGB, red: 1, green: 0, blue: 0)))
                let rect = CGRect(x: 10, y: 10, width: 8, height: 8)
                filtered.fill(Path(rect), with: .color(.white), style: .init(antialiased: false))
                let pending = try XCTUnwrap(filtered.drawingBackend.renderPass)
                XCTAssertFalse(pending.isFinished)
                commands.rejectNextRenderEncoder = reject
                context.finish()
                XCTAssertTrue(pending.isFinished)
                XCTAssertFalse(commands.rejectNextRenderEncoder)
                let ink = context.contentBoundsState.compositableBounds
                XCTAssertEqual(ink, reject ? earlier : earlier.union(rect))
                context.fill(Path(CGRect(x: 22, y: 22, width: 4, height: 4)), with: .color(.white))
                let pixels = try read(context, device: device)
                func sample(_ x: Int) -> [UInt8] {
                    let index = (x * 32 + x) * 4
                    return Array(pixels[index..<(index + 4)])
                }
                XCTAssertEqual(sample(3), [255, 255, 255, 255])
                XCTAssertEqual(sample(12), reject ? [0, 0, 255, 255] : [255, 0, 0, 255])
                XCTAssertEqual(sample(23), [255, 255, 255, 255])
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
            }
        }
    }

    @MainActor
    func testUnresolvedImagePaintDoesNotPublishGlyphMasksOrBounds() async throws {
        try await withDevice { device, queue in
            let owner = StyleTestAppContext(graphicsDeviceContext: device)
            let previous = appContext
            appContext = owner
            defer {
                appContext = previous
                withExtendedLifetime(owner) {}
            }
            var root = URL(fileURLWithPath: #filePath)
            for _ in 0..<5 { root.deleteLastPathComponent() }
            let font = root.appendingPathComponent(
                "Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
            let source = try image(.red, device: device)
            for bitmap in [true, false] {
                for missing in [true, false] {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                    var context = try makeContext(commands)
                    context.environment.defaultFontRenderingMode = bitmap ? .bitmap() : .vector()
                    context.clear(with: .clear)
                    var text = context.resolve(Text("I").font(.file(font, size: 21)))
                    text.shading = .tiledImage(missing ? VUI.Image("__missing_glyph_paint__") : source)
                    context.draw(text, at: CGPoint(x: 4, y: 2), anchor: .topLeading)
                    let pixels = try read(context, device: device)
                    let ink = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 3] > 0 }
                    XCTAssertEqual(ink.isEmpty, missing, "bitmap \(bitmap), missing \(missing)")
                    XCTAssertTrue(ink.allSatisfy { pixels[$0 + 1] == 0 && pixels[$0 + 2] == 0 })
                    XCTAssertEqual(context.contentBoundsState.hasCompositableContent, !missing)
                    XCTAssertEqual(context.contentBoundsState.compositableBounds.isNull, missing)
                    XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
                }
            }
        }
    }
}
