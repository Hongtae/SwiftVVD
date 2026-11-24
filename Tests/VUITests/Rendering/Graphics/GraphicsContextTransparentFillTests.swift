import XCTest
import VVD
@testable import VUI

final class GraphicsContextTransparentFillTests: XCTestCase {
    private final class PaintCalls: @unchecked Sendable {
        var count = 0
        var color = VUI.Color.clear
    }
    private struct WatchedStyle: ShapeStyle {
        let calls: PaintCalls
        func _apply(to shape: inout _ShapeStyle_Shape) {
            calls.count += 1
            shape.resolvedShading = .color(calls.color)
        }
    }
    private func context(_ buffer: any CommandBuffer, scale: CGFloat = 1,
                         msaa: Bool = true, size: CGSize = CGSize(width: 32, height: 32),
                         viewport: CGRect? = nil) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: viewport ?? CGRect(origin: .zero, size: size * scale),
            contentOffset: .zero, contentScaleFactor: scale,
            resolution: size * scale, commandBuffer: buffer))
    }
    private var path: Path {
        Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
             cornerRadius: 3.5)
    }

    func testTransparentFillKeepsCompositionRecordingBoundsAndPaintEvaluation() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let context = try context(buffer)
        let calls = PaintCalls()
        let shading = GraphicsContext.Shading.style(WatchedStyle(calls: calls))
        context.fill(path, with: shading)
        XCTAssertEqual(buffer.descriptors.count, 1)
        XCTAssertNil(buffer.descriptors.first?.depthStencilAttachment.renderTarget)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(context.contentBoundingRect, path.boundingBoxOfPath)
        let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
        recording.fill(path, with: shading)
        let recorded = try XCTUnwrap(recording.recording)
        XCTAssertEqual(recorded.items.count, 1)
        XCTAssertEqual(calls.count, 2)
        recorded.draw(in: context)
        XCTAssertEqual(buffer.descriptors.count, 2)
        XCTAssertEqual(calls.count, 2)
        let moved = recorded.moveContents()
        moved.draw(in: context)
        XCTAssertEqual(buffer.descriptors.count, 3)
        XCTAssertEqual(calls.count, 2)
        calls.color = .red
        moved.draw(in: context)
        XCTAssertEqual(buffer.descriptors.count, 4)
        XCTAssertEqual(calls.count, 2)
        context.fill(path, with: shading)
        XCTAssertEqual(buffer.descriptors.count, 6)
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(context.contentBoundingRect, path.boundingBoxOfPath)
    }

    func testTransparentFillPassAdmissionDependsOnResolvedAlphaAndBlend() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        for scene in 0..<15 {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try context(buffer, viewport: scene == 11 ? CGRect(x: 4, y: 0, width: 28, height: 32) : nil)
            var shading = GraphicsContext.Shading.color(.clear)
            switch scene {
            case 1: context.blendMode = .copy
            case 2: context.blendMode = .destinationIn
            case 3: context.blendMode = .clear
            case 4: context.opacity = .infinity
            case 5: context.opacity = Double.greatestFiniteMagnitude
            case 6:
                var matrix = ColorMatrix.identity
                matrix.a5 = 0.25
                context.addFilter(.colorMatrix(matrix))
            case 7: context.addFilter(.blur(radius: 2))
            case 8:
                shading = .linearGradient(Gradient(colors: [.clear, .clear]),
                    startPoint: .zero, endPoint: CGPoint(x: 32, y: 32))
            case 9:
                shading = .color(.sRGBLinear, red: .nan, green: 0, blue: 0, opacity: 0)
            case 10: shading = .color(.red.opacity(0.0001))
            case 12: context.opacity = -1
            case 13: context.opacity = .nan
            case 14:
                shading = .color(.sRGBLinear, red: 2.5, green: 0, blue: 0, opacity: 0)
            default: break
            }
            context.fill(path, with: shading)
            if [0, 1, 2, 3, 7].contains(scene) {
                // The prepared primitive applies copy, destination-in and clear
                // directly. A transparent blur needs no extra effect pass.
                XCTAssertEqual(buffer.descriptors.count, 1, "scene \(scene)")
            } else {
                XCTAssertGreaterThanOrEqual(buffer.descriptors.count, 2, "scene \(scene)")
            }
        }
    }

    func testEmptyAndRejectedFillsResolveStyleBeforeGeometryRejection() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let context = try context(try XCTUnwrap(queue.makeCommandBuffer()))
        let calls = PaintCalls()
        let shading = GraphicsContext.Shading.style(WatchedStyle(calls: calls))
        context.fill(Path(), with: shading)
        context.fill(Path(ellipseIn: CGRect(x: 80, y: 0, width: 10, height: 10)), with: shading)
        XCTAssertEqual(calls.count, 2)
    }

    // Compare full source rasterization with the optimized path under the
    // same composition rules, including subsequent target reuse.
    func testTransparentFillPreservesWholeTargetPixelsAndBounds() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        func render(scene: Int, scale: CGFloat, msaa: Bool, opacity: Double, size: CGSize, mode: Int) throws -> ([UInt8], CGRect) {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try context(buffer, scale: scale, msaa: msaa, size: size)
            // Normal composition also clears hidden RGB at zero destination alpha.
            context.clear(with: BackendColor(r: 0.15, g: 0.4, b: 0.7, a: scene == 0 ? 0 : 0.65))
            if scene != 0 {
                context.fill(Path(ellipseIn: CGRect(x: 1, y: 2, width: 15, height: 18)), with: .color(.blue.opacity(0.43)))
            }
            var path = self.path
            var shading = GraphicsContext.Shading.color(.clear)
            var style = FillStyle()
            switch scene {
            case 1: shading = .color(.red.opacity(0.37))
            case 2: shading = .style(WatchedStyle(calls: PaintCalls()))
            case 3: shading = .color(.red.opacity(0))
            case 4:
                shading = .linearGradient(Gradient(colors: [.clear, .clear]),
                    startPoint: .zero, endPoint: CGPoint(x: 32, y: 16))
            case 5: context.clip(to: Path(CGRect(x: 8, y: 4, width: 12, height: 24)))
            case 6: context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 4, width: 12, height: 24)))
            case 7:
                context.clipToLayer { $0.fill(Path(ellipseIn: CGRect(x: 5, y: 3, width: 22, height: 25)), with: .color(.white.opacity(0.37))) }
            case 8: context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0))
            case 9: context.blendMode = .copy
            case 10: context.blendMode = .destinationIn
            case 11: context.blendMode = .clear
            case 12:
                var matrix = ColorMatrix.identity
                matrix.a5 = 0.25
                context.addFilter(.colorMatrix(matrix))
            case 13: context.addFilter(.shadow(color: .red, radius: 3, x: 4, y: 1))
            case 14: context.addFilter(.blur(radius: 3))
            case 15: context.opacity = 0
            case 16: context.concatenate(CGAffineTransform(a: -1, b: 0.125, c: 0.25, d: 0.8, tx: 30, ty: 1.5))
            case 17: context.clipBoundingRect = CGRect(x: 24, y: 24, width: 4, height: 4)
            case 18:
                path.addEllipse(in: CGRect(x: 8, y: 6, width: 10, height: 12))
                style = FillStyle(eoFill: true)
            case 19:
                context.viewTransform = context.viewTransform.concatenating(
                    CGAffineTransform(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 0.1, ty: -0.2))
            default: break
            }
            context.opacity *= opacity
            switch mode {
            case 0: context.referenceUnskippedFill(path, with: shading, style: style)
            case 1: context.fill(path, with: shading, style: style)
            default:
                let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
                recording.fill(path, with: shading, style: style)
                XCTAssertEqual(recording.recording?.items.count, 1)
                recording.recording!.moveContents().draw(in: context)
            }
            if scene != 0 {
                context.fill(Path(ellipseIn: CGRect(x: 18.25, y: 2.5, width: 10.5, height: 13.75)),
                             with: .color(.green.opacity(0.51)))
            }
            let done = expectation(description: "GPU completed")
            buffer.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try buffer.commit())
            wait(for: [done], timeout: 10)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
            return (pixels, context.contentBoundingRect)
        }
        for scene in 0..<20 {
            for scale: CGFloat in [1, 2] {
                for msaa in [false, true] {
                    for opacity in [1.0, 0.5] {
                        for size in [CGSize(width: 32, height: 32), CGSize(width: 31, height: 29)] {
                            let expected = try render(scene: scene, scale: scale, msaa: msaa, opacity: opacity, size: size, mode: 0)
                            if scene == 0 { XCTAssertTrue(expected.0.allSatisfy { $0 == 0 }) }
                            for mode in [1, 2] {
                                let actual = try render(scene: scene, scale: scale, msaa: msaa, opacity: opacity, size: size, mode: mode)
                                XCTAssertEqual(zip(actual.0, expected.0).filter { $0 != $1 }.count, 0,
                                    "scene \(scene), scale \(scale), MSAA \(msaa), opacity \(opacity), size \(size), mode \(mode)")
                                XCTAssertEqual(actual.1, expected.1)
                            }
                        }
                    }
                }
            }
        }
    }
}

