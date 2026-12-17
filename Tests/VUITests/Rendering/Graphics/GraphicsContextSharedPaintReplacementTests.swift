import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextSharedPaintReplacementTests: GraphicsDeviceTestCase {
    func testPublicPreparedPaintReplacementAndProviderReuse() throws {
        let fontURL = try XCTUnwrap(defaultFontURL)
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: fontURL)).string,
                       "0fe599aba604c33d7ac9bb5f642dd15198bf7fbf037b0bbb78b4dcb89d340fc5")
        let references = Dictionary(uniqueKeysWithValues: replacementReferences.indices.map {
            ($0, replacementReferences[$0])
        })
        try checkReplacement(references: references, font: .system(size: 8), capturePrefix: "",
                             textResourceReferences: sharedTextResourceReferences)
    }

    func testSharedTextWithRegisteredFontResource() throws {
        try checkReplacement(references: sharedTextResourceReferences,
                             font: .custom("Roboto-Regular", fixedSize: 8), capturePrefix: "roboto-")
    }

    private func referencePixels(_ encoded: String) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: encoded))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
        else { throw CocoaError(.fileReadCorruptFile) }
        return Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    // Only the text draw uses a different font in the original system images.
    // Check the surrounding draws against those images as well as the complete
    // frame against the registered font below.
    private func checkSystemFontControl(_ pixels: [UInt8], original: [UInt8], width: Int, label: String) {
        XCTAssertEqual(pixels.count, original.count, label)
        var outside = 0
        var full = 0
        for (index, pair) in zip(pixels, original).enumerated() {
            let delta = abs(Int(pair.0) - Int(pair.1))
            full = max(full, delta)
            let pixel = index / 4
            let point = CGPoint(x: pixel % width, y: pixel / width)
            if !replacementRect.contains(point) { outside = max(outside, delta) }
        }
        XCTAssertLessThanOrEqual(outside, 2, label)
        print("\(label), SF vs Roboto maximum \(full), outside text \(outside)")
    }

    private func checkReplacement(references: [Int: String], font: VUI.Font, capturePrefix: String,
                                  textResourceReferences: [Int: String] = [:]) throws {
        let device = try XCTUnwrap(self.device)
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let queue = try XCTUnwrap(device.renderQueue())
        let bytes = Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
        let texture = try XCTUnwrap(VVD.Image(width: 2, height: 2, pixelFormat: .rgba8,
            data: bytes).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1)
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                .replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let name = "custom_shading_output_range"
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
            withExtension: "spv", subdirectory: "SPIRV"))
        var shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
            arguments: [.float4(0.75, 0.125, 0.375, 0.5)])
        shader.dithersColor = false
        let size = CGSize(width: 40, height: 32)
        let selected = ProcessInfo.processInfo.environment["VUI_SHARED_PAINT_INPUT"].flatMap(Int.init)
        for input in references.keys.sorted() where selected == nil || selected == input {
            let original = try referencePixels(XCTUnwrap(references[input]))
            let resource = try textResourceReferences[input].map(referencePixels)
            let reference = resource ?? original
            var variants: [[UInt8]] = []
            for msaa in [false, true] {
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment[EnvironmentValues.PlatformColorSchemeKey.self] = .light
                    environment.disableMSAA = !msaa
                    environment = .tracking(environment._plist)
                    var root = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(origin: .zero, size: size),
                        contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                        commandBuffer: commands))
                    root.clear(with: .clear)
                    if recorded {
                        var source = root.recordingContext(size: size)
                        replacementPaint(&source, input, shader, image, font)
                        source.recording!.moveContents().draw(in: root)
                    } else { replacementPaint(&root, input, shader, image, font) }
                    let target = root.backdrop
                    let done = expectation(description: "replacement paint completes")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(target, device: device, clampsRGBToAlpha: false)
                    let label = "input \(input), recorded \(recorded), msaa \(msaa)"
                    XCTAssertEqual(pixels.count, reference.count, label)
                    if resource != nil {
                        checkSystemFontControl(pixels, original: original, width: Int(size.width), label: label)
                    }
                    if input % 32 == 19 || input % 32 == 20 {
                        let hasTextInk = (0..<18).contains { y in
                            (14..<40).contains { x in pixels[(y * 40 + x) * 4 + 3] != 0 }
                        }
                        XCTAssertTrue(hasTextInk, "input \(input), text resources must produce visible ink")
                    }
                    let maximum = try XCTUnwrap(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max())
                    XCTAssertLessThanOrEqual(maximum, 2, label)
                    variants.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_SHARED_PAINT_CAPTURE_DIRECTORY"] {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent(
                            "\(capturePrefix)input-\(input)-recorded-\(recorded)-msaa-\(msaa).rgba"))
                    }
                }
            }
            for pixels in variants.dropFirst() { XCTAssertTrue(pixels == variants[0], "input \(input), replay/MSAA") }
        }
    }
}

private func replacementFill(_ context: GraphicsContext, _ shading: GraphicsContext.Shading, _ rect: CGRect) {
    context.fill(Path(rect), with: shading, style: .init(antialiased: false))
}

private let replacementRect = CGRect(x: 18, y: 3, width: 11, height: 10)

