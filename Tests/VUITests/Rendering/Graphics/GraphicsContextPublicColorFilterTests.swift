import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPublicColorFilterTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    func testPreparedGradientColorRangeReachesLayerAndFrame() throws {
        let sourceHeap = RBHeap.Storage.make(inlineCapacity: 64)
        let receivingHeap = RBHeap.Storage.make(inlineCapacity: 64)
        let gradient = ResolvedGradient(stops: [
            .init(color: .init(colorSpace: .sRGB, red: 0.9, green: 0.2, blue: 0.4, opacity: 0.3), location: 0),
            .init(color: .init(colorSpace: .sRGB, red: 0.1, green: 0.8, blue: 0.6, opacity: 0.9), location: 1)
        ], colorSpace: .device, headroom: nil)
        let source = try XCTUnwrap(RBFill.Gradient(gradient,
            geometry: .axial(.zero, CGPoint(x: 1, y: 0)), in: sourceHeap))
        var paint = source.copy(in: receivingHeap)
        XCTAssertEqual(paint.appendColorFunction(
            RBColorStyle.MatrixFn(RBColorStyle.Contrast(amount: 1.4)), flags: [.nonlinear]), 1)
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 0, y: 0, width: 16, height: 16))))
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: paint,
            transform: .identity, clip: nil)
        let layer = RBDisplayList.Layer(taking: [item], flags: 0x100)
        let info = try XCTUnwrap(layer.colorInfo)
        XCTAssertEqual(info.flags & 2, 2)
        XCTAssertEqual(info.headroom, 1)
        XCTAssertEqual(source.colorInfo.flags & 2, 0)
        XCTAssertEqual(source.stops.map { $0.value.components.w }, paint.stops.map { $0.value.components.w })
        let frame = RenderColorInfo()
        frame.include(source.colorInfo)
        XCTAssertFalse(frame.hasExtendedColor)
        frame.include(info)
        XCTAssertTrue(frame.hasExtendedColor)

        let sentinel = SIMD4<Float16>(-1, -1, 0, 0)
        var solid = RBColorInfo()
        solid.color(RecordedColor(SIMD4<Float>(sentinel), colorSpace: .sRGB))
        XCTAssertEqual(solid.flags & 2, 0)
        var colors = RBColorInfo()
        withUnsafePointer(to: sentinel) {
            colors.colors(UnsafeRawPointer($0), count: 1,
                stride: MemoryLayout<SIMD4<Float16>>.stride,
                colorSpace: .sRGB, headroom: SIMD2(1, 0))
        }
        XCTAssertEqual(colors.flags & 2, 2)
        XCTAssertEqual(colors.headroom, 1)
        withExtendedLifetime((sourceHeap, receivingHeap)) {}
    }

    func testGradientFunctionAlphaExtractionAndOpacityPreserveSourceStops() throws {
        let heap = RBHeap.Storage.make(inlineCapacity: 64)
        let gradient = ResolvedGradient(stops: [
            .init(color: .init(colorSpace: .sRGB, red: 0.8, green: 0.3, blue: 0.1, opacity: 1), location: 0),
            .init(color: .init(colorSpace: .sRGB, red: 0.1, green: 0.6, blue: 0.9, opacity: 1), location: 1)
        ], colorSpace: .device, headroom: nil)
        let source = try XCTUnwrap(RBFill.Gradient(gradient, geometry: .axial(.zero, CGPoint(x: 1, y: 0)), in: heap))
        let colors = source.stops.map { $0.value.components }
        var matrix = ColorMatrix.identity
        matrix.a4 = 0.5
        let half = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        var extracted = source.copy(in: heap)
        XCTAssertEqual(extracted.appendColorFunction(half, flags: [.nonlinear, .extractAlpha]), 0.5)
        XCTAssertEqual(extracted.stops.map { $0.value.components }, colors)
        XCTAssertTrue(extracted.isOpaque)
        var retained = source.copy(in: heap)
        XCTAssertEqual(retained.appendColorFunction(half, flags: [.nonlinear]), 1)
        XCTAssertEqual(retained.stops.map { $0.value.components.w }, [0.5, 0.5])
        XCTAssertFalse(retained.isOpaque)
        matrix.a4 = 2
        let twice = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        XCTAssertEqual(retained.appendColorFunction(twice, flags: [.nonlinear]), 1)
        XCTAssertTrue(retained.isOpaque)
        XCTAssertEqual(source.stops.map { $0.value.components }, colors)
        XCTAssertTrue(source.isOpaque)
        withExtendedLifetime(heap) {}
    }

    func testSingleColorPaintFunctionsRetainHalfOrderAndFloatConversion() {
        let color = RecordedColor(SIMD4(0.8, 0.3, 0.1, 0.5), colorSpace: .sRGB)
        var matrix = ColorMatrix()
        matrix.r1 = 0.5
        matrix.r2 = 0.2
        matrix.r4 = 0.25
        matrix.r5 = 0.1
        matrix.g2 = 0.75
        matrix.g5 = 0.05
        matrix.b1 = 0.1
        matrix.b3 = 0.4
        matrix.a4 = 0.5
        let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        let brightness = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.125))
        var converted = RBFill.Color(value: color)
        converted.convert(to: .linearSRGB)
        XCTAssertEqual(converted.value.components,
                       SIMD4(0.603515625, 0.0732421875, 0.01001739501953125, 0.5))
        for (order, expected) in [
            (0, SIMD4<Float>(1.533203125, 0.309814453125, 0.128662109375, 0.25)),
            (1, SIMD4<Float>(1.7080078125, 0.497314453125, 0.253662109375, 0.25)),
            (2, SIMD4<Float>(1.658203125, 0.434814453125, 0.253662109375, 0.25))
        ] {
            var paint = RBFill.Color(value: color)
            if order == 1 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            paint.appendColorFunction(function, options: .linearColor, isPremultiplied: true)
            if order == 2 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            XCTAssertEqual(paint.value.components, expected, "order \(order)")
            XCTAssertEqual(paint.value.colorSpace, .linearSRGB)
        }
    }

    func testGradientPaintFunctionsRetainHalfStopOrderAndBasis() throws {
        let color = Color.Resolved(colorSpace: .sRGB, red: 0.8, green: 0.3, blue: 0.1, opacity: 0.5)
        let white = Color.Resolved(colorSpace: .sRGB, red: 1, green: 1, blue: 1, opacity: 0.25)
        let gradient = ResolvedGradient(stops: [
            .init(color: color, location: 0, interpolation: nil),
            .init(color: white, location: 1, interpolation: nil)
        ], colorSpace: .device, headroom: nil)
        var matrix = ColorMatrix()
        matrix.r1 = 0.5
        matrix.r2 = 0.2
        matrix.r4 = 0.25
        matrix.r5 = 0.1
        matrix.g2 = 0.75
        matrix.g5 = 0.05
        matrix.b1 = 0.1
        matrix.b3 = 0.4
        matrix.a4 = 0.5
        let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        let brightness = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.125))
        for (order, expected) in [
            (0, [SIMD4<Float>(1.53125, 0.3095703125, 0.12841796875, 0.25),
                 SIMD4<Float>(2.69921875, 1.900390625, 1, 0.125)]),
            (1, [SIMD4<Float>(1.7060546875, 0.4970703125, 0.25341796875, 0.25),
                 SIMD4<Float>(2.875, 2.087890625, 1.125, 0.125)]),
            (2, [SIMD4<Float>(1.65625, 0.4345703125, 0.25341796875, 0.25),
                 SIMD4<Float>(2.82421875, 2.025390625, 1.125, 0.125)])
        ] {
            let heap = RBHeap.Storage.make(inlineCapacity: 64)
            defer { withExtendedLifetime(heap) {} }
            var paint = try XCTUnwrap(RBFill.Gradient(gradient, geometry: .axial(.zero, CGPoint(x: 1, y: 0)), in: heap))
            if order == 1 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            paint.appendColorFunction(function, options: .linearColor, isPremultiplied: true)
            if order == 2 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            XCTAssertEqual(paint.stops.map { $0.value.components }, expected, "order \(order)")
            XCTAssertEqual(paint.resolved.colorSpace, .device)
            XCTAssertEqual(paint.resolved.stops.map(\.location), [0, 1])
        }
    }

    func testPaintPremultipliedDivisionUsesExactZero() {
        var matrix = ColorMatrix()
        matrix.r5 = 0.1
        matrix.g5 = 0.05
        matrix.a4 = 0.5
        var paint = RBFill.Color(value: RecordedColor(SIMD4(0.8, 0.3, 0.1, 0.0005), colorSpace: .sRGB))
        paint.applyColorMatrix(matrix, isPremultiplied: true)
        XCTAssertEqual(paint.value.components.w, 0.00025010108947753906)
        XCTAssertGreaterThan(paint.value.components.x, 400)
        paint = RBFill.Color(value: RecordedColor(SIMD4(0.8, 0.3, 0.1, 0), colorSpace: .sRGB))
        paint.applyColorMatrix(matrix, isPremultiplied: true)
        XCTAssertEqual(paint.value.components, .zero)
    }

    func testPublicColorFilterCompleteBuffers() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 0..<192 {
            let data = try XCTUnwrap(Data(base64Encoded: publicColorFilterReferences[scene]))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                XCTFail("Invalid complete reference")
                continue
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(native.count, 1024)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "scene \(scene), replay differs")
            for (actual, isRecorded) in [(immediate, false), (recorded, true)] {
                let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), recorded \(isRecorded)")
            }
        }
    }

    func testTransparentRootSelectionPreservesRecordedOwnersAndSkipsFilterWork() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in [62, 64, 158, 160] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            let size = CGSize(width: 16, height: 16)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
                resolution: size, commandBuffer: commands))
            retainedDeviceResources = context.deviceResources
            context.clear(with: .clear)
            let clearDraws = commands.encoders.reduce(0) { $0 + $1.drawScissors.count }
            var recorder = context.recordingContext(size: size)
            publicColorFilterScene(&recorder, scene: scene)
            let contents = recorder.recording!.moveContents()
            let items = contents.items
            XCTAssertEqual(items.count, 2)
            XCTAssertEqual(contents.profile.rawValue, 0)
            let foreground = try XCTUnwrap(items.last as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
            let style = try XCTUnwrap(foreground.style)
            let color = foreground.fill.value.components
            XCTAssertEqual(color, SIMD4(Float(Float16(0.8)), Float(Float16(0.3)), Float(Float16(0.1)), 0))
            contents.draw(in: context)
            context.finish()
            XCTAssertEqual(contents.items.map(ObjectIdentifier.init), items.map(ObjectIdentifier.init))
            XCTAssertTrue(foreground.style === style)
            XCTAssertEqual(foreground.fill.value.components, color)
            XCTAssertEqual(contents.profile.rawValue, 0)
            // Only the background submits a draw; an alpha-generating filter
            // must not create a private target for the rejected root source.
            XCTAssertEqual(commands.encoders.reduce(0) { $0 + $1.drawScissors.count }, clearDraws + 1)
            let done = expectation(description: "transparent root readback")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            XCTAssertEqual(pixels, Array(repeating: [UInt8](arrayLiteral: 25, 51, 77, 255), count: 256).flatMap { $0 })
            withExtendedLifetime((contents, context)) {}
        }
    }

    func testContentsSelectionPrecedesCopyAndDoesNotPruneChildCopies() throws {
        final class ObservedPrimitive: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            var copies = 0
            override func copy(using builder: RBDisplayList.Builder) -> RBDisplayList.Item {
                copies += 1
                let copy = RBDisplayList.GenericItem(coverage: coverage, fill: fill,
                    transform: transform, clip: clip)
                copy.recording = recording
                copy.style = style
                copy.alpha = alpha
                copy.blendMode = blendMode
                return copy
            }
        }
        let device = try makeGraphicsTestDeviceContext()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 16, height: 16)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        var recorder = context.recordingContext(size: size)
        publicColorFilterScene(&recorder, scene: 62)
        let owner = recorder.recording!.moveContents()
        let original = try XCTUnwrap(owner.items.last as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
        for (sourceProfile, receiverProfile, nested, blend, expectedCopies) in [
            (0, 2, false, GraphicsContext.BlendMode.normal, 0),
            (2, 2, false, .normal, 1),
            (0, 0, false, .normal, 1),
            (0, 2, true, .normal, 1),
            (0, 2, false, .copy, 1)
        ] {
            let item = ObservedPrimitive(coverage: original.coverage, fill: original.fill,
                transform: original.transform, clip: original.clip)
            item.recording = original.recording
            item.style = original.style
            item.blendMode = blend
            let child = RBDisplayList.Layer()
            child.appendItem(item)
            let root: RBDisplayList.Layer
            if nested {
                root = RBDisplayList.Layer()
                root.appendItem(RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0)))
            } else { root = child }
            let contents = RBDisplayList.Contents(rootLayer: root, profile: .init(rawValue: UInt8(sourceProfile)))
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: UInt8(receiverProfile)))
            _ = builder.drawPreparedCommands(contents, in: context)
            XCTAssertEqual(item.copies, expectedCopies,
                           "source \(sourceProfile), receiver \(receiverProfile), child \(nested), blend \(blend)")
            XCTAssertTrue(item.style === original.style)
            XCTAssertEqual(item.fill.value.components, original.fill.value.components)
            withExtendedLifetime((contents, builder)) {}
        }
        withExtendedLifetime((owner, context)) {}
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 16, height: 16)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            publicColorFilterScene(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else { publicColorFilterScene(&context, scene: scene) }
        context.finish()
        let completed = expectation(description: "public color filter readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        // A premultiplied matrix may intentionally produce RGB above alpha.
        // RGBA8 render targets clamp each channel independently.
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let folder = ProcessInfo.processInfo.environment["VUI_PUBLIC_COLOR_FILTER_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        withExtendedLifetime(context) {}
        return result
    }
}

private func publicColorFilterScene(_ context: inout GraphicsContext, scene: Int) {
    let kind = scene % 12
    let paint = (scene / 12) % 8
    let options: GraphicsContext.FilterOptions = scene >= 96 ? .linearColor : []
    let plain = FillStyle(antialiased: false)
    context.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)),
                 with: .color(Color(.sRGB, red: 0.1, green: 0.2, blue: 0.3)), style: plain)
    if paint == 6 {
        context.blendMode = .copy
        context.clip(to: Path(CGRect(x: 3, y: 2, width: 10, height: 11)), style: plain)
        context.translateBy(x: 1, y: 2)
    }
    if paint == 7 { context.blendMode = .sourceIn }
    let operand = Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.4)
    var matrix = ColorMatrix()
    matrix.r1 = 0.5
    matrix.r2 = 0.2
    matrix.r4 = 0.25
    matrix.r5 = 0.1
    matrix.g2 = 0.75
    matrix.g5 = 0.05
    matrix.b1 = 0.1
    matrix.b3 = 0.4
    matrix.a4 = 0.5
    matrix.a5 = 0.125
    var noOffset = matrix
    noOffset.a5 = 0
    var diagonal = ColorMatrix()
    diagonal.r1 = 0.5
    diagonal.g2 = 0.75
    diagonal.b3 = 0.4
    diagonal.a4 = 0.5
    switch kind {
    case 0: context.addFilter(.alphaMultiply(operand), options: options)
    case 1: context.addFilter(.colorMultiply(operand), options: options)
    case 2: context.addFilter(.colorMatrix(matrix, isPremultiplied: false), options: options)
    case 3: context.addFilter(.colorMatrix(matrix, isPremultiplied: true), options: options)
    case 4: context.addFilter(.colorMatrix(matrix), options: options)
    case 5: context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
    case 6:
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
        context.addFilter(.brightness(0.125), options: options)
    case 7:
        context.addFilter(.brightness(0.125), options: options)
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
    case 8:
        context.addFilter(.colorMatrix(matrix, isPremultiplied: false), options: options)
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
    case 9:
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
        context.addFilter(.colorMatrix(matrix, isPremultiplied: false), options: options)
    case 10: context.addFilter(.colorMatrix(diagonal, isPremultiplied: true), options: options)
    default: context.addFilter(.colorMatrix(diagonal, isPremultiplied: false), options: options)
    }
    let color = Color(.sRGB, red: 0.8, green: 0.3, blue: 0.1,
                      opacity: paint == 4 ? 0.0005 : paint == 5 ? 0 : 0.5)
    let rect = Path(CGRect(x: 4, y: 4, width: 8, height: 8))
    let draw = { (child: inout GraphicsContext) in
        child.fill(rect, with: .color(color), style: plain)
    }
    switch paint {
    case 1, 4, 6, 7: context.drawLayer(content: draw)
    case 2:
        context.fill(rect, with: .linearGradient(Gradient(colors: [color, .white.opacity(0.25)]),
            startPoint: CGPoint(x: 4, y: 4), endPoint: CGPoint(x: 12, y: 4)), style: plain)
    case 3:
        let image = Image(size: CGSize(width: 8, height: 8)) { drawing in
            drawing.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: .color(color), style: plain)
            drawing.fill(Path(CGRect(x: 4, y: 0, width: 4, height: 8)), with: .color(.white.opacity(0.25)), style: plain)
        }
        context.draw(image, in: CGRect(x: 4, y: 4, width: 8, height: 8))
    default: draw(&context)
    }
}


