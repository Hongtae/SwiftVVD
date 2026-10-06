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
                        recorded: Bool, amplified: Bool = false, constant: Bool = false) throws -> [UInt8] {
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
                tag.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)), with: .color(.white))
            }
            var context = original
            var matrix = ColorMatrix()
            if amplified {
                context.blendMode = .copy
                matrix.a4 = 128
                if constant { matrix.r1 = 0; matrix.g2 = 0; matrix.b3 = 0; matrix.b5 = 1 }
            } else { matrix.a4 = 0; matrix.a5 = 1 }
            context.addFilter(.colorMatrix(matrix), options: linear ? .linearColor : [])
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
        XCTAssertTrue(commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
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
}