private func replacementPaint(_ root: inout GraphicsContext, _ input: Int, _ shader: VUI.Shader, _ image: VUI.Image, _ font: VUI.Font) {
    let operation = input % 32
    root.opacity = 0.75
    if input < 32 {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        root.environment = environment
    } else {
        root.environment.colorScheme = .dark
    }
    root.drawLayer { replacementFill($0, .color(.blue), CGRect(x: 3, y: 3, width: 9, height: 8)) }
    let rect = replacementRect
    let mesh = MeshGradient(width: 2, height: 2,
        points: [.init(0, 0), .init(1, 0), .init(0, 1), .init(1, 1)],
        colors: [.red, .red, .red, .red])
    let gradient = LinearGradient(colors: [.red, .green], startPoint: .leading, endPoint: .trailing)
    var shading: GraphicsContext.Shading?
    switch operation {
    case 0: break
    case 1: shading = .shader(shader)
    case 2: shading = root.resolve(.shader(shader))
    case 3: shading = .meshGradient(mesh)
    case 4: shading = root.resolve(.meshGradient(mesh))
    case 5: shading = .backdrop
    case 6: shading = root.resolve(.backdrop)
    case 7: shading = .foreground
    case 8: shading = root.resolve(.foreground)
    case 9: shading = .style(Color.red)
    case 10: shading = root.resolve(.style(Color.red))
    case 11: shading = .style(gradient)
    case 12: shading = root.resolve(.style(gradient))
    case 13: shading = .style(mesh)
    case 14: shading = root.resolve(.style(mesh))
    case 15: shading = .tiledImage(image)
    case 16: shading = root.resolve(.tiledImage(image))
    case 17: root.draw(image, in: rect)
    case 18: root.draw(root.resolve(image), in: rect)
    case 19: root.draw(Text("Hi").font(font).foregroundStyle(.red), in: rect)
    case 20:
        var text = root.resolve(Text("Hi").font(font))
        text.shading = .color(.blue)
        root.draw(text, in: rect)
    case 21: shading = .palette([.color(.red), .color(.green)])
    case 22: shading = .palette([.shader(shader), .color(.green)])
    case 23: shading = .linearGradient(Gradient(colors: [.red, .green]), startPoint: .zero, endPoint: CGPoint(x: 32, y: 0))
    case 24: shading = .linearGradient(Gradient(colors: [.blue]), startPoint: .zero, endPoint: CGPoint(x: 32, y: 0))
    case 25: shading = .linearGradient(Gradient(colors: [.blue.opacity(0.5)]), startPoint: .zero, endPoint: CGPoint(x: 32, y: 0))
    case 26: shading = root.resolve(.linearGradient(Gradient(colors: [.blue]), startPoint: .zero, endPoint: CGPoint(x: 32, y: 0)))
    case 27: shading = .linearGradient(Gradient(colors: []).colorSpace(.perceptual), startPoint: .zero, endPoint: CGPoint(x: 32, y: 0))
    case 28: shading = .linearGradient(Gradient(colors: []), startPoint: .zero, endPoint: CGPoint(x: 32, y: 0))
    case 29: shading = .style(Color.blue)
    case 30: shading = root.resolve(.style(Color.blue))
    case 31: shading = .style(shader)
    default: fatalError()
    }
    if let shading { replacementFill(root, shading, rect) }
    replacementFill(root, .color(.blue), CGRect(x: 3, y: 20, width: 9, height: 8))
    replacementFill(root, .linearGradient(Gradient(colors: []).colorSpace(.perceptual),
                              startPoint: .zero, endPoint: CGPoint(x: 32, y: 0)),
         CGRect(x: 23, y: 20, width: 9, height: 8))
}


private let replacementReferences: [String] = [
    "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",
]

private let sharedTextResourceReferences: [Int: String] = [
    19: "KLUv/WAAE70EAIQFAG2/vz8QET9LExRLeyAhew8EBA+HIyWHBAEBBE4UFU5cGBlclycplxMFBRM+EBE+AAAAAIEhI4FIExNIpistpqQrLKRGEhNGTRQVTZYnKZYSBQUSoyosoxcgIC+zLQ4wKvSwCrZM8QMNGYUW+oP6nFSQpilHCaPgj0shBwQkIREyssUF0EVwXVr4MmuURgjgOOmquAI=",
    20: "KLUv/WAAEzUEAJQEAG2/vyA5OQAnRERBcnIABgsLAEZ8fAABAgIqSUkAMlhYU5KSAAgODgAeNDQAAAAARnt7ACRAQFyiolmdnUh/fwAoRkZdo6OcnBag4GYuXs8BEDGzLQ4wVD2gsmXCn4aM0kL+1eesWpIaFQUfJw2jChigcnuhgnQKeGmgaY3QE2W8dLWL",
    51: "KLUv/WAAE70EAIQFAG2/vz8QET9LExRLeyAhew8EBA+HIyWHBAEBBE4UFU5cGBlclycplxMFBRM+EBE+AAAAAIEhI4FIExNIpistpqQrLKRGEhNGTRQVTZYnKZYSBQUSoyosoxcgIC+zLQ4wKvSwCrZM8QMNGYUW+oP6nFSQpilHCaPgj0shBwQkIREyssUF0EVwXVr4MmuURgjgOOmquAI=",
    52: "KLUv/WAAEzUEAJQEAG2/vyA5OQAnRERBcnIABgsLAEZ8fAABAgIqSUkAMlhYU5KSAAgODgAeNDQAAAAARnt7ACRAQFyiolmdnUh/fwAoRkZdo6OcnBag4GYuXs8BEDGzLQ4wVD2gsmXCn4aM0kL+1eesWpIaFQUfJw2jChigcnuhgnQKeGmgaY3QE2W8dLWL",
]
