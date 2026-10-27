import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextClipSimplificationTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testCompletePrimitiveClipSimplification() throws {
        let device = try makeGraphicsTestDeviceContext()
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let shaderURL = try XCTUnwrap(bundle.url(forResource: "custom_position_shading.frag", withExtension: "spv", subdirectory: "SPIRV"))
        let selected = ProcessInfo.processInfo.environment["VUI_CLIP_SIMPLIFICATION_SCENE"].flatMap(Int.init)
        for scene in selected.map({ [$0] }) ?? Array(0..<88) {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: clipSimplificationReferences[scene]))
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let immediate = try render(scene, recorded: false, shaderURL: shaderURL, device: device)
            let recorded = try render(scene, recorded: true, shaderURL: shaderURL, device: device)
            XCTAssertEqual(recorded, immediate, "Replay scene \(scene)")
            XCTAssertEqual(immediate.count, native.count)
            let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "Scene \(scene), max \(maximum)")
        }
    }

    func testMixedClipOwnershipAndContextCopy() throws {
        let device = try makeGraphicsTestDeviceContext()
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let shaderURL = try XCTUnwrap(bundle.url(forResource: "custom_position_shading.frag", withExtension: "spv", subdirectory: "SPIRV"))
        for scene in 0..<16 {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: clipOwnershipReferences[scene]))
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let immediate = try render(scene, recorded: false, shaderURL: shaderURL, device: device, ownership: true)
            let recorded = try render(scene, recorded: true, shaderURL: shaderURL, device: device, ownership: true)
            XCTAssertEqual(recorded, immediate, "Ownership replay scene \(scene)")
            XCTAssertEqual(immediate.count, native.count)
            let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "Ownership scene \(scene), max \(maximum)")
        }
    }

    private func render(_ scene: Int, recorded: Bool, shaderURL: URL,
                        device: GraphicsDeviceContext, ownership: Bool = false) throws -> [UInt8] {
        let scale: CGFloat = scene % 2 == 0 ? 1 : 2
        let size = CGSize(width: 24, height: 24)
        let pixels = CGSize(width: 24 * scale, height: 24 * scale)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: pixels), contentOffset: .zero, contentScaleFactor: scale,
            resolution: pixels, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            if ownership { drawOwnership(&recorder, scene: scene, shaderURL: shaderURL) }
            else { draw(&recorder, scene: scene, shaderURL: shaderURL) }
            recorder.recording!.moveContents().draw(in: context)
        } else if ownership { drawOwnership(&context, scene: scene, shaderURL: shaderURL) }
        else { draw(&context, scene: scene, shaderURL: shaderURL) }
        context.finish()
        let completed = expectation(description: "primitive clip readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let folder = ProcessInfo.processInfo.environment["VUI_CLIP_SIMPLIFICATION_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("\(ownership ? "ownership" : "vui")-\(scene)-\(recorded).rgba"))
        }
        return result
    }

    private func drawOwnership(_ context: inout GraphicsContext, scene: Int, shaderURL: URL) {
        let profile = scene / 2
        let hard = FillStyle(antialiased: false)
        let full = Path(CGRect(x: 0, y: 0, width: 24, height: 24))
        context.clip(to: full, style: hard)
        let base = context.transform
        let outer = CGRect(x: 3.25, y: 4.25, width: 18.5, height: 17)
        let inner = CGRect(x: 7.25, y: 8.25, width: 8.5, height: 7)
        switch profile {
        case 0, 2, 4:
            context.clip(to: Path(ellipseIn: outer), style: hard)
            if profile == 0 { context.clip(to: Path(inner), style: hard) }
        case 1:
            context.clip(to: Path(inner), style: hard)
            context.clip(to: Path(ellipseIn: outer), style: hard)
        case 3:
            context.translateBy(x: 2, y: -1)
            context.clip(to: Path(outer), style: hard)
            context.transform = base
        case 5:
            context.clip(to: Path(CGRect.zero), style: hard)
            context.clip(to: Path(inner), style: hard)
        case 6:
            context.clip(to: Path(ellipseIn: outer), style: hard, options: .inverse)
            context.clip(to: Path(inner), style: hard)
        default:
            context.clip(to: Path(outer), style: hard)
            context.clip(to: Path(inner))
        }
        var shader = VUI.Shader(function: ShaderFunction(library: ShaderLibrary(url: shaderURL),
                                                        name: "custom_position_shading"), arguments: [])
        shader.dithersColor = false
        let clipBefore = context.clipBoundingRect
        if profile == 2 {
            var copy = context
            copy.clip(to: Path(inner), style: hard)
            copy.fill(full, with: .shader(shader), style: hard)
            context.fill(Path(CGRect(x: 3, y: 4, width: 4, height: 17)), with: .color(.white), style: hard)
        } else if profile == 4 {
            context.drawLayer { child in
                child.clip(to: Path(inner), style: hard)
                child.fill(full, with: .shader(shader), style: hard)
            }
        } else {
            context.fill(full, with: .shader(shader), style: hard)
            if profile == 3 {
                context.translateBy(x: 0.5, y: 0.5)
                context.fill(full, with: .color(.white), style: hard)
                context.transform = base
            }
        }
        XCTAssertEqual(context.clipBoundingRect, clipBefore, "Parent clip, ownership scene \(scene)")
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, shaderURL: URL) {
        let paint = scene < 72 ? scene / 36 : (scene - 72) / 8
        let profile = scene < 72 ? (scene / 2) % 18 : 18 + ((scene - 72) / 2) % 4
        context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)), style: .init(antialiased: false))
        let base = context.transform
        if profile == 10 { context.translateBy(x: 2, y: -1) }
        if profile == 11 {
            context.concatenate(CGAffineTransform(a: 0.8, b: 0.15, c: -0.1, d: 0.9, tx: 2, ty: 1))
        }
        let rect = CGRect(x: 6.25, y: 7.25, width: 10.25, height: 8.5)
        var clip = Path(rect)
        if profile == 5 { clip = Path(ellipseIn: rect) }
        if profile == 6 { clip = Path(roundedRect: rect, cornerRadius: 2) }
        if profile == 14 { clip = Path(CGRect.zero) }
        if profile == 15 { clip = Path(CGRect(x: 27, y: 26, width: 2, height: 3)) }
        let style = FillStyle(antialiased: profile == 1 || profile == 3)
        if profile == 12 {
            context.clip(to: Path(rect.insetBy(dx: 1, dy: 1)), style: style)
        }
        if profile == 16 || profile == 17 {
            context.clipToLayer(opacity: profile == 16 ? 0.5 : 0) { layer in
                layer.fill(clip, with: .color(.white), style: style)
            }
        } else {
            context.clip(to: clip, style: style, options: profile == 4 ? .inverse : [])
        }
        if profile == 13 {
            context.clip(to: Path(rect.insetBy(dx: 1, dy: 1)), style: style)
        }
        context.transform = base
        if profile == 18 || profile == 19 {
            context.concatenate(CGAffineTransform(a: 0.8, b: 0.15, c: -0.1, d: 0.9, tx: 2, ty: 1))
        }
        if profile == 20 {
            context.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 24, ty: 0))
        }
        if profile == 21 {
            context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 24, ty: 0))
        }
        var path = Path(CGRect(x: 0, y: 0, width: 24, height: 24))
        if profile == 7 || profile == 19 { path = Path(CGRect(x: 10, y: 10, width: 10, height: 10)) }
        if profile == 8 { path = Path(ellipseIn: CGRect(x: 0, y: 0, width: 24, height: 24)) }
        if profile == 9 { path = Path(roundedRect: CGRect(x: 0, y: 0, width: 24, height: 24), cornerRadius: 3) }
        var shader = VUI.Shader(function: ShaderFunction(library: ShaderLibrary(url: shaderURL),
                                                        name: "custom_position_shading"), arguments: [])
        shader.dithersColor = false
        let shading: GraphicsContext.Shading = paint == 0 ? .color(.white) : .shader(shader)
        let clipBeforeDraw = context.clipBoundingRect
        context.fill(path, with: shading, style: .init(antialiased: profile == 2 || profile == 3))
        XCTAssertEqual(context.clipBoundingRect, clipBeforeDraw, "Public clip state, scene \(scene)")
    }
}

