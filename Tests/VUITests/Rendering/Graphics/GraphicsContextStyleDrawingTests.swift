import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextStyleDrawingTests: XCTestCase {
    private struct EmptyStyle: ShapeStyle {
        typealias Resolved = Never
        func _apply(to shape: inout _ShapeStyle_Shape) {}
    }

    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?

    override func setUpWithError() throws { device = try makeGraphicsTestDeviceContext() }
    override func tearDownWithError() throws { retainedDeviceResources = nil; device = nil }

    private func render(recorded: Bool, clampsRGBToAlpha: Bool = true,
                        paint: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 16, height: 16)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            paint(&context)
        }
        let done = expectation(description: "style drawing readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: clampsRGBToAlpha)
    }

    private func render(_ kind: Int, resolved: Bool, filter: Int, recorded: Bool,
                        mode: GraphicsContext.BlendMode = .normal, background: Bool = false,
                        radius: CGFloat = 1) throws -> [UInt8] {
        func paint(_ context: inout GraphicsContext) {
            if background {
                context.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)),
                    with: .color(VUI.Color(.sRGB, red: 1, green: 0, blue: 0)))
            }
            context.blendMode = mode
            if kind == 12 { context.opacity = 0 }
            if filter != 0 {
                var matrix = ColorMatrix()
                if filter == 1 { matrix.a4 = 2 }
                else { matrix.a4 = 0; matrix.a5 = 1 }
                context.addFilter(.colorMatrix(matrix))
            }
            let color = VUI.Color(.sRGB, red: 1, green: 0, blue: 0)
            let gradient = LinearGradient(colors: [color, color], startPoint: .leading, endPoint: .trailing)
            let blue = VUI.Color(.sRGB, red: 0, green: 0, blue: 1)
            let green = VUI.Color(.sRGB, red: 0, green: 1, blue: 0)
            let style: AnyShapeStyle
            switch kind {
            case 0: style = AnyShapeStyle(AnyShapeStyle(color).opacity(0.25))
            case 1: style = AnyShapeStyle(color.opacity(0.25))
            case 2: style = AnyShapeStyle(gradient.opacity(0.25))
            case 3: style = AnyShapeStyle(MeshGradient(width: 2, height: 2,
                points: [.init(0, 0), .init(1, 0), .init(0, 1), .init(1, 1)],
                colors: [color, color, color, color]).opacity(0.25))
            case 4: style = AnyShapeStyle(gradient.opacity(2))
            case 6: style = AnyShapeStyle(color.shadow(.drop(
                color: VUI.Color(.sRGB, red: 0, green: 0, blue: 1), radius: 1, x: 3)))
            case 7: style = AnyShapeStyle(color.shadow(.inner(
                color: VUI.Color(.sRGB, red: 0, green: 0, blue: 1), radius: 1, x: 3)))
            case 8: style = AnyShapeStyle(EmptyStyle())
            case 9: style = AnyShapeStyle(VUI.Color.clear)
            case 10: style = AnyShapeStyle(color.opacity(0))
            case 11: style = AnyShapeStyle(AnyShapeStyle(color).opacity(0))
            case 12: style = AnyShapeStyle(color)
            case 13: style = AnyShapeStyle(color.shadow(.drop(color: blue, radius: radius, x: 3))
                .shadow(.drop(color: green, radius: radius, x: 5)))
            case 14: style = AnyShapeStyle(color.shadow(.inner(color: blue, radius: radius, x: 3))
                .shadow(.drop(color: green, radius: radius, x: -3)))
            case 15: style = AnyShapeStyle(color.shadow(.drop(color: green, radius: radius, x: -3))
                .shadow(.inner(color: blue, radius: radius, x: 3)))
            case 16: style = AnyShapeStyle(color.shadow(.inner(color: blue, radius: radius, x: 5))
                .shadow(.inner(color: green, radius: radius, x: -5)))
            case 17: style = AnyShapeStyle(color.shadow(.drop(color: blue, radius: radius, x: 3)).opacity(0.5))
            case 18: style = AnyShapeStyle(AnyShapeStyle(color).opacity(0.5)
                .shadow(.drop(color: blue, radius: radius, x: 3)))
            case 19: style = AnyShapeStyle(color.opacity(0.5).shadow(.inner(color: blue, radius: radius, x: 3)))
            case 20: style = AnyShapeStyle(color.shadow(.inner(color: blue, radius: radius, x: 3)).opacity(0.5))
            case 21: style = AnyShapeStyle(LinearGradient(colors: [color, green], startPoint: .leading, endPoint: .trailing)
                .shadow(.inner(color: blue, radius: radius, x: 3)))
            case 22: style = AnyShapeStyle(color.shadow(.inner(color: blue, radius: radius, x: 5)))
            case 23: style = AnyShapeStyle(color.shadow(.inner(color: green, radius: radius, x: -5)))
            case 24: style = AnyShapeStyle(color.shadow(.inner(color: blue, radius: radius, x: 3))
                .shadow(.inner(color: green, radius: radius, x: -3)))
            default: style = AnyShapeStyle(gradient.opacity(-0.5))
            }
            let input = GraphicsContext.Shading.style(style)
            context.fill(Path(CGRect(x: 4, y: 4, width: 8, height: 8)),
                with: resolved ? context.resolve(input) : input,
                style: FillStyle(antialiased: false))
        }
        let result = try render(recorded: recorded, paint: paint)
        if let directory = ProcessInfo.processInfo.environment["VUI_STYLE_CAPTURE_DIRECTORY"] {
            try Data(result).write(to: URL(fileURLWithPath: directory)
                .appendingPathComponent("effects-\(kind)-\(Int(radius))-\(filter)-\(resolved)-\(recorded).rgba"))
        }
        return result
    }

    func testStyleOpacityKeepsItsContextAndFilterOrdering() throws {
        for kind in 0..<6 {
            for filter in 0..<3 {
                for resolved in [false, true] {
                    var alpha: UInt8 = kind < 4 ? 64 : (kind == 4 ? 255 : 0)
                    if filter == 1 && kind < 4 { alpha = 128 }
                    if filter == 2 && (kind == 1 || (kind == 0 && resolved)) { alpha = 255 }
                    let expected: [UInt8] = (0..<256).flatMap { index in
                        let inside = (4..<12).contains(index % 16) && (4..<12).contains(index / 16)
                        return [inside ? alpha : 0, 0, 0, inside || filter == 2 ? alpha : 0]
                    }
                    for recorded in [false, true] {
                        let actual = try render(kind, resolved: resolved, filter: filter, recorded: recorded)
                        let maximumError = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                        XCTAssertLessThanOrEqual(maximumError, 1,
                            "Style \(kind), filter \(filter), resolved \(resolved), recorded \(recorded)")
                    }
                }
            }
        }
    }

    private func drawStyle(_ context: inout GraphicsContext,
                           kind: Int, resolved: Bool, gain: Float, opacity: Double, outer: Double) {
        let red = VUI.Color(.sRGB, red: 1, green: 0, blue: 0)
        let blue = VUI.Color(.sRGB, red: 0, green: 0, blue: 1)
        let style: AnyShapeStyle
        switch kind {
        case 0:
            style = AnyShapeStyle(AnyShapeStyle(red).opacity(opacity))
        case 1:
            style = AnyShapeStyle(red.opacity(opacity))
        case 2:
            let gradient = LinearGradient(colors: [red, red], startPoint: .leading, endPoint: .trailing)
            style = AnyShapeStyle(gradient.opacity(opacity))
        case 3:
            let gradient = LinearGradient(colors: [red, blue], startPoint: .leading, endPoint: .trailing)
            style = AnyShapeStyle(gradient.opacity(opacity))
        case 4:
            let gradient = LinearGradient(colors: [red, red.opacity(0.25)],
                                          startPoint: .leading, endPoint: .trailing)
            style = AnyShapeStyle(gradient.opacity(opacity))
        default:
            style = AnyShapeStyle(red)
        }
        context.opacity = kind == 5 ? outer * opacity : outer
        var matrix = ColorMatrix()
        matrix.a4 = gain
        context.addFilter(.colorMatrix(matrix))
        let input = GraphicsContext.Shading.style(style)
        context.fill(Path(CGRect(x: 4, y: 4, width: 8, height: 8)),
                     with: resolved ? context.resolve(input) : input,
                     style: FillStyle(antialiased: false))
    }

    func testStyleOpacityMultipliesTheFilteredPaintBeforeStorage() throws {
        let input = try XCTUnwrap(Data(base64Encoded: styleOpacityReference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: input), output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid style opacity reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        guard reference.count == 360 * 2 * 1024 else { return XCTFail("Incomplete style images") }
        let directory = ProcessInfo.processInfo.environment["VUI_STYLE_OPACITY_CAPTURE_DIRECTORY"]
        let gains: [Float] = [0.5, 1, 1.5, 2, 4]
        let opacities = [0.25, 0.5, 0.75]
        // The two complete reference images for each scene are adjacent.
        for scene in 0..<360 {
            let kind = scene / 60
            let resolved = (scene / 30) % 2 == 1
            let outer = (scene / 15) % 2 == 0 ? 0.5 : 1.0
            let opacity = opacities[(scene / 5) % 3]
            let gain = gains[scene % 5]
            func image(recorded: Bool) throws -> [UInt8] {
                let pixels = try render(recorded: recorded, clampsRGBToAlpha: false) {
                    drawStyle(&$0, kind: kind, resolved: resolved,
                              gain: gain, opacity: opacity, outer: outer)
                }
                XCTAssertEqual(pixels.count, 1024)
                for build in 0..<2 {
                    let offset = (scene * 2 + build) * 1024
                    let expected = reference[offset..<(offset + 1024)]
                    let peak = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(peak, 1, "Style scene \(scene), replay \(recorded)")
                }
                if let directory {
                    let url = URL(fileURLWithPath: directory)
                        .appendingPathComponent("\(scene)-\(recorded).rgba")
                    try Data(pixels).write(to: url)
                }
                return pixels
            }
            let direct = try image(recorded: false)
            let replay = try image(recorded: true)
            XCTAssertEqual(direct, replay, "Style scene \(scene)")
        }
    }

    func testEmptyStyleRemainsClearThroughAlphaChangingFilters() throws {
        for filter in 0..<3 {
            for resolved in [false, true] {
                for recorded in [false, true] {
                    let pixels = try render(8, resolved: resolved, filter: filter, recorded: recorded)
                    XCTAssertTrue(pixels.allSatisfy { $0 == 0 },
                        "Empty style, filter \(filter), resolved \(resolved), recorded \(recorded)")
                }
            }
        }
    }

    func testStyleShadowsReachThePathDrawingConsumer() throws {
        for kind in [6, 7] {
            for resolved in [false, true] {
                for recorded in [false, true] {
                    let pixels = try render(kind, resolved: resolved, filter: 0, recorded: recorded)
                    let offset = (8 * 16 + (kind == 6 ? 13 : 8)) * 4
                    XCTAssertGreaterThan(pixels[offset + 2], 0,
                        "Shadow \(kind), resolved \(resolved), recorded \(recorded)")
                    XCTAssertGreaterThan(pixels[offset + 3], kind == 6 ? 200 : 254)
                }
            }
        }
    }

    func testStyleEffectOrderingAndOpacity() throws {
        let clear: [UInt8] = [0, 0, 0, 0]
        let red: [UInt8] = [255, 0, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        let green: [UInt8] = [0, 255, 0, 255]
        let halfRed: [UInt8] = [128, 0, 0, 128]
        let quarterBlue: [UInt8] = [0, 0, 64, 64]
        let rows: [(Int, [(Int, [UInt8])])] = [
            (13, [(4, clear), (8, red), (3, blue), (1, green)]),
            (14, [(1, clear), (3, green), (3, blue), (5, red), (4, clear)]),
            (15, [(1, clear), (3, green), (3, blue), (5, red), (4, clear)]),
            (16, [(4, clear), (4, blue), (4, green), (4, clear)]),
            (22, [(4, clear), (4, blue), (4, red), (4, clear)]),
            (23, [(4, clear), (4, red), (4, green), (4, clear)]),
            (17, [(4, clear), (8, halfRed), (3, quarterBlue), (1, clear)]),
            (18, [(4, clear), (8, halfRed), (3, quarterBlue), (1, clear)]),
            (19, [(4, clear), (3, [64, 0, 128, 192]), (5, halfRed), (4, clear)]),
            (20, [(4, clear), (3, [64, 0, 128, 191]), (5, halfRed), (4, clear)])
        ]
        for (kind, segments) in rows {
            let row = segments.flatMap { Array(repeating: $0.1, count: $0.0).flatMap { $0 } }
            let expected = (0..<16).flatMap { (4..<12).contains($0) ? row : Array(repeating: UInt8(0), count: 64) }
            for resolved in [false, true] {
                for recorded in [false, true] {
                    let actual = try render(kind, resolved: resolved, filter: 0, recorded: recorded, radius: 0)
                    XCTAssertTrue(actual == expected,
                        "Effect \(kind), resolved \(resolved), recorded \(recorded)")
                }
            }
        }
    }

    func testStyleEffectRecordingRetainsFiltersAndPaint() throws {
        for kind in 13...24 {
            for radius in [CGFloat(0), 1] {
                for filter in [0, 2] {
                    for resolved in [false, true] {
                        let immediate = try render(kind, resolved: resolved, filter: filter,
                                                   recorded: false, radius: radius)
                        let recorded = try render(kind, resolved: resolved, filter: filter,
                                                  recorded: true, radius: radius)
                        XCTAssertTrue(immediate == recorded,
                            "Effect \(kind), radius \(radius), filter \(filter), resolved \(resolved)")
                    }
                }
            }
        }
    }

    func testTransparentStyleDiscardPrecedesFiltersAndRespectsBlend() throws {
        for kind in 8...12 {
            for mode in [GraphicsContext.BlendMode.normal, .copy] {
                for resolved in [false, true] {
                    let pixel: [UInt8] = mode == .normal ? [255, 0, 0, 255]
                        : (kind == 12 || (kind == 11 && !resolved) ? [0, 0, 0, 0] : [0, 0, 0, 255])
                    let expected = Array(repeating: pixel, count: 256).flatMap { $0 }
                    for recorded in [false, true] {
                        let actual = try render(kind, resolved: resolved, filter: 2, recorded: recorded,
                                                mode: mode, background: true)
                        XCTAssertTrue(actual == expected,
                            "Clear style \(kind), blend \(mode.rawValue), resolved \(resolved), recorded \(recorded)")
                    }
                }
            }
        }
    }
    func testOuterStyleShadowBlurWithoutPathAntialiasing() throws {
        let references: [(Int, String)] = [
        (6, """
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAEBAAAICAAADw8AABAQAAAQEAAAEBAAABAQAAAPDwAACAgAAAEBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEBAAASEgAANTUA
            AE9PAABQUAAAUFAAAFBQAABQUAAAT08AADU1AAASEgAAAAAAAAAAAAAAAAAAAAD/AAD//wAA//8AAP//AAD//wAA//8AAP//AAD/
            /wAA/wAAr68AAKysAAB8fAAANTUAAAAAAAAAAAAAAAAAAAAA/wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP8AAO/vAADq
            6gAArKwAAE9PAAAAAAAAAAAAAAAAAAAAAP8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD/AAD//wAA7+8AAK+vAABQUAAA
            AAAAAAAAAAAAAAAAAAD/AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA/wAA//8AAO/vAACvrwAAUFAAAAAAAAAAAAAAAAAA
            AAAA/wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP8AAP//AADv7wAAr68AAFBQAAAAAAAAAAAAAAAAAAAAAP8AAP//AAD/
            /wAA//8AAP//AAD//wAA//8AAP//AAD/AAD//wAA7+8AAK+vAABQUAAAAAAAAAAAAAAAAAAAAAD/AAD//wAA//8AAP//AAD//wAA
            //8AAP//AAD//wAA/wAA7+8AAOrqAACsrAAAT08AAAAAAAAAAAAAAAAAAAAA/wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8A
            AP8AAK+vAACsrAAAfHwAADU1AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEBAAASEgAANTUAAE9PAABQUAAAUFAAAFBQAABQUAAAT08A
            ADU1AAASEgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQEAAAgIAAAPDwAAEBAAABAQAAAQEAAAEBAAAA8PAAAICAAAAQEAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==
            """),
        (13, """
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAEBAAAICAABDxAACBAXAA4QHgAPEB8ADxAfAA8PHgAPCBgADwEQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEBAAASEgABNTUA
            DE9bACRQdQA2UIcAN1CHADdQhwA3T4YAQDV0AEoSWwAAAAAAAAAAAAAAAAAAAAD/AAD//wAA//8AAP//AAD//wAA//8AAP//AAD/
            /wAA/wA3r+YAOazlAFp81gCINb0AAAAAAAAAAAAAAAAAAAAA/wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP8AD+/+ABPq
            /gBOrPoAok/wAAAAAAAAAAAAAAAAAAAAAP8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD/AAD//wAQ7/8AUK//AKRQ9AAA
            AAAAAAAAAAAAAAAAAAD/AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA/wAA//8AEO//AFCv/wCkUPQAAAAAAAAAAAAAAAAA
            AAAA/wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP8AAP//ABDv/wBQr/8ApFD0AAAAAAAAAAAAAAAAAAAAAP8AAP//AAD/
            /wAA//8AAP//AAD//wAA//8AAP//AAD/AAD//wAQ7/8AUK//AKRQ9AAAAAAAAAAAAAAAAAAAAAD/AAD//wAA//8AAP//AAD//wAA
            //8AAP//AAD//wAA/wAP7/4AE+r+AE6s+gCiT/AAAAAAAAAAAAAAAAAAAAAA/wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8A
            AP8AN6/mADms5QBafNYAiDW9AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEBAAASEgABNTUADE9bACRQdQA2UIcAN1CHADdQhwA3T4YA
            QDV0AEoSWwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQEAAAgIAAEPEAAIEBcADhAeAA8QHwAPEB8ADw8eAA8IGAAPARAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==
            """),
        (17, """
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAACAgAABAQAAAQEAAAEBAAABAQAAAQEAAAEBAAAAgIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFBQAADQ0A
            ABQUAAAUFAAAFBQAABQUAAAUFAAAFBQAAA0NAAAFBQAAAAAAAAAAAAAAAAAAAACAAACAgAAAgIAAAICAAACAgAAAgIAAAICAAACA
            gAAAgAAAKysAACsrAAAfHwAADQ0AAAAAAAAAAAAAAAAAAAAAgAAAgIAAAICAAACAgAAAgIAAAICAAACAgAAAgIAAAIAAADw8AAA6
            OgAAKysAABQUAAAAAAAAAAAAAAAAAAAAAIAAAICAAACAgAAAgIAAAICAAACAgAAAgIAAAICAAACAAABAQAAAPDwAACsrAAAUFAAA
            AAAAAAAAAAAAAAAAAACAAACAgAAAgIAAAICAAACAgAAAgIAAAICAAACAgAAAgAAAQEAAADw8AAArKwAAFBQAAAAAAAAAAAAAAAAA
            AAAAgAAAgIAAAICAAACAgAAAgIAAAICAAACAgAAAgIAAAIAAAEBAAAA8PAAAKysAABQUAAAAAAAAAAAAAAAAAAAAAIAAAICAAACA
            gAAAgIAAAICAAACAgAAAgIAAAICAAACAAABAQAAAPDwAACsrAAAUFAAAAAAAAAAAAAAAAAAAAACAAACAgAAAgIAAAICAAACAgAAA
            gIAAAICAAACAgAAAgAAAPDwAADo6AAArKwAAFBQAAAAAAAAAAAAAAAAAAAAAgAAAgIAAAICAAACAgAAAgIAAAICAAACAgAAAgIAA
            AIAAACsrAAArKwAAHx8AAA0NAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFBQAADQ0AABQUAAAUFAAAFBQAABQUAAAUFAAAFBQA
            AA0NAAAFBQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAICAAAEBAAABAQAAAQEAAAEBAAABAQAAAQEAAACAgAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==
            """)
        ]
        for (kind, encoded) in references {
            let expected = Array(try XCTUnwrap(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters)))
            XCTAssertEqual(expected.count, 16 * 16 * 4)
            for resolved in [false, true] {
                for recorded in [false, true] {
                    let actual = try render(kind, resolved: resolved, filter: 0, recorded: recorded)
                    let maximumError = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximumError, kind == 13 ? 1 : 0,
                        "Outer effect \(kind), resolved \(resolved), recorded \(recorded)")
                }
            }
        }
    }


    func testNonuniformGradientStylePreservesItsColorSpaceThroughInnerShadow() throws {
        let references = [
            "AAD//wAA//8AAP//2JsB/8e0AP+wygH/juAA/1X1AP8AAP//AAD//wAA///ZnQL/xrQA/6/LAP+O4AD/VfQA/wAA//8AAP//AAD//9mcAf/HtAD/r8oB/4/gAP9V9QD/AAD//wAA//8AAP//2ZwC/8a1AP+vywH/j+AA/1X1AP8AAP//AAD//wAA///ZnAL/xrQA/6/LAP+P4AD/VPQA/wAA//8AAP//AAD//9idAf/HtAD/sMoB/47gAP9V9AD/AAD//wAA//8AAP//2JwC/8e0AP+uywD/j+AA/1X1AP8AAP//AAD//wAA///YnAH/x7UA/67LAf+P3wD/VPUA/w==",
            "AAD//wgD9/8vG8v/aUuD/4Z6U/95i1H/YZpQ/zqoUP8AAP//Dgbw/0gosP+SalT/tqUV/6S+EP+F0hD/UOUQ/wAA//8PBu//SCmv/5VrUf+7qRD/r8oB/4/gAP9V9QD/AAD//w8G7/9JKa//lWtR/7qqEP+vywH/j+AA/1X1AP8AAP//Dwbv/0kpr/+Va1H/uqkQ/6/LAP+P4AD/VPQA/wAA//8PBu//SSmv/5RsUf+7qRD/sMoB/47gAP9V9AD/AAD//w4G8P9IKLD/kmlU/7elFf+jvhD/htIQ/1DmEP8AAP//CAP3/y8by/9pTIP/hnpT/3eLUf9imVD/OqhQ/w==",
        ]
        for radius in 0...1 {
            let crop = Array(try XCTUnwrap(Data(base64Encoded: references[radius])))
            var expected = [UInt8](repeating: 0, count: 16 * 16 * 4)
            for row in 0..<8 {
                expected.replaceSubrange(((row + 4) * 16 + 4) * 4..<((row + 4) * 16 + 12) * 4,
                    with: crop[row * 32..<(row + 1) * 32])
            }
            for resolved in [false, true] {
                var immediate: [UInt8] = []
                for recorded in [false, true] {
                    let actual = try render(21, resolved: resolved, filter: 0,
                        recorded: recorded, radius: CGFloat(radius))
                    let errors = zip(actual, expected).map { abs(Int($0) - Int($1)) }
                    XCTAssertLessThanOrEqual(errors.max()!, 1,
                        "Radius \(radius), resolved \(resolved), recorded \(recorded)")
                    if recorded { XCTAssertEqual(actual, immediate) }
                    else { immediate = actual }
                }
            }
        }
    }

    func testAlphaReplacingFiltersPreserveStyleShadowCoverage() throws {
        let body: [UInt16] = [0, 0, 0, 0, 0xff0, 0xff0, 0xff0, 0xff0,
                              0xff0, 0xff0, 0xff0, 0xff0, 0, 0, 0, 0]
        func inner(_ middle: UInt16) -> [UInt16] {
            [0, 0, 0, 0, 0xff0, 0xff0, middle, middle, middle, middle, 0xff0, 0xff0, 0, 0, 0, 0]
        }
        let drop: [UInt16] = [0, 0, 0xffc0, 0xffe0, 0xf000, 0xf000, 0xf000, 0xf000,
                              0xf000, 0xf000, 0xf000, 0xf000, 0xffe0, 0xffc0, 0, 0]
        for kind in 13...24 {
            let halfDrop = kind == 17 || kind == 18
            let alpha: UInt8 = halfDrop ? 128 : kind == 20 ? 191 : 255
            var expected = (0..<256).flatMap { _ -> [UInt8] in [0, 0, 0, alpha] }
            func set(_ rows: [UInt16], _ color: [UInt8]) {
                for y in 0..<16 {
                    for x in 0..<16 where rows[y] & (1 << x) != 0 {
                        let start = (y * 16 + x) * 4
                        expected.replaceSubrange(start..<(start + 4), with: color)
                    }
                }
            }
            if kind == 13 { set(body, [255, 0, 0, alpha]) }
            else if halfDrop {
                set(drop, [0, 0, 128, alpha])
                set(body, [128, 0, 0, alpha])
            } else if kind == 20 {
                set(body, [64, 0, 0, alpha])
                set(inner(0x1f0), [64, 0, 128, alpha])
            } else {
                let mask: UInt16 = kind == 23 ? 0xfe0 : [16, 22].contains(kind) ? 0x7f0 : 0x1f0
                set(inner(mask), kind == 23 ? [0, 255, 0, alpha] : [0, 0, 255, alpha])
            }
            for resolved in [false, true] {
                for recorded in [false, true] {
                    let actual = try render(kind, resolved: resolved, filter: 2, recorded: recorded)
                    let differences = zip(actual, expected).map { abs(Int($0) - Int($1)) }
                    XCTAssertLessThanOrEqual(differences.max()!, kind == 20 ? 1 : 0,
                        "Filtered effect \(kind), resolved \(resolved), recorded \(recorded)")
                    // The half-opacity child retains only the bounded UNORM
                    // composition rounding difference in twelve channels.
                    XCTAssertLessThanOrEqual(differences.filter { $0 != 0 }.count, kind == 20 ? 12 : 0)
                }
            }
        }
    }

    func testInnerStyleShadowsUseInvertedPrimitiveCoverage() throws {
        let references: [(Int, String)] = [
            (7, "AAD//wgA9/80AMv/fACD/6wAU/+vAFD/rwBQ/68AUP8AAP//DwDw/08AsP+sAFP/6gAV/+8AEP/vABD/7wAQ/wAA//8QAO//UACv/68AUP/vABD//wAA//8AAP//AAD/AAD//xAA7/9QAK//rwBQ/+8AEP//AAD//wAA//8AAP8AAP//EADv/1AAr/+vAFD/7wAQ//8AAP//AAD//wAA/wAA//8QAO//UACv/68AUP/vABD//wAA//8AAP//AAD/AAD//w8A8P9PALD/rABT/+oAFf/vABD/7wAQ/+8AEP8AAP//CAD3/zQAy/98AIP/rABT/68AUP+vAFD/rwBQ/w=="),
            (16, "AAD//wAA//8AAP//Agb3/wIyy/8AfIP/AKxT/wCvUP8AAP//AAD//wAA//8FCvD/BUqw/wCsU/8A6hX/AO8Q/wAA//8AAP//AAD//wUL7/8FS6//AK9Q/wDvEP8A/wD/AAD//wAA//8AAP//BQvv/wVLr/8Ar1D/AO8Q/wD/AP8AAP//AAD//wAA//8FC+//BUuv/wCvUP8A7xD/AP8A/wAA//8AAP//AAD//wUL7/8FS6//AK9Q/wDvEP8A/wD/AAD//wAA//8AAP//BQrw/wVKsP8ArFP/AOoV/wDvEP8AAP//AAD//wAA//8CBvf/AjLL/wB8g/8ArFP/AK9Q/w=="),
            (19, "QACAwEIAfL5NAGazXwBCoWsAKpVsACiUbAAolGwAKJRAAIDARAB4vFMAWaxrACqVewAKhXwACIR8AAiEfAAIhEAAgMBEAHi8VABYrGwAKJR8AAiEgAAAgIAAAICAAACAQACAwEQAeLxUAFisbAAolHwACISAAACAgAAAgIAAAIBAAIDARAB4vFQAWKxsACiUfAAIhIAAAICAAACAgAAAgEAAgMBEAHi8VABYrGwAKJR8AAiEgAAAgIAAAICAAACAQACAwEQAeLxTAFmsawAqlXsACoV8AAiEfAAIhHwACIRAAIDAQgB8vk0AZrNfAEKhawAqlWwAKJRsACiUbAAolA=="),
            (20, "QACAv0IAfL5NAGWzXwBBoWsAKZVsACiUbAAolGwAKJRAAIC/RAB4vFQAWKxrACmVewAKhXwACIR8AAiEfAAIhEAAgL9EAHe8VABXrGwAKJR8AAiEgAAAgIAAAICAAACAQACAv0QAd7xUAFesbAAolHwACISAAACAgAAAgIAAAIBAAIC/RAB3vFQAV6xsACiUfAAIhIAAAICAAACAgAAAgEAAgL9EAHe8VABXrGwAKJR8AAiEgAAAgIAAAICAAACAQACAv0QAeLxUAFisawAplXsACoV8AAiEfAAIhHwACIRAAIC/QgB8vk0AZbNfAEGhawAplWwAKJRsACiUbAAolA=="),
            (22, "AAD//wAA//8AAP//CAD3/zQAy/98AIP/rABT/68AUP8AAP//AAD//wAA//8PAPD/TwCw/6wAU//qABX/7wAQ/wAA//8AAP//AAD//xAA7/9QAK//rwBQ/+8AEP//AAD/AAD//wAA//8AAP//EADv/1AAr/+vAFD/7wAQ//8AAP8AAP//AAD//wAA//8QAO//UACv/68AUP/vABD//wAA/wAA//8AAP//AAD//xAA7/9QAK//rwBQ/+8AEP//AAD/AAD//wAA//8AAP//DwDw/08AsP+sAFP/6gAV/+8AEP8AAP//AAD//wAA//8IAPf/NADL/3wAg/+sAFP/rwBQ/w=="),
            (23, "r1AA/6xTAP98gwD/NMsA/wj3AP8A/wD/AP8A/wD/AP/vEAD/6hUA/6xTAP9PsAD/D/AA/wD/AP8A/wD/AP8A//8AAP/vEAD/r1AA/1CvAP8Q7wD/AP8A/wD/AP8A/wD//wAA/+8QAP+vUAD/UK8A/xDvAP8A/wD/AP8A/wD/AP//AAD/7xAA/69QAP9QrwD/EO8A/wD/AP8A/wD/AP8A//8AAP/vEAD/r1AA/1CvAP8Q7wD/AP8A/wD/AP8A/wD/7xAA/+oVAP+sUwD/T7AA/w/wAP8A/wD/AP8A/wD/AP+vUAD/rFMA/3yDAP80ywD/CPcA/wD/AP8A/wD/AP8A/w=="),
            (24, "AAD//wUC9/8kEMv/VCiD/1RYU/8ki1D/BapQ/wCvUP8AAP//DgHw/0oFsP+eDlP/nkwV/0qlEP8O4RD/AO8Q/wAA//8QAO//UACv/6QLUP+kSxD/UK8A/xDvAP8A/wD/AAD//xAA7/9QAK//pAtQ/6RLEP9QrwD/EO8A/wD/AP8AAP//EADv/1AAr/+kC1D/pEsQ/1CvAP8Q7wD/AP8A/wAA//8QAO//UACv/6QLUP+kSxD/UK8A/xDvAP8A/wD/AAD//w4B8P9KBbD/ng5T/55MFf9KpRD/DuEQ/wDvEP8AAP//BQL3/yQQy/9UKIP/VFhT/ySLUP8FqlD/AK9Q/w==")
        ]
        for (kind, encoded) in references {
            let inside = Array(try XCTUnwrap(Data(base64Encoded: encoded)))
            XCTAssertEqual(inside.count, 8 * 8 * 4)
            var expected = [UInt8](repeating: 0, count: 16 * 16 * 4)
            for y in 0..<8 {
                expected.replaceSubrange(((y + 4) * 64 + 16)..<((y + 4) * 64 + 48),
                                         with: inside[(y * 32)..<((y + 1) * 32)])
            }
            for resolved in [false, true] {
                for recorded in [false, true] {
                    let actual = try render(kind, resolved: resolved, filter: 0, recorded: recorded)
                    let differences = zip(actual, expected).map { abs(Int($0) - Int($1)) }
                    // These layer combinations have a bounded half/UNORM
                    // composition difference. Single opaque coverage is exact.
                    let quantizedChannels = [19: 8, 20: 14, 24: 2][kind] ?? 0
                    XCTAssertLessThanOrEqual(differences.max()!, quantizedChannels > 0 ? 1 : 0,
                        "Inner effect \(kind), resolved \(resolved), recorded \(recorded)")
                    XCTAssertLessThanOrEqual(differences.filter { $0 != 0 }.count, quantizedChannels)
                }
            }
        }
    }

}

private let styleOpacityReference = """
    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\
    AAAAAgDtPiCHBhUAAQ==
    """
