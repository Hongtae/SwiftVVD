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
    19: "KLUv/WAAE/UEAAQGAGa/vwAAAAAAAAAAPxARP0sTFEt7ICF7DwQED4cjJYcEAQEEThQVTlwYGVyXJymXEwUFEz4QET4AAAAAgSEjgUgTE0imKy2mpCsspEYSE0ZNFBVNlicplhIFBRKjKiyjFiAgL7MtDjAq9LAKtkzxAw0ZhRb6g/qcVJCmKUcJo+CPSyEHBCQhETKixQXQRXBdWvhy1ugUd5x0VVwB",
    20: "KLUv/WAAE3UEABQFAGa/vwAAAAAAAAAAIDk5ACdEREFycgAGCwsARnx8AAECAipJSQAyWFhTkpIACA4OAB40NAAAAABGe3sAJEBAXKKiWZ2dSH9/AChGRl2jo5ycFSAAM7MtDjBU6AkVbJnwAw0ZhRb6B/U5qyBJcbRU8HFS4DEUjEEabkPBEKBVsXmpmrZbIynuOOkqvwI=",
    51: "KLUv/WAAE/UEAAQGAGa/vwAAAAAAAAAAPw4PP0sQEkt7Gx17DwMED4ceIIcEAQEEThESTlwUFlyXISOXEwQEEz4ODz4AAAAAgRwegUgQEUimJCempCQnpEYPEUZNERJNliEjlhIEBBKjJCajFiAgL7MtDjAq9LAKtkzxAw0ZhRb6g/qcVJCmKUcJo+CPSyEHBCQhETKixQXQRXBdWvhy1ugUd5x0VVwB",
    52: "KLUv/WAAE10EACKFEx2QiQszIJjo6cyVGsGHy2MushL+LRnYtjDNzMv+PtYuFMXhnGFK272MJGmsRVhK9p+SYIQC16qAEPF7B2OQ52SfAzjGRGuFlRr8/y/L4xWgwCbIeGsPADOzLQ4wVD2hasuEHw0ZtYX+qc9ZNUkRLYWPk+qBwgZJNytAgE4BL800bI2kcLx0ldM=",
]