// Independent Debug and optimized captures have identical complete buffers.
private let clipSimplificationReferences: [String] = [
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqgQmUaVUABQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+jQQfGg6NH3ACmLLKByg=",
    "KLUv/WAACD0BAEgA14AA1///1+wNoJA+gJlhHgEptc5TWAE0BUCdsZIE4AlQ0qr6Dw==",
    "KLUv/WAAI30BADgAgACA/+wADaDgPmAzExY9hXZUsTq++GyYTNHQpuSpXxyaIRWA0EAkZTSsfB4D",
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqAAKYaVUABQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+zQMfeg6NH3ACmLLKByg=",
    "KLUv/WAACFUBAFAA14AA1///1+wLDqCAPoCtWQ5BRK0NUwGIM9BGA6ozVpJAPAFlWlUnAQ==",
    "KLUv/WAAI30BADgAgACA/+wADaDgPmAzExY9hXZUsTq++GyYTNHQpuSpXxyaIRWA0EAkZTSsfB4D",
    "KLUv/WAACNUAACD/AP8AB4CwPoFIrQ1z1QEEjrgSQAAmrQrI",
    "KLUv/WAAIzUBAFD/AAAAAP8A/wD/CKCgdDxQK/fMuy/9SMnfkJ+mSApM4FHQ41cR",
    "KLUv/WAACDUBADAA/wD/AP8LoNA+UHOXeAGpXt9J5U8xccYZO6ph0hmJpEJelbEB",
    "KLUv/WAAIzUCAHgA/wD/AP8A/wAAAAAAAAAUoOB6DSBtGcsDUNQHOApB8R4q1CObYoZArYSrZfB/tsQWBcOr62+KoLg0SAhUOEFQNZDlQxE=",
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqAAKYaVUABQ==",
    "KLUv/WAAI50BAEAA/wD/AAAAAA2AQLkOykFFB786vx4Nahygpg8EqvID37GNhl9tP5PKAEVBKgA0WvmABA==",
    "KLUv/WAACKUAABgA/wAFgJA+1aCCwRgqQIMw+Qqg",
    "KLUv/WAAI7UAABgA/wAFgJA+rQMfSgyNH3ACnJnuAxQ=",
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqAAKYaVUABQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+zQMfeg6NH3ACmLLKByg=",
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqAAKYaVUABQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+zQMfeg6NH3ACmLLKByg=",
    "KLUv/WAACK0AABgA/wAFgJA+PaGC5BgqgABlLhVAAQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+/QUfIg6NH5AApjzxAQo=",
    "KLUv/WAACB0BADAA/wD//wAKoLA+UClzeWW0q7Jr1hMEBSS5Y3WDUHW61TwB",
    "KLUv/WAAIwUCAIgA/wD/AP8A/wAAAAAAAAAAABCgsHYdcMMySzsQIr6vEnnP1qiqqZ5R9fxDtRpTzTesQpRAoTOGAolF0WGnf0w=",
    "KLUv/WAACKUAABgA/wAFgJA+QaECzBgqwIAmxgqg",
    "KLUv/WAAI7UAABgA/wAFgJA+BQYfngyNHyABQNPQByg=",
    "KLUv/WAACKUAABgA/wAFgJA+QaECzBgqwIAmxgqg",
    "KLUv/WAAI7UAABgA/wAFgJA+BQYfngyNHyABQNPQByg=",
    "KLUv/WAACEUAAAgAAQD88IEQ",
    "KLUv/WAAI0UAAAgAAQD8gwdC",
    "KLUv/WAACEUAAAgAAQD88IEQ",
    "KLUv/WAAI0UAAAgAAQD8gwdC",
    "KLUv/WAACK0AABgAgAAFgJA+5aDC4BiqAAKYaVUABQ==",
    "KLUv/WAAIy0BAFgAgACAgICAAAAAAAcAhUCFWB3f8UEDSvI3ND4hkB4DlMHKB0I=",
    "KLUv/WAACEUAAAj/AQD88IEQ",
    "KLUv/WAAI0UAAAj/AQD8gwdC",
    "KLUv/WAACBUCAALEBwngAT/Q27e2jf0nPKKNXBy6dua4eXXKUcDFk45kExALAOVcBeaDVAVABLhgGZyrA8sjPhcXBHRPYSa4tCpwBQ==",
    "KLUv/WAAI20DADQDAGCAQL+AgGAggIBAgCAAIGC/gCCAICAgQCBAQIC/gEAgIEBAQEBgYCC/gGBAIGBgQGCAHKCwJvADIFe1sAaNNHy8Dtj/impwlO/96orV4SHd+6sVqoLxKN7rt9X6UKoSTxkO8dLHNVnlOxM=",
    "KLUv/WAACMUDAEJHEhPAAQBzDHeKTG8iZ3iMwHyVLsYHAcAwnO7pfubtvXYNEgT52rt8u7MuMZvc7Eue3EcXDRF513P8tnuuEROUlBI0ikjUENWgCQIPAMFNodZ5uQCwyEDBqWpwqaBLh7mn69J27uk62m7Ep+PSF+75zAQBrQoIAQ==",
    "KLUv/WAAI5UEAALFCxCwAQCICsgqFQSGGJrdA43125dv9IesKrmZr5SSps16iUAQADQ3vY07hNIQXUoIKKAgJ1BqNaCmgiowbQCFdqixOj732TBlgoYmKWYG3N+KVzFnQzGyMqyKwXgMmxFbl5Vh1QzGx7QR4XVVGVbdYDyWzYitS6ph0w3aZ6GUq0X/vx6iqYbiZ9xSKV4LKx/4",
    "KLUv/WAACBUCAALEBwngAT/Q27e2jf0nPKKNXBy6dua4eXXKUcDFk45kExALAOVcBeaDVAWACbhMCZyrY0ojPheXAXBPYSaztCpwBQ==",
    "KLUv/WAAI20DADQDAGCAQL+AgGAggIBAgCAAIGC/gCCAICAgQCBAQIC/gEAgIEBAQEBgYCC/gGBAIGBgQGCAHKCwJvADIFe1sAbNM3x8D9j/impwlO/96orV4SHd+6sVqoLxKN7rt9X6UKoSTxkO8dLHNVnlOxM=",
    "KLUv/WAACPUDAILHExXAAQBzDHeKTG8id3iMwHyV2uzd9wGBATAMBEVxuqf7mbf32kWIIOZr7/LtzrpG2eZmX/LkPrqIzMy7nuO33XOVUYSSU4NIEY0qREWoCAEPALkRqLVhrkjASQYKTlWDSwVdOsw9XZe2c0/X0XYjPh2XvnDPZyYIaFVACA==",
    "KLUv/WAAI5UEAALFCxCwAQCICsgqFQSGGJrdA43125dv9IesKrmZr5SSps16iUAQADQ3vY07hNIQXUoIKKAgJ1BqNaCmgiowbQCFdqixOj732TBlgoYmKWYG3N+KVzFnQzGyMqyKwXgMmxFbl5Vh1QzGx7QR4XVVGVbdYDyWzYitS6ph0w3aZ6GUq0X/vx6iqYbiZ9xSKV4LKx/4",
    "KLUv/WAACE0DALQDICAgv0AgQL9gIGC/gCCAv0BAv0BAYL9gQIC/gEAgYGC/QGCAv2BgIL+AYECAgL9AgCC/YIBAv4CAYAAQoHCX34sBUCdti8Vl0E4DZrmsBlWZi25e0Ucm9nyOuWZQ1aM99F8o8kFjCg==",
    "KLUv/WAAI9UDAFIECAjwAQDo9Xod+ap7qKqq+iycj4a0IiEfKUnGgoIMwAAEK6jwbHgtQBOJoIgBEWBU4f//P7cotwERUIKGAUyV0whuBjJXs3Bi/PD3I2r5SFcc0pWHcKUhXGkIl8IAbfYghH5A4WvjT0N9lZUc9pfG91Rrr0HYtKL9",
    "KLUv/WAACL0CALKECAjwAQDq9Tod/QAA4ClLHm0lrOTEzV6EpY5ZfQ5rO9MubyIUoNBYWv4eYOzCYmMBUr2+SwUYCKQNUmQwtUwIfKoYc5DhHExwigxyBnoSCWNOXlU5AQ==",
    "KLUv/WAAI10EAEIECAjwAQDq9Tod+aqqqgqSEe0kAPDQhGgOxj8tpSNB2YIBMKBAKZyCAZAYhS2wBlDEB85B5s7QVsclwpSOcuiWYVMVQ52qSN1RcCtQ7aKR4lekgo9KOtJx1smkwt6wKQbab6lIh9cGni7LI+LicGogf2EPNTtBYSjD6CHpo7hDCv1smwnxCrJ8XgM=",
    "KLUv/WAACBUCAALEBwngAT/Q27e2jf0nPKKNXBy6dua4eXXKUcDFk45kExALAOVcBeaDVAWACbhMCZyrY0ojPheXAXBPYSaztCpwBQ==",
    "KLUv/WAAI9UEANQDAICAYL8ggIBAgCBggEAAAGAgYL+AIIAgICBAIEBAgL+AQCAgQEBAQGBgIL+AYEAgYGBAYIAAAAAAAAAAAC2gICfgA9AcEsJqAYlArdXv5XNAu2mZKBXV6dPesEmZDZVygjqdxJ2omjiNBHdCNT3IXJrXhlTQgwIdCs5tWa8MqcCB/HqNXxedSkdHcKJZ6pBE+mhlTVr59AQ=",
    "KLUv/WAACCUCAFIECAjwAQDq9Tod/VjJiZu9CMesPrcUdnlzbWfCU5Y82koIC4BAZv57GU3KCqhBSnHpXA64KFwOuCguB1wUM7nkKxAC",
    "KLUv/WAAI2UDADQDAGBgIL+AYEAgYGBAYIAAgEC/gIBgIICAQIAgIGC/gCCAICAgQCBAQIC/gEAgIEBAQEBgHKCwJvADIFe1sAatM3z8Bqx6STXp3S4HLlnddLXLA0tUZUzP9uQtsGKoWomngRIvfVyT6b4zAQ==",
    "KLUv/WAACBUCAALEBwngAT/Q27e2jf0nPKKNXBy6dua4eXXKUcDFk45kExALAOVcBeaDVAWACbhMCZyrY0ojPheXAXBPYSaztCpwBQ==",
    "KLUv/WAAI20DADQDAGCAQL+AgGAggIBAgCAAIGC/gCCAICAgQCBAQIC/gEAgIEBAQEBgYCC/gGBAIGBgQGCAHKCwJvADIFe1sAbNM3x8D9j/impwlO/96orV4SHd+6sVqoLxKN7rt9X6UKoSTxkO8dLHNVnlOxM=",
    "KLUv/WAACBUCAALEBwngAT/Q27e2jf0nPKKNXBy6dua4eXXKUcDFk45kExALAOVcBeaDVAWACbhMCZyrY0ojPheXAXBPYSaztCpwBQ==",
    "KLUv/WAAI20DADQDAGCAQL+AgGAggIBAgCAAIGC/gCCAICAgQCBAQIC/gEAgIEBAQEBgYCC/gGBAIGBgQGCAHKCwJvADIFe1sAbNM3x8D9j/impwlO/96orV4SHd+6sVqoLxKN7rt9X6UKoSTxkO8dLHNVnlOxM=",
    "KLUv/WAACBUCAALEBwngAT/Q27a2j/1HObl1nciGFx2xycUjnQScOfTYGhALAD1dBQQGaQVgBlywDM7VgeURn4sLArqnMBNcLhW4Ag==",
    "KLUv/WAAI20DADQDACBgYL9AYIBgYCCAYEAAgIC/QIAgYIBAgIBgICC/QCBAYCBggCCAQEC/QEBgYECAgEAgHKCwJvADIFe1sAb9NXy8Dtj/impwlO/96orV4SHd+6sVqoLxKN7rt9WCoWqNpAyHeOnjmjzxnQk=",
    "KLUv/WAACI0CAALEBwngAT/Q27e2jf2bV6ccXTzpSDYnPKKNXAQcunbmGBAToFAr//TA1oSFhcZltFtoQZy4fLdQcyMZVI4YhHSpIow0hPS4JEBIGM14SbfCIw==",
    "KLUv/WAAI80DAFIECAjwAQDodXod/cDy1qQAYEyS/ejnSynqRZBq4lvhPEUIK6DwKOgDwNoCFqsBEMIHxCwoAZlCVBKtQ01Kd6izkh1VCv9Q0mzNcNVDrOTxMtTOjlQkLJ631jpQh7RwetvagNRhYJ/hVJ713wwtMgbCktx1XXb6TwQ=",
    "KLUv/WAACBUCAALEBwngAT/Y07e2jf0bufCITlxyxJM2hzm6dgacsnl1FBALAEFdBUCDVAVwAy5SBtLqkPKIpcVFAF1JmIksxgpcAQ==",
    "KLUv/WAAI2UDADQDAIAggL8gICBAIEBgIGAAQCC/IEBAQEBgYECAYEC/IGBgQGCAYGAggGC/IICAQIAgYIBAHKCwJvADIFe1sAYFNny8B6x6RzWI8r1f3bE6CeneX+1QFSNRvNdvq/2hVCVKDoR46eOaNPSdCQ==",
    "KLUv/WAACBUCAALEBwngAT/Y07e2jf0bufCITlxyxJM2hzm6dgacsnl1FBALAEFdBUCDVAVwAy5SBtLqkPKIpcVFAF1JmIksxgpcAQ==",
    "KLUv/WAAI2UDADQDAIAggL8gICBAIEBgIGAAQCC/IEBAQEBgYECAYEC/IGBgQGCAYGAggGC/IICAQIAgYIBAHKCwJvADIFe1sAYFNny8B6x6RzWI8r1f3bE6CeneX+1QFSNRvNdvq/2hVCVKDoR46eOaNPSdCQ==",
    "KLUv/WAACEUAAAgAAQD88IEQ",
    "KLUv/WAAI0UAAAgAAQD8gwdC",
    "KLUv/WAACEUAAAgAAQD88IEQ",
    "KLUv/WAAI0UAAAgAAQD8gwdC",
    "KLUv/WAACA0CAAKEBwjgATPp9HzWHyc8oo1cHLp25rh5dcpRwMWTjmQTEAsA5VwF5oNUBYAJuEwJnKtjSiM+F5cBcE9hJrO0KnAF",
    "KLUv/WAAI/0DAKQDADBAIGBAQDAQQEAgQBAAEDBgQBBAEBAQIBAgIEBgQCAQECAgICAwMBBgQDAgEDAwIDBAQCBgAAAAAB+gwCbo1gBzQZNlDIVAFavj67tWqFwH9GdFangg3NrXK1aHJ+nYvlox6hgP8X4freqGm/5kDQLTGi38RpNkr4SVL2g=",
    "KLUv/WAACHUCAKQDICAgv0AgQL9gIGC/gCCAv0BAv0BAYL9gQIC/gEAgYGC/QGCAv2BgIL+AYECAgL9AgCC/YIBAv4CAYAUAfQ+uH3CAKg9Q5QGq+KBzCQ==",
    "KLUv/WAAI90CACQDICAgvyAgIL9AIEBgIGCAIIBAQEBAYGBAgIBAIGBgQGCAYGAggGBAgIBAgCBggECAgGAUoIAC03sGcC/XDPw9YM8XvQgutn/RK9Fh2y+1SBxgq9dQyG60NgU=",
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqgQmUaVUABQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+jQQfGg6NH3ACmLLKByg=",
    "KLUv/WAACMUAACAA/wD/BoBwPhnNyIreiCnQRICCBJQf1A==",
    "KLUv/WAAI2UBAGgA/wAA/wAA/wAA/wAAC6BA5gOAmTu5g4/cQ1f+Lx2lBwqeNhTNV2ogjF7z",
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqgQmUaVUABQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+jQQfGg6NH3ACmLLKByg=",
    "KLUv/WAACK0AABgA/wAFgJA+5aDC4BiqgQmUaVUABQ==",
    "KLUv/WAAI7UAABgA/wAFgJA+jQQfGg6NH3ACmLLKByg=",
    "KLUv/WAACBUEACIFCQngAT/Q27a2jf2xluzaxauYRDFS4nY9vjgJM1RxhxkPLTLRQyqgEAfZMwqAVjBRwQYFpGqN50LDvsUv/YQMHjte3Edxgo4TMXTksVPzRzpnpJxAqJz7aZRciqEg9cvBS07sPaUlIJCcLh7nkQuUoo9PiL7ol+vJAyXkL5xWpWA=",
    "KLUv/WAAI/UHAOKECAngAT9Y07e2jf2m0uob2i/yJ8mTzFEC4Yn2TgmzoqHlsYFpoJCxUQRwzgQSmc0BSUDVqoO7P+z8lu7cFtwzBLoh0ltAwJ0x/OPU0OkmdOXqxvlJixsidYtwc5yf+GyDMJ2dgJdwnEHTHIq0KeGWmnbV3wIuDpvOLoY0ZwCyQ6c/DSzu6agKdNj0LdzpFu4/QHOvppx/nRyMUrnd8gxg2mV+3xDpJji3t7GF82njLjPnhkhvEdoc/CVsww2rP7OiIpiGb4Z4C+77vObEfa6S9G1Acdvsmm3BYnExfftSJ2t7W06G4KRTXT1iJes7JfE2M3zZ2JoiGXhW+fMH",
    "KLUv/WAACBUCACLEBwjwAQDqdXod/Zqnli5ltWzjSY7TttOZb1kRnlztSAgMABnNyAWuBV4RH7E0QMGNAUHaGxB014AuEi9vgvKDKw==",
    "KLUv/WAAIz0FALQDAGBgIL+AYEC/ACBgYEBggL8AYIBAv4CAYCCAgECAIL9gYGAgYL+AIIAgICBAgCBAgEAgIEBAv0BAYAA1qHA1jhhgFgWUGAYRsEQhF5oQA5H8/9fpOOTyZBtF/X4KKNqwFeQwfiFj4I/8tnkg0IFmgqFEbz73f7mNDUcA598WGOJ/tYAN3TDH0Y/fbrcBw/N2f/mG2KaJA+hWbiI/WWDWC9iEUV0d",
    "KLUv/WAACBUCAALEBwngAT/Q27a3jf2nh1k7nvAiR7SxecrVUcARNznpEhALAOVcBeaDVAVABLhgGZyrA8sjPhcXBHRPYSa4tCpwBQ==",
    "KLUv/WAAI20DADQDAECAIL8ggICAgGBggEAAIEC/ICAggCCAYCBgQGC/IEBAgEAgYECAYIC/IGBggGBAYGAgHKCwJvADIFe1sAaNNHy8Dtj/impwlO/96orV4SHd+6sVqoLxKN7rt9X6UKoSTxkO8dLHNVnlOxM=",
    "KLUv/WAACBUCAFIECAjwAQDq9Tod/VjpTEu9CE/Z5ZiVYMk3V0/E0db23GYIC6BAZv57QHJiHuVQwXyQamaC6AQgOgFEOjEF06puCA==",
    "KLUv/WAAIzUDAKQCAIBAIL8ggIBgYEAAIEBAvyAggIBgYEBAYL8gQIAgYIBgQIC/IGCAQGAgHKCwRocDIFe1sAaNNHy9Dti/impwFB6ev1axKjyJxmdfVKgKxqNwfOPbFX0oFYmnDAfhyMyLWOU7Ew==",
]

