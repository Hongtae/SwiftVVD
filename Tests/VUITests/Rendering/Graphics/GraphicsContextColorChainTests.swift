import Foundation
import VVD
import XCTest
@testable import VUI

private struct ColorChainScene {
    let name: String
    let paint: (inout GraphicsContext) -> Void
}

private func colorChainScenes() -> [ColorChainScene] {
    var scenes: [ColorChainScene] = []
    for value in [0.2, 0.8] {
        for delta in [-0.5, 0.5] {
            for linear in [false, true] {
                for boundary in ["none", "clip", "transform", "blur-zero", "blur", "projection", "color-space"] {
                    scenes.append(ColorChainScene(name: "pair-\(value)-\(delta)-\(linear)-\(boundary)") { c in
                        c.addFilter(.brightness(-delta), options: linear ? .linearColor : [])
                        switch boundary {
                        case "clip": c.clip(to: Path(CGRect(x: 8, y: 8, width: 48, height: 32)))
                        case "transform": c.translateBy(x: 4, y: 0)
                        case "blur-zero": c.addFilter(.blur(radius: 0))
                        case "blur": c.addFilter(.blur(radius: 1))
                        case "projection": c.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 2, y: 0))))
                        default: break
                        }
                        c.addFilter(.brightness(delta), options: (linear != (boundary == "color-space")) ? .linearColor : [])
                        c.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 48)),
                               with: .color(Color(.sRGB, white: value)), style: FillStyle(antialiased: false))
                    })
                }
            }
        }
    }
    scenes.append(ColorChainScene(name: "alpha-restored") { c in
        var outer = ColorMatrix()
        outer.a4 = 0; outer.a5 = 1
        var inner = ColorMatrix()
        inner.a4 = 0
        c.addFilter(.colorMatrix(outer))
        c.addFilter(.colorMatrix(inner))
        c.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 48)), with: .color(Color(.sRGB, white: 0.8)))
    })
    for alpha in [0.25, 1.0] {
        scenes.append(ColorChainScene(name: "order-\(alpha)") { c in
            c.addFilter(.brightness(0.2))
            c.addFilter(.colorMultiply(Color(.sRGB, white: 0.5)))
            c.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 48)), with: .color(Color(.sRGB, white: 0.8, opacity: alpha)))
        })
    }
    for alpha in [0.25, 1.0] {
        for opacity in [0.5, 1.0] {
            for background in [false, true] {
                scenes.append(ColorChainScene(name: "overflow-\(alpha)-\(opacity)-\(background)") { c in
                    let path = Path(CGRect(x: 0, y: 0, width: 64, height: 48))
                    if background { c.fill(path, with: .color(.black)) }
                    c.opacity = opacity
                    c.addFilter(.brightness(0.5))
                    c.fill(path, with: .color(Color(.sRGB, white: 0.8, opacity: alpha)))
                })
            }
        }
    }
    for boundary in ["none", "clip", "blur", "space"] {
        for mode in ["normal", "copy", "destinationIn", "destinationOut", "sourceIn", "sourceOut", "clear", "plusLighter"] {
            scenes.append(ColorChainScene(name: "alpha-empty-\(boundary)-\(mode)") { c in
                let full = Path(CGRect(x: 0, y: 0, width: 64, height: 48))
                c.fill(full, with: .color(Color(.sRGB, red: 1, green: 0, blue: 0)))
                let modes: [String: GraphicsContext.BlendMode] = [
                    "normal": .normal, "copy": .copy, "destinationIn": .destinationIn,
                    "destinationOut": .destinationOut, "sourceIn": .sourceIn,
                    "sourceOut": .sourceOut, "clear": .clear, "plusLighter": .plusLighter
                ]
                c.blendMode = modes[mode]!
                var outer = ColorMatrix(); outer.a4 = 0; outer.a5 = 1
                var inner = ColorMatrix(); inner.a4 = 0
                c.addFilter(.colorMatrix(outer))
                switch boundary {
                case "clip": c.clip(to: Path(CGRect(x: 8, y: 8, width: 48, height: 32)))
                case "blur": c.addFilter(.blur(radius: 1))
                default: break
                }
                c.addFilter(.colorMatrix(inner), options: boundary == "space" ? .linearColor : [])
                c.fill(full, with: .color(Color(.sRGB, white: 0.8)))
            })
        }
    }
    for delta in [-1.0, 0.5] {
        for grouped in [false, true] {
            scenes.append(ColorChainScene(name: "overflow-followup-\(delta)-\(grouped)") { c in
                func paint(_ c: inout GraphicsContext) {
                    let full = Path(CGRect(x: 0, y: 0, width: 64, height: 48))
                    var filtered = c
                    filtered.addFilter(.brightness(delta))
                    filtered.fill(full, with: .color(Color(.sRGB, white: 0.8)))
                    c.fill(full, with: .color(Color(.sRGB, white: delta < 0 ? 1 : 0, opacity: 0.5)))
                }
                if grouped { c.drawLayer { paint(&$0) } } else { paint(&c) }
            })
        }
    }
    for alpha in [0.2, 0.8] {
        for delta in [-0.5, 0.5] {
            for boundary in ["none", "blur", "space"] {
                scenes.append(ColorChainScene(name: "alpha-pair-\(alpha)-\(delta)-\(boundary)") { c in
                    var outer = ColorMatrix(); outer.a5 = Float(-delta)
                    var inner = ColorMatrix(); inner.a5 = Float(delta)
                    c.addFilter(.colorMatrix(outer))
                    if boundary == "blur" { c.addFilter(.blur(radius: 1)) }
                    c.addFilter(.colorMatrix(inner), options: boundary == "space" ? .linearColor : [])
                    c.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 48)),
                           with: .color(Color(.sRGB, white: 0.8, opacity: alpha)))
                })
            }
        }
    }
    for background in [false, true] {
        for alpha in [0.2, 0.8] {
            for delta in [-0.5, 0.5] {
                scenes.append(ColorChainScene(name: "alpha-single-\(alpha)-\(delta)-\(background)") { c in
                    let full = Path(CGRect(x: 0, y: 0, width: 64, height: 48))
                    if background { c.fill(full, with: .color(.black)) }
                    var matrix = ColorMatrix(); matrix.a5 = Float(delta)
                    c.addFilter(.colorMatrix(matrix))
                    c.fill(full, with: .color(Color(.sRGB, white: 0.8, opacity: alpha)))
                })
            }
        }
    }
    for delta in [-1.0, 0.5] {
        for boundary in ["combined", "none", "blur", "space"] {
            scenes.append(ColorChainScene(name: "alpha-rgb-\(delta)-\(boundary)") { c in
                let full = Path(CGRect(x: 0, y: 0, width: 64, height: 48))
                c.fill(full, with: .color(delta < 0 ? .white : .black))
                var matrix = ColorMatrix(); matrix.a4 = 0.5
                if boundary == "combined" {
                    matrix.r5 = Float(delta); matrix.g5 = Float(delta); matrix.b5 = Float(delta)
                    c.addFilter(.colorMatrix(matrix))
                } else {
                    c.addFilter(.colorMatrix(matrix))
                    if boundary == "blur" { c.addFilter(.blur(radius: 1)) }
                    c.addFilter(.brightness(delta), options: boundary == "space" ? .linearColor : [])
                }
                c.fill(full, with: .color(Color(.sRGB, white: 0.8)))
            })
        }
    }
    for rgb in [-1.0, 0.5] {
        for alpha in [0.2, 0.8] {
            for delta in [-0.5, 0.5] {
                scenes.append(ColorChainScene(name: "alpha-range-\(rgb)-\(alpha)-\(delta)") { c in
                    let full = Path(CGRect(x: 0, y: 0, width: 64, height: 48))
                    var filtered = c
                    var matrix = ColorMatrix(); matrix.a5 = Float(delta)
                    matrix.r5 = Float(rgb); matrix.g5 = Float(rgb); matrix.b5 = Float(rgb)
                    filtered.addFilter(.colorMatrix(matrix))
                    filtered.fill(full, with: .color(Color(.sRGB, white: 0.8, opacity: alpha)))
                    c.fill(full, with: .color(Color(.sRGB, white: 0.5, opacity: 0.5)))
                })
            }
        }
    }
    for rgb in [-1.0, 0.5] {
        for alpha in [0.2, 0.8] {
            for delta in [-0.5, 0.5] {
                scenes.append(ColorChainScene(name: "alpha-range-separated-\(rgb)-\(alpha)-\(delta)") { c in
                    let full = Path(CGRect(x: 0, y: 0, width: 64, height: 48))
                    var filtered = c
                    var matrix = ColorMatrix(); matrix.a5 = Float(delta)
                    filtered.addFilter(.colorMatrix(matrix))
                    filtered.addFilter(.brightness(rgb))
                    filtered.fill(full, with: .color(Color(.sRGB, white: 0.8, opacity: alpha)))
                    c.fill(full, with: .color(Color(.sRGB, white: 0.5, opacity: 0.5)))
                })
            }
        }
    }
    for alpha in [0.01, 0.02, 0.1] {
        scenes.append(ColorChainScene(name: "alpha-amplified-\(alpha)") { c in
            var matrix = ColorMatrix(); matrix.a4 = Float(1 / alpha)
            c.addFilter(.colorMatrix(matrix))
            c.fill(Path(CGRect(x: 8, y: 8, width: 48, height: 32)),
                   with: .color(Color(.sRGB, white: 0.8, opacity: alpha)))
        })
    }
    for prelude in [false, true] {
        scenes.append(ColorChainScene(name: "alpha-history-\(prelude)") { c in
            if prelude {
                var earlier = c
                earlier.addFilter(.brightness(0.5))
                earlier.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)), with: .color(.white))
            }
            var outer = ColorMatrix(); outer.a5 = -0.5
            var inner = ColorMatrix(); inner.a5 = 0.5
            c.addFilter(.colorMatrix(outer))
            c.addFilter(.blur(radius: 1))
            c.addFilter(.colorMatrix(inner))
            c.fill(Path(CGRect(x: 8, y: 8, width: 48, height: 32)),
                   with: .color(Color(.sRGB, white: 0.8, opacity: 0.8)))
        })
    }
    for prelude in [0.001, 0.01, 0.02, 0.04, 0.05, 0.1] {
        scenes.append(ColorChainScene(name: "alpha-range-threshold-\(prelude)") { c in
            if prelude > 0 {
                var earlier = c
                earlier.addFilter(.brightness(prelude))
                earlier.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)), with: .color(.white))
            }
            var outer = ColorMatrix(); outer.a5 = -0.5
            var inner = ColorMatrix(); inner.a5 = 0.5
            c.addFilter(.colorMatrix(outer))
            c.addFilter(.blur(radius: 1))
            c.addFilter(.colorMatrix(inner))
            c.fill(Path(CGRect(x: 8, y: 8, width: 48, height: 32)),
                   with: .color(Color(.sRGB, white: 0.8, opacity: 0.8)))
        })
    }
    for amount in [-0.01, 0.01, 0.02, 0.04] {
        scenes.append(ColorChainScene(name: "alpha-inline-range-\(amount)") { c in
            var outer = ColorMatrix(); outer.a5 = -0.5
            var inner = ColorMatrix(); inner.a5 = 0.5
            c.addFilter(.colorMatrix(outer))
            c.addFilter(.blur(radius: 1))
            c.addFilter(.colorMatrix(inner))
            c.addFilter(.brightness(amount))
            c.fill(Path(CGRect(x: 8, y: 8, width: 48, height: 32)),
                   with: .color(Color(.sRGB, white: 1, opacity: 0.8)))
        })
    }
    for prelude in ["after", "cancelled-before", "cancelled-after"] {
        scenes.append(ColorChainScene(name: "alpha-history-\(prelude)") { c in
            var earlier = c
            func drawPrelude() {
                earlier.addFilter(.brightness(0.5))
                if prelude.hasPrefix("cancelled") { earlier.addFilter(.brightness(-0.5)) }
                earlier.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)), with: .color(.white))
            }
            if prelude == "cancelled-before" { drawPrelude() }
            var outer = ColorMatrix(); outer.a5 = -0.5
            var inner = ColorMatrix(); inner.a5 = 0.5
            c.addFilter(.colorMatrix(outer))
            c.addFilter(.blur(radius: 1))
            c.addFilter(.colorMatrix(inner))
            c.fill(Path(CGRect(x: 8, y: 8, width: 48, height: 32)),
                   with: .color(Color(.sRGB, white: 0.8, opacity: 0.8)))
            if prelude != "cancelled-before" { drawPrelude() }
        })
    }
    for value in [0.2, 0.8] {
        for delta in [-0.5, 0.5] {
            for boundary in ["none", "blur"] {
                scenes.append(ColorChainScene(name: "copy-pair-\(value)-\(delta)-\(boundary)") { c in
                    c.blendMode = .copy
                    c.addFilter(.brightness(-delta))
                    if boundary == "blur" { c.addFilter(.blur(radius: 1)) }
                    c.addFilter(.brightness(delta))
                    c.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 48)),
                           with: .color(Color(.sRGB, white: value)))
                })
            }
        }
    }
    return scenes
}

