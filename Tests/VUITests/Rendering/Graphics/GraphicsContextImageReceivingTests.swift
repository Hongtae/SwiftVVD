import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextImageReceivingTests: GraphicsDeviceTestCase {
    private func draw(viewport: CGRect, resolution: CGSize, background: BackendColor,
                      _ body: (inout GraphicsContext, RenderPassCountingCommandBuffer) throws -> Void) throws -> [UInt8] {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: resolution, commandBuffer: commands))
        XCTAssertTrue(context.clear(with: background))
        try body(&context, commands)
        context.finish()
        XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
        let completed = expectation(description: "Image composition finished")
        commands.addCompletedHandler { _ in completed.fulfill() }
        try commands.commit()
        wait(for: [completed], timeout: 15)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    func testInitialClipUsesDrawingSpace() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let viewport = CGRect(x: 8, y: 4, width: 64, height: 48)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(), viewport: viewport,
            contentOffset: CGPoint(x: 1.25, y: -1.5), contentScaleFactor: 2,
            resolution: CGSize(width: 80, height: 56), commandBuffer: try XCTUnwrap(queue.makeCommandBuffer())))
        XCTAssertEqual(context.clipBoundingRect, CGRect(x: -1.25, y: 1.5, width: 32, height: 24))
        context.translateBy(x: -4, y: 3)
        XCTAssertEqual(context.clipBoundingRect, CGRect(x: 2.75, y: -1.5, width: 32, height: 24))
        context.clip(to: Path(CGRect(x: -2, y: 0, width: 10, height: 16)))
        XCTAssertEqual(context.clipBoundingRect, CGRect(x: 2.75, y: 0, width: 5.25, height: 16))
    }

    func testClippedImageCopyPublishesOnlyWrittenBounds() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
            data: Data(repeating: 255, count: 64)).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1, orientation: .up).interpolation(.low)
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        let rect = viewport.insetBy(dx: 6, dy: 6)
        for clip in [Path(rect), Path(ellipseIn: rect)] {
            for reject in [false, true] {
                let pixels = try draw(viewport: viewport, resolution: viewport.size,
                                      background: .blue) { context, commands in
                    context.clip(to: clip)
                    context.finish()
                    context.blendMode = .copy
                    commands.rejectNextRenderEncoder = reject
                    context.draw(image, in: viewport)
                    context.finish()
                    XCTAssertFalse(commands.rejectNextRenderEncoder)
                    XCTAssertEqual(context.contentBoundsState.hasCompositableContent, !reject)
                    let bounds = context.contentBoundsState.compositableBounds
                    XCTAssertEqual(bounds, reject ? .null : rect)
                }
                let center = (16 * 32 + 16) * 4
                XCTAssertEqual(Array(pixels[center..<(center + 4)]),
                               reject ? [0, 0, 255, 255] : [255, 255, 255, 255])
                XCTAssertEqual(Array(pixels.prefix(4)), [0, 0, 255, 255])
            }
        }
    }

    func testReducedTextureQuadUsesCoverageGridAndUnmodifiedPaintCoordinates() throws {
        let target = CGRect(x: 0, y: 0, width: 32, height: 32)
        let frame = CGRect(x: -3.634, y: -1.451, width: 39.98, height: 39.98)
        _ = try draw(viewport: target, resolution: target.size, background: .white) { context, commands in
            commands.captureVertices = true
            let texture = context.backdrop
            let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false))
            defer { pass.end() }
            for reduced in [false, true] {
                XCTAssertTrue(context.drawingBackend.encodeTexture(
                    renderPass: pass, texture: texture, frame: frame,
                    transform: context.viewTransform, textureFrame: target,
                    blendState: .opaque, color: .white,
                    quadraticSamplingBounds: reduced ? target : nil))
            }
            let draws = try XCTUnwrap(commands.encoders.last).vertexDraws
            XCTAssertEqual(draws.map(\.count), [6, 6])
            guard draws.count == 2 else { return }
            var moved = false
            for (ordinary, reduced) in zip(draws[0], draws[1]) {
                XCTAssertEqual(ordinary.texcoord.0, reduced.texcoord.0)
                XCTAssertEqual(ordinary.texcoord.1, reduced.texcoord.1)
                for (before, after, scale) in [
                    (ordinary.position.0, reduced.position.0, Float(16)),
                    (ordinary.position.1, reduced.position.1, Float(-16))
                ] {
                    let pixel = 16 + before * scale
                    XCTAssertEqual(16 + after * scale, (pixel * 256).rounded() / 256)
                    moved = moved || before != after
                }
            }
            XCTAssertTrue(moved)
        }
    }

    func testFiltersMaintainFullViewportColorInPaddedTarget() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let alphas: [UInt8] = [0, 1, 17, 64, 127, 192, 254, 255]
        let bytes = alphas.flatMap { [$0, $0, $0, $0] }
        let texture = try XCTUnwrap(VVD.Image(width: 4, height: 2, pixelFormat: .rgba8,
            data: Data(bytes)).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1, orientation: .up).interpolation(.low)
        let background = BackendColor(r: 0.45, g: 0.375, b: 0.6, a: 0.75)
        let color = Color(.sRGB, red: 0.9, green: 0.25, blue: 0.6, opacity: 0.8)
        let size = CGSize(width: 64, height: 48)
        var effects: [(String, GraphicsContext.Filter, Bool)] = [
            ("blur", .blur(radius: 12), true),
            ("fractional blur", .blur(radius: 8.25), true),
            ("immediate blur", .blur(radius: 12), false)
        ]
        for mode: GraphicsContext.BlendMode in [.normal, .multiply, .colorDodge, .overlay] {
            for radius: CGFloat in [2, 12] {
                effects.append(("blend \(mode), radius \(radius)",
                                .shadow(color: color, radius: radius, x: 2, y: 1,
                                        blendMode: mode, options: .shadowOnly), true))
            }
        }
        for (label, filter, prepared) in effects {
            var reference: [UInt8] = []
            for offset in [0, 2, 3, 8, 10] {
                let viewport = CGRect(origin: CGPoint(x: offset, y: offset), size: size)
                let padded = CGSize(width: 64 + 2 * offset, height: 48 + 2 * offset)
                let pixels = try draw(viewport: viewport, resolution: padded,
                                      background: background) { context, _ in
                    XCTAssertEqual(context.clipBoundingRect, CGRect(origin: .zero, size: size))
                    if !prepared { context.storage.destinationList.builder.setProfile(.init(rawValue: 0)) }
                    context.addFilter(filter)
                    context.draw(image, in: CGRect(x: 7, y: 11, width: 42, height: 25))
                    XCTAssertTrue(context.contentBoundsState.hasCompositableContent)
                }
                if offset != 0 {
                    let stride = Int(padded.width) * 4
                    let backgroundPixel: [UInt8] = [115, 96, 153, 191]
                    let untouched = Array(repeating: backgroundPixel, count: Int(padded.width)).flatMap { $0 }
                    let unchanged = (0..<Int(padded.height)).allSatisfy { y in
                        let row = pixels[(y * stride)..<((y + 1) * stride)]
                        if y < offset || y >= offset + 48 { return row.elementsEqual(untouched) }
                        return row.prefix(4 * offset).elementsEqual(untouched.prefix(4 * offset)) &&
                            row.suffix(4 * offset).elementsEqual(untouched.suffix(4 * offset))
                    }
                    XCTAssertTrue(unchanged, "padding changed, \(label)")
                }
                var cropped: [UInt8] = []
                for y in offset..<(offset + 48) {
                    let start = (y * Int(padded.width) + offset) * 4
                    cropped.append(contentsOf: pixels[start..<(start + 64 * 4)])
                }
                if offset == 0 {
                    reference = cropped
                } else {
                    let delta = zip(reference, cropped).map { abs(Int($0) - Int($1)) }
                    XCTAssertLessThanOrEqual(delta.max() ?? 0, 2, "\(label), padding \(offset)")
                }
            }
        }
    }
}