private let clipOwnershipReferences: [String] = [
    "KLUv/WAACBUCAALEBwngAT/Y07e2jf0bufCITlxyxJM2hzm6dgacsnl1FBALAEFdBUCDVAWwAC5dAtLq6NKIpcWlAVxJmEkvxgpcAQ==",
    "KLUv/WAAI2UDADQDAIAggL8gICBAIEBgIGAAQCC/IEBAQEBgYECAYEC/IGBgQGCAYGAggGC/IICAQIAgYIBAHKCwJvADIFe1sAZFNXx8DNj/jmoQ5Xu/umN1EtK9v9qhKkaieK/fVvtDqUqUHAjx0sc1aeg7Ew==",
    "KLUv/WAACBUCAALEBwngAT/Y07e2jf0bufCITlxyxJM2hzm6dgacsnl1FBALAOFcBaCDVAWwAC5dAtLq6NKIpcWlAVxJmEkvxgpcAQ==",
    "KLUv/WAAI2UDADQDAIAggL8gICBAIEBgIGAAQCC/IEBAQEBgYECAYEC/IGBgQGCAYGAggGC/IICAQIAgYIBAHKCwJvADIFe1sAaFNHw8Ddj/jWoU5Xu/emN1FtK9v7qhKsaieK/fVvtDqWo8HQrx0sc1aeg7Ew==",
    "KLUv/WAACO0CABKECAvgAT9YGTx4eNHaD2fa5c21lZ6y5NGLVnLiZqljVp8LCAgVoEAv/3iwUjTBwjrBPkc950gbJJQfu5P7R5PJoGp4WlpIFU1LPrV77BxTWhmRqu/0DHISAHp11g==",
    "KLUv/WAAI70EAAIFCgvgAT/YGz19etdeD6qqqmqml23QwqUp0hAtUpIMZ6GV88NeGIZhGAY2oMBW4ANAi2mxMgaE4he46wYnVUeCWDcIFV7pg1p3VR1SBibXgFR2qC69k9UfStI7Sm0gklzoviY8hYThTpRQvtPX9c5w1Q0Eshu9YxUMdwxJ5UgUHGy4voZEPYFKpYNFb4ChyaBRB8DBdzk=",
    "KLUv/WAACK0AABgA/wAFgJA+aaBi4Bg+gBGgYVSAAg==",
    "KLUv/WAAI7UAABgA/wAFgJA+1cGPMQ5NDxwIoJLyAxQ=",
    "KLUv/WAACBUCAALEBwngAT/Y07e2jf0bufCITlxyxJM2hzm6dgacsnl1FBALAEFdBUCDVAWwAC5dAtLq6NKIpcWlAVxJmEkvxgpcAQ==",
    "KLUv/WAAI2UDADQDAIAggL8gICBAIEBgIGAAQCC/IEBAQEBgYECAYEC/IGBgQGCAYGAggGC/IICAQIAgYIBAHKCwJvADIFe1sAZFNXx8DNj/jmoQ5Xu/umN1EtK9v9qhKkaieK/fVvtDqUqUHAjx0sc1aeg7Ew==",
    "KLUv/WAACEUAAAgAAQD88IEQ",
    "KLUv/WAAI0UAAAgAAQD8gwdC",
    "KLUv/WAACEUAAAgAAQD88IEQ",
    "KLUv/WAAI0UAAAgAAQD8gwdC",
    "KLUv/WAACD0EAPJHFRXAAQBzOCzE+/JYU1asR3dIuqRpJh4zMzMzYyBiCDQMImEQRANAQHDTN9rLnuSVutmv7XRv84rymk+z23ozHinO+q7d2re8ImVu+ooqjhS5qrpSZQISIFBq2haLARm/WwGHrISJMoMIWGBcSDGtMC6EGCvcXGg0sdEK4BiMpI2QxVjdKw==",
    "KLUv/WAAI2UEAPKFCwzQAQAoggig2eg0+wEe2U/8k3szaFNsrDQtGdZkxLf0b/ApLrWrYQ5EwphEZxAqoOAmaHE1sMCCstBaAEFAyeHA2XdQFj+19xrggFZuSj1DBeVmWNUY/izET1frzRD1EPoYyq5m683Q6gH0MEpcfe352PQY+gzEz1b7hxCXpgbRwyjxldvFof9W",
]
