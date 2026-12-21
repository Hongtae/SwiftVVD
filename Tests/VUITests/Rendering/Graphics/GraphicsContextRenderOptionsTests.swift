import Foundation
import VVD
import XCTest
@testable import VUI

private let renderOptionsSize = CGSize(width: 64, height: 48)
private let renderOptionsFull = CGRect(origin: .zero, size: renderOptionsSize)
private struct RenderOptionsScene {
    let name: String
    let paint: (inout GraphicsContext) -> Void
}
private func renderOptionsFill(_ c: inout GraphicsContext, _ rect: CGRect = renderOptionsFull, color: VUI.Color = .white) {
    c.fill(Path(rect), with: .color(color), style: FillStyle(antialiased: false))
}
private func renderOptionsScenes() -> [RenderOptionsScene] {
    var result: [RenderOptionsScene] = []
    for linear in [false, true] {
        for filter in ["brightness", "multiply", "invert"] {
            result.append(RenderOptionsScene(name: "linear-\(filter)-\(linear)") { c in
                let f: GraphicsContext.Filter = filter == "brightness" ? .brightness(0.2)
                    : filter == "multiply" ? .colorMultiply(Color(.sRGB, white: 0.5)) : .colorInvert()
                c.addFilter(f, options: linear ? .linearColor : [])
                renderOptionsFill(&c, color: Color(.sRGB, white: 0.5))
            })
        }
    }
    for opaque in [false, true] {
        for alpha in [0.5, 1.0] {
            result.append(RenderOptionsScene(name: "blur-opaque-\(opaque)-alpha-\(alpha)") { c in
                c.addFilter(.blur(radius: 2, options: opaque ? .opaque : []))
                renderOptionsFill(&c, CGRect(x: 16, y: 12, width: 32, height: 24), color: Color(.sRGB, red: 1, green: 0, blue: 0, opacity: alpha))
            })
        }
    }
    for shadowMode in ["normal", "copy", "sourceIn", "destinationOut"] {
        for above in [false, true] {
            result.append(RenderOptionsScene(name: "shadow-\(shadowMode)-above-\(above)") { c in
                let blend: GraphicsContext.BlendMode = shadowMode == "normal" ? .normal : shadowMode == "copy" ? .copy : shadowMode == "sourceIn" ? .sourceIn : .destinationOut
                c.addFilter(.shadow(color: Color(.sRGB, red: 1, green: 0, blue: 0), radius: 0, x: 8, blendMode: blend, options: above ? .shadowAbove : []))
                renderOptionsFill(&c, CGRect(x: 16, y: 12, width: 24, height: 24), color: Color(.sRGB, red: 0, green: 0, blue: 1))
            })
        }
    }
    for kind in ["linear", "radial", "conic"] {
        for linear in [false, true] {
            result.append(RenderOptionsScene(name: "gradient-\(kind)-linear-\(linear)") { c in
                let g = Gradient(colors: [.black, .white])
                let options: GraphicsContext.GradientOptions = linear ? .linearColor : []
                let shading: GraphicsContext.Shading
                switch kind {
                case "radial": shading = .radialGradient(g, center: CGPoint(x: 32, y: 24), startRadius: 0, endRadius: 32, options: options)
                case "conic": shading = .conicGradient(g, center: CGPoint(x: 32, y: 24), options: options)
                default: shading = .linearGradient(g, startPoint: .zero, endPoint: CGPoint(x: 64, y: 0), options: options)
                }
                c.fill(Path(renderOptionsFull), with: shading, style: FillStyle(antialiased: false))
            })
        }
    }
    result.append(RenderOptionsScene(name: "gradient-degenerate") { c in
        c.fill(Path(renderOptionsFull), with: .linearGradient(Gradient(colors: [Color(.sRGB, red: 1, green: 0, blue: 0), Color(.sRGB, red: 0, green: 0, blue: 1)]), startPoint: .zero, endPoint: .zero))
    })
    return result
}

final class GraphicsContextRenderOptionsTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?
    override func setUpWithError() throws { device = try XCTUnwrap(makeGraphicsDeviceContext()) }
    override func tearDownWithError() throws { retainedDeviceResources = nil; device = nil }
    private func render(recorded: Bool, paint: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var c = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: renderOptionsFull, contentOffset: .zero, contentScaleFactor: 1, resolution: renderOptionsSize,
            commandBuffer: commands))
        retainedDeviceResources = c.deviceResources
        c.clear(with: .clear)
        if recorded {
            var recorder = c.recordingContext(size: renderOptionsSize)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: c)
        } else { paint(&c) }
        let done = expectation(description: "render options readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(c.backdrop, device: device)
    }
    private func sample(_ name: String, x: Int, y: Int, recorded: Bool) throws -> [UInt8] {
        let scene = try XCTUnwrap(renderOptionsScenes().first { $0.name == name })
        let data = try render(recorded: recorded, paint: scene.paint)
        let i = (y * 64 + x) * 4
        return Array(data[i..<i+4])
    }
    func testRotationResetPreservesClipBounds() throws {
        for recorded in [false, true] {
            for clipped in [false, true] {
                _ = try render(recorded: recorded) { c in
                    if clipped { c.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 12))) }
                    let original = c.clipBoundingRect
                    c.rotate(by: .degrees(45))
                    c.transform = .identity
                    XCTAssertEqual(c.clipBoundingRect, original, "recorded \(recorded), clipped \(clipped)")
                }
            }
        }
    }
    func testLinearColorFilterUsesLinearColorSpace() throws {
        for recorded in [false, true] {
            for (filter, linear, expected) in [("invert", true, 229), ("brightness", true, 172),
                ("multiply", true, 60), ("invert", false, 128), ("brightness", false, 179),
                ("multiply", false, 64)] {
                let rgba = try sample("linear-\(filter)-\(linear)", x: 28, y: 24, recorded: recorded)
                for value in rgba.prefix(3) { XCTAssertEqual(Double(value), Double(expected), accuracy: 1) }
                XCTAssertEqual(rgba[3], 255)
            }
        }
    }
    func testOpaqueBlurProducesOpaqueInterior() throws {
        for recorded in [false, true] {
            XCTAssertEqual(try sample("blur-opaque-true-alpha-0.5", x: 28, y: 24, recorded: recorded), [255,0,0,255])
        }
    }
    func testShadowBelowHonorsBlendMode() throws {
        for recorded in [false, true] {
            for mode in ["sourceIn", "destinationOut"] {
                XCTAssertEqual(try sample("shadow-\(mode)-above-false", x: 44, y: 24, recorded: recorded), [0,0,0,0])
            }
        }
    }
    func testGradientInterpolationColorSpace() throws {
        for recorded in [false, true] {
            for (name, expected) in [("gradient-linear-linear-true", 154), ("gradient-radial-linear-true", 162),
                ("gradient-conic-linear-false", 126), ("gradient-linear-linear-false", 82),
                ("gradient-radial-linear-false", 92), ("gradient-conic-linear-true", 187)] {
                XCTAssertEqual(Double(try sample(name, x: 20, y: 24, recorded: recorded)[0]), Double(expected), accuracy: 2, name)
            }
        }
    }
    func testDegenerateLinearGradientUsesLastStopUnlessMirrored() throws {
        for recorded in [false, true] {
            for options: GraphicsContext.GradientOptions in [[], .repeat, .mirror, [.repeat, .mirror], .linearColor] {
                let data = try render(recorded: recorded) { c in
                    c.fill(Path(renderOptionsFull), with: .linearGradient(Gradient(colors: [
                        Color(.sRGB, red: 1, green: 0, blue: 0), Color(.sRGB, red: 0, green: 0, blue: 1)]),
                        startPoint: .zero, endPoint: .zero, options: options))
                }
                let expected: [UInt8] = options.contains(.mirror) ? [255, 0, 1, 255] : [0, 0, 255, 255]
                let index = (24 * 64 + 28) * 4
                XCTAssertEqual(Array(data[index..<index + 4]), expected)
            }
        }
    }

    func testClipCreatedUnderRotationUsesFixedBoundsAndCopiesStayIndependent() throws {
        for recorded in [false, true] {
            _ = try render(recorded: recorded) { c in
                let saved = c
                c.translateBy(x: 24, y: 16)
                c.rotate(by: .degrees(45))
                c.clip(to: Path(CGRect(x: 0, y: 0, width: 8, height: 4)))
                let local = c.clipBoundingRect
                XCTAssertEqual(local.minX, -2, accuracy: 0.00001)
                XCTAssertEqual(local.minY, -4, accuracy: 0.00001)
                XCTAssertEqual(local.width, 12, accuracy: 0.00001)
                XCTAssertEqual(local.height, 12, accuracy: 0.00001)
                c.transform = .identity
                XCTAssertEqual(c.clipBoundingRect.minX, 21.171573638916016, accuracy: 0.00001)
                XCTAssertEqual(c.clipBoundingRect.minY, 16, accuracy: 0.00001)
                XCTAssertEqual(c.clipBoundingRect.width, 8.485280990600586, accuracy: 0.00001)
                XCTAssertEqual(c.clipBoundingRect.height, 8.485280990600586, accuracy: 0.00001)
                XCTAssertEqual(saved.clipBoundingRect, renderOptionsFull)
            }
        }
    }

    func testShadowBelowBlendsAgainstEmptyGroupBeforeTranslucentForeground() throws {
        for recorded in [false, true] {
            for mode: GraphicsContext.BlendMode in [.normal, .sourceIn, .destinationOut, .copy, .multiply] {
                let data = try render(recorded: recorded) { c in
                    c.addFilter(.shadow(color: Color(.sRGB, red: 0, green: 0, blue: 1),
                        radius: 0, x: 8, blendMode: mode))
                    renderOptionsFill(&c, CGRect(x: 16, y: 12, width: 24, height: 24),
                        color: Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5))
                }
                let visible = mode != .sourceIn && mode != .destinationOut
                let expected: [UInt8] = visible ? [128, 0, 64, 191] : [128, 0, 0, 128]
                let index = (24 * 64 + 28) * 4
                for channel in 0..<4 {
                    XCTAssertEqual(Double(data[index + channel]), Double(expected[channel]), accuracy: 1)
                }
            }
        }
    }

    func testOpaqueBlurPreservesTransparentInputAndZeroRadius() throws {
        for recorded in [false, true] {
            for linear in [false, true] {
                for radius: CGFloat in [0, 2] {
                    for alpha in [0.0, 0.25] {
                        let data = try render(recorded: recorded) { c in
                            c.addFilter(.blur(radius: radius, options: .opaque), options: linear ? .linearColor : [])
                            renderOptionsFill(&c, CGRect(x: 16, y: 12, width: 32, height: 24),
                                color: Color(.sRGB, red: 1, green: 0, blue: 0, opacity: alpha))
                        }
                        let index = (24 * 64 + 28) * 4
                        let expected: UInt8 = alpha == 0 ? 0 : radius == 0 ? 64 : linear ? 125 : 255
                        let expectedAlpha: UInt8 = alpha == 0 ? 0 : radius == 0 ? 64 : 255
                        XCTAssertEqual(Array(data[index..<index + 4]), [expected, 0, 0, expectedAlpha])
                        XCTAssertEqual(Array(data[(24 * 64 + 4) * 4..<(24 * 64 + 5) * 4]), [0, 0, 0, 0])
                    }
                }
            }
        }
    }

    func testLinearBlurInterpolatesLightAndGradientAlphaStaysPremultiplied() throws {
        for recorded in [false, true] {
            var images: [[UInt8]] = []
            for linear in [false, true] {
                images.append(try render(recorded: recorded) { c in
                    c.addFilter(.blur(radius: 2), options: linear ? .linearColor : [])
                    c.drawLayer { child in
                        renderOptionsFill(&child, CGRect(x: 0, y: 0, width: 32, height: 48), color: .black)
                        renderOptionsFill(&child, CGRect(x: 32, y: 0, width: 32, height: 48), color: .white)
                    }
                })
                let gradient = try render(recorded: recorded) { c in
                    let colors = [Color(.sRGB, red: 1, green: 0, blue: 0),
                                  Color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0)]
                    c.fill(Path(renderOptionsFull), with: .linearGradient(Gradient(colors: colors),
                        startPoint: .zero, endPoint: CGPoint(x: 64, y: 0), options: linear ? .linearColor : []))
                }
                let index = (24 * 64 + 20) * 4
                XCTAssertEqual(Array(gradient[index..<index + 4]), [173, 0, 0, 173])
            }
            // The backend kernel is independent of interpolation color space.
            // Compare its light-space result with the sRGB transfer curve rather
            // than requiring a particular Gaussian kernel approximation.
            for x in 26...38 {
                let index = (24 * 64 + x) * 4
                let encoded = Double(images[1][index]) / 255
                let light = encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
                XCTAssertEqual(light * 255, Double(images[0][index]), accuracy: 2)
                XCTAssertEqual(images[1][index + 3], 255)
            }
            XCTAssertGreaterThan(images[1][(24 * 64 + 30) * 4], images[0][(24 * 64 + 30) * 4])
        }
    }

    func testOpaqueBlurNormalizesMixedAlphaAfterFiltering() throws {
        for recorded in [false, true] {
            var images: [[UInt8]] = []
            for opaque in [false, true] {
                images.append(try render(recorded: recorded) { c in
                    c.addFilter(.blur(radius: 2, options: opaque ? .opaque : []))
                    c.drawLayer { child in
                        renderOptionsFill(&child, CGRect(x: 0, y: 0, width: 32, height: 48),
                            color: Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.25))
                        renderOptionsFill(&child, CGRect(x: 32, y: 0, width: 32, height: 48),
                            color: Color(.sRGB, red: 0, green: 0, blue: 1))
                    }
                })
            }
            for x in 26...38 {
                let index = (24 * 64 + x) * 4
                let alpha = Double(images[0][index + 3])
                for channel in 0..<3 {
                    XCTAssertEqual(Double(images[1][index + channel]),
                        Double(images[0][index + channel]) * 255 / alpha,
                        accuracy: 255 / (alpha - 0.5))
                }
                XCTAssertEqual(images[1][index + 3], 255)
            }
        }
    }
}
