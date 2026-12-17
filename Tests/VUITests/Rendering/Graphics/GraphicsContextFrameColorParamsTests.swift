import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextFrameColorParamsTests: XCTestCase {
    @MainActor
    func testGeneratedImageRoundingAndRasterizationOptions() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(resources) {} }
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let owner = RBDevice.sharedDevice(device.device)
            var environment = EnvironmentValues()
            environment.displayScale = 2
            var parent = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                environment: environment, inputs: .init(sceneResources: SceneResources(),
                    viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue, renderDevice: owner))
            for width: CGFloat in [0, 0.25, 1, 1.25] {
                var calls = 0
                let expected = width == 0 ? CGSize.zero : CGSize(width: ceil(width * 2) / 2, height: 2.5)
                let image = VUI.Image(size: CGSize(width: width, height: 2.25)) { child in
                    calls += 1
                    XCTAssertEqual(child.clipBoundingRect, CGRect(origin: .zero, size: expected))
                    XCTAssertEqual(child.transform, CGAffineTransform(scaleX: 2, y: 2))
                    child.fill(Path(child.clipBoundingRect), with: .color(.white))
                }
                XCTAssertEqual(parent.resolve(image).size, expected)
                XCTAssertEqual(calls, width == 0 ? 0 : 1)
            }
            environment.displayScale = 1
            parent.environment = environment
            let original = parent.resolve(VUI.Image(size: bounds.size) { child in
                child.fill(Path(bounds.insetBy(dx: 2, dy: 2)), with: .color(.white))
            })
            guard case let .texture(originalBacking) = original.resolved.contents else {
                return XCTFail("Expected a source image backing")
            }
            try checkGeneratedColors(in: parent, device: device, owner: owner)
            for (mode, mixed, copied, opaqueCopy): (ColorRenderingMode, UInt8, UInt8, UInt8) in [
                (.nonLinear, 128, 64, 64), (.linear, 223, 94, 137), (.extendedLinear, 188, 64, 92)] {
                for opaque in [false, true] {
                    let direct = VUI.Image(size: bounds.size, opaque: opaque, colorMode: mode) { child in
                        child.draw(original, in: bounds, style: .init(antialiased: false))
                    }
                    guard case let .texture(forwarded) = parent.resolve(direct).resolved.contents else {
                        return XCTFail("Expected the forwarded source")
                    }
                    XCTAssertTrue(forwarded === originalBacking)
                    let image = VUI.Image(size: bounds.size, opaque: opaque, colorMode: mode) { child in
                        let half = Path(CGRect(x: 0, y: 0, width: 4, height: 8))
                        child.fill(half, with: .color(Color(.sRGB, red: 1, green: 0, blue: 0)))
                        child.fill(half, with: .color(Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.5)))
                        child.blendMode = .copy
                        child.fill(Path(CGRect(x: 4, y: 0, width: 2, height: 8)),
                                   with: .color(Color(.sRGB, red: 0.5, green: 0, blue: 0, opacity: 0.5)))
                    }
                    let resolved = parent.resolve(image)
                    owner.rbDevice.withQueueContext {}
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let destination = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: bounds, contentOffset: .zero,
                        contentScaleFactor: 1, resolution: bounds.size, commandBuffer: commands))
                    destination.clear(with: .clear)
                    destination.draw(resolved, in: bounds)
                    destination.finish()
                    try complete(commands)
                    let pixels = try readGraphicsRGBA8(destination.backdrop, device: device)
                    guard case let .texture(resource) = resolved.resolved.contents else {
                        return XCTFail("Expected a generated image backing")
                    }
                    let backing = try XCTUnwrap(resource.texture)
                    XCTAssertEqual(resource.colorSpace, mode == .nonLinear ? .sRGB : .linearSRGB)
                    XCTAssertEqual(backing.pixelFormat, mode == .extendedLinear ? .rgba16Float : .rgba8Unorm)
                    let stored = try readGraphicsRGBA8(backing, device: device)
                    let mixedByte: UInt8 = mode == .linear ? 188 : 128
                    for channel in 0..<2 {
                        XCTAssertLessThanOrEqual(abs(Int(stored[136 + channel]) - Int(mixedByte)), 1)
                    }
                    XCTAssertEqual(Array(stored[138..<140]), [0, 255])
                    let key = "\(mode), opaque \(opaque)"
                    for (x, expected): (Int, [UInt8]) in [
                        (2, [mixed, mixed, 0, 255]),
                        (5, [opaque ? opaqueCopy : copied, 0, 0, opaque ? 255 : 128]),
                        (7, [0, 0, 0, opaque ? 255 : 0])] {
                        let index = (4 * 8 + x) * 4
                        // The bitmap transfer may round to either adjacent 8-bit code.
                        for i in 0..<4 {
                            XCTAssertLessThanOrEqual(abs(Int(pixels[index + i]) - Int(expected[i])),
                                                     i == 3 ? 0 : 1, "\(key), x \(x), channel \(i)")
                        }
                    }
                }
            }
        }
    }

    // The same displayed byte can represent distinct linear Half values.
    // Check both the recorded operands and the backing before parent sampling.
    private func checkGeneratedColors(in parent: GraphicsContext,
                                      device: GraphicsDeviceContext,
                                      owner: RBDevice) throws {
        let encoded = Color(.sRGB, red: 0.5, green: 0, blue: 0, opacity: 0.5)
        let linear = encoded.resolve(in: parent.environment).linearRed
        let colors = [
            encoded,
            Color(.sRGBLinear, red: Double(linear), green: 0, blue: 0, opacity: 0.5),
            Color(.sRGBLinear, red: 0.5, green: 0, blue: 0, opacity: 0.5),
            Color(.sRGB, red: 0.50048828125, green: 0, blue: 0, opacity: 0.3),
        ]
        let size = CGSize(width: colors.count, height: 2)
        let resolvedWords: [UInt16] = [
            0x2ed9, 0, 0, 0x3800, 0x2ed9, 0, 0, 0x3800,
            0x3400, 0, 0, 0x3800, 0x2c1e, 0, 0, 0x34cd,
        ]
        let componentWords: [UInt16] = [
            0x2ee8, 0, 0, 0x3800, 0x2ee8, 0, 0, 0x3800,
            0x3403, 0, 0, 0x3800, 0x2c25, 0, 0, 0x34cd,
        ]
        enum Input: CaseIterable { case provider, resolved, components }

        for mode in [ColorRenderingMode.nonLinear, .linear, .extendedLinear] {
            let space: RBColorSpace = mode == .nonLinear ? .sRGB : .linearSRGB
            for copy in [true, false] {
                for input in Input.allCases {
                    let image = VUI.Image(size: size, colorMode: mode) { child in
                        XCTAssertEqual(child.recording?.defaultColorSpace, space)
                        child.blendMode = copy ? .copy : .normal
                        for (x, color) in colors.enumerated() {
                            let rect = CGRect(x: x, y: 0, width: 1, height: 2)
                            let value = color.resolve(in: child.environment)
                            let shading: GraphicsContext.Shading
                            switch input {
                            case .provider:
                                shading = .color(color)
                            case .resolved:
                                shading = child.resolve(.color(color))
                            case .components:
                                shading = .color(.sRGB, red: Double(value.red), green: 0,
                                                 blue: 0, opacity: Double(value.opacity))
                            }
                            child.fill(Path(rect), with: shading)
                            let item = child.recording?.items.last
                            let paint = item?.color
                            let source: RBColorSpace = input == .components ? .sRGB : space
                            let red = source == .sRGB ? value.red : value.linearRed
                            XCTAssertEqual(paint?.colorSpace, source)
                            XCTAssertEqual(paint?.components.x, Float(Float16(red)))
                            XCTAssertEqual(paint?.components.w, Float(Float16(value.opacity)))
                            if !copy {
                                // Standard components must reach the normal draw directly,
                                // even in a linear list with an eight-bit attachment.
                                let options = RBDisplayList.RenderingOptions(
                                    transform: .identity,
                                    pixels: .identity,
                                    opacity: 1,
                                    viewport: CGRect(origin: .zero, size: size))
                                XCTAssertEqual(item?.canRenderPrepared(options: options), true)
                            }
                        }
                    }
                    let resolved = parent.resolve(image)
                    guard case let .texture(resource) = resolved.resolved.contents else {
                        return XCTFail("Missing generated colors")
                    }
                    owner.rbDevice.withQueueContext {}
                    let texture = try XCTUnwrap(resource.texture)
                    XCTAssertEqual(texture.width, colors.count)
                    XCTAssertEqual(texture.height, 2)
                    guard mode == .extendedLinear else { continue }
                    guard texture.pixelFormat == .rgba16Float else {
                        return XCTFail("Expected linear Half storage")
                    }
                    let row = input == .components ? componentWords : resolvedWords
                    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
                    let length = row.count * 2
                    guard staging.length >= length * MemoryLayout<UInt16>.stride else {
                        return XCTFail("Incomplete generated image")
                    }
                    let bytes = try XCTUnwrap(staging.contents())
                    let words = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt16.self),
                                                    count: length)
                    withExtendedLifetime(staging) {
                        XCTAssertEqual(Array(words), row + row, "\(input), copy \(copy)")
                    }
                }
            }
        }
    }

    @MainActor
    func testImageCallbacksSelectPrecisionBeforeEncodingAndKeepOutputEncoding() async throws {
        try await withGraphicsTestDeviceContext { try check(device: $0, disableHalf: false) }
    }

    @MainActor
    func testImageCallbacksKeepPrecisionWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { try check(device: $0, disableHalf: true) }
    }

    private func check(device sourceDevice: GraphicsDeviceContext, disableHalf: Bool) throws {
        let device = disableHalf ? GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(sourceDevice.device,
            features: sourceDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))) : sourceDevice
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let size = CGSize(width: 32, height: 32)
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var environment = EnvironmentValues()
        environment.disableMSAA = true
        environment.displayScale = 1
        let parent = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: environment, viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        parent.clear(with: .clear)
        for floating in [false, true] {
            let bytes = floating ? Self.floatingSource.withUnsafeBytes { Data($0) }
                : Data([191,32,64,191,32,128,64,128,64,32,191,191,32,64,128,128])
            let texture = try upload(bytes, floating: floating, device: device, queue: queue)
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            for tint in [false, true] {
                for grouped in [false, true] {
                    let key = "float-\(floating)-tint-\(tint)-grouped-\(grouped)-half-disabled-\(disableHalf)"
                    let result = try XCTUnwrap(parent.renderImage(size: size) { context in
                        func paint(_ child: inout GraphicsContext) {
                            var resolved = child.resolve(image)
                            if tint { resolved.shading = .color(.green.opacity(0.7)) }
                            child.draw(resolved, in: CGRect(x: 6.25, y: 7.5, width: 19.5, height: 15.75))
                        }
                        if grouped { context.drawLayer(content: paint) } else { paint(&context) }
                    })
                    let target = try XCTUnwrap(result.texture)
                    XCTAssertEqual(target.pixelFormat, floating ? .rgba16Float : .rgba8Unorm, key)
                    XCTAssertEqual(result.colorSpace, .sRGB, key)
                    try drain(queue)
                    if floating && target.pixelFormat == .rgba16Float {
                        let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: target))
                        let data = Data(bytes: try XCTUnwrap(buffer.contents()), count: 32 * 32 * 8)
                        if let path = ProcessInfo.processInfo.environment["VUI_FRAME_COLOR_CAPTURE_DIRECTORY"] {
                            let folder = URL(fileURLWithPath: path)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            try data.write(to: folder.appendingPathComponent(key + ".bin"))
                        }
                        let values = data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
                        let expected = tint ? Self.tintSamples : Self.colorSamples
                        for (sample, point) in [(10, 10), (22, 10), (10, 20), (22, 20)].enumerated() {
                            for channel in 0..<4 {
                                let actual = Float16(bitPattern: values[(point.1 * 32 + point.0) * 4 + channel])
                                let reference = Float16(bitPattern: expected[sample * 4 + channel])
                                XCTAssertLessThanOrEqual(abs(Float(actual) - Float(reference)),
                                    Float(reference.ulp) * 2, key + ": sample \(sample), channel \(channel)")
                            }
                        }
                    }
                    let pixels = try readGraphicsRGBA8(target, device: device)
                    let referenceKey = "\(floating ? 1 : 0):\((floating ? 24 : 0) + (tint ? 1 : 0))"
                    let reference = try decode(Self.references[referenceKey]!)
                    XCTAssertEqual(pixels.count, reference.count)
                    XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2, key)
                    if let path = ProcessInfo.processInfo.environment["VUI_FRAME_COLOR_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: path)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: folder.appendingPathComponent(key + ".rgba"))
                    }
                }
            }
        }
        parent.finish()
        try complete(commands)
    }


    @MainActor
    func testColorModePreservesAllInitializedNativeValues() async throws {
        let rows = try JSONDecoder().decode([[UInt32]].self, from: Data(decode(Self.modeValues)))
        XCTAssertEqual(rows.count, 5040)
        for row in rows {
            let space: RBColorSpace = row[0] >> 8 & 255 == 17 ? .sRGB : .linearSRGB
            var mode = RBColorMode(component: .init(rawValue: UInt8(row[0] & 255)),
                workingColorSpace: space, colorSpace: .init(rawValue: row[0] >> 16 & 255),
                flags: UInt8(row[0] >> 24))
            let info = RBColorInfo(headroom: Float16(bitPattern: UInt16(truncatingIfNeeded: row[1])),
                                   flags: UInt8(truncatingIfNeeded: row[1] >> 16))
            mode.include(info, headroomLimit: Float(bitPattern: row[2]))
            XCTAssertEqual(mode.component.rawValue, UInt8(row[3] & 255))
            XCTAssertEqual(mode.workingColorSpace, space)
            XCTAssertEqual(mode.colorSpace.rawValue, row[0] >> 16 & 255)
            XCTAssertEqual(mode.flags, UInt8(row[0] >> 24))
        }
    }

    @MainActor
    func testExplicitTargetsAndUnknownProducerKeepTheirOwnPolicy() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(resources) {} }
            let size = CGSize(width: 32, height: 32)
            let texture = try upload(Self.floatingSource.withUnsafeBytes { Data($0) }, floating: true,
                                     device: device, queue: queue)
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            var environment = EnvironmentValues()
            environment.disableMSAA = true
            environment.displayScale = 1
            for format in [PixelFormat.rgba8Unorm, .rgba16Float] {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let targets = try XCTUnwrap(RenderTargetSet(device: device.device, width: 32, height: 32,
                    colorFormat: format, colorSpace: .sRGB))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                    environment: environment, viewport: CGRect(origin: .zero, size: size),
                    contentOffset: .zero, contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                context.clear(with: .clear)
                context.draw(context.resolve(image), in: CGRect(x: 6.25, y: 7.5, width: 19.5, height: 15.75))
                context.finish()
                XCTAssertTrue(context.renderTargets === targets)
                XCTAssertEqual(targets.colorFormat, format)
                XCTAssertEqual(targets.colorSpace, .sRGB)
                let output = try XCTUnwrap(context.renderImage(size: size) { drawing in
                    var resolved = drawing.resolve(image)
                    resolved.resolved.contents = .texture(ImageTexture(texture, colorSpace: .linearSRGB))
                    drawing.draw(resolved, in: CGRect(x: 6.25, y: 7.5, width: 19.5, height: 15.75))
                })
                XCTAssertEqual(output.texture?.pixelFormat, .rgba8Unorm)
                XCTAssertEqual(output.colorSpace, .sRGB)
                try drain(queue)
                try complete(commands)
            }
        }
    }

    @MainActor
    func testExtendedColorImageOutputUsesFloatingStorage() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(resources) {} }
            let size = CGSize(width: 32, height: 32)
            var environment = EnvironmentValues()
            environment.disableMSAA = true
            environment.displayScale = 1
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let parent = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: environment, viewport: CGRect(origin: .zero, size: size),
                contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            for grouped in [false, true] {
                let output = try XCTUnwrap(parent.renderImage(size: size) { context in
                    func paint(_ drawing: inout GraphicsContext) {
                        drawing.fill(Path(CGRect(x: 6.25, y: 7.5, width: 19.5, height: 15.75)),
                            with: .color(Color(.sRGBLinear, red: 2, green: 0.25, blue: 0.5, opacity: 1)))
                    }
                    if grouped { context.drawLayer(content: paint) } else { paint(&context) }
                })
                let texture = try XCTUnwrap(output.texture)
                XCTAssertEqual(texture.pixelFormat, .rgba16Float)
                XCTAssertEqual(output.colorSpace, .sRGB)
                try drain(queue)
                let pixels = try readGraphicsRGBA8(texture, device: device)
                let reference = try decode(Self.extendedColorReference)
                XCTAssertEqual(pixels.count, reference.count)
                XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2)
                if let path = ProcessInfo.processInfo.environment["VUI_FRAME_COLOR_CAPTURE_DIRECTORY"] {
                    let folder = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data(pixels).write(to: folder.appendingPathComponent("extended-color-grouped-\(grouped).rgba"))
                    let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
                    try Data(bytes: XCTUnwrap(buffer.contents()), count: 32 * 32 * 8)
                        .write(to: folder.appendingPathComponent("extended-color-grouped-\(grouped).bin"))
                }
            }
            parent.finish()
            try complete(commands)
        }
    }

    private func decode(_ value: String) throws -> [UInt8] {
        let input = try XCTUnwrap(Data(base64Encoded: value))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: input), output: output, algorithm: .zstd)
        else { throw NSError(domain: "FrameColorFixture", code: 1) }
        return Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func upload(_ data: Data, floating: Bool, device: GraphicsDeviceContext,
                        queue: CommandQueue) throws -> Texture {
        let texture = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: floating ? .rgba16Float : .rgba8Unorm, width: 2, height: 2,
            usage: [.sampled, .copySource, .copyDestination])))
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: data.count, storageMode: .shared,
                                                          cpuCacheMode: .writeCombined))
        data.withUnsafeBytes { buffer.contents()!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: 2, imageHeight: 2),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: 2, height: 2, depth: 1))
        copy.endEncoding()
        try complete(commands)
        return texture
    }

    private func drain(_ queue: CommandQueue) throws {
        try complete(XCTUnwrap(queue.makeCommandBuffer()))
    }

    private func complete(_ commands: CommandBuffer) throws {
        let done = expectation(description: "frame color submission")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    private static let floatingSource: [Float16] = [
        2.25, 0.125, 0.25, 0.75, 0.375, 0.5, 0.25, 0.5,
        0.75, 0.125, 0.75, 0.75, 0.375, 0.25, 0.5, 0.5]
    private static let colorSamples: [UInt16] = [
        15576, 13654, 14169, 14848, 14094, 14336, 13797, 14336,
        14848, 13654, 14848, 14848, 14094, 13797, 14336, 14336]
    private static let tintSamples: [UInt16] = [
        11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722,
        11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722]
    private static let references: [String: String] = [
        "0:0": "KLUv/WAAD8UVAKZnmDtwCtsB5TlSYXFonyV2pfoihbIeR42ozqmpY5t9pSkDuFBv4fkwrVlY+0xsA1S6W9iWo2xZ/aJwSuZ8BIIAigCLAMenEKfwJlUlAHzVmiSsqkKhWVWTaFXnoFZrUbYau3CrnyHWcShpTsrjHI8bgnhBrbWvz/aiWduBcm6PAt/eTMIdCZW7cGjuqhLddU5195jtHsNw978r8FoVGvp3CPV7AX6/4yt/gwnf1kF8jtvxZyXId/1kHmNI8xQwNQ9g6XwIZ0M5wiRfldBnZ25i7ZJpc5sxJO+TCIRvVI4ytC/n6A5KS0GmNQ/Hkf0Da2+gZ4qdXOhXw9djz7NHqax9uQlxkcveGwMzhGWGSnnmhzMvS4BopsiBuklbsm1gTrfNP8UuPIEJDl+DQs8GC8xaFp2bK3z63qHyCLcYnTJRhWcm9oroIk5Bbex4YB9hUXfFZ6ctr3ZoZcM1QrG97AkOTiLhyUs438zgY4V+acQaggCkDfWiuSM8M1biRWWQr9HkszpIWNtTpLlTFpFX6MeDi3oo8roTzghEXGil2ky9pPG0F7xy7qbfiQ3wpYuRrzbNZ5/MWDsgpuZGjbpXGuywDwqLPC15mYNyTJrIBq2NNnzs9UV0I/1RvMMDEREPDhISrNTEBCtFQbFSVVSsVBYWqtXFhWrFeYqFgZFiZWS0Wg4P0hxf1/4se+JqW57MdUc03hdHg+EQD1n2CJlnGo6mNUbqWsazbdfJfX+PY56D8vhKBHy2KOXVIqkzN8mE9jLtPuAGuJvsBLKbn2omtIQNXz1BpmLTLuFt4Vvil6tOH19/Aioo4HpHAkEM4ekCI2Di/+8lStsBATBQ+Xw+8PBYwoArB1swKkc0R8URDVE7qmlUjmqMiiMaonZU06gc1fRougAnwj221OQaLEE1F40IBaOwk7Ia2A==",
        "0:1": "KLUv/WAAD9UFAAQJAA40F0MNMxdCDTIWQA0wFT4MLhU7DCwUOQsrEzcLKRI0CicSMgolETAJJBAuCSMQLQAZYSt8G2gvhmcuhBpkLYAZYCt7GFwpdhdZKHIWVSZtFVIlaRROI2QUSyFgE0cgWxJGH1oRQR1TABdYJ3EPOxpMAAAAAAQQBxUUBA8HEwQOBhIDDQYREAMMBQ8DCwUOECAwt1sOAaCg8vlWALWAAG3AS3ir8pMaQAlEenNFR4RIEFJAknI12Q==",
        "1:24": "KLUv/WAAD5UTAHZjgjzADrsBBPeS1xL72Brdru1EnFeasXDMUibcz8X6fdbzjNJ4Wopg/T8U8Z9bclj807UIu4ot/ByunGNZrFp4AGsAbAD+29KGdXoyIGvzMOSdmrpntcpxBJ6As+aR1D6jymiqXKV20sBuhJmLSTGcSzFZn0i9UeLmKRjeVafuV57/4sovWyllD2jS8xHREOlgoBECMrIRMkJiYAFJyQGQEhOODxMUBB4oKQk6UkIdHCGRx4aIU1CA6z4IdJ+1y+LNmhKpDUXXXbEuJlc4x1RZ11DvG9TmEky8z0bd0zj/c6lTQ9+sJhe1L67XTY0X0xHnUcz6RfWWCTeveeH9xqX7O/3HCf0yh3RwmpUUo5YEi7mlmItRL5xhyKxXot4turkL5D1W6n6mC/pTmfVVohZWat2arwbLvpw8+7KmkfSu4G1+oeOdh+ue97JDHolmbYHUkuB4YygbbFE4y05Zz0p6077NdUa873TdZxD5r6HkuJuzUhW1LBV5yVCGYyHONpW17EVvnNPmE1x4z173Flr8x6DyyxERAQRISGwDJia2CAqKbaKiYqOwsNgqLi42CwyM7SIjY8sAgTYQCADoA57MWjlqLce6l4NhzNnkzM205ijs3bLDuYindwgcvF/x8P+DEGVZOzWYVcajlsYT7403g3G8m2keTet0emOYm/O08L6BpfueFf8/lCACPKihTCzRRJKRfPMQX0cCcQVF8ECRgOL/bzSo5AFAqXw+xV4/GMNcOUlwHGCl3UAGLGwvpvCBSYyZHoPEA6/BVb7JmMBEA6+BKp9ETEb6oayIrt8DfwlK1+AEYSZRWmhi+Ggoq68I",
        "1:25": "KLUv/WAAD9UFABQJAA40F0MNNBdCDTIWQA0wFj4MLhU7DCwUOQsrEzcLKRI0CicRMgolETAJJBAuCSMQLQAZYSt8G2kvhmcuhBpkLYAZYCt7GFwpdhdZKHIWVSZtFVIlaRROI2QUSyJgE0cgWxJFH1kRQR1TABdYJ3EPOxpLAAAAAAQQBxUUBA8HEwQOBhIDDQYRAwwGEAUPAwsFDg8gILlbDgGgoPL5ViAqwwvOCW9Vf1IDKIFIb654RIgERwpIUq4KGw=="
    ]
    private static let extendedColorReference = "KLUv/WAADwUCANgAgEVegADsf67s/4m8/wDXdJ/XAAAAACgVHSgMAAFAQeXzwQrEDuVWwYdjQQ0eSry4B1shXJRxI5YumpQrwAY="
    private static let modeValues = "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"

}