private extension GraphicsContext {
    func referenceUnskippedFill(_ path: Path, with shading: Shading, style: FillStyle = FillStyle()) {
        if shading.properties.isEmpty { return }
        if recording != nil, record(bounds: path.boundingBoxOfPath, .fill(path, shading, style)) { return }
        if isSourceBoundsOutsideDestination(path.boundingBoxOfPath) {
            recordContentBounds(path.boundingBoxOfPath)
            return
        }

        if let plane = SolidColorPlane(path: path, shading: shading, style: style, context: self) {
            plane.draw(in: self)
            recordContentBounds(path.boundingBoxOfPath)
            return
        }

        if let primitive = analyticShadowPrimitive(path, shading: shading, style: style) {
            if let group = PrimitiveShadowGroup(source: primitive, context: self) {
                group.draw(in: self)
                recordContentBounds(path.boundingBoxOfPath)
                return
            }
            if let renderPass = beginRenderPass(enableStencil: false, enableMSAA: false) {
                let encoded = encodePrimitive(renderPass: renderPass, primitive: primitive, transform: transform)
                renderPass.end()
                if encoded {
                    drawSource(primitive: primitive)
                    recordContentBounds(path.boundingBoxOfPath)
                    return
                }
            }
        }

        let isAntialiased = self.environment.disableMSAA == false && style.isAntialiased
        if let renderPass = self.beginRenderPass(enableStencil: true, enableMSAA: isAntialiased) {
            if self.encodeStencilPathFillCommand(renderPass: renderPass,
                                                 path: path) {

                let stencil: _Stencil = style.isEOFilled ? .testEven : .testNonZero
                let resolved = resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
                self.encodeShadingBoxCommand(renderPass: renderPass,
                                             resolvedShading: resolved,
                                             stencil: stencil,
                                             blendState: .opaque,
                                             bounds: path.boundingBoxOfPath)
                renderPass.end()
                self.drawSource(coverage: .fill(path, style),
                                colorOperations: resolved.supportsColorOperations,
                                colorInput: resolved.resolvedColorInput)
                self.recordContentBounds(path.boundingBoxOfPath)
            } else {
                renderPass.end()
            }
        }
    }
}
