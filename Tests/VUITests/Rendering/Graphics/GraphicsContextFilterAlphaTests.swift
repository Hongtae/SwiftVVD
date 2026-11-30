import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextFilterAlphaTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?

    override func setUpWithError() throws { device = try XCTUnwrap(makeGraphicsDeviceContext()) }
    override func tearDownWithError() throws { retainedDeviceResources = nil; device = nil }

    private func render(bits: UInt16, extended: Bool, layer: Bool, linear: Bool,
                        recorded: Bool, amplified: Bool = false, constant: Bool = false,
                        appliesColorMatrix: Bool = true, backdropExtent: CGFloat = 1) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 8, height: 8)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        func paint(_ original: inout GraphicsContext) {
            if extended {
                var tag = original
                tag.addFilter(.brightness(0.5))
                tag.fill(Path(CGRect(x: 0, y: 0, width: backdropExtent, height: backdropExtent)),
                         with: .color(.white))
            }
            var context = original
            var matrix = ColorMatrix()
            if amplified {
                context.blendMode = .copy
                matrix.a4 = 128
                if constant { matrix.r1 = 0; matrix.g2 = 0; matrix.b3 = 0; matrix.b5 = 1 }
            } else { matrix.a4 = 0; matrix.a5 = 1 }
            if appliesColorMatrix {
                context.addFilter(.colorMatrix(matrix), options: linear ? .linearColor : [])
            }
            let fill = { (c: inout GraphicsContext) in
                c.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 4)),
                    with: .color(Color(.sRGB, red: 0, green: 0, blue: 1,
                                       opacity: Double(Float16(bitPattern: bits)))),
                    style: FillStyle(antialiased: false))
            }
            if layer { context.drawLayer(content: fill) } else { fill(&context) }
        }
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { paint(&context) }
        let done = expectation(description: "low alpha filter readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    func testAlphaThresholdScissorUsesDestinationViewport() throws {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 32)
        let viewport = CGRect(x: 8, y: 8, width: 16, height: 16)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: CGPoint(x: -8, y: -8), contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        let pass = try XCTUnwrap(context.beginRenderPass(viewport: CGRect(origin: .zero, size: size),
            renderTarget: context.backdrop, loadAction: .clear, clearColor: .blue,
            useStencil: false, useMSAA: false))
        pass.end()
        context.addFilter(.alphaThreshold(min: 0.1, max: 1, color: .white), options: .linearColor)
        context.fill(Path(CGRect(x: 9, y: 9, width: 3, height: 3)), with: .color(.red))
        let target = context.backdrop
        let done = expectation(description: "Threshold in offset viewport")
        commands.addCompletedHandler { _ in done.fulfill() }
        try commands.commit()
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(target, device: device)
        func pixel(_ x: Int, _ y: Int) -> ArraySlice<UInt8> {
            let offset = (y * target.width + x) * 4
            return pixels[offset..<offset + 4]
        }
        XCTAssertEqual(pixel(10, 10), [255, 255, 255, 255])
        XCTAssertEqual(pixel(14, 14), [0, 0, 255, 255])
    }

    func testAlphaReplacingFilterPreservesInputPrecisionBoundary() throws {
        for extended in [false, true] {
            for layer in [false, true] {
                for linear in [false, true] {
                    for bits: UInt16 in [0, 0x0400, 0x1000, 0x1418, 0x1419, 0x141a, 0x1800, 0x2000, 0x3400] {
                        let blue = extended ? bits >= 0x141a : bits >= 0x2000
                        let discarded = bits == 0 && !layer
                        let expected: [UInt8] = (0..<64).flatMap { i -> [UInt8] in
                            if discarded {
                                return extended && i == 0 ? [255, 255, 255, 255] : [0, 0, 0, 0]
                            }
                            let inside = (2..<6).contains(i % 8) && (2..<6).contains(i / 8)
                            return [0, 0, inside && blue ? 255 : 0, 255]
                        }
                        for recorded in [false, true] {
                            let actual = try render(bits: bits, extended: extended, layer: layer,
                                                    linear: linear, recorded: recorded)
                            XCTAssertEqual(actual, expected,
                                "alpha bits \(bits), extended \(extended), layer \(layer), linear \(linear), recorded \(recorded)")
                        }
                    }
                }
            }
        }
    }

    func testCopyBlendColorFunctionsPreserveFaintInputBeforeAmplification() throws {
        for extended in [false, true] {
            for linear in [false, true] {
                for constant in [false, true] {
                    for (bits, value): (UInt16, UInt8) in [(0x1000, 16), (0x1419, 33), (0x141a, 33), (0x2000, 255)] {
                        let expected: [UInt8] = (0..<64).flatMap { i in
                            let inside = (2..<6).contains(i % 8) && (2..<6).contains(i / 8)
                            return [0, 0, inside ? value : 0, inside ? value : 0]
                        }
                        for recorded in [false, true] {
                            XCTAssertEqual(try render(bits: bits, extended: extended, layer: false,
                                linear: linear, recorded: recorded, amplified: true, constant: constant), expected,
                                "alpha bits \(bits), extended \(extended), linear \(linear), constant \(constant)")
                        }
                    }
                }
            }
        }
    }

    func testCopyWithoutColorMatrixPreservesBackdropAfterFormatPromotion() throws {
        // The bright white draw promotes storage before the recorded copy.
        // The faint blue rectangle rounds to zero in the 8-bit readback.
        let expected: [UInt8] = (0..<64).flatMap { index -> [UInt8] in
            let inside = (2..<6).contains(index % 8) && (2..<6).contains(index / 8)
            return [UInt8](repeating: inside ? 0 : 255, count: 4)
        }
        for recorded in [false, true] {
            let actual = try render(bits: 0x1000, extended: true, layer: false, linear: false,
                                    recorded: recorded, amplified: true, appliesColorMatrix: false,
                                    backdropExtent: 8)
            XCTAssertEqual(actual, expected, "recorded \(recorded)")
        }
    }

    func testRecordedEmptyColorMatrixUsesPreparedLayer() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        for kind in 0..<3 {
            for scale in [1, 2] {
                for _ in 0..<2 {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let size = CGSize(width: 8 * scale, height: 8 * scale)
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: .init(), viewport: CGRect(origin: .zero, size: size),
                        contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                        commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    var recorder = context.recordingContext(size: size)
                    recorder.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                    var matrix = ColorMatrix()
                    matrix.a4 = 0
                    matrix.a5 = 1
                    recorder.addFilter(.colorMatrix(matrix))
                    recorder.drawLayer { child in
                        if kind != 0 {
                            child.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 4)),
                                with: .color(Color(.sRGB, red: 0, green: 0, blue: 1,
                                                   opacity: kind == 1 ? 0 : 0.25)),
                                style: FillStyle(antialiased: false))
                        }
                    }
                    let contents = recorder.recording!.moveContents()
                    let root = try XCTUnwrap(contents.rootLayer)
                    let items = root.items
                    let source = try XCTUnwrap(items.first as? RBDisplayList.LayerItem)
                    let child = try XCTUnwrap(source.layer)
                    let childItems = child.items
                    let style = source.style
                    XCTAssertEqual(child.isEmpty, kind == 0)
                    // Complete recorded Contents enter their logical receiving
                    // copy. The source remains available for another replay.
                    XCTAssertEqual(context.drawPreparedRoot(root, sourceProfile: contents.profile), .rendered)
                    XCTAssertEqual(root.items.map(ObjectIdentifier.init), items.map(ObjectIdentifier.init))
                    XCTAssertTrue(source.layer === child)
                    XCTAssertTrue(source.style === style)
                    XCTAssertEqual(child.items.map(ObjectIdentifier.init), childItems.map(ObjectIdentifier.init))
                    XCTAssertNil(child.firstFilter)
                    context.finish()
                    let done = expectation(description: "prepared empty color matrix")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 20)
                    let width = 8 * scale
                    let expected: [UInt8] = (0..<(width * width)).flatMap { index -> [UInt8] in
                        let x = index % width, y = index / width
                        let blue = kind == 2 && (2 * scale..<6 * scale).contains(x)
                            && (2 * scale..<6 * scale).contains(y)
                        return [0, 0, blue ? 255 : 0, 255]
                    }
                    XCTAssertEqual(try readGraphicsRGBA8(context.backdrop, device: device,
                                                         clampsRGBToAlpha: false), expected)
                    withExtendedLifetime((contents, items, childItems, style)) {}
                }
            }
        }
    }
}