final class GraphicsContextColorChainTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var deviceServices: GraphicsTestDeviceServiceScope!
    private var retainedDeviceResources: AnyObject?

    override func setUp() async throws {
        deviceServices = await GraphicsTestDeviceServiceScope()
        device = try makeGraphicsTestDeviceContext()
        try await deviceServices.register(device)
    }

    override func tearDown() async throws {
        retainedDeviceResources = nil
        device = nil
        try await deviceServices.finish()
        deviceServices = nil
    }

    private func render(_ scene: ColorChainScene, recorded: Bool) throws -> [UInt8] {
        let size = CGSize(width: 64, height: 48)
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let verifiesPreparedTarget = scene.name.hasPrefix("alpha-single-")
        commands.captureVertices = verifiesPreparedTarget
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            scene.paint(&recorder)
            let contents = recorder.recording!.moveContents()
            let root = try XCTUnwrap(contents.rootLayer)
            let items = root.items
            let styles = items.map(\.style)
            let clips = items.map(\.clip)
            let firstFilter = root.firstFilter
            contents.draw(in: context)
            XCTAssertTrue(root.firstFilter === firstFilter)
            XCTAssertEqual(root.items.count, items.count)
            for (index, item) in root.items.enumerated() {
                XCTAssertTrue(item === items[index])
                XCTAssertTrue(item.style === styles[index])
                XCTAssertTrue(item.clip === clips[index])
                XCTAssertNotNil(item.recording)
            }
        } else { scene.paint(&context) }
        context.finish()
        if verifiesPreparedTarget {
            // The complete source/filter/spill sequence stays in its receiving
            // normalized target. Only an immediate background is a separate pass.
            XCTAssertEqual(context.backdrop.pixelFormat, .rgba8Unorm, scene.name)
            XCTAssertEqual(commands.descriptors.count,
                !recorded && scene.name.hasSuffix("-true") ? 3 : 2, scene.name)
            let pass = try XCTUnwrap(commands.descriptors.last)
            XCTAssertEqual(pass.colorAttachments.compactMap { $0.renderTarget?.pixelFormat },
                           [.rgba8Unorm, .rg16Float, .rgba8Unorm], scene.name)
            let constants = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
            let matrices = constants.filter { data in
                data.count == 48 && data.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self) == 0x88001c
                }
            }
            XCTAssertEqual(matrices.count, 1, scene.name)
            XCTAssertEqual(matrices.first?.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 44, as: UInt32.self)
            }, 0, scene.name)
        }
        let done = expectation(description: "Color chain readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if verifiesPreparedTarget,
           let folder = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_ALPHA_CAPTURE_DIRECTORY"] {
            let key = scene.name + (recorded ? "-replay" : "-direct")
            let root = URL(fileURLWithPath: folder)
            try Data(pixels).write(to: root.appendingPathComponent(key + ".rgba"))
            try Data(String(commands.descriptors.count).utf8)
                .write(to: root.appendingPathComponent(key + ".passes"))
        }
        return pixels
    }

    private func check(_ scene: ColorChainScene, _ expected: [UInt8], tolerance: Int = 1,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        var reference: [UInt8]?
        for recorded in [false, true] {
            let pixels = try render(scene, recorded: recorded)
            let sample = Array(pixels[(24 * 64 + 32) * 4..<(24 * 64 + 32) * 4 + 4])
            let error = zip(sample, expected).map { abs(Int($0) - Int($1)) }.max()!
            XCTAssertLessThanOrEqual(error, tolerance, "\(scene.name), recorded=\(recorded): \(sample) expected \(expected)", file: file, line: line)
            if let reference {
                let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertEqual(maximum, 0, "\(scene.name) whole-image replay", file: file, line: line)
            } else { reference = pixels }
        }
    }

    func testInverseColorFiltersPreserveIntermediateValuesAcrossStages() throws {
        for scene in colorChainScenes() where scene.name.hasPrefix("pair-") && !scene.name.hasSuffix("color-space") {
            let expected: UInt8 = scene.name.hasPrefix("pair-0.2-") ? 51 : 204
            try check(scene, [expected, expected, expected, 255])
        }
    }

    func testColorSpaceTransitionsAndOrder() throws {
        let expected: [String: UInt8] = [
            "pair-0.2--0.5-false-color-space": 0, "pair-0.2--0.5-true-color-space": 175,
            "pair-0.2-0.5-false-color-space": 65, "pair-0.2-0.5-true-color-space": 0,
            "pair-0.8--0.5-false-color-space": 218, "pair-0.8--0.5-true-color-space": 199,
            "pair-0.8-0.5-false-color-space": 139, "pair-0.8-0.5-true-color-space": 255]
        for scene in colorChainScenes() {
            if let value = expected[scene.name] { try check(scene, [value, value, value, 255]) }
            if scene.name == "order-0.25" { try check(scene, [38, 38, 38, 64]) }
            if scene.name == "order-1.0" { try check(scene, [153, 153, 153, 255]) }
        }
    }

    func testEmptyAlphaDiscardDependsOnBlendModeAndStageBoundary() throws {
        for scene in colorChainScenes() {
            if scene.name == "alpha-restored" { try check(scene, [0, 0, 0, 0], tolerance: 0) }
            guard scene.name.hasPrefix("alpha-empty-") else { continue }
            let expected: [UInt8]
            if scene.name.hasSuffix("-clear") || scene.name.hasSuffix("-sourceOut") {
                expected = [0, 0, 0, 0]
            } else if scene.name.hasSuffix("-copy") || scene.name.hasSuffix("-sourceIn") {
                let value: UInt8 = scene.name.contains("-blur-") || scene.name.contains("-space-") ? 0 : 204
                expected = [value, value, value, 255]
            } else { expected = [255, 0, 0, 255] }
            try check(scene, expected)
        }
    }

    func testExtendedColorSurvivesOpacityAndDestinationComposition() throws {
        for scene in colorChainScenes() where scene.name.hasPrefix("overflow-") && !scene.name.contains("followup") {
            let fields = scene.name.split(separator: "-")
            let alpha = Double(fields[1])! * Double(fields[2])!
            let background = fields[3] == "true"
            let gray = UInt8((min(background ? alpha * 1.3 : alpha, 1) * 255).rounded())
            try check(scene, [gray, gray, gray, background ? 255 : UInt8((alpha * 255).rounded())])
        }
    }

    func testExtendedColorSurvivesFollowingDrawAndLayerComposition() throws {
        for scene in colorChainScenes() where scene.name.hasPrefix("overflow-followup") {
            let value: UInt8 = scene.name.contains("--1.0-") ? 102 : 166
            try check(scene, [value, value, value, 255])
        }
    }

    func testAlphaChangingStagesHaveIndependentClampingBoundaries() throws {
        for scene in colorChainScenes() where scene.name.hasPrefix("alpha-pair-") || scene.name.hasPrefix("alpha-single-") {
            let low = scene.name.contains("-0.2-")
            let negative = scene.name.contains("--0.5-")
            let expected: [UInt8]
            if scene.name.hasPrefix("alpha-pair-") {
                if scene.name.hasSuffix("-none") { expected = low ? [41,41,41,51] : [163,163,163,204] }
                else if low && negative { expected = [0,0,0,128] }
                else if !low && !negative { expected = [128,128,128,128] }
                else { expected = low ? [41,41,41,52] : [163,163,163,203] }
            } else {
                let rgb: UInt8 = low ? (negative ? 0 : 144) : (negative ? 61 : 255)
                let alpha: UInt8 = scene.name.hasSuffix("-true") ? 255 : low ? (negative ? 0 : 179) : (negative ? 76 : 255)
                expected = [rgb,rgb,rgb,alpha]
            }
            // Each normalized intermediate can round by one byte on this backend.
            // Two separate alpha stages therefore allow two bytes, while the
            // large underflow/overflow differences remain explicitly guarded.
            try check(scene, expected, tolerance: 2)
        }
    }

    func testAlphaScalingPreservesExtendedRGB() throws {
        for scene in colorChainScenes() where scene.name.hasPrefix("alpha-rgb-") {
            let negative = scene.name.contains("--1.0-")
            let value: UInt8 = scene.name.hasSuffix("-space") ? (negative ? 43 : 133) : (negative ? 102 : 166)
            try check(scene, [value, value, value, 255])
        }
    }

    func testAlphaOffsetLayerBoundaryRetainsColorFunctionOrder() throws {
        let expected: [String: [UInt8]] = [
            "alpha-range--1.0-0.2--0.5": [71, 71, 71, 128],
            "alpha-range--1.0-0.2-0.5": [64, 64, 64, 217],
            "alpha-range--1.0-0.8--0.5": [64, 64, 64, 165],
            "alpha-range--1.0-0.8-0.5": [64, 64, 64, 255],
            "alpha-range-0.5-0.2--0.5": [64, 64, 64, 128],
            "alpha-range-0.5-0.2-0.5": [180, 180, 180, 217],
            "alpha-range-0.5-0.8--0.5": [113, 113, 113, 165],
            "alpha-range-0.5-0.8-0.5": [191, 191, 191, 255],
            "alpha-range-separated--1.0-0.2--0.5": [71, 71, 71, 89],
            "alpha-range-separated--1.0-0.2-0.5": [46, 46, 46, 217],
            "alpha-range-separated--1.0-0.8--0.5": [56, 56, 56, 166],
            "alpha-range-separated--1.0-0.8-0.5": [31, 31, 31, 255],
            "alpha-range-separated-0.5-0.2--0.5": [14, 14, 14, 89],
            "alpha-range-separated-0.5-0.2-0.5": [180, 180, 180, 217],
            "alpha-range-separated-0.5-0.8--0.5": [114, 114, 114, 166],
            "alpha-range-separated-0.5-0.8-0.5": [255, 255, 255, 255],
        ]
        for scene in colorChainScenes() where scene.name.hasPrefix("alpha-range") && !scene.name.hasPrefix("alpha-range-threshold") {
            try check(scene, try XCTUnwrap(expected[scene.name]), tolerance: 2)
        }
    }

    func testColorFiltersPreserveLowAlphaInputBeforeAmplification() throws {
        for scene in colorChainScenes() where scene.name.hasPrefix("alpha-amplified-") {
            try check(scene, [204, 204, 204, 255])
        }
    }

    func testLayerPrecisionDependsOnCanvasColorsAndBlendMode() throws {
        let expected: [String: [UInt8]] = [
            "alpha-inline-range--0.01": [128, 128, 128, 128],
            "alpha-inline-range-0.01": [128, 128, 128, 128],
            "alpha-inline-range-0.02": [128, 128, 128, 128],
            "alpha-inline-range-0.04": [204, 204, 204, 204],
            "alpha-history-false": [128, 128, 128, 128],
            "alpha-history-true": [163, 163, 163, 204],
            "alpha-history-after": [163, 163, 163, 204],
            "alpha-history-cancelled-before": [128, 128, 128, 128],
            "alpha-history-cancelled-after": [128, 128, 128, 128],
            "alpha-range-threshold-0.001": [128, 128, 128, 128],
            "alpha-range-threshold-0.01": [128, 128, 128, 128],
            "alpha-range-threshold-0.02": [128, 128, 128, 128],
            "alpha-range-threshold-0.04": [163, 163, 163, 204],
            "alpha-range-threshold-0.05": [163, 163, 163, 204],
            "alpha-range-threshold-0.1": [163, 163, 163, 204],
            "copy-pair-0.2--0.5-blur": [128, 128, 128, 255],
            "copy-pair-0.2--0.5-none": [51, 51, 51, 255],
            "copy-pair-0.2-0.5-blur": [52, 52, 52, 255],
            "copy-pair-0.2-0.5-none": [51, 51, 51, 255],
            "copy-pair-0.8--0.5-blur": [203, 203, 203, 255],
            "copy-pair-0.8--0.5-none": [204, 204, 204, 255],
            "copy-pair-0.8-0.5-blur": [128, 128, 128, 255],
            "copy-pair-0.8-0.5-none": [204, 204, 204, 255],
        ]
        for scene in colorChainScenes() {
            if let value = expected[scene.name] { try check(scene, value, tolerance: 2) }
        }
    }
}
