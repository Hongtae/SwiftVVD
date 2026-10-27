import XCTest
import VVD
@testable import VUI

final class GraphicsContextSolidRoundedFillTests: XCTestCase {
    private final class Calls: @unchecked Sendable { var count = 0 }
    private struct WatchedStyle: ShapeStyle {
        let calls: Calls
        func _apply(to shape: inout _ShapeStyle_Shape) {
            calls.count += 1
            shape.resolvedShading = .color(.red.opacity(0.37))
        }
    }
    private var path: Path {
        Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
    }
    private func context(_ buffer: any CommandBuffer, scale: CGFloat = 1,
                         msaa: Bool = true, size: CGSize = CGSize(width: 32, height: 32)) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(origin: .zero, size: size * scale), contentOffset: .zero,
            contentScaleFactor: scale, resolution: size * scale, commandBuffer: buffer))
    }

    func testSolidRoundedFillKeepsSourceCompositionMSAAAndPaintEvaluationWithoutStencil() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        for msaa in [false, true] {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let context = try context(buffer, msaa: msaa)
            let calls = Calls()
            let shading = GraphicsContext.Shading.style(WatchedStyle(calls: calls))
            context.fill(path, with: shading)
            XCTAssertEqual(buffer.descriptors.count, 2)
            XCTAssertNil(buffer.descriptors[0].depthStencilAttachment.renderTarget)
            XCTAssertEqual(buffer.descriptors[0].colorAttachments[0].renderTarget?.sampleCount, msaa ? 4 : 1)
            XCTAssertEqual(buffer.descriptors[0].colorAttachments[0].loadAction, .clear)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(context.contentBoundingRect, path.boundingBoxOfPath)
            let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
            recording.fill(path, with: shading)
            XCTAssertEqual(recording.recording?.items.count, 1)
            XCTAssertEqual(calls.count, 2)
            recording.recording!.moveContents().draw(in: context)
            XCTAssertEqual(buffer.descriptors.count, 4)
            XCTAssertNil(buffer.descriptors[2].depthStencilAttachment.renderTarget)
            XCTAssertEqual(calls.count, 2)
        }
    }

    func testUnsupportedRoundedFillInputsKeepStencilSource() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        for scene in 0..<12 {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try context(buffer)
            var path = self.path
            var shading = GraphicsContext.Shading.color(.red.opacity(0.37))
            switch scene {
            case 0: path = Path(roundedRect: path.boundingBoxOfPath, cornerRadius: 3.5, style: .continuous)
            case 1: path.addEllipse(in: CGRect(x: 8, y: 8, width: 6, height: 6))
            case 2: context.blendMode = .copy
            case 3: context.addFilter(.blur(radius: 2))
            case 4:
                shading = .linearGradient(Gradient(colors: [.red, .blue]),
                    startPoint: .zero, endPoint: CGPoint(x: 32, y: 32))
            case 5: context.opacity = .infinity
            case 6: context.opacity = -1
            case 7: context.opacity = .nan
            case 8: shading = .color(.sRGBLinear, red: 2, green: 0, blue: 0, opacity: 1)
            case 9: shading = .color(.sRGBLinear, red: .nan, green: 0, blue: 0, opacity: 1)
            case 10: context.scaleBy(x: 0, y: 1)
            default: path = Path(ellipseIn: path.boundingBoxOfPath)
            }
            context.fill(path, with: shading)
            XCTAssertNotNil(buffer.descriptors.first?.depthStencilAttachment.renderTarget, "scene \(scene)")
        }
    }

    private func render(_ device: GraphicsDeviceContext, queue: any CommandQueue,
                        scene: Int, color: VUI.Color, scale: CGFloat, msaa: Bool,
                        mode: Int) throws -> ([UInt8], CGRect) {
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        var context = try context(buffer, scale: scale, msaa: msaa,
            size: scene % 2 == 0 ? CGSize(width: 32, height: 32) : CGSize(width: 31, height: 29))
        context.clear(with: BackendColor(r: 0.15, g: 0.4, b: 0.7, a: scene == 0 ? 0 : 0.65))
        var path = self.path
        var style = FillStyle()
        switch scene {
        case 1: context.opacity = 0.5
        case 2: context.clip(to: Path(CGRect(x: 8, y: 4, width: 12, height: 24)))
        case 3: context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 4, width: 12, height: 24)))
        case 4:
            context.clipToLayer { $0.fill(Path(ellipseIn: CGRect(x: 5, y: 3, width: 22, height: 25)), with: .color(.white.opacity(0.37))) }
        case 5: context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0))
        case 6: context.concatenate(CGAffineTransform(a: -1, b: 0.125, c: 0.25, d: 0.8, tx: 30, ty: 1.5))
        case 7: style = FillStyle(eoFill: true)
        case 8: context.clipBoundingRect = CGRect(x: 24, y: 24, width: 4, height: 4)
        case 9:
            path = Path(roundedRect: CGRect(x: -6.25, y: 8.75, width: 45.5, height: 8.25),
                        cornerSize: CGSize(width: 5.25, height: 2.5))
        case 10: path = Path(roundedRect: CGRect(x: 12.1, y: 9.2, width: 1.3, height: 1.4), cornerRadius: 0.4)
        case 11:
            context.viewTransform = context.viewTransform.concatenating(
                CGAffineTransform(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 0.1, ty: -0.2))
        default: break
        }
        switch mode {
        case 0: context.referenceRoundedStencilFill(path, with: .color(color), style: style)
        case 1: context.fill(path, with: .color(color), style: style)
        default:
            let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
            recording.fill(path, with: .color(color), style: style)
            recording.recording!.moveContents().draw(in: context)
        }
        let bounds = context.contentBoundingRect
        if scene != 0 {
            // Exercise subsequent source reuse and target exchange.
            context.fill(Path(ellipseIn: CGRect(x: 18.25, y: 2.5, width: 10.5, height: 13.75)),
                         with: .color(.green.opacity(0.51)))
        }
        let done = expectation(description: "GPU completed")
        buffer.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try buffer.commit())
        wait(for: [done], timeout: 10)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        let pixels = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()),
            count: context.backdrop.width * context.backdrop.height * 4))
        return (pixels, bounds)
    }

    func testSolidRoundedFillPreservesWholeTargetPixelsAndBounds() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let colors: [VUI.Color] = [.white, .red.opacity(0.37), .blue.opacity(0.28),
            Color(red: 0.45490193, green: 0.45490193, blue: 0.5019608, opacity: 0.08)]
        for scene in 0..<12 {
            for color in colors {
                for scale: CGFloat in [1, 2] {
                    for msaa in [false, true] {
                        let expected = try render(device, queue: queue, scene: scene, color: color, scale: scale, msaa: msaa, mode: 0)
                        for mode in [1, 2] {
                            let actual = try render(device, queue: queue, scene: scene, color: color, scale: scale, msaa: msaa, mode: mode)
                            XCTAssertEqual(zip(actual.0, expected.0).filter { $0 != $1 }.count, 0,
                                "scene \(scene), color \(color), scale \(scale), MSAA \(msaa), mode \(mode)")
                            XCTAssertEqual(actual.1, expected.1)
                        }
                    }
                }
            }
        }
    }

    func testSolidRoundedFillPreservesColorQuantizationAcrossAllAlphaBytes() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        for alpha in 0...255 {
            let color = VUI.Color(.sRGB,
                red: Double((alpha * 73) % 256) / 255,
                green: Double((alpha * 151 + 31) % 256) / 255,
                blue: Double((alpha * 199 + 127) % 256) / 255,
                opacity: Double(alpha) / 255)
            for msaa in [false, true] {
                let scene = alpha % 12
                let scale: CGFloat = alpha.isMultiple(of: 2) ? 1 : 2
                let expected = try render(device, queue: queue, scene: scene, color: color,
                    scale: scale, msaa: msaa, mode: 0)
                let actual = try render(device, queue: queue, scene: scene, color: color,
                    scale: scale, msaa: msaa, mode: 1)
                XCTAssertEqual(zip(actual.0, expected.0).filter { $0 != $1 }.count, 0,
                    "alpha \(alpha), scene \(scene), scale \(scale), MSAA \(msaa)")
                XCTAssertEqual(actual.1, expected.1)
            }
        }
    }
}

private extension GraphicsContext {
    func referenceRoundedStencilFill(_ path: Path, with shading: Shading, style: FillStyle) {
        if shading.properties.isEmpty { return }
        if recording != nil, record(bounds: path.boundingBoxOfPath, .fill(path, shading, style)) { return }
        if isSourceBoundsOutsideDestination(path.boundingBoxOfPath) {
            recordContentBounds(path.boundingBoxOfPath)
            return
        }
        let aa = !environment.disableMSAA && style.isAntialiased
        if let pass = beginRenderPass(enableStencil: true, enableMSAA: aa) {
            if encodeStencilPathFillCommand(renderPass: pass, path: path) {
                encodeShadingBoxCommand(renderPass: pass, shading: shading,
                    stencil: style.isEOFilled ? .testEven : .testNonZero,
                    blendState: .opaque, bounds: path.boundingBoxOfPath)
                pass.end()
                drawSource()
                recordContentBounds(path.boundingBoxOfPath)
            } else { pass.end() }
        }
    }
}
