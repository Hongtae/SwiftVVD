import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextGradientDegenerateTests: XCTestCase {
    func testOriginalDegenerateGradientPixelsAndReplay() throws {
        let device = try XCTUnwrap(makeGraphicsTestDeviceContext())
        var retainedDeviceResources: AnyObject?
        let output = ProcessInfo.processInfo.environment["VUI_GRADIENT_DEGENERATE_CAPTURE_DIRECTORY"]
        let selected = ProcessInfo.processInfo.environment["VUI_GRADIENT_DEGENERATE_SCENE"].flatMap(Int.init)
        for scene in selected.map({ [$0] }) ?? Array(0..<348) {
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
                    let done = expectation(description: "gradient boundary readback")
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

    private func drawOriginal(_ context: inout GraphicsContext, scene: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                     with: .color(VUI.Color(.sRGB, red: 0.15, green: 0.4, blue: 0.7)),
                     style: FillStyle(antialiased: false))
        let antialiased = scene % 2 != 0
        let geometry = scene / 2 % 3
        let profile = scene / 6 % 6
        let options: GraphicsContext.GradientOptions = [[], .mirror, .repeat, .linearColor][scene / 36]
        context.blendMode = .normal
        context.opacity = 0.5
        let path: Path
        switch geometry {
        case 0:
            path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
                        cornerRadii: RectangleCornerRadii(topLeading: 1.25, bottomLeading: 7.5,
                                                         bottomTrailing: 3, topTrailing: 8.75),
                        style: .continuous)
        case 1:
            path = Path(roundedRect: CGRect(x: -4, y: -8, width: 80, height: 64),
                        cornerRadius: 31, style: .continuous)
        default:
            path = Path { value in
                value.addRect(CGRect(x: 3.25, y: 4.5, width: 15.5, height: 18.25))
                value.addRect(CGRect(x: 12.5, y: 10.75, width: 15.25, height: 16.5))
            }
        }
        let red = VUI.Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.37)
        let blue = VUI.Color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.28)
        let stops: [Gradient.Stop]
        switch profile {
        case 0: stops = []
        case 1: stops = [.init(color: red, location: 0.4)]
        case 2: stops = [.init(color: red, location: 0.4), .init(color: blue, location: 0.4)]
        case 3: stops = [.init(color: red, location: 0.85), .init(color: blue, location: 0.15)]
        default: stops = [.init(color: red, location: 0.15), .init(color: blue, location: 0.85)]
        }
        let start = profile >= 4 ? CGPoint(x: 12, y: 12) : CGPoint(x: 10, y: 8)
        let end = profile == 4 ? start : profile == 5 ? CGPoint(x: 12.00000001, y: 12) : CGPoint(x: 19, y: 21)
        let shading = GraphicsContext.Shading.linearGradient(Gradient(stops: stops),
            startPoint: start, endPoint: end, options: options)
        context.fill(path, with: shading,
                     style: FillStyle(eoFill: geometry == 2, antialiased: antialiased))
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) {
        if scene < 144 { drawOriginal(&context, scene: scene) }
        else if scene < 156 { drawConstantColor(&context, scene: scene - 144) }
        else { drawExtra(&context, scene: scene - 156) }
    }

    private func drawConstantColor(_ context: inout GraphicsContext, scene: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                     with: .color(VUI.Color(.sRGB, red: 0.15, green: 0.4, blue: 0.7)),
                     style: FillStyle(antialiased: false))
        switch scene / 4 {
        case 0: context.translateBy(x: 0.5, y: 0.25)
        case 1: context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 31, ty: 0))
        default: context.concatenate(CGAffineTransform(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 4, ty: 1))
        }
        context.opacity = 0.5
        let path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
                        cornerRadii: RectangleCornerRadii(topLeading: 1.25, bottomLeading: 7.5,
                                                         bottomTrailing: 3, topTrailing: 8.75),
                        style: .continuous)
        let color = VUI.Color(.sRGB, red: 0.25, green: 0.4, blue: 0.7, opacity: 0.37)
        var shading = GraphicsContext.Shading.linearGradient(
            Gradient(stops: [.init(color: color, location: 0.4)]),
            startPoint: CGPoint(x: 10, y: 8), endPoint: CGPoint(x: 19, y: 21))
        if scene / 2 % 2 != 0 { shading = context.resolve(shading) }
        context.fill(path, with: shading, style: FillStyle(antialiased: scene % 2 != 0))
    }

    private func drawExtra(_ context: inout GraphicsContext, scene: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                     with: .color(VUI.Color(.sRGB, red: 0.15, green: 0.4, blue: 0.7)),
                     style: FillStyle(antialiased: false))
        context.opacity = 0.5
        let single = Gradient(stops: [
            .init(color: VUI.Color(.sRGB, red: 0.25, green: 0.4, blue: 0.7, opacity: 0.37),
                  location: 0.4)])
        if scene >= 180 {
            let index = scene - 180
            let shading: GraphicsContext.Shading = index / 6 == 0
                ? .radialGradient(single, center: CGPoint(x: 14, y: 15), startRadius: 4, endRadius: 9)
                : .conicGradient(single, center: CGPoint(x: 14, y: 15), angle: .degrees(-43))
            let path: Path
            switch index / 2 % 3 {
            case 0:
                path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
                            cornerRadii: RectangleCornerRadii(topLeading: 1.25, bottomLeading: 7.5,
                                                             bottomTrailing: 3, topTrailing: 8.75),
                            style: .continuous)
            case 1:
                path = Path(roundedRect: CGRect(x: -4, y: -8, width: 80, height: 64),
                            cornerRadius: 31, style: .continuous)
            default:
                path = Path { value in
                    value.addRect(CGRect(x: 3.25, y: 4.5, width: 15.5, height: 18.25))
                    value.addRect(CGRect(x: 12.5, y: 10.75, width: 15.25, height: 16.5))
                }
            }
            context.fill(path, with: shading,
                         style: FillStyle(eoFill: index / 2 % 3 == 2, antialiased: index % 2 != 0))
            return
        }
        let resolved = scene % 2 != 0
        let clip = scene / 2 % 3
        let width: CGFloat = scene / 6 % 2 == 0 ? 0.5 : 4
        let cap: CGLineCap = [.butt, .round, .square][scene / 12 % 3]
        let profile = scene / 36
        if clip == 1 {
            context.clip(to: Path(CGRect(x: 8.25, y: 7.5, width: 15.5, height: 16.25)))
        } else if clip == 2 {
            context.clip(to: Path(ellipseIn: CGRect(x: 3.5, y: 4.25, width: 24, height: 24)))
        }
        var shading: GraphicsContext.Shading
        switch profile {
        case 0:
            shading = .linearGradient(single, startPoint: CGPoint(x: 10, y: 8),
                                      endPoint: CGPoint(x: 19, y: 21))
        case 1:
            shading = .radialGradient(single, center: CGPoint(x: 14, y: 15), startRadius: 4, endRadius: 9)
        case 2:
            shading = .conicGradient(single, center: CGPoint(x: 14, y: 15), angle: .degrees(-43))
        default:
            let gradient = Gradient(stops: [
                .init(color: VUI.Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.37), location: 0.15),
                .init(color: VUI.Color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.28), location: 0.85)])
            shading = .linearGradient(gradient, startPoint: CGPoint(x: 12, y: 12),
                                      endPoint: CGPoint(x: profile == 3 ? 12 : 12.00000001, y: 12),
                                      options: .repeat)
        }
        if resolved { shading = context.resolve(shading) }
        let path = Path { value in
            value.move(to: CGPoint(x: 4.25, y: 7.75))
            value.addLine(to: CGPoint(x: 27.25, y: 23.75))
        }
        context.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: cap))
    }

    private func decode(_ value: String) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: value))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
            throw NSError(domain: "GradientDegenerateReference", code: 1)
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 4096)
        return Array(data)
    }

    private let references = [
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD80BAFAmZrP/TlOSTlOSEKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADy0HAKQHJmaz/yxjrv85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MmGpSFaXPFugPVugNV+nJ2ayLmKsOV2kQFqeQ1ibR1aYRleZPVugM2CoKGWy/0xUlDhepEFZnUtVlU1Uk/8wYasyYKlFV5lHV5guYq0uoNAiTS1N4BJJ0LYBFYiKge9l3Uu2fnzahGX2TFh7la3xBqyTXBAJQGtBT+VAUsRDTTQpTZom6QYTEw4+ufhTeMmhhWrSurRmGnFKzMlWVko4ZyrOnfCB8eFBZyo7pZ9RXLYmPBVQiR8=",
        "KLUv/WAAD00BAIAmZrP/TlOSTlOSTlOSTlOSCICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD60CAKQCJmaz/zVfp/9NVJP/TlOSUzJgqS5irf9LVZUoZbH/RleZPVugMWGqRleYEaDwJsil5gB1cQd2nIP9Txp+p629aayxqSh/J/ar9+Bkrfgp1kwJqSg=",
        "KLUv/WAADyUBADgmZrP/TlOSCIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD7UDAMQCJmaz/zVfp/86XaJEWJr/TlOSSVWWMGGrLmKtPVugOF6kK2SvJmaz/yZms/8coHATWwNwzkQmJukG3stqEMQ9A4zmgVSLHfhqOMVOf9ffQ48sjQZ52A7Hsv+ht2bvpPOONac1W8xARcvzp5+LH2vTmQqo3g4=",
        "KLUv/WAAD60CAFAmZrP/TlOSIVi+K6Dg1QBQNbMlFUBl4HtfxYW0niBiRWkgbkl0knilRZJA4pRTqRilTkuIMR06EulAqcMYPd3FyxxLSx7rQWkNHUnsszRBSgVU6Ac=",
        "KLUv/WAAD90HAOQHJmaz/yxjrv85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MmGpSFaXPFugI165IVi+JGG3Ilq8JWO1JF+4I126Ily7R1aYW7xGV5k9W6AzYKgoZbL/TFSUJGC4I165XLpZvb3/JWK2ZbT/JGK2Ilu7I126PaAAg1GAaQLQlBK0aQAViIqB73n9U1qupOmWy+TBCazAgWxnSV0Q6aI7msB54NIgtoJqWuDCNDyNPmlxPWAyxQyWzgfHLyQCCodnvNDwcLQURqCYSmEPPz5ZgF9NpviHF54tlkqH40x4bBx54JmUT+knEtYtEE8FVOIH",
        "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",
        "KLUv/WAAD2UCABQCJmaz/yRht/8hWL69JGK2JWO1/yFZZbT/Ilu8I165JWK2ECDQ2uI2dhw97H0hnQKRMVJAZIwUACkyBSBlSIFFRg4ovX8dAqmBLCI=",
        "KLUv/WAADyUBADgmZrP/IVi+CIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD60DAKQCJmaz/yRht/8jX7giW7v/IVi+WbwlYrZjtSNeuSRguCVktCZms/8mZrP/HKBww8wacM5EJibpBt7LahDEfQaY5oFUFhv42nCKnX7X34cf2RoN8mAdGsv+Q9+ajU4K5dZzbs0eM1DRgvzJz+XHmnTKAqq3Aw==",
        "KLUv/WAAD80BAFAmZrP/IVi+IVi+EKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADyUGACIGFx/AJQHAj9BO8kuZkkzT/8htuZNMUsqdUpq/9vR9Oh0trumqVA7rYxQwK6HhmCDoMS/EWWlVo3YlMziwsGv6mBfiNEk5/FX5eAgAvisTBN01/WP+MwyLc0fQGwooK6CwiJha0AAADREbGRVMxcD3UrVXt/r/aQuf6ZiAMWEtmASpJKkFN3r4LGg6GDizspUKqKf11PbUNPfRHLKn6Sldmoa0DW/mydZM2kn/80Oe1LQeWZM/yOl0p/SzdMvwSQVU5wc=",
        "KLUv/WAAD00BAIAmZrP/IVi+IVi+IVi+IVi+CICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD2UCABQCJmaz/yRht/8hWL69JGK2JWO1/yFZZbT/Ilu8I165JWK2ECDQ2uI2dhw97H0hnQKRMVJAZIwUACkyBSBlSIFFRg4ovX8dAqmBLCI=",
        "KLUv/WAADyUBADgmZrP/IVi+CIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD60DAKQCJmaz/yRht/8jX7giW7v/IVi+WbwlYrZjtSNeuSRguCVktCZms/8mZrP/HKBww8wacM5EJibpBt7LahDEfQaY5oFUFhv42nCKnX7X34cf2RoN8mAdGsv+Q9+ajU4K5dZzbs0eM1DRgvzJz+XHmnTKAqq3Aw==",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD80BAFAmZrP/TlOSTlOSEKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADy0HAKQHJmaz/yxjrv85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MmGpSFaXPFugPVugNV+nJ2ayLmKsOV2kQFqeQ1ibR1aYRleZPVugM2CoKGWy/0xUlDhepEFZnUtVlU1Uk/8wYasyYKlFV5lHV5guYq0uoNAiTS1N4BJJ0LYBFYiKge9l3Uu2fnzahGX2TFh7la3xBqyTXBAJQGtBT+VAUsRDTTQpTZom6QYTEw4+ufhTeMmhhWrSurRmGnFKzMlWVko4ZyrOnfCB8eFBZyo7pZ9RXLYmPBVQiR8=",
        "KLUv/WAAD00BAIAmZrP/TlOSTlOSTlOSTlOSCICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD60CAKQCJmaz/zVfp/9NVJP/TlOSUzJgqS5irf9LVZUoZbH/RleZPVugMWGqRleYEaDwJsil5gB1cQd2nIP9Txp+p629aayxqSh/J/ar9+Bkrfgp1kwJqSg=",
        "KLUv/WAADyUBADgmZrP/TlOSCIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD7UDAMQCJmaz/zVfp/86XaJEWJr/TlOSSVWWMGGrLmKtPVugOF6kK2SvJmaz/yZms/8coHATWwNwzkQmJukG3stqEMQ9A4zmgVSLHfhqOMVOf9ffQ48sjQZ52A7Hsv+ht2bvpPOONac1W8xARcvzp5+LH2vTmQqo3g4=",
        "KLUv/WAAD90CAIgmZrP/IVi+/05TkiFYviZmsymg0GsUYC2z5RWgMvC9rHiBop7qlTpA9ya7n9g/cd5UjlLnJExMcy5h3uQwpzAHpxA2Rrp3ThNYWopYD0j10GhinyVVnr6Aavw=",
        "KLUv/WAAD90HAOQHJmaz/yVktf85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MmGpSFaXPFugI165IVi+JGG3Ilq8JWO1JF+4I126Ily7R1aYW7xGV5k9W6AzYKgoZbL/TFSUJGC4I165XLpZvb3/JWK2ZbT/JGK2Ilu7JWO1PagAg1GAaQLQlBK0aQARIBxBJHwiPCLcFYkEEwiZsDUViMrA97z2kmurMN25TFpwAuEB1Vl6F5jGuk8QD9zB2KsuKjQNdFrrAWHeDJY++FwYgjho0ydAWzjFlOx53Jlfkemfhb3DUq84FNoSeeAnZZJ+omId6FMBlfgB",
        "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",
        "KLUv/WAAD00BAIAmZrP/TlOSTlOSTlOSTlOSCICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD40CAJQCJmaz/zVfp/9NVJP/TlOSMmCpLmKt/0tVlShlsf9GV5k9W6AxYapGV5gQoBCjXGoOELvZdtTJVtJEmmkgTWlACKlEGFIdcpBI/UuhTQmBKA==",
        "KLUv/WAADyUBADgmZrP/TlOSCIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD7UDAMQCJmaz/zVfp/86XaJEWJr/TlOSSVWWMGGrLmKtPVugOF6lK2SvJmaz/yZms/8coHATWwNwzkQmJukG3stqEMQ9A4zmgVSLHfhqOMVOf9ffQ48sjQZ52A7Hsv+ht2bvpPOONac1W8xARcvzp5+LH2vTmQqo3g4=",
        "KLUv/WAAD80BAFAmZrP/TlOSTlOSEKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAAD20HAFQIJmaz/yxjrv85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MmGpSFaXPFugPVugNV+nJ2ayLmKsOV2kQFqeQ1ibR1aYRleZR1aXSD1boDNgqChlsv9MVJQ4XqQ+W6BBWZ1LVZVNVJP/MGGrMmCpQ1mb/0VXmUdXmC5irS6gsCDISE0TIFFJkHQVjIqB76W6l2yNME8TsXHfq2wJP2ApyQUIQUw0gfeBe67lOqXTeopgTvE6mIl+6CO47NFCtbQ2rZ0GnKrD9HY2DY47Ee9O8gA486AzWs/tZ5OW9o2nAirtAw==",
        "KLUv/WAAD00BAIAmZrP/TlOSTlOSTlOSTlOSCICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD40CAJQCJmaz/zVfp/9NVJP/TlOSMmCpLmKt/0tVlShlsf9GV5k9W6AxYapGV5gQoBCjXGoOELvZdtTJVtJEmmkgTWlACKlEGFIdcpBI/UuhTQmBKA==",
        "KLUv/WAADyUBADgmZrP/TlOSCIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD7UDAMQCJmaz/zVfp/86XaJEWJr/TlOSSVWWMGGrLmKtPVugOF6lK2SvJmaz/yZms/8coHATWwNwzkQmJukG3stqEMQ9A4zmgVSLHfhqOMVOf9ffQ48sjQZ52A7Hsv+ht2bvpPOONac1W8xARcvzp5+LH2vTmQqo3g4=",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD80BAFAmZrP/TlOSTlOSEKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADy0HAKQHJmaz/yxjrv85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MmGpSFaXPFugPVugNV+nJ2ayLmKsOV2kQFqeQ1ibR1aYRleZPVugM2CoKGWy/0xUlDhepEFZnUtVlU1Uk/8wYasyYKlFV5lHV5guYq0uoNAiTS1N4BJJ0LYBFYiKge9l3Uu2fnzahGX2TFh7la3xBqyTXBAJQGtBT+VAUsRDTTQpTZom6QYTEw4+ufhTeMmhhWrSurRmGnFKzMlWVko4ZyrOnfCB8eFBZyo7pZ9RXLYmPBVQiR8=",
        "KLUv/WAAD00BAIAmZrP/TlOSTlOSTlOSTlOSCICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD60CAKQCJmaz/zVfp/9NVJP/TlOSUzJgqS5irf9LVZUoZbH/RleZPVugMWGqRleYEaDwJsil5gB1cQd2nIP9Txp+p629aayxqSh/J/ar9+Bkrfgp1kwJqSg=",
        "KLUv/WAADyUBADgmZrP/TlOSCIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD7UDAMQCJmaz/zVfp/86XaJEWJr/TlOSSVWWMGGrLmKtPVugOF6kK2SvJmaz/yZms/8coHATWwNwzkQmJukG3stqEMQ9A4zmgVSLHfhqOMVOf9ffQ48sjQZ52A7Hsv+ht2bvpPOONac1W8xARcvzp5+LH2vTmQqo3g4=",
        "KLUv/WAAD1UDAFAmZrP/IVi+TlOSLqDwlQDgMKIaMBWIysD3qhjoIUGV6gRKj3QU/c2bOs2Mv2m1XG730p8643zpT51zDv2mvpcmGkFrMJScHfeHRv9LhpS70Abb3N8ZCkt+31HWomj/nH2SHFwyMxVQnR8=",
        "KLUv/WAAD80IAJQHJmaz/yVktf8jX7gkNl6m/zNgqP8uYq3/KWWxIly7/yFYvk5Tkk1Tk/9EWJr/MmGpWrw8W6AjXrkkYbclY7VIVpcjXbpHVphbvEZXmUJZnD1boChlsv9MVJQkYLhBWZ1ZvU1Uk/8wYatltP8kYrb/Ilu7R1eY/0Bank2gMEEOqUkCkBZEqGkDFYjKwPd61Way8u+7AU+Hs4xsYSLQTRURvua90BxACPK4XwMyV/i1gW5qLCyEOFWoD+cA5oVA/Rl9NqCCXAHgKODVkwTfg3Qqd1ArKHj+jwDoigDlfl8aosD1PwIgqwHm6D7SG6DIfyEqwDpNADr2R7Imsj2MyC8RzsfRVHBl12d84NkPcM/2E4kHvE8qoKI+",
        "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",
        "KLUv/WAAD00BAIAmZrP/IVi+IVi+IVi+IVi+CICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD2UCABQCJmaz/yRht/8hWL69JGK2JWO1/yFZZbT/Ilu8I165JWK2ECDQ2uI2dhw97H0hnQKRMVJAZIwUACkyBSBlSIFFRg4ovX8dAqmBLCI=",
        "KLUv/WAADyUBADgmZrP/IVi+CIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD60DAKQCJmaz/yRht/8jX7giW7v/IVi+WbwlYrZjtSNeuSRguCVktCZms/8mZrP/HKBww8wacM5EJibpBt7LahDEfQaY5oFUFhv42nCKnX7X34cf2RoN8mAdGsv+Q9+ajU4K5dZzbs0eM1DRgvzJz+XHmnTKAqq3Aw==",
        "KLUv/WAAD80BAFAmZrP/IVi+IVi+EKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADyUGACIGFx/AJQHAj9BO8kuZkkzT/8htuZNMUsqdUpq/9vR9Oh0trumqVA7rYxQwK6HhmCDoMS/EWWlVo3YlMziwsGv6mBfiNEk5/FX5eAgAvisTBN01/WP+MwyLc0fQGwooK6CwiJha0AAADREbGRVMxcD3UrVXt/r/aQuf6ZiAMWEtmASpJKkFN3r4LGg6GDizspUKqKf11PbUNPfRHLKn6Sldmoa0DW/mydZM2kn/80Oe1LQeWZM/yOl0p/SzdMvwSQVU5wc=",
        "KLUv/WAAD00BAIAmZrP/IVi+IVi+IVi+IVi+CICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD2UCABQCJmaz/yRht/8hWL69JGK2JWO1/yFZZbT/Ilu8I165JWK2ECDQ2uI2dhw97H0hnQKRMVJAZIwUACkyBSBlSIFFRg4ovX8dAqmBLCI=",
        "KLUv/WAADyUBADgmZrP/IVi+CIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD60DAKQCJmaz/yRht/8jX7giW7v/IVi+WbwlYrZjtSNeuSRguCVktCZms/8mZrP/HKBww8wacM5EJibpBt7LahDEfQaY5oFUFhv42nCKnX7X34cf2RoN8mAdGsv+Q9+ajU4K5dZzbs0eM1DRgvzJz+XHmnTKAqq3Aw==",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD10AACAmZrP/AQD5518i",
        "KLUv/WAAD80BAFAmZrP/TlOSTlOSEKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADy0HAKQHJmaz/yxjrv85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MmGpSFaXPFugPVugNV+nJ2ayLmKsOV2kQFqeQ1ibR1aYRleZPVugM2CoKGWy/0xUlDhepEFZnUtVlU1Uk/8wYasyYKlFV5lHV5guYq0uoNAiTS1N4BJJ0LYBFYiKge9l3Uu2fnzahGX2TFh7la3xBqyTXBAJQGtBT+VAUsRDTTQpTZom6QYTEw4+ufhTeMmhhWrSurRmGnFKzMlWVko4ZyrOnfCB8eFBZyo7pZ9RXLYmPBVQiR8=",
        "KLUv/WAAD00BAIAmZrP/TlOSTlOSTlOSTlOSCICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD60CAKQCJmaz/zVfp/9NVJP/TlOSUzJgqS5irf9LVZUoZbH/RleZPVugMWGqRleYEaDwJsil5gB1cQd2nIP9Txp+p629aayxqSh/J/ar9+Bkrfgp1kwJqSg=",
        "KLUv/WAADyUBADgmZrP/TlOSCIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD7UDAMQCJmaz/zVfp/86XaJEWJr/TlOSSVWWMGGrLmKtPVugOF6kK2SvJmaz/yZms/8coHATWwNwzkQmJukG3stqEMQ9A4zmgVSLHfhqOMVOf9ffQ48sjQZ52A7Hsv+ht2bvpPOONac1W8xARcvzp5+LH2vTmQqo3g4=",
        "KLUv/WAAD60CAFAmZrP/TlOSIVi+K6Dg1QBQNbMlFUBl4HtfxYW0niBiRWkgbkl0knilRZJA4pRTqRilTkuIMR06EulAqcMYPd3FyxxLSx7rQWkNHUnsszRBSgVU6Ac=",
        "KLUv/WAAD90HAOQHJmaz/yxjrv85XaP/Ol2iNl6m/zNgqP8uYq3/KWWxQlmc/05Tkk1Tk/9EWJr/MWGpSFaXPFugI165IVi+JGG3Ilq8JWO1JF+4I126Ily7R1aYW7xGV5k9W6AzYKgoZbL/TFSUJGC4I165XLpZvb3/JWK2ZbT/JGK2Ilu7I126PaAAg1GAaQLQlBK0aQAViIqB73n9U1qupOmWy+TBCazAgWxnSV0Q6aI7msB54NIgtoJqWuDCNDyNPmlxPWAyxQyWzgfHLyQCCodnvNDwcLQURqCYSmEPPz5ZgF9NpviHF54tlkqH40x4bBx54JmUT+knEtYtEE8FVOIH",
        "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",
        "KLUv/WAAD80BAFAmZrP/IVi+IVi+EKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADyUGACIGFx/AJQHAj9BO8kuZkkzT/8htuZNMUsqdUpq/9vR9Oh0trumqVA7rYxQwK6HhmCDoMS/EWWlVo3YlMziwsGv6mBfiNEk5/FX5eAgAvisTBN01/WP+MwyLc0fQGwooK6CwiJha0AAADREbGRVMxcD3UrVXt/r/aQuf6ZiAMWEtmASpJKkFN3r4LGg6GDizspUKqKf11PbUNPfRHLKn6Sldmoa0DW/mydZM2kn/80Oe1LQeWZM/yOl0p/SzdMvwSQVU5wc=",
        "KLUv/WAAD00BAIAmZrP/IVi+IVi+IVi+IVi+CICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD2UCABQCJmaz/yRht/8hWL69JGK2JWO1/yFZZbT/Ilu8I165JWK2ECDQ2uI2dhw97H0hnQKRMVJAZIwUACkyBSBlSIFFRg4ovX8dAqmBLCI=",
        "KLUv/WAADyUBADgmZrP/IVi+CIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD60DAKQCJmaz/yRht/8jX7giW7v/IVi+WbwlYrZjtSNeuSRguCVktCZms/8mZrP/HKBww8wacM5EJibpBt7LahDEfQaY5oFUFhv42nCKnX7X34cf2RoN8mAdGsv+Q9+ajU4K5dZzbs0eM1DRgvzJz+XHmnTKAqq3Aw==",
        "KLUv/WAAD80BAFAmZrP/IVi+IVi+EKCwUwcQK3dpBxW8MvA9VqpJQB3CEXAo1aR/oD/V+ZOHdrDpYdTPEnOpC6hgCg==",
        "KLUv/WAADyUGACIGFx/AJQHAj9BO8kuZkkzT/8htuZNMUsqdUpq/9vR9Oh0trumqVA7rYxQwK6HhmCDoMS/EWWlVo3YlMziwsGv6mBfiNEk5/FX5eAgAvisTBN01/WP+MwyLc0fQGwooK6CwiJha0AAADREbGRVMxcD3UrVXt/r/aQuf6ZiAMWEtmASpJKkFN3r4LGg6GDizspUKqKf11PbUNPfRHLKn6Sldmoa0DW/mydZM2kn/80Oe1LQeWZM/yOl0p/SzdMvwSQVU5wc=",
        "KLUv/WAAD00BAIAmZrP/IVi+IVi+IVi+IVi+CICgIn12db4+eAl4aZDSkKL/kC4gFXJl",
        "KLUv/WAAD2UCABQCJmaz/yRht/8hWL69JGK2JWO1/yFZZbT/Ilu8I165JWK2ECDQ2uI2dhw97H0hnQKRMVJAZIwUACkyBSBlSIFFRg4ovX8dAqmBLCI=",
        "KLUv/WAADyUBADgmZrP/IVi+CIBwkx1NQBXiJFBJbsA/IFsOrNLTnA+QUEB1SQ==",
        "KLUv/WAAD60DAKQCJmaz/yRht/8jX7giW7v/IVi+WbwlYrZjtSNeuSRguCVktCZms/8mZrP/HKBww8wacM5EJibpBt7LahDEfQaY5oFUFhv42nCKnX7X34cf2RoN8mAdGsv+Q9+ajU4K5dZzbs0eM1DRgvzJz+XHmnTKAqq3Aw==",
        "KLUv/WAADx0CAIAmZrP/KyYrKysrJiYmJisrE6CQeg1ALbPVBpWgMtjiKjIuNBmNUMAoAEwRcJBKegWgCkD9p0wIHpgENElAogSqKgM=",
        "KLUv/WAAD20DAFQCJmaz/ycmJ2az/ysqZrP/KWaz/ycpKiknKSorJyYqKScqKCoqJx6ggHhpDlAtI9YGCUAFYXypyv9PF0TTxSX1QA4xiBSnmgJ5yqUAqiQKAJVP89OctDtuEg5nQqc7YUf54JR4wigzawPV2AE=",
        "KLUv/WAADx0CAIAmZrP/KyYrKysrJiYmJisrE6CQeg1ALbPVBpWgMtjiKjIuNBmNUMAoAEwRcJBKegWgCkD9p0wIHpgENElAogSqKgM=",
        "KLUv/WAAD20DAFQCJmaz/ycmJ2az/ysqZrP/KWaz/ycpKiknKSorJyYqKScqKCoqJx6ggHhpDlAtI9YGCUAFYXypyv9PF0TTxSX1QA4xiBSnmgJ5yqUAqiQKAJVP89OctDtuEg5nQqc7YUf54JR4wigzawPV2AE=",
        "KLUv/WAAD50BAFgmZrP/KyYrKyYmJg2gsHgdMC1D5gH9UKFekXp3tpSeikdB0j/8wCj6OweaTlLSUipLAQ==",
        "KLUv/WAADyUDAOgmZrP/J2az/ykqJygrKCkoKicpKicmKicpKiopJx2ggHo58DBDUtAB/aisUxR1d9swp9E5lyaNBre0/4XtQRqTcmk85VJIV3wUKhMulr6eQDc4IM2LkbLOEl1cX6KBuSmVymQ=",
        "KLUv/WAAD50BAFgmZrP/KyYrKyYmJg2gsHgdMC1D5gH9UKFekXp3tpSeikdB0j/8wCj6OweaTlLSUipLAQ==",
        "KLUv/WAADyUDAOgmZrP/J2az/ykqJygrKCkoKicpKicmKicpKiopJx2ggHo58DBDUtAB/aisUxR1d9swp9E5lyaNBre0/4XtQRqTcmk85VJIV3wUKhMulr6eQDc4IM2LkbLOEl1cX6KBuSmVymQ=",
        "KLUv/WAAD+0BAGgmZrP/KyYrKysmJiYmFaAQXw2ArVsOJaEC4ViVIMdsqqBJCqDSUBKp0EgVoniUoDth5xqkJsP0bjVQIRk=",
        "KLUv/WAAD2UEAHQCJmaz/ylms/8rZrP/Kihms/8nKyYoKiknKSorKScmKSgqKShms/8pKKAAXbEEoM4EEADVDKlABdKwuh6ym3n/c6da8fgS6eGmyAkHFFo9MPmK/2caD5CKk/4zpUThQadxWJ5iUEKHcoqD2im/JP5A5bwlLoqW0DcY9Ia7H/x0t/tVm+akt3wjlfgB",
        "KLUv/WAAD+0BAGgmZrP/KyYrKysmJiYmFaAQXw2ArVsOJaEC4ViVIMdsqqBJCqDSUBKp0EgVoniUoDth5xqkJsP0bjVQIRk=",
        "KLUv/WAAD2UEAHQCJmaz/ylms/8rZrP/Kihms/8nKyYoKiknKSorKScmKSgqKShms/8pKKAAXbEEoM4EEADVDKlABdKwuh6ym3n/c6da8fgS6eGmyAkHFFo9MPmK/2caD5CKk/4zpUThQadxWJ5iUEKHcoqD2im/JP5A5bwlLoqW0DcY9Ia7H/x0t/tVm+akt3wjlfgB",
        "KLUv/WAAD20BADgmZrP/KysmCoAwtw4Bl2r8PlgpuVpUEoAq4JOoKx9WBbAwSufGLy9FYtVNAQ==",
        "KLUv/WAAD20BADgmZrP/KysmCoAwtw4Bl2r8PlgpuVpUEoAq4JOoKx9WBbAwSufGLy9FYtVNAQ==",
        "KLUv/WAAD6UBAJAmZrP/JyYnZrP/KCgoJyZms/8LABx9C74AFhiBArcFBlCP4GEpBtf2g0mVgsSAKzLyXyI=",
        "KLUv/WAAD6UBAJAmZrP/JyYnZrP/KCgoJyZms/8LABx9C74AFhiBArcFBlCP4GEpBtf2g0mVgsSAKzLyXyI=",
        "KLUv/WAAD50BAEgmZrP/JygnKCcMgABfHQFAoeBs8J8AlASgKlwtVAygTnhYKgBQF/YCHAw13yCnjMB/ZQ==",
        "KLUv/WAAD50BAEgmZrP/JygnKCcMgABfHQFAoeBs8J8AlASgKlwtVAygTnhYKgBQF/YCHAw13yCnjMB/ZQ==",
        "KLUv/WAAD8UBAEgmZrP/KysrJiYOgDC7BgGXgrhGWPnXgCnTTVOBOtMnqTB4WJXmpr8QXXwqD0zqvvFFkXpD1ZUB",
        "KLUv/WAAD8UBAEgmZrP/KysrJiYOgDC7BgGXgrhGWPnXgCnTTVOBOtMnqTB4WJXmpr8QXXwqD0zqvvFFkXpD1ZUB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD7UBAJgmZrP/KCYoJigoJiZms/8mZrP/C4BweB2I3wirDFICgGLp1aLCABWEh1VRkAYdBCmIU1h1ZQ==",
        "KLUv/WAAD7UBAJgmZrP/KCYoJigoJiZms/8mZrP/C4BweB2I3wirDFICgGLp1aLCABWEh1VRkAYdBCmIU1h1ZQ==",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD80BAFAmZrP/KyYrKyYmEKAwuwYQL1eLDQGgEM2zimqKDu+hRriFKjU89P8PU376S3lpg2kRTNIYC6l8Cg==",
        "KLUv/WAAD80BAFAmZrP/KyYrKyYmEKAwuwYQL1eLDQGgEM2zimqKDu+hRriFKjU89P8PU376S3lpg2kRTNIYC6l8Cg==",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD3UBAFgmZrP/KysmJmaz/wmAELsOjd8IK6VXi0oCUAV8ElXlw6oAFkZ1rvzyUiZW3RQ=",
        "KLUv/WAAD3UBAFgmZrP/KysmJmaz/wmAELsOjd8IK6VXi0oCUAV8ElXlw6oAFkZ1rvzyUiZW3RQ=",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD70BAEAmZrP/KyYrKw+AYLsGhb2hEL0TVvJ3YCoBlAqgmumTVJQeVqWBtAfiw6frH9LgTUEauFpIdWU=",
        "KLUv/WAAD70BAEAmZrP/KyYrKw+AYLsGhb2hEL0TVvJ3YCoBlAqgmumTVJQeVqWBtAfiw6frH9LgTUEauFpIdWU=",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD20BADgmZrP/KysmCoAwtw4Bl2r8PlgpuVpUEoAq4JOoKx9WBbAwSufGLy9FYtVNAQ==",
        "KLUv/WAAD20BADgmZrP/KysmCoAwtw4Bl2r8PlgpuVpUEoAq4JOoKx9WBbAwSufGLy9FYtVNAQ==",
        "KLUv/WAAD6UBAJAmZrP/JyYnZrP/KCgoJyZms/8LABx9C74AFhiBArcFBlCP4GEpBtf2g0mVgsSAKzLyXyI=",
        "KLUv/WAAD6UBAJAmZrP/JyYnZrP/KCgoJyZms/8LABx9C74AFhiBArcFBlCP4GEpBtf2g0mVgsSAKzLyXyI=",
        "KLUv/WAAD50BAEgmZrP/JygnKCcMgABfHQFAoeBs8J8AlASgKlwtVAygTnhYKgBQF/YCHAw13yCnjMB/ZQ==",
        "KLUv/WAAD50BAEgmZrP/JygnKCcMgABfHQFAoeBs8J8AlASgKlwtVAygTnhYKgBQF/YCHAw13yCnjMB/ZQ==",
        "KLUv/WAAD8UBAEgmZrP/KysrJiYOgDC7BgGXgrhGWPnXgCnTTVOBOtMnqTB4WJXmpr8QXXwqD0zqvvFFkXpD1ZUB",
        "KLUv/WAAD8UBAEgmZrP/KysrJiYOgDC7BgGXgrhGWPnXgCnTTVOBOtMnqTB4WJXmpr8QXXwqD0zqvvFFkXpD1ZUB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD7UBAJgmZrP/KCYoJigoJiZms/8mZrP/C4BweB2I3wirDFICgGLp1aLCABWEh1VRkAYdBCmIU1h1ZQ==",
        "KLUv/WAAD7UBAJgmZrP/KCYoJigoJiZms/8mZrP/C4BweB2I3wirDFICgGLp1aLCABWEh1VRkAYdBCmIU1h1ZQ==",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD80BAFAmZrP/KyYrKyYmEKAwuwYQL1eLDQGgEM2zimqKDu+hRriFKjU89P8PU376S3lpg2kRTNIYC6l8Cg==",
        "KLUv/WAAD80BAFAmZrP/KyYrKyYmEKAwuwYQL1eLDQGgEM2zimqKDu+hRriFKjU89P8PU376S3lpg2kRTNIYC6l8Cg==",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD3UBAFgmZrP/KysmJmaz/wmAELsOjd8IK6VXi0oCUAV8ElXlw6oAFkZ1rvzyUiZW3RQ=",
        "KLUv/WAAD3UBAFgmZrP/KysmJmaz/wmAELsOjd8IK6VXi0oCUAV8ElXlw6oAFkZ1rvzyUiZW3RQ=",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD70BAEAmZrP/KyYrKw+AYLsGhb2hEL0TVvJ3YCoBlAqgmumTVJQeVqWBtAfiw6frH9LgTUEauFpIdWU=",
        "KLUv/WAAD70BAEAmZrP/KyYrKw+AYLsGhb2hEL0TVvJ3YCoBlAqgmumTVJQeVqWBtAfiw6frH9LgTUEauFpIdWU=",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD20BADgmZrP/KysmCoAwtw4Bl2r8PlgpuVpUEoAq4JOoKx9WBbAwSufGLy9FYtVNAQ==",
        "KLUv/WAAD20BADgmZrP/KysmCoAwtw4Bl2r8PlgpuVpUEoAq4JOoKx9WBbAwSufGLy9FYtVNAQ==",
        "KLUv/WAAD6UBAJAmZrP/JyYnZrP/KCgoJyZms/8LABx9C74AFhiBArcFBlCP4GEpBtf2g0mVgsSAKzLyXyI=",
        "KLUv/WAAD6UBAJAmZrP/JyYnZrP/KCgoJyZms/8LABx9C74AFhiBArcFBlCP4GEpBtf2g0mVgsSAKzLyXyI=",
        "KLUv/WAAD50BAEgmZrP/JygnKCcMgABfHQFAoeBs8J8AlASgKlwtVAygTnhYKgBQF/YCHAw13yCnjMB/ZQ==",
        "KLUv/WAAD50BAEgmZrP/JygnKCcMgABfHQFAoeBs8J8AlASgKlwtVAygTnhYKgBQF/YCHAw13yCnjMB/ZQ==",
        "KLUv/WAAD8UBAEgmZrP/KysrJiYOgDC7BgGXgrhGWPnXgCnTTVOBOtMnqTB4WJXmpr8QXXwqD0zqvvFFkXpD1ZUB",
        "KLUv/WAAD8UBAEgmZrP/KysrJiYOgDC7BgGXgrhGWPnXgCnTTVOBOtMnqTB4WJXmpr8QXXwqD0zqvvFFkXpD1ZUB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD7UBAJgmZrP/KCYoJigoJiZms/8mZrP/C4BweB2I3wirDFICgGLp1aLCABWEh1VRkAYdBCmIU1h1ZQ==",
        "KLUv/WAAD7UBAJgmZrP/KCYoJigoJiZms/8mZrP/C4BweB2I3wirDFICgGLp1aLCABWEh1VRkAYdBCmIU1h1ZQ==",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD80BAFAmZrP/KyYrKyYmEKAwuwYQL1eLDQGgEM2zimqKDu+hRriFKjU89P8PU376S3lpg2kRTNIYC6l8Cg==",
        "KLUv/WAAD80BAFAmZrP/KyYrKyYmEKAwuwYQL1eLDQGgEM2zimqKDu+hRriFKjU89P8PU376S3lpg2kRTNIYC6l8Cg==",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD3UBAFgmZrP/KysmJmaz/wmAELsOjd8IK6VXi0oCUAV8ElXlw6oAFkZ1rvzyUiZW3RQ=",
        "KLUv/WAAD3UBAFgmZrP/KysmJmaz/wmAELsOjd8IK6VXi0oCUAV8ElXlw6oAFkZ1rvzyUiZW3RQ=",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD30BAIgmZrP/JyYnZrP/KCgnJmaz/wkAHH0LvgAWGIECaIHCw1aXcDCUUpAYcEVG/ksE",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD4UBAEAmZrP/JygnJwuAILsOAUCh4GzwlwCUBKAqXC2qCg+rIgDFwl6Ag6HkG+SUEfivDA==",
        "KLUv/WAAD70BAEAmZrP/KyYrKw+AYLsGhb2hEL0TVvJ3YCoBlAqgmumTVJQeVqWBtAfiw6frH9LgTUEauFpIdWU=",
        "KLUv/WAAD70BAEAmZrP/KyYrKw+AYLsGhb2hEL0TVvJ3YCoBlAqgmumTVJQeVqWBtAfiw6frH9LgTUEauFpIdWU=",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAADy0DAPgmZrP/KWaz/ycqKCspKycnKSj/KSj/JycmKigmZrP/G6Cg9sIBoFxSKmkDHHyv3wNKus3oAFNwJiluku4sZZpvpLLVpNelP2kputanB9sJH6aqmowuNzUXHky1e/AJpykD/5AB",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD4UDADQCJmaz/ycpZrP/Kyhms/8rKiYqZrP/KyknKigqKSgpKCcoJykdoKB26cBQRBKZDh2kMJ8vlT+Stceb0krHryOoSkwByFS8+lSUAkwdBozyH0hCgCZJAzQIIxmYlklipWOu9zi4GJnVCo9OWWXVIQE=",
        "KLUv/WAAD30BADgmZrP/I1+4C4CwEw8Bl2r8PliVXC2qBKAK+CRq5cOq/oXRByMG1sldTGqJVTcF",
        "KLUv/WAADzUCAJAmZrP/JF+4I1+4JmazJCZms/8RgHAXbo3fCBXB4akEgGoAav8MmYIx4WGpBJ+E6gp+l7pWh/QHg+NfGMK11peXUmLVTQE=",
        "KLUv/WAADx0DAPAmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltCQboFCrsgbwLJAkKscAQG3yrXwbEHxOD6tRNSmOOFXt/0kSdoK2VGkvBAZpCRUum+W0mPQFXGQfYvoToC6NHlTaNPHDHQ==",
        "KLUv/WAADw0DAOgmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltBqgUKmkOvAskCQqxwBAbfKtfBsQfE4Pq1E/qS3Nef40xWSCi+wJLwAGaWkVUZblZDFxC7hqH2L6E16XTg8q/Zr4IQk=",
        "KLUv/WAADz0DAPAmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZbYfqGCLsxsALyiS6jBSUPH/r8RPaw0BQBKcLeFCL8OWT8jq15AKXzyMWAb9E3xYbkj/hO8B2Be0Dx8LZKDUAwJ+yLuBnkRAHhk=",
        "KLUv/WAADz0DAPgmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZGW2HahAj7MbIClIJNkBMFQwcRL//59rDQFAEpwt/YIXNcxUyOp/+b19mGD/RHn8O8S5hPFg8NnaB9SFNlj1EKdn824gTyIgjww=",
        "KLUv/WAAD80BADgmZrP/IVi+EIDQawMBl3K4Rlj9a0BqF2iaClSZPkml4GGreLBSACY3BUgdmOTeH4fhF8W0DVVXBg==",
        "KLUv/WAAD80BADgmZrP/IVi+EIDQawMBl3K4Rlj9a0BqF2iaClSZPkml4GGreLBSACY3BUgdmOTeH4fhF8W0DVVXBg==",
        "KLUv/WAAD+0FAOQEJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JGK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbNfuGK2Ily7/yVktGAiXLxguCVjXrkmZrP/LaAwp4awJXBUBIFUdQAafM+/OJXE1UgvGNLHCxskU7d6k0H/C1vgE049C6EPCDxTQG5RegF/TjOBLBBIVyPY30ItDpZyksWfWvOA8L9zWO2Y8vCX7wQztC89A1xhL31AXMG4g0vdnlAqM/CLHw==",
        "KLUv/WAADwUGACQFJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JWK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbMkX7giXLv/JWS0YCRhtyNcIlkkYLglY165Jmaz/yugEIcMYUtQEgQAQ2UDGnyP/3FqCasRvGJKHiOwYQ2QAqtRaja96JLROKtJq+lTruWWUjSZddkgWW2hqS+kcOFhqckB+xMKjyP5wsvPf7VjygNfvieebVUySlynmT4k+6DeQaVuTzCVGfjfDw==",
        "KLUv/WAAD5UGACQFJmaz/yVitiNduv8hWL7/Ily7/yVktCRguFm9/yRhtyZls/8hWrwmZSVktSRitr1eubNjWyJbvGWzvl+4Yrb/IrRgJWS0vFlaJWNeuWW0Jmaz/zmgAK+ogB6gEEQwRA6Wx9gr8U82ENgG2BYx/ufPrQdH9bQpRB/DrQtShwSkyDggPW31EEiBh1JszRcnKFiUuYZiYcEAktWEzaeS38hWFQicDzwfHFqsQOBvIoAeQlG0iOSjwsOoe8HqHzAvbIU02AunDShWqv9p2xEpqayCKQ==",
        "KLUv/WAAD5UGAFQFJmaz/yVitiNduv8hWL7/I1y7/yVktCRguFm9/yRhtyZls/8iWrwmZSVktf8iXLslYra9XrmzY1tbY7VlsyRfuCK0YCRht1wiWbxZWl8lY1m9Jmaz/zigAJFIYA/QMGaIG5bH+JW3mDQbpHxLAiAnf6U/DziRqaen9hI4JBEWCqaCYSj5lDBKgIAUAK+aCQ6mCJ1iIYXhoZOrSfiJFhMk+zARieDNE/AmAaI+8J/YgA9QFC1a8plQDkHnHzAubMIsnASSAhQr1c+07UgpqawSPw==",
        "KLUv/WAAD80BAHgmZrP/I1+4Jmaz/yZms/8NgLATD4bfCKt/fU49SEuvFhULoDrAwQNV6+LTg+EegbgxCeBtYdXdAQ==",
        "KLUv/WAADz0DAOAmZrP/I1+4/yRfuCMkJmazIyMkJCZms/8mZrP/GoBwObQGht8IVT681E2J/MVL75BSPCyVn1z0CuEAUCEAha+WNDDw+5OCdoX84enDbO6CNBz7YaW6135QsvjXH1i5MQneNRVWXRk=",
        "KLUv/WAADx0DAPAmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltCQboFCrsgbwLJAkKscAQG3yrXwbEHxOD6tRNSmOOFXt/0kSdoK2VGkvBAZpCRUum+W0mPQFXGQfYvoToC6NHlTaNPHDHQ==",
        "KLUv/WAADw0DAOgmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltBqgUKmkOvAskCQqxwBAbfKtfBsQfE4Pq1E/qS3Nef40xWSCi+wJLwAGaWkVUZblZDFxC7hqH2L6E16XTg8q/Zr4IQk=",
        "KLUv/WAADz0DAPAmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZbYfqGCLsxsALyiS6jBSUPH/r8RPaw0BQBKcLeFCL8OWT8jq15AKXzyMWAb9E3xYbkj/hO8B2Be0Dx8LZKDUAwJ+yLuBnkRAHhk=",
        "KLUv/WAADz0DAPgmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZGW2HahAj7MbIClIJNkBMFQwcRL//59rDQFAEpwt/YIXNcxUyOp/+b19mGD/RHn8O8S5hPFg8NnaB9SFNlj1EKdn824gTyIgjww=",
        "KLUv/WAAD+UBADgmZrP/IVi+EoDQawOBv6EMzRNW/yswBWN2+kyJcEtWNTzQ/w8v5SAFjAISwHtgUofAj5MNDwAvFVLdFA==",
        "KLUv/WAAD+UBADgmZrP/IVi+EoDQawOBv6EMzRNW/yswBWN2+kyJcEtWNTzQ/w8v5SAFjAISwHtgUofAj5MNDwAvFVLdFA==",
        "KLUv/WAAD+0FANQEJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JGK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbNfuGK2Ily7/yVktGAiXLxgJWNeuSZms/8tqCCphrAlcBAEEExVBzEkT/gjwRWNif89PQcafK9diubq5mLn49b0/UFhVxv92YvJVSzNJvIh7kySW6QF5JwygSKBrmYmLFQOEDmp9gDhA5w8B5tDOWzy/PbahYyv3rY/XHXoDi63J1RkBtT1Aw==",
        "KLUv/WAAD/0FABQFJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JWK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbMkX7giXLv/JWS0YCRhtyNcIlkkYCVjXrkmZrP/K6AQpwphS1ASBABDZQMafI//cWoJq5G8YkoeI7BhDZACq1FqNr3ogn07q0nX9CnXckspmph14SBdbaGpLKRw4WGpyQH7ExIeR/IFl53/QseUB758TzyrVckocJVm8pD4g3EHlbo9wVRm4H8/",
        "KLUv/WAAD5UGABQFJmaz/yVitiNduv8hWL7/Ily7/yVktCRguFm9/yRhtyZls/8hWrwmZSVktSRitr1eubNjWyJbvGWzvl+4Yrb/IrRgJWS0vFolY165ZbQmZrP/OqAQraiAHrAOIhgiB5bH2CvxTzYQ6AZYADH+yp9ZBQ7qaaWIPo5dE6eHAylV2RBOn7h+EEyggbTd84UJCizIXkNZWDDIdDVh+KnkN7YFyoHMB/6Oh5ZWDuifWKAPoQwtIvmo4DD6XrD7B4wLG+EE9sIpgJUl6n/adkRKKqtyCg==",
        "KLUv/WAAD5UGAFQFJmaz/yVitiNduv8hWL7/I1y7/yVktCRguFm9/yRhtyZls/8iWrwmZSVktf8iXLslYra9XrmzY1tbY7VlsyRfuCK0YCRht1wiWbxaX7glY165Jmaz/zigAK9IYA/AMGaIHJbH+BW3mPQGkdkwAZGVv9KfAWbl6ulSgz4mFQgJplC9HZZyUhDlgFBKAFfNChqmEIS6sILwYMnVFHzqhQmScZiIRPBzhLwpAqsR0JtugAdTCi0i+ahQDqPzDzEvNMAnnISTAAQr1V9p29Epqaw6Pw==",
        "KLUv/WAAD4UBAFgmZrP/I1+4Jmaz/wqAkFMPjd8Iq9KrRZUA1AGfRK18WLV/YfRgxMC6uItJn1h1dw==",
        "KLUv/WAADzUCAJAmZrP/JF+4I1+4JmazJCZms/8RgHAXbo3fCCuDqbMKAKgGoPbPkCkYEx6WSvBJqK7gd6lrdUh/MDj+hSFca315KSVW3RQ=",
        "KLUv/WAADx0DAPAmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltCQboFCrsgbwLJAkKscAQG3yrXwbEHxOD6tRNSmOOFXt/0kSdoK2VGkvBAZpCRUum+W0mPQFXGQfYvoToC6NHlTaNPHDHQ==",
        "KLUv/WAADw0DAOgmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltBqgUKmkOvAskCQqxwBAbfKtfBsQfE4Pq1E/qS3Nef40xWSCi+wJLwAGaWkVUZblZDFxC7hqH2L6E16XTg8q/Zr4IQk=",
        "KLUv/WAADz0DAPAmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZbYfqGCLsxsALyiS6jBSUPH/r8RPaw0BQBKcLeFCL8OWT8jq15AKXzyMWAb9E3xYbkj/hO8B2Be0Dx8LZKDUAwJ+yLuBnkRAHhk=",
        "KLUv/WAADz0DAPgmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZGW2HahAj7MbIClIJNkBMFQwcRL//59rDQFAEpwt/YIXNcxUyOp/+b19mGD/RHn8O8S5hPFg8NnaB9SFNlj1EKdn824gTyIgjww=",
        "KLUv/WAAD+UBAFAmZrP/IVi+IVi+EICwUweFvaEMvRNW+TswpQBKBVBl+iSVpIettoNJAWwDkwIk/iHdvXWRJgKhC6luCg==",
        "KLUv/WAAD+UBAFAmZrP/IVi+IVi+EICwUweFvaEMvRNW+TswpQBKBVBl+iSVpIettoNJAWwDkwIk/iHdvXWRJgKhC6luCg==",
        "KLUv/WAAD+0FANQEJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JGK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbNfuGK2Ily7/yVktGAiXLxgJWNeuSZms/8tqCCphrAlcBAEEExVBzEkT/gjwRWNif89PQcafK9diubq5mLn49b0/UFhVxv92YvJVSzNJvIh7kySW6QF5JwygSKBrmYmLFQOEDmp9gDhA5w8B5tDOWzy/PbahYyv3rY/XHXoDi63J1RkBtT1Aw==",
        "KLUv/WAAD/0FABQFJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JWK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbMkX7giXLv/JWS0YCRhtyNcIlkkYCVjXrkmZrP/K6AQpwphS1ASBABDZQMafI//cWoJq5G8YkoeI7BhDZACq1FqNr3ogn07q0nX9CnXckspmph14SBdbaGpLKRw4WGpyQH7ExIeR/IFl53/QseUB758TzyrVckocJVm8pD4g3EHlbo9wVRm4H8/",
        "KLUv/WAAD5UGABQFJmaz/yVitiNduv8hWL7/Ily7/yVktCRguFm9/yRhtyZls/8hWrwmZSVktSRitr1eubNjWyJbvGWzvl+4Yrb/IrRgJWS0vFolY165ZbQmZrP/OqAQraiAHrAOIhgiB5bH2CvxTzYQ6AZYADH+yp9ZBQ7qaaWIPo5dE6eHAylV2RBOn7h+EEyggbTd84UJCizIXkNZWDDIdDVh+KnkN7YFyoHMB/6Oh5ZWDuifWKAPoQwtIvmo4DD6XrD7B4wLG+EE9sIpgJUl6n/adkRKKqtyCg==",
        "KLUv/WAAD5UGAFQFJmaz/yVitiNduv8hWL7/I1y7/yVktCRguFm9/yRhtyZls/8iWrwmZSVktf8iXLslYra9XrmzY1tbY7VlsyRfuCK0YCRht1wiWbxaX7glY165Jmaz/zigAK9IYA/AMGaIHJbH+BW3mPQGkdkwAZGVv9KfAWbl6ulSgz4mFQgJplC9HZZyUhDlgFBKAFfNChqmEIS6sILwYMnVFHzqhQmScZiIRPBzhLwpAqsR0JtugAdTCi0i+ahQDqPzDzEvNMAnnISTAAQr1V9p29Epqaw6Pw==",
        "KLUv/WAAD30BADgmZrP/I1+4C4CwEw8Bl2r8PliVXC2qBKAK+CRq5cOq/oXRByMG1sldTGqJVTcF",
        "KLUv/WAADzUCAJAmZrP/JF+4I1+4JmazJCZms/8RgHAXbo3fCBXB4akEgGoAav8MmYIx4WGpBJ+E6gp+l7pWh/QHg+NfGMK11peXUmLVTQE=",
        "KLUv/WAADx0DAPAmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltCQboFCrsgbwLJAkKscAQG3yrXwbEHxOD6tRNSmOOFXt/0kSdoK2VGkvBAZpCRUum+W0mPQFXGQfYvoToC6NHlTaNPHDHQ==",
        "KLUv/WAADw0DAOgmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltBqgUKmkOvAskCQqxwBAbfKtfBsQfE4Pq1E/qS3Nef40xWSCi+wJLwAGaWkVUZblZDFxC7hqH2L6E16XTg8q/Zr4IQk=",
        "KLUv/WAADz0DAPAmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZbYfqGCLsxsALyiS6jBSUPH/r8RPaw0BQBKcLeFCL8OWT8jq15AKXzyMWAb9E3xYbkj/hO8B2Be0Dx8LZKDUAwJ+yLuBnkRAHhk=",
        "KLUv/WAADz0DAPgmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZGW2HahAj7MbIClIJNkBMFQwcRL//59rDQFAEpwt/YIXNcxUyOp/+b19mGD/RHn8O8S5hPFg8NnaB9SFNlj1EKdn824gTyIgjww=",
        "KLUv/WAAD80BADgmZrP/IVi+EIDQawMBl3K4Rlj9a0BqF2iaClSZPkml4GGreLBSACY3BUgdmOTeH4fhF8W0DVVXBg==",
        "KLUv/WAAD80BADgmZrP/IVi+EIDQawMBl3K4Rlj9a0BqF2iaClSZPkml4GGreLBSACY3BUgdmOTeH4fhF8W0DVVXBg==",
        "KLUv/WAAD+0FAOQEJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JGK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbNfuGK2Ily7/yVktGAiXLxguCVjXrkmZrP/LaAwp4awJXBUBIFUdQAafM+/OJXE1UgvGNLHCxskU7d6k0H/C1vgE049C6EPCDxTQG5RegF/TjOBLBBIVyPY30ItDpZyksWfWvOA8L9zWO2Y8vCX7wQztC89A1xhL31AXMG4g0vdnlAqM/CLHw==",
        "KLUv/WAADwUGACQFJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JWK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbMkX7giXLv/JWS0YCRhtyNcIlkkYLglY165Jmaz/yugEIcMYUtQEgQAQ2UDGnyP/3FqCasRvGJKHiOwYQ2QAqtRaja96JLROKtJq+lTruWWUjSZddkgWW2hqS+kcOFhqckB+xMKjyP5wsvPf7VjygNfvieebVUySlynmT4k+6DeQaVuTzCVGfjfDw==",
        "KLUv/WAAD5UGACQFJmaz/yVitiNduv8hWL7/Ily7/yVktCRguFm9/yRhtyZls/8hWrwmZSVktSRitr1eubNjWyJbvGWzvl+4Yrb/IrRgJWS0vFlaJWNeuWW0Jmaz/zmgAK+ogB6gEEQwRA6Wx9gr8U82ENgG2BYx/ufPrQdH9bQpRB/DrQtShwSkyDggPW31EEiBh1JszRcnKFiUuYZiYcEAktWEzaeS38hWFQicDzwfHFqsQOBvIoAeQlG0iOSjwsOoe8HqHzAvbIU02AunDShWqv9p2xEpqayCKQ==",
        "KLUv/WAAD5UGAFQFJmaz/yVitiNduv8hWL7/I1y7/yVktCRguFm9/yRhtyZls/8iWrwmZSVktf8iXLslYra9XrmzY1tbY7VlsyRfuCK0YCRht1wiWbxZWl8lY1m9Jmaz/zigAJFIYA/QMGaIG5bH+JW3mDQbpHxLAiAnf6U/DziRqaen9hI4JBEWCqaCYSj5lDBKgIAUAK+aCQ6mCJ1iIYXhoZOrSfiJFhMk+zARieDNE/AmAaI+8J/YgA9QFC1a8plQDkHnHzAubMIsnASSAhQr1c+07UgpqawSPw==",
        "KLUv/WAAD80BAHgmZrP/I1+4Jmaz/yZms/8NgLATD4bfCKt/fU49SEuvFhULoDrAwQNV6+LTg+EegbgxCeBtYdXdAQ==",
        "KLUv/WAADz0DAOAmZrP/I1+4/yRfuCMkJmazIyMkJCZms/8mZrP/GoBwObQGht8IVT681E2J/MVL75BSPCyVn1z0CuEAUCEAha+WNDDw+5OCdoX84enDbO6CNBz7YaW6135QsvjXH1i5MQneNRVWXRk=",
        "KLUv/WAADx0DAPAmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltCQboFCrsgbwLJAkKscAQG3yrXwbEHxOD6tRNSmOOFXt/0kSdoK2VGkvBAZpCRUum+W0mPQFXGQfYvoToC6NHlTaNPHDHQ==",
        "KLUv/WAADw0DAOgmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltBqgUKmkOvAskCQqxwBAbfKtfBsQfE4Pq1E/qS3Nef40xWSCi+wJLwAGaWkVUZblZDFxC7hqH2L6E16XTg8q/Zr4IQk=",
        "KLUv/WAADz0DAPAmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZbYfqGCLsxsALyiS6jBSUPH/r8RPaw0BQBKcLeFCL8OWT8jq15AKXzyMWAb9E3xYbkj/hO8B2Be0Dx8LZKDUAwJ+yLuBnkRAHhk=",
        "KLUv/WAADz0DAPgmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZGW2HahAj7MbIClIJNkBMFQwcRL//59rDQFAEpwt/YIXNcxUyOp/+b19mGD/RHn8O8S5hPFg8NnaB9SFNlj1EKdn824gTyIgjww=",
        "KLUv/WAAD+UBADgmZrP/IVi+EoDQawOBv6EMzRNW/yswBWN2+kyJcEtWNTzQ/w8v5SAFjAISwHtgUofAj5MNDwAvFVLdFA==",
        "KLUv/WAAD+UBADgmZrP/IVi+EoDQawOBv6EMzRNW/yswBWN2+kyJcEtWNTzQ/w8v5SAFjAISwHtgUofAj5MNDwAvFVLdFA==",
        "KLUv/WAAD+0FANQEJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JGK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbNfuGK2Ily7/yVktGAiXLxgJWNeuSZms/8tqCCphrAlcBAEEExVBzEkT/gjwRWNif89PQcafK9diubq5mLn49b0/UFhVxv92YvJVSzNJvIh7kySW6QF5JwygSKBrmYmLFQOEDmp9gDhA5w8B5tDOWzy/PbahYyv3rY/XHXoDi63J1RkBtT1Aw==",
        "KLUv/WAAD/0FABQFJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JWK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbMkX7giXLv/JWS0YCRhtyNcIlkkYCVjXrkmZrP/K6AQpwphS1ASBABDZQMafI//cWoJq5G8YkoeI7BhDZACq1FqNr3ogn07q0nX9CnXckspmph14SBdbaGpLKRw4WGpyQH7ExIeR/IFl53/QseUB758TzyrVckocJVm8pD4g3EHlbo9wVRm4H8/",
        "KLUv/WAAD5UGABQFJmaz/yVitiNduv8hWL7/Ily7/yVktCRguFm9/yRhtyZls/8hWrwmZSVktSRitr1eubNjWyJbvGWzvl+4Yrb/IrRgJWS0vFolY165ZbQmZrP/OqAQraiAHrAOIhgiB5bH2CvxTzYQ6AZYADH+yp9ZBQ7qaaWIPo5dE6eHAylV2RBOn7h+EEyggbTd84UJCizIXkNZWDDIdDVh+KnkN7YFyoHMB/6Oh5ZWDuifWKAPoQwtIvmo4DD6XrD7B4wLG+EE9sIpgJUl6n/adkRKKqtyCg==",
        "KLUv/WAAD5UGAFQFJmaz/yVitiNduv8hWL7/I1y7/yVktCRguFm9/yRhtyZls/8iWrwmZSVktf8iXLslYra9XrmzY1tbY7VlsyRfuCK0YCRht1wiWbxaX7glY165Jmaz/zigAK9IYA/AMGaIHJbH+BW3mPQGkdkwAZGVv9KfAWbl6ulSgz4mFQgJplC9HZZyUhDlgFBKAFfNChqmEIS6sILwYMnVFHzqhQmScZiIRPBzhLwpAqsR0JtugAdTCi0i+ahQDqPzDzEvNMAnnISTAAQr1V9p29Epqaw6Pw==",
        "KLUv/WAAD4UBAFgmZrP/I1+4Jmaz/wqAkFMPjd8Iq9KrRZUA1AGfRK18WLV/YfRgxMC6uItJn1h1dw==",
        "KLUv/WAADzUCAJAmZrP/JF+4I1+4JmazJCZms/8RgHAXbo3fCCuDqbMKAKgGoPbPkCkYEx6WSvBJqK7gd6lrdUh/MDj+hSFca315KSVW3RQ=",
        "KLUv/WAADx0DAPAmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltCQboFCrsgbwLJAkKscAQG3yrXwbEHxOD6tRNSmOOFXt/0kSdoK2VGkvBAZpCRUum+W0mPQFXGQfYvoToC6NHlTaNPHDHQ==",
        "KLUv/WAADw0DAOgmZrP/ZbQkYrb/JWS1JGG3/yVitiVktGNjtrZltBqgUKmkOvAskCQqxwBAbfKtfBsQfE4Pq1E/qS3Nef40xWSCi+wJLwAGaWkVUZblZDFxC7hqH2L6E16XTg8q/Zr4IQk=",
        "KLUv/WAADz0DAPAmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZbYfqGCLsxsALyiS6jBSUPH/r8RPaw0BQBKcLeFCL8OWT8jq15AKXzyMWAb9E3xYbkj/hO8B2Be0Dx8LZKDUAwJ+yLuBnkRAHhk=",
        "KLUv/WAADz0DAPgmZrP/JWS0ZbT/JGG3/yVitmS1JWO1JGO2Ybe2ZGW2HahAj7MbIClIJNkBMFQwcRL//59rDQFAEpwt/YIXNcxUyOp/+b19mGD/RHn8O8S5hPFg8NnaB9SFNlj1EKdn824gTyIgjww=",
        "KLUv/WAAD+UBAFAmZrP/IVi+IVi+EICwUweFvaEMvRNW+TswpQBKBVBl+iSVpIettoNJAWwDkwIk/iHdvXWRJgKhC6luCg==",
        "KLUv/WAAD+UBAFAmZrP/IVi+IVi+EICwUweFvaEMvRNW+TswpQBKBVBl+iSVpIettoNJAWwDkwIk/iHdvXWRJgKhC6luCg==",
        "KLUv/WAAD+0FANQEJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JGK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbNfuGK2Ily7/yVktGAiXLxgJWNeuSZms/8tqCCphrAlcBAEEExVBzEkT/gjwRWNif89PQcafK9diubq5mLn49b0/UFhVxv92YvJVSzNJvIh7kySW6QF5JwygSKBrmYmLFQOEDmp9gDhA5w8B5tDOWzy/PbahYyv3rY/XHXoDi63J1RkBtT1Aw==",
        "KLUv/WAAD/0FABQFJmaz/yNduv8lZLQiWrz/IVm9/yRht1i+JmW0JWK2I165/yZlJWS1/yJbuyJbvP8lY7UmZbMkX7giXLv/JWS0YCRhtyNcIlkkYCVjXrkmZrP/K6AQpwphS1ASBABDZQMafI//cWoJq5G8YkoeI7BhDZACq1FqNr3ogn07q0nX9CnXckspmph14SBdbaGpLKRw4WGpyQH7ExIeR/IFl53/QseUB758TzyrVckocJVm8pD4g3EHlbo9wVRm4H8/",
        "KLUv/WAAD5UGABQFJmaz/yVitiNduv8hWL7/Ily7/yVktCRguFm9/yRhtyZls/8hWrwmZSVktSRitr1eubNjWyJbvGWzvl+4Yrb/IrRgJWS0vFolY165ZbQmZrP/OqAQraiAHrAOIhgiB5bH2CvxTzYQ6AZYADH+yp9ZBQ7qaaWIPo5dE6eHAylV2RBOn7h+EEyggbTd84UJCizIXkNZWDDIdDVh+KnkN7YFyoHMB/6Oh5ZWDuifWKAPoQwtIvmo4DD6XrD7B4wLG+EE9sIpgJUl6n/adkRKKqtyCg==",
        "KLUv/WAAD5UGAFQFJmaz/yVitiNduv8hWL7/I1y7/yVktCRguFm9/yRhtyZls/8iWrwmZSVktf8iXLslYra9XrmzY1tbY7VlsyRfuCK0YCRht1wiWbxaX7glY165Jmaz/zigAK9IYA/AMGaIHJbH+BW3mPQGkdkwAZGVv9KfAWbl6ulSgz4mFQgJplC9HZZyUhDlgFBKAFfNChqmEIS6sILwYMnVFHzqhQmScZiIRPBzhLwpAqsR0JtugAdTCi0i+ahQDqPzDzEvNMAnnISTAAQr1V9p29Epqaw6Pw==",
        "KLUv/WAAD60BAFAmZrP/KyYrKysmDqAQXw0wLWe1ARWgguB7qcQFUmWmAYdSo/QDoP5SBeGBSaCShJS4gIql",
        "KLUv/WAAD60DAJQCJmaz/ydms/8oJylms/8rKipms/8rKSkoKicoKSopKCb/KCkqJykqKScgoHC0QgcwTxkqHBWgQvC9VQEww8WA/wiJl/QCcYhBpnecn/4pT/NRKFRcipdyU3H8KTddpzN5Th80CTiajySCS2kZJTx3AVUlAQ==",
        "KLUv/WAADw0BAEAmZrP/KysrKwgAeHU+9MFLAN7jIGUcUuF/SKGA9EIuEQ==",
        "KLUv/WAAD6UBAHgmZrP/KGaz/ysrJysqKSsOoNB2bSBxcRt4nJfr4dR9XWpak95uHUh12TR28V8K4TQhmgQ=",
        "KLUv/WAADx0BADgmZrP/KyYmCABNQAUhTgIVJDfgH1x3LQevCoDzCCRWQHWz",
        "KLUv/WAAD7UCAAQCJmaz/ygmKmaz/ysqKitms/8nJykqJygnJmaz/yZms/8UoLB02gHQ1MQxFgMI3luVS5IT9RVz5yGFhJME4Mj+f09ee3hLGm91MoMrozOXkmQFVJkE",
        "KLUv/WAAD60BAFAmZrP/KyYrKysmDqAQXw0wLWe1ARWgguB7qcQFUmWmAYdSo/QDoP5SBeGBSaCShJS4gIql",
        "KLUv/WAAD60DAJQCJmaz/ydms/8oJylms/8rKipms/8rKSkoKicoKSopKCb/KCkqJykqKScgoHC0QgcwTxkqHBWgQvC9VQEww8WA/wiJl/QCcYhBpnecn/4pT/NRKFRcipdyU3H8KTddpzN5Th80CTiajySCS2kZJTx3AVUlAQ==",
        "KLUv/WAADw0BAEAmZrP/KysrKwgAeHU+9MFLAN7jIGUcUuF/SKGA9EIuEQ==",
        "KLUv/WAAD6UBAHgmZrP/KGaz/ysrJysqKSsOoNB2bSBxcRt4nJfr4dR9XWpak95uHUh12TR28V8K4TQhmgQ=",
        "KLUv/WAADx0BADgmZrP/KyYmCABNQAUhTgIVJDfgH1x3LQevCoDzCCRWQHWz",
        "KLUv/WAAD7UCAAQCJmaz/ygmKmaz/ysqKitms/8nJykqJygnJmaz/yZms/8UoLB02gHQ1MQxFgMI3luVS5IT9RVz5yGFhJME4Mj+f09ee3hLGm91MoMrozOXkmQFVJkE",
    ]
}