private let publicColorFilterReferences = [
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/Ujo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgvOkP/hEk/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/Ujo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/h1BJBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/klxRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/j1hRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/X0hMBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADg6Pkj/a0lKBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/RkM/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/LDU8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/UTo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgvOkP/hEk/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/UTo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/h1BJBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/klxRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/j1hRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/X0hMBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADg6Pkj/a0lKBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/RkM/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/LDU8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA70CACQDGTNN/x5Mav8eSmn/HUln/x1HZf8dRWP/HERh/xxCX/8cQV0eTGtIakBrQEFIHRkzTf8NICAxs20K71IgPDBDp0KlczpmGL1IxpbKuQNi4xdGl0BlRA==",
    "KLUv/WAAAx0CAJQCGTNN/xw0RP8cNkf/HDdK/xw5Tv8cOlH/HDxU/xw9V/8cP1s7PhkzTf8HAArvhApCoKBDIw8y1gxB2V/W5xKolwg=",
    "KLUv/WAAA30CAAQDGS9D/1E7Pf9PPkD/TkJD/0xFRv9LSEr/S01P/0pRUv9KVldQSVFKTU5KTUYZL0P/CQAK74QKHFDE0ErMDk3qAEwymDcEwn5ZY06g3iw=",
    "KLUv/WAAAw0DAGQDLzpD/4JLQf9/TkT/fFJI/3hUSv90V07/cltS/25eVf9rYVhRWE1HSE7/cUV1ckdVS0svOkP/ECBQJ7NwAwrvqsBA63IACT9EYnoKuAVTdJmwdOlgOB6i2V9odAnUQQQ=",
    "KLUv/WAAA30CAAQDGS9D/1E7Pf9PPkD/TkJD/0xFRv9LSEr/S01P/0pRUv9KVldQSVFKTU5KTUYZL0P/CQAK74QKHFDE0ErMDk3qAEwymDcEwn5ZY06g3iw=",
    "KLUv/WAAA2UCAMQCGTNN/4VRS/+CVU7/flhR/3tbVf94Xlj/dGFb/3FkXv9uaGJUVHdhdxkzTf8KAArvhApAPkHE4JAPTQLewFBXgHgIwf6yRpdAvUQ=",
    "KLUv/WAAA80CADQDGTNN/5BdUv+MX1X/iGJY/4RkW/+AZl7/fGlg/3hrY/9zbmaQXVNndFJdXmxrXXMZM03/DiBwl9k2Cu9UYAA4IK9gdSqUd2CUZHceu00ML49fdnQJVE0E",
    "KLUv/WAAA8UCAGQDGTNN/41ZUv+JXFX/hV9Y/4FhW/99ZF7/emdg/3ZpY/9ybGaNWVNeeVJd/3pmXv95el0ZM03/CwAK70SFHBj0BCTGQeoCpAQdExgBeIfAxi9rdAnUSwQ=",
    "KLUv/WAAA50CAPQCGS9D/2BKTP9gTk7/YVFP/2FVUv9jWVT/ZV9X/2hlWv9ra1xQUE9TXl9JZhkvQ/8MAArvhAIAX+ehGr40BKQDIPjApAMuI8georC/rNElUC8R",
    "KLUv/WAAA20CAOQCOj5I/2tLSv9qTEv/aU9M/2dRTv9mU0//ZldR/2ZaUv9lXVRqZ1RrZWhSOj5I/wkACu+EChxQzNBKgYcmPQATG8w2RCd+WaNLoF4i",
    "KLUv/WAAA3UCANQCGTNN/0VFQf9DSET/QUtI/z9OTP89UVD/O1VT/zlYV/83W1tUVERFU0QZM03/CwAK74QKcB8aWGkQSAeaAUsC6AoS+xCT/WV9LoF6iQ==",
    "KLUv/WAAA/0DAIQEGTNN/yw2Pf8rOED/KjpC/yk8Rf8pPUf/KEBK/ydBTf8mRE8sNj7/KzdA/yo5Qz5CP0z/JkND/ypITDU+SD05Oz0oPjkZM03/GKCALNXW3gEgLyN6Cu+iGviFYgdL9PBROQIBDRGlTl7SaBKYhV1rg51L6tYQTP6iMQnUsQM=",
    "KLUv/WAAA/UAAFAZM03/Hk1sIFN0BgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/HDRDHkBVBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZL0P/UTo8aVNJBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAvOkP/hEk/qG9XBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZL0P/UTo8aVNJBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/h09Jq3VhBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/kltRuYRrBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/j1dRtX9rBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZL0P/X0hMc2BVBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFA6Pkj/a0lKgV1RBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/RkM/V2hTBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/LDQ9NEVEBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZL0P/AQD5VZcI",
    "KLUv/WAAA10AACAvOkP/AQD5VZcI",
    "KLUv/WAAA10AACAZL0P/AQD5VZcI",
    "KLUv/WAAA8UAADAZM03/M0AFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/M0AFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/M0AFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA10AACAZL0P/AQD5VZcI",
    "KLUv/WAAA10AACA6Pkj/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA+0AAEgZM03/AAokLjMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AAgLBTMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAAwUBAGAZM03/AwIAIEEaDGAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA/0AAFgZM03/DQAgdCkPYAYAMECBJVCBY6g7YAoE5DCgLhE=",
    "KLUv/WAAAwUBAGAZM03/AwIAIEEaDGAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/AHQpD0AGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA/0AAFgZM03/DQAAfzUXQAYAMECBJVCBY6g7YAoE5DCgLhE=",
    "KLUv/WAAA/0AAFgZM03/DQAAfDEXQAYAMECBJVCBY6g7YAoE5DCgLhE=",
    "KLUv/WAAAwUBAGAZM03/AwIAIEwiEkAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/Iw4AEFcgCzAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/ADMdBUAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/ABkOA0AGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA70AADAACiQuMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAACAsFMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEADAgAgQhoMYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAZDQAgdCkPYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEADAgAgQhoMYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAAdCkPQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEAZDQAAfzUXQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAZDQAAfDEXQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEADAgAgTCISQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAjDgAQVyALMAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAAMx0FQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAAGQ4DQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgzQkP/cU9PBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YExTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Y1VcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YlJcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/U0pZBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADguP0r/T0pTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Rj4/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/ODc9BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgzQkP/cU9PBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YExTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Y1VcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YlJcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/U0pZBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADguP0r/T0pTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Rj4/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/ODc9BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA70CACQDGTNN/x5Mav8eSmn/HUln/x1HZf8dRWP/HERh/xxCX/8cQV0eTGtIakBrQEFIHRkzTf8NICAxs20K71IgPDBDp0KlczpmGL1IxpbKuQNi4xdGl0BlRA==",
    "KLUv/WAAA4UCAPQCGTNN/xw0Q/8cNUf/HDdK/xw5Tv8cOlH/HDxU/xw9V/8cP1scNERDTThEORkzTf8KAArvRAUfGvQIpECAXuBkGxgpYFwOIY1f1ugSqJcI",
    "KLUv/WAAA2UCANQCITVD/1hDTP9VRU3/VEhP/1FLUv9QTlX/UFJa/05XX/9PXWVPTk5STEshNUP/CQAK74QKYL50JRRAGQeWJEJ0nSGo8Mv6XAL1EgE=",
    "KLUv/WAAA6UCAOQCM0JD/29QUP9sUVH/aVRT/2ZWVf9jV1j/YVtd/19eYP9dYmVYZlJTXGdmM0JD/w0gEC0z8wrvokqKIOEw9FK84QTfiRlJAvOc4+HZ/rLRJVAhEQ==",
    "KLUv/WAAA2UCANQCITVD/1hDTP9VRU3/VEhP/1FLUv9QTlX/UFJa/05XX/9PXWVPTk5STEshNUP/CQAK74QKYL50JRRAGQeWJEJ0nSGo8Mv6XAL1EgE=",
    "KLUv/WAAA30CANQCGTNN/15NVP9bTlb/WFBY/1VRWv9SUlz/T1Re/0xVYP9IVmJPSVNISUsZM03/CwAK74QKAAAMLPRwgGIEUsBwBScDL0MU4Jc1ugTqJQI=",
    "KLUv/WAAA8UCAAQDGTNN/2JVXf9eVl7/W1Zf/1hXYP9UV2H/UVhi/01YY/9KWGRhVU5XV1dhVlgZM03/D6CAdq3/GTArs24K76p4JR1JGo1Qw5/gEA9wyuwGteSXjZlA9SQ=",
    "KLUv/WAAA8UCABQDGTNN/2FTXf9dU17/WlRf/1dVYP9UVWH/UFZi/01XY/9JWGRgU0phVmBSVF5SGTNN/w0ACu+ECnBfGNo0hgYeBuZkQG4DUxqgBxAGsQzR3V/W6BKolwg=",
    "KLUv/WAAA90BAEQCITVD/1JLWf9STlv/UE9SXf9QVF7/UVdg/1FbY/9SX2RRTVJOBwBtlwJ3QMUDwSGs4GWNAQA9gXqJ",
    "KLUv/WAAA/UBAIQCLj9K/05LVP9NS1P/TEtU/0pMVf9ITVX/R09X/0dQWP9GUltNLj9K/wUACu9EBR9c9KyGUMMv63MJ1EsE",
    "KLUv/WAAA+0CAJQDGTNN/0U/Qf9DQkX/QURJ/z9HTv89SVL/O0xW/zlPWv83UV5FP0L/Q0FF/0FESkFJSkpGRkIZM03/DAAK74QKAQZAewOJcWgkCTgHMEYgBbLLIU7/yxpdAvUSAQ==",
    "KLUv/WAAA80CAOQCGTNN/zc4P/82OkL/NT1G/zM/Sf8yQU3/MUNQ/y9FU/8uSFc8RUw4ODA0GTNN/w+AwHat/xkK74QKHNqdA8TB4J0ABuZzaBKgEZjAVZANUdQva8wE6iUB",
    "KLUv/WAAA/UAAFAZM03/G0NgHUppBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/HDNCHj9UBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAhNUP/WUJLbFtaBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAzQkP/cU9Ph2piBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAhNUP/WUJLbFtaBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/YExTdWNjBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/YlFYeGhoBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/YU5WdmVmBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAhNUP/U0pZXlpgBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAuP0r/T0pTWlZaBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/Rj1AV1pWBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/ODY9REtNBgBtR0HygCq8UAWAMcAxEqiXCA==",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAhNUP/AQD5VZcI",
    "KLUv/WAAA10AACAzQkP/AQD5VZcI",
    "KLUv/WAAA10AACAhNUP/AQD5VZcI",
    "KLUv/WAAA8UAADAZM03/GjQFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/GjQFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/GjQFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA10AACAhNUP/AQD5VZcI",
    "KLUv/WAAA10AACAuP0r/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA+0AAEgZM03/AAokLjMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AAgKBDMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAAwUBAGAZM03/CwgAIEkiG2AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/HRUAIGEvH2AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/CwgAIEkiG2AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/AE0mGUAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AE8rHkAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AE4oHEAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAAwUBAGAZM03/CwgAIEAkH0AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/Fw8CEDshFTAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/ADMXBkAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/ACURA0AGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA70AADAACiQuMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAACAoEMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEALCAAgSSIbYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAdFQAgYS8fYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEALCAAgSSIbYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAATSYZQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAATyseQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAATigcQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEALCAAgQCQfQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAXDwIQOyEVMAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAAMxcGQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAAJREDQAAFAG2gwHgIKrjKdRliUMEV",
]
