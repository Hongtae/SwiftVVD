import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextEmptyAnyGradientTests: XCTestCase {
    func testEmptyAnyGradientRetainsSharedPaint() throws {
        let device = try XCTUnwrap(makeGraphicsTestDeviceContext())
        var retainedDeviceResources: AnyObject?
        let output = ProcessInfo.processInfo.environment["VUI_EMPTY_ANY_GRADIENT_CAPTURE_DIRECTORY"]
        let selected = ProcessInfo.processInfo.environment["VUI_EMPTY_ANY_GRADIENT_SCENE"].flatMap(Int.init)
        for scene in selected.map({ [$0] }) ?? Array(0..<48) {
            let native = try decode(references[scene])
            let size = CGSize(width: 32, height: 32)
            var first: [UInt8]?
            for msaa in [false, true] {
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment.disableMSAA = !msaa
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(origin: .zero, size: size),
                        contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                        commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if recorded {
                        var recorder = context.recordingContext(size: size)
                        draw(&recorder, scene: scene)
                        recorder.recording!.moveContents().draw(in: context)
                    } else { draw(&context, scene: scene) }
                    let done = expectation(description: "constant gradient readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    if let output {
                        try Data(pixels).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("vui-\(scene)-\(msaa)-\(recorded).rgba"))
                    }
                    XCTAssertEqual(pixels.count, native.count)
                    let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), MSAA \(msaa), recorded \(recorded)")
                    if let first { XCTAssertTrue(first == pixels, "scene \(scene), replay/backend row") }
                    else { first = pixels }
                    withExtendedLifetime(retainedDeviceResources) {}
                }
            }
        }
    }
    private func draw(_ context: inout GraphicsContext, scene: Int) {
        let scenario = scene / 4
        let resolved = scene % 2 != 0
        let stroke = scene / 2 % 2 != 0
        let seedPath = Path(CGRect(x: 1, y: 1, width: 8, height: 8))
        let solid = GraphicsContext.Shading.color(VUI.Color(.sRGB, red: 0.8, green: 0.15, blue: 0.3))
        let translucent = GraphicsContext.Shading.color(VUI.Color(.sRGB, red: 0.2, green: 0.8, blue: 0.4, opacity: 0.37))
        let gradient = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [VUI.Color(.sRGB, red: 0.8, green: 0.2, blue: 0.1),
                              VUI.Color(.sRGB, red: 0.1, green: 0.5, blue: 0.9, opacity: 0.6)]),
            startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 32, y: 32))
        func seed(_ destination: inout GraphicsContext, _ shading: GraphicsContext.Shading) {
            destination.fill(seedPath, with: shading, style: FillStyle(antialiased: false))
        }
        var empty = GraphicsContext.Shading.linearGradient(
            Gradient(stops: []).colorSpace(.perceptual),
            startPoint: CGPoint(x: 3, y: 7), endPoint: CGPoint(x: 23, y: 29))
        if resolved { empty = context.resolve(empty) }
        func drawEmpty(_ destination: inout GraphicsContext) {
            destination.opacity = 0.5
            destination.blendMode = .copy
            if stroke {
                destination.stroke(Path { value in
                    value.move(to: CGPoint(x: 13.25, y: 14.75))
                    value.addLine(to: CGPoint(x: 27.25, y: 24.75))
                }, with: empty, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            } else {
                destination.fill(Path(CGRect(x: 12.25, y: 12.5, width: 12.5, height: 10.25)),
                                 with: empty, style: FillStyle(antialiased: false))
            }
        }
        switch scenario {
        case 0: break
        case 1: seed(&context, solid)
        case 2: seed(&context, translucent)
        case 3: seed(&context, gradient)
        case 4: seed(&context, context.resolve(gradient))
        case 5:
            seed(&context, solid)
            seed(&context, .linearGradient(Gradient(stops: []), startPoint: .zero,
                                         endPoint: CGPoint(x: 32, y: 32)))
        case 6:
            seed(&context, solid)
            var copy = context
            copy.opacity = 0.25
            seed(&copy, translucent)
        case 7:
            seed(&context, solid)
            context.drawLayer { layer in seed(&layer, translucent) }
        case 8:
            seed(&context, translucent)
            context.drawLayer { layer in drawEmpty(&layer) }
            return
        case 9:
            context.translateBy(x: 3, y: 2)
            seed(&context, gradient)
            context.transform = .identity
        case 10:
            seed(&context, translucent)
            _ = context.resolve(solid)
        default:
            context.opacity = 0
            seed(&context, translucent)
        }
        drawEmpty(&context)
    }

    private func decode(_ value: String) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: value))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
            throw NSError(domain: "ConstantGradientReceivingReference", code: 1)
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 4096)
        return Array(data)
    }

    private let references = [
        "KLUv/WAAD0UAAAgAAQD894EQ",
        "KLUv/WAAD0UAAAgAAQD894EQ",
        "KLUv/WAAD0UAAAgAAQD894EQ",
        "KLUv/WAAD0UAAAgAAQD894EQ",
        "KLUv/WAADxUBAFAAAMwmTf9mEyaAByBwLXdN/JCUHxRR6lXoPqACMvpTxgY=",
        "KLUv/WAAD60AADAAAMwmTf8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUCAFAAAMwmTf9mEyaAFICwVxsdlyaYCqz+jjm9t+VU4idROzxs9Q8mvUEKmAIS8HY3dejHhARSgTcV1O4DU53LyE+BDQ==",
        "KLUv/WAAD60AADAAAMwmTf8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUBAFAAABNMJl4JJhMvByBwLXdN/JCUHxRR6lXoPqACMvpTxgY=",
        "KLUv/WAAD60AADAAABNMJl4EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUCAFAAABNMJl4JJhMvFICwVxsdlyaYCqz+jjm9t+VU4idROzxs9Q8mvUEKmAIS8HY3dejHhARSgTcV1O4DU53LyE+BDQ==",
        "KLUv/WAAD60AADAAABNMJl4EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAAD5UOAFYSSDhArQNkTTMLoeeWXiICoKlNYaMnu4qCtdlmW4h7IdrNYLE0i7JEbun/f5GYxMqLxEREyu+Xttl4+TkAOwA7AF72iG34w0nInaHziJRPzro6FGrRi5KxSbZhkNljlLfEzeEC8+j15Q5Yp0sxLptkFp9mFaNKJmiIe/sSkcKphA55Kl8mVOhZ2VrkqjOlqLjQ+DLJR8zUYlVuDWKNV2fR69MkmIdLvio1Boh1d6gV7g0XqEcBCZWvkJz7Ylizpwl8uE3DKIxfcm61dG49O2FFF8CKGcCqGyh1e7568XgagEOnBXw6beCB0zAQ24TARQIFeXtrWjfA1j540Y2rfnDaLnOCoWdM+2nMH981FkuxI4LFhmRavrgh7fhffUP+Fd/UPGKoUVGF6AKBij4C0JriBgDyeYjpIKcESMAUQWJEJPF/blUHjcCBBEN3+xd26HsJe/czpPFPGfYxlazz/cZndOBC2WEmVJDGfuLvbuILDpNakVwGIkJuIBMsb7RwxHJFUiGDAYJPBwn4fXq7j2MbPF4EDCT8ETEQfyY8lI0dwdSlKxq5EZ8DG+WWhlmo/6Mz7pYSyftLaEcq/zn4vvfIuDHLUxSYN/yC+3klzuHTuBg=",
        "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",
        "KLUv/WAAD+UGAIQJAADFNyX6wzgn+cA6K/e/PC71vD0w9Lk+MvK4PzbxtUE47wDDOSj5wjos9787L/W8PDPyt0A377JBOe0AwDssukI57bBDPOwAvjst9b08QDWzQjrtsUM97K9CPuoAvDwx9Lo/MvK3tEE4Qjzsr0M+6qxEQOkAQLOxrqpFQecAt7RAQTpBQueoRkXlALZGQuenRkTlpUdG5AAgILC0cg7Yy08QCi43WXBnYAAGMH4+MgEcAAswwNhlmZ7yJwC4C4yBg5mvYdzCG7ZjhR/cvWKwxpQRP0uJmf6n7go=",
        "KLUv/WAAD60AADAAAMwmTf8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAAD60AADAAAMwmTf8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAAD60AADAAAMwmTf8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAAD60AADAAAMwmTf8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUBAFAAAL41T/8JJhMvByBwLXdN/JCUHxRR6lXoPqACMvpTxgY=",
        "KLUv/WAAD60AADAAAL41T/8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUCAFAAAL41T/8JJhMvFICwVxsdlyaYCqz+jjm9t+VU4idROzxs9Q8mvUEKmAIS8HY3dejHhARSgTcV1O4DU53LyE+BDQ==",
        "KLUv/WAAD60AADAAAL41T/8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUBAFAAAJNjVv8JJhMvByBwLXdN/JCUHxRR6lXoPqACMvpTxgY=",
        "KLUv/WAAD60AADAAAJNjVv8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUCAFAAAJNjVv8JJhMvFICwVxsdlyaYCqz+jjm9t+VU4idROzxs9Q8mvUEKmAIS8HY3dejHhARSgTcV1O4DU53LyE+BDQ==",
        "KLUv/WAAD60AADAAAJNjVv8EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUBAFAAABNMJl4JJhMvByBwLXdN/JCUHxRR6lXoPqACMvpTxgY=",
        "KLUv/WAAD60AADAAABNMJl4EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUCAFAAABNMJl4JJhMvFICwVxsdlyaYCqz+jjm9t+VU4idROzxs9Q8mvUEKmAIS8HY3dejHhARSgTcV1O4DU53LyE+BDQ==",
        "KLUv/WAAD60AADAAABNMJl4EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAAD6UOAFQSAMM0H/rBNCH5vTUi97o1I/W3Nib0tDco8rE2KfGuNyvvAMA1IPm9NjYkJ/S1NSjysjcp8a+rOCztALw1I/e6NTUm9LU2N6w3Le2pOC/sALs2NicqqDcv7KU4MOoAuCgqLu2oOC/spjkw6qM5MukApTigODTnALI2KSztqTcuMTk05505NeUAri2in5w5NuWaOjfkAEEeI2xAHyRrPh8lajwfJWk7HyZoOiAnaDggKGc3IClmNSApZTQgKmQzICxkMSAsYzAhLWIAQB8jJGo9HyY2ICorISxjLy4hLmElHzUyISssIS9gACAhIS0iL2ArITA5LyoiMV8tIigiMV4AIS0hMl4nIjJdACopM10lIjNcACAkIzQsKSEiIjVbACIyIiEjNlpdoCFhRGQaFiQtAfBWcdMACUEFjWd71S/GYMr9zrqTMyOI/FvPXlll1yXZm8SYDqBp3gyagiCI/E3jjgJAbAFHvhQw4TZgItAQFlj/TQNwAC+LiKtEZpQjmA6gwA0P0F0FEGh3uIeT3xozQI6WQIMM/IwIPIXQzR9lwABqro+dH3YQZsmbBkMzPGDe7OwwF+NNaPRvzu90Bz/dIXsASmCYKQr4BpwfMIWbYFTDFg==",
        "KLUv/WAAD90GADQJAMM0H/rBNCH5vTUi97o1I/W3Nib0tDco8rE2KfGuNyvvAMA1IPm9NjYkJ/S1NSjysjcp8a+rOCztALw1I/e6NTUm9LU2N6w3Le2pOC/sALs2NicqqDcv7KU4MOoAuCgqLu2oOC/spjkw6qM5MukApTigODTnALI2KSztqTcuMTk05505NeUAri2in5w5NuWaOjfkICDAdGYaAz0BPmicqcoDDCDquhhjxoMAtNngpmagWXAA/KzNBBwX44yMJn7i8B0X8+aV4e4DWqAwJw3wDOA/oIRNz6i6Kw==",
        "KLUv/WAAD70OAAQUAMM0H/rBNCH5vTUi97o1I/W3Nib0tDco8rE2KfGuNyvvAMA1IPm9NjYkJ/S1NSjysjcp8a+rOCztALw1I/e6NTUm9LU2N6w3Le2pOC/sALs2NicqqDcv7KU4MOoAuCgqLu2oOC/spjkw6qM5MukApTigODTnALI2KSztqTcuMTk05505NeUAri2in5w5NuWaOjfkAEEeI2xAHyRrPh8lah8jJGo9HyZpOx8maCU6HydoOCAoZzcgKWYAACA1ICplNCErZAA5ICtkMjEhLGMAOCpkMy8hLWIuIS5hLSEvYAA2IS0rITBgKiIxXwAyLCwpKCIyXiciM10lIjNcACIxJCM0XCIjNVsAISI1WyEjNlofIzdZADIiHiM4WBwkOVgbIzpXACM4WBskOVcZJDpWGCQ7VQAjFiQ8VAAkFSU9VABWqOFgZMAmgALGWAvQtJIBoikcxCEOEiiHBMYI//9ptw2ItPAhUPiGpJeaEDDjdC/CWBkMUY3LEDWeufEPQbp/xh6Yy9hYhR4KAquTKB0ymB15dL3veTnD2EbufP58NQ73bZYuysE6K+Snn/Vdj5nOtnPlJGs4a+Z8zrHg4uP9v8SdMne82O9wZToCN7L/lWHEjIepBQ==",
        "KLUv/WAAD90GADQJAMM0H/rBNCH5vTUi97o1I/W3Nib0tDco8rE2KfGuNyvvAMA1IPm9NjYkJ/S1NSjysjcp8a+rOCztALw1I/e6NTUm9LU2N6w3Le2pOC/sALs2NicqqDcv7KU4MOoAuCgqLu2oOC/spjkw6qM5MukApTigODTnALI2KSztqTcuMTk05505NeUAri2in5w5NuWaOjfkICDAdGYaAz0BPmicqcoDDCDquhhjxoMAtNngpmagWXAA/KzNBBwX44yMJn7i8B0X8+aV4e4DWqAwJw3wDOA/oIRNz6i6Kw==",
        "KLUv/WAADxUBAFAAABNMJl4JJhMvByBwLXdN/JCUHxRR6lXoPqACMvpTxgY=",
        "KLUv/WAAD60AADAAABNMJl4EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAADxUCAFAAABNMJl4JJhMvFICwVxsdlyaYCqz+jjm9t+VU4idROzxs9Q8mvUEKmAIS8HY3dejHhARSgTcV1O4DU53LyE+BDQ==",
        "KLUv/WAAD60AADAAABNMJl4EAHkDH7oPTAVcRn8K2A==",
        "KLUv/WAAD8UAADAACSYTLwAFAE3ADzQNzA8ufXMjYvEHVw==",
        "KLUv/WAAD0UAAAgAAQD894EQ",
        "KLUv/WAAD7UBADAACSYTLwAQgLBbA4nsBKu/Y07vbTlN/CSqDg9b/YNJN0jBm0GCVx+Y1KEfE0BuMvcViz+wAQ==",
        "KLUv/WAAD0UAAAgAAQD894EQ",
    ]
}
