import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextDirectColorMatrixTests: XCTestCase {
    struct Input: Decodable {
        let scene: Int
        let color: [Double]
        let alpha: Double
        let linear: Bool
        let empty: Bool
        let columns: [Float]
        let scale: Int
        let pixels: Data
        let premultiplied: Bool?
    }

    private func matrix(_ c: [Float]) -> ColorMatrix {
        var value = ColorMatrix()
        value.r1 = c[0]
        value.g1 = c[1]
        value.b1 = c[2]
        value.a1 = c[3]
        value.r2 = c[4]
        value.g2 = c[5]
        value.b2 = c[6]
        value.a2 = c[7]
        value.r3 = c[8]
        value.g3 = c[9]
        value.b3 = c[10]
        value.a3 = c[11]
        value.r4 = c[12]
        value.g4 = c[13]
        value.b4 = c[14]
        value.a4 = c[15]
        value.r5 = c[16]
        value.g5 = c[17]
        value.b5 = c[18]
        value.a5 = c[19]
        return value
    }

    @MainActor func testDirectColorMatrixAcrossReceivingPaths() async throws {
        // Retain complete images for alpha association, color spaces and both densities.
        let environment = ProcessInfo.processInfo.environment
        let output = environment["VUI_DIRECT_MATRIX_CAPTURE_DIRECTORY"].map { URL(fileURLWithPath: $0) }
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        }
        let compressed = try XCTUnwrap(Data(base64Encoded: directMatrixReferences))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream,
                                        algorithm: .zstd) else {
            return XCTFail("Invalid direct matrix controls")
        }
        let decoded = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let inputs = try JSONDecoder().decode([Input].self, from: decoded)
        XCTAssertEqual(inputs.count, 312)
        try await withGraphicsTestDeviceContext { device in
            var retainedResources: AnyObject?
            defer { withExtendedLifetime(retainedResources) {} }
            let queue = try XCTUnwrap(device.renderQueue())
            for input in inputs {
                let size = CGSize(width: 8 * input.scale, height: 8 * input.scale)
                let reference = input.pixels
                let count = Int(size.width * size.height) * 4
                XCTAssertEqual(reference.count, count + 256)
                XCTAssertEqual(reference.suffix(256), Data(repeating: 0, count: 256))
                for route in ["immediate", "recording", "canvas", "surface"] {
                    var first: Data?
                    for repetition in [0, 1] {
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: .init(), viewport: CGRect(origin: .zero, size: size),
                            contentOffset: .zero, contentScaleFactor: route == "canvas" ? CGFloat(input.scale) : 1, resolution: size,
                            commandBuffer: commands))
                        retainedResources = context.deviceResources
                        context.clear(with: .clear)
                        func paint(_ original: inout GraphicsContext) {
                            original.addFilter(.colorMatrix(matrix(input.columns),
                                isPremultiplied: input.premultiplied ?? false),
                                options: input.linear ? .linearColor : [])
                            if !input.empty {
                                original.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 4)),
                                    with: .color(Color(.sRGB, red: input.color[0],
                                        green: input.color[1], blue: input.color[2], opacity: input.alpha)),
                                    style: FillStyle(antialiased: false))
                            }
                        }
                        var retained: [Any] = []
                        if route == "recording" {
                            var source = context.recordingContext(size: size)
                            source.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                            paint(&source)
                            let contents = source.recording!.moveContents()
                            let sourceRoot = contents.rootLayer
                            let items = sourceRoot?.items ?? []
                            let styles = items.map(\.style)
                            contents.draw(in: context)
                            XCTAssertEqual(sourceRoot?.items.map(ObjectIdentifier.init) ?? [], items.map(ObjectIdentifier.init))
                            for (item, style) in zip(items, styles) { XCTAssertTrue(item.style === style) }
                        } else if route == "canvas" || route == "surface" {
                            var callbacks = 0
                            var sourceRoot: RBDisplayList.Layer?
                            let canvas = Canvas { recording, proposedSize in
                                callbacks += 1
                                XCTAssertEqual(proposedSize, CGSize(width: 8, height: 8))
                                XCTAssertEqual(recording.transform, .identity)
                                XCTAssertNil(recording.storage.backend)
                                XCTAssertEqual(recording.recording?.builder.profile.rawValue, 1)
                                paint(&recording)
                                sourceRoot = recording.recording?.builder.contents?.rootLayer
                            }
                            let rendererHost = DirectMatrixHost()
                            let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                                rendererHost: rendererHost, features: [DirectMatrixCanvasProfile()])
                            host.setSize(CGSize(width: 8, height: 8))
                            host.instantiateIfNeeded()
                            try host.data.withCurrent {
                                host.data.rootSubgraph.update()
                                let list = try XCTUnwrap(host.rootDisplayList).value
                                let items = sourceRoot?.items ?? []
                                let styles = items.map(\.style)
                                if route == "surface" {
                                    let inputs = GraphicsContext.DrawingInputs(sceneResources: context.sceneResources,
                                        viewport: context.viewport, contentScaleFactor: CGFloat(input.scale),
                                        resourceCommandQueue: context.commandQueue)
                                    let surface = RenderBackend.Surface(inputs: inputs, environment: .init()) { receiving in
                                        XCTAssertNil(receiving.storage.backend)
                                        XCTAssertEqual(receiving.recording?.builder.profile.rawValue, 2)
                                        var receiving = receiving
                                        receiving.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                                        DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiving)
                                    }
                                    surface.draw(in: context)
                                    retained.append(surface)
                                } else {
                                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                                }
                                XCTAssertEqual(sourceRoot?.items.map(ObjectIdentifier.init) ?? [],
                                    items.map(ObjectIdentifier.init))
                                for (item, style) in zip(items, styles) { XCTAssertTrue(item.style === style) }
                                host.data.rootSubgraph.update()
                                _ = host.rootDisplayList?.value
                                XCTAssertEqual(callbacks, 1)
                            }
                            retained.append(contentsOf: [host, rendererHost])
                        } else {
                            context.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                            paint(&context)
                        }
                        context.finish()
                        let done = expectation(description: "direct color matrix")
                        commands.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done], timeout: 20)
                        XCTAssertEqual(context.backdrop.width, Int(size.width))
                        XCTAssertEqual(context.backdrop.height, Int(size.height))
                        let actual = Data(try readGraphicsRGBA8(context.backdrop, device: device,
                                                               clampsRGBToAlpha: false))
                        let maximum = zip(actual, reference.prefix(count)).map { abs(Int($0) - Int($1)) }.max()!
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "scene \(input.scene), scale \(input.scale), route \(route), repetition \(repetition)")
                        if let first { XCTAssertEqual(actual, first, "Repeated \(route) render changed") } else { first = actual }
                        if let output {
                            try actual.write(to: output.appendingPathComponent(
                                "\(input.scene)-\(input.scale)-\(route)-\(repetition).rgba"))
                        }
                        withExtendedLifetime(retained) {}
                    }
                }
            }
        }
    }
}

private final class DirectMatrixCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}

private final class DirectMatrixHost: ViewRendererHost {
    var storage: ViewGraph!
    let sceneResources = SceneResources()
    var currentTimestamp = Time(seconds: 0)
    var valuesNeedingUpdate: ViewGraphRootValues = []
    var renderingPhase = ViewRenderingPhase()
    var externalUpdateCount = 0
    var viewGraph: ViewGraph { storage }
    var responderNode: ResponderNode? { nil }
    var gestureGraph: GestureGraph? { nil }
    func requestUpdate(after: Double) {}
    func `as`<T>(_ type: T.Type) -> T? { self as? T }
    func updateRootView() {}
    func updateEnvironment() {}
    func updateSize() {}
    func updateSafeArea() {}
    func updateContainerSize() {}
}

private let directMatrixReferences = [
    "KLUv/aDlqAYA7DsA9hpZIfBYNyC6hKoHhdooJDCGXdeF0VXL9sruPhRaEtlENpESAlQATgBPAIBrKzWNSrReK0swsEIP5SE5nickPaXQJHoj0rpo",
    "2G1IdF6UNIqmVIkUPevySGH3dd7oCbsOGXbWlcEVyxYwL1wpYGIC1igUhjbWNQOWN3obkqXCBBXDmF5qKa0MbsL9CXR0UL7VwoEivs6kk4OmvL48",
    "BOUgFMGQYZ8nhkbjdWXv7RSNQMgLHQIx/Hm94MDtIVDbcHUFB76PoJbybzsknPB6e6J46ejncqSEXn+STspfYVhkDDtAwNfcANQK+I7wpfyTODpK",
    "77zauNZBDcv7JLVBuVaUtn5K5yrV/Gm7CIrQT3GZ7yEoUrpFcnDMmtGn+QY5XwzTy/jTZmwne6uF3Az/hQvK9ooIotGLzZshEh+oSbJ/vX1/+VoX",
    "EtsfAg6yPwqJ9wwBt58I2oZZfK212WbYxJXaWem0WfYj+QWC2KhSbiYpKEpBsxmCCRUCgphSEKsisgNiEAgBiYAhSFCIAEEIKAImoQkrxAgK8Qgx",
    "AiIgirUDzH5FdJ+3usz7jfQrVGcMSwWL/H3d6iuuPLJ0fR0E5u/vUsGKv49b9SXW4cHOwVdp6avpAW+piZWG37aiy9iKExPFekFk2fNPDEBwwAOx",
    "fp7BGANM73MrIlt+2uokZVHCz1bnDQQ4CNK5NMwsPyuU8ykz6VgysyWSllIZy9L8spVKZreSibEOS72ZDXrCArIAPKC82wzuGGX2m6MRmeeHrY5j",
    "FkmYjPHogYQNRzP3h5YLnIHdzBXMCKFUxbJCn2ul8dmtOJNiHfb0kg3wCQdkATyg67QbLDPE5j93IvLiX61+656wsVYOVEQY7Vw3ZN42+0EAq4+p",
    "WIL+hmVjPWFAlgEPSN/eYM0Qtr+5F5GXL7X6XffCx1oxUCGAUZ8rDjdzTMSMY6b6Dbhdq1Cel53/BACEBTxAyyMZjpJAVDa3IrLJb1qdVBYlPLKK",
    "NxjkokIn0jgB+Yz+4J/JTVrZUKnZuU9QIAzAA8wwyfAqVSK1OTYicz7S6jizqMGwlfjBILcseqIcB/owIHZrVsURduF3PrTSVtgteQpakUPElr/n",
    "PqujxaLCE8/q4RHbfDzPWREttlaeblYNx9j66znNSumxu1I9yaxo4VOYbL44LbUq6vZtVdjVAIi0Kitx7aVa5dn9XFXCes5IrIJiL6n7o1Sr4u7z",
    "Kr+lC3NVlKuAtxs969ITVxCM34FknWdwxyiz3xxzSH7/V4EQCcdq+YEHB0U6lw6TDzMjh/kplttjlSYlt27/RAiS+x2Q9dsMhhHI9J7bHdLxCyvI",
    "wsJmBXEwyC2LnijHgfQzAJYqq3E6X+qsbuUvVi0vkkSra2OAr61wDfqEDbLwO6A8m4M7oBh85pCHVH5khYBrXDhrGfgAiGminIUD11KnCy1Yag/A",
    "RqW7zj1BgzD4HWDGJIa3VBHVzLGH5HzLCiyRMK2WDzxwYdTnyhCZ/mcwWmYFnKDWU0+cINi/AxFmvsE6Q+z+c9chD3+zwi8kLKulBw4CjnauH1LW",
    "pplySVxBE8ltPf+JEQTndyDW5zkYI5DpPTc7pOODVpCFhWe1YCC4qxmJAY70mfvH4IW7tNEEf4DZaCWq4NZZTxAgzMADFCSy4apJZHVz3yEXv7TC",
    "JyRMq6UHDgKGdq4PyazG3j+MzJ+57K7YBMtxnf8EEIT1O0DLIxmOkkBUNjce0uSrVkhcw4N1QMEHl0RdzMQfd9yvAfistSrY1QXq/LXau1qzTrKV",
    "JVg3vHPaqhTWMzvdVgbBusmd51ZFg/Ugnngry6wb1nPfqjTrGZ6CK6M3635VXf4zXaqtroo/Vyy8XSPd6hwEr0FA6mh9Vz5d8bXX40cqrb/xiwDL",
    "a+koFQkKHb+ueNHr8YJRgm901SXYv/465u3qaf0aPGJ2V9rFlrDNnwhBcn8HZP82gzECmN7nFkQ2+b1KFZZSGFiRBxlTPpq5P7S8IzMxtl4FJF7s",
    "9idCkNzfAdnf5mCMgab3uaUQeejzKrVYymBgRR5kTQ46c2PoedeMCT+rwo1XWU7sZNjsnnhBML8DuUy+wTpDbP5zDyKv/F3lC0sRvFfXB5/csuiJ",
    "chxIzwPgrLsaSOzJI5VXfdHb1YxY10feFURvmg8+8a+Ln/iA4IAHYv08gzEGmL3n9kP26rpSwlbBvPJ4MMhFhU6k40ExByilXR3kkmCXPrGCYP4O",
    "pJLz4G9xHs85DEQ+9l1pkmAdg3u1ZOBEwGjN9SHNqjki81Q/Ea8Uqhl2QbALnzhA8AIPhGiegztGmX7nCEQmXa+Ig4Ue4RHsq8UHGgiJbm4c2pTH",
    "QO/6ABLYhuZWh+Rbhw38hA+y8jsg+9sYjBGGYABfQRgWvJcdR1iy1OjA+TnnD45qmeiJcnzMok3FXI8HDkaccmuVGrtMFkvktIJ2uO4QqVYXCl0D",
    "euS1AjpddxjJVhf2hflysf0fIev6bj3RkmC48vsfuQrz2tCfJckUqQ5e0RSnQHtkEaDiIqMl9BTPZmo0mDWnb0RNhmI+WjhU5ZXEwOzOJ9QKZEMA",
    "ViFqIBDxNhAKvO9wmPWPNjjTCpAz/cA6tzlhsewHAAAAAEBBYgBhAGEA9nzsEHFuiWXfhE3Pb2A6DqqdgIM8YziS82lGbA7lcD0uWhPvfIXXabY2",
    "pOpzfHlg+RUNqZwukrRng0JUPvWIKEE1KVjDM/Fiy8dYRoKzPQYGx5G12fwERlN9IAplCz0ecBsUf1IVunh5ZPkTDbFyWDGLb8WWmE/JdJhffO+F",
    "7gZ2UsaP66I/USSCDS/OCihspOOIfZjPjRP2aHC4H3pNS0c5E6MBfcyA0pmgo8nAc83kcjj+KF6+qDAJ+N56oTSA744GBgh9QEl12QGQhHN8sVv1",
    "PWLwfEwT0fBtKCoXGimaylkoHeiTF3WALICiHceilM//i3J2rDDSs498mA9CJEwwWpnFsxAjMZ8sO6w2PC3K+PBE9AmJST/3045vcZDP11SUC5d9",
    "sZ9GfS4+Giw/MUEqQa5XBvBdwVhz5J5Mcw7ByfMN0XT5Vo2q7K6xsuw4xOyyw5p7VceXCnj+bozaHSPSwbMNo8q3pKYgCZu0Z6QhKv9hRpR1gVd/",
    "3DMBUcjbEYNlqOLOUkY5eaIZCcKhGFMOE7kxDzIYDASFQAgBgiIECUIRQAlO2CFGUAgoIERAhIbtAQzWvO4A7CaY/+Id5FgUkikyLg+a07FBOZ/H",
    "2JMxgTOvR03CAD88BsADen2pATogIuYBwZBqMOYVUIDPwf/L6gC1BvOf3XF18gEV+PIy81coNcB6O9jyIjqwjlUOmMLAldc4pbDBD48B4AE9yg7I",
    "HyoyD3gMqQdTXgEdfA5WYFYNUGuY/+w+HiEFimMaBU9eGHxhlEpgSiMseR1K2H0VBGZvcORFAhZghCMeF+ABUhJiSAESFjtWMsCPMOQ1HZmwAbM5",
    "gDhw/rMx/npwgAY/XkJz2FIFrCsJO16gs9AKAVM4uPEahyRM8LNjADygx7ID8qECTAOKIfVgxiugBJ8O9r5YBykUgWCKjmHlk454BS9ejLyFDU7w",
    "uAAP8HhIhxRISNhjjgEKworXoYOdB6MNSgcplIBgio6hsIsFJ17GfoUNfngIAA/weEhDCjVM/FiOARbCiNeFg10Hq16sgxSUQDBFjaHIRQUfXsZw",
    "gRF+fAh+B3h5SEMKSkjsMZMBKsKG16GEXQdDXqyDNJRAMEWPYQE9Q4MLr+Dm36CQ9YTXtX9dZH3wOqoB/5jWC16nAey81gOvHxvwX2g94HUtYBda",
    "/7uOxsA/duv9rtMCO7/1vusO/gmrA6s70TMnwANLFWWHy8Eo2QNZheyCTddzWOHPdXWgESEvm9ijSZfjAUJdPrkwuwmPN/BA8IkzoCOG5BlTKwAx",
    "OHWVKyU+XUNy8OFc3jNw9P7GKAhMBNSaCpYMA1pdlUrC7PYeyb8DfBjyEFIdDWfMVgBhMOtKKCr8ugYOHrSd/4wdSdk7Dsh1ec8TbF3lA9HvQHji",
    "HsAbR/uM+RVAGvy6souEb9fAwQNt85+xI/UyjPnmp/ipNX/JQKDYlbUSlrftkQQ8QIaFPuRQxsIYaxYgHyy7EooK666Bgwc1cpihIwh4BwmiXdLT",
    "ML0xjxfggdiPa0AnhukfSy3AQrh2lS4Vxl1DBxvI4jJDRjXg0YJul5okTG+sx9PvQGTjOZAPIfAaUwtQEMZdhXrbg23X8MEC4vGaEaP7YQcL0l3S",
    "84LNK/tA+R2I/bgGdGKY/rHcAmyEd1fF3nYw7Ro+WIB4XjPC6H7kIIN6l4Q0DG/c4wU8EPvDP+AzzPYbayxANth3lfE2Cna60g58VJmnifrIvvSh",
    "gYCXnzQsb47HA/BAcuM5kA8h8BozC1APDl6FeZsHU13JB4qQ8z8xRvewQ4KGl/B5sLyBxwvwQPzGM5APQvAaMwtQH0y8Cp23mbDWlXSglgIPE/UI",
    "yh4kyHiZycH0pny8/A60Np4D+RACrzG1AAXh41Vovc0Kg11JB6o05n/ijiRlbPSCktff1w0IrFdepXUbY415rdHuVWd980Jq93DWnlf1dns166HX",
    "Kruasya9xH23qFo/vZ7ePay16lWOia2xsL1RjxvwAGwM+pBDORtvrFuA/Z+9GHpve/DzGj94ogaHGToCgcbBnD8vZ1hhfGceMOABWB7SkEItEz8W",
    "zwUICORefMi3Pfh6jR88UYPDDD2C0iNHufi5nfdiCDeMb90j9TsA40MaUtBg4sfCBbgBfi8Oz7c9+HuNHzxoNv8ZO5Kyf3zz7yWc1WD3Ch8ofgfi",
    "G89AfijBa0ywCxAUKL74sG/zYOQr/cAhBR4mqhEE6BhVLn4OeuSL+cUA+9v2SAIeIMNCH3Ios+KN9QvIAOvLur+3sPqyP2DrYjnN6nH7SotsV18Y",
    "t8IA3zxmgAdiP64BHSG+dwwHAz6B9GUP8DGMviwMWA6c/2wYvx8n4ISWv5ni0RdmrTDAN48Z8EDsj2tAJ4bpH0swYAecLxuAL8Lmy+KAaQU4zOpx",
    "qPQA8m6+NiNwFkhdvrQEpjVSyde78Q/z2/NIAh7AkxBDGpBmeYD1YmNh7MgN8Hu0HtP0AN3z0WXNBztdPCNh/tLyBbWULOzvj8cQeEC+lBigA6T6",
    "A9UXFkujCzfgr6b1aJMHUU4Mtxsf2Xk9Rg76aiza61lf2N8ajxTwAIyHZEiBJPkDnC8Oi75HjsDfo/WYJg/Qno9uZj7Y6XqMHPRrLNTrsxYY4JuP",
    "2e9A7MdlQAeEGQQcMA6LfddOEGAKGNIbOx/T9ADt+dJl5oOdbmdhHvSY5uK81Czy70MQdHlRi/a6NFDz4uGA758e9HmRlvi6dFD0osPGOb1WB3de",
    "QGsTvtQJjlpAjxjpew4Ot1ZAt5O+VAhnKaDRRAOf7sN68cf7wffkOac/C3DQJuQC0qLR03vC61dETAB2aoQgENEOzN0+1JTlb9IRFFAKgAKiLDIB",
    "/qQK7aqqqqqqmgF5AHsAfQAYk+nuitC+Zwf/RXwqeqZ3hJTEakyywP1ZgJSlHhlhu0nr7n5MXDvT8199qy8KAffogZOlLibYLk8YuzVvA3N6CKgP",
    "1lApFrdPLBmBvXlvOf0FUwg7q667vbI1bfm22OZ7J7tz9jHKSqtUZwTphQWgCszlCb/rPDIoXEs+o1EMqy1IvN2yaYNIQlI+UjpSUiq4TWLQd60w",
    "/JXfvHqTlObbPDSnq5XYEPHzOIRHSWm+DTbouUoLz+MXXs1roGkItJBK3HSF38ERCZIGMllDwCl9uJwJ/4HnTApgsihvSb2C5cKP3e2KMCaLtuxC",
    "vUKN4MdkwYIC8osCzUmzSRg4qlYQHCR+EY7TotkkBgisVhgdFL/JIwWoeUhNopbBuoRfv0TsyRIcB1CPE0DhN3Cdk828HdoLlhH+68YZyLBgRzpt",
    "lod/33zJDMuYhT77wYA/4AhYcXpGSHl2XhKPu7PAVfXXrzo7CZSNe+hhinoIHiAWHSa4iczrQRUJZwK/CeNP+WbVYMPVW2wqfvBCds0iU5NoT/wJ",
    "zaa0PO2Hz4KfUfEk3SzaqgT1ChMv8zHIQ0eebxbFan7xcM/yUUEe0RE8G+Ggx11TgerxVRNwOy0u3/5tPDueh5pbfSny7dHCs3RkdGSdcjbaoW/V",
    "Yjh4g5yo8s4pKCmrAwIJEUKjEGPOFCHJOiIYEIREgCAEGQYRKARUgiMENwiDCAkSCSECIiRuDzbYU7EiNvYkO9YQsTl2h2VX4RqZoAEh/xBYc3Y0",
    "ArB5u7gcc3CISVSGugMecGFx8aGxJJd9EB5yjJgcuwOzJXwxKJwanhiYRBx1XmsCMx7HnGly5uGkqD6z/TswPKebfHbFdnPHzyNuicUxDzP7hRtk",
    "Yg1oFRaoOTxa1l4Dk3OAbEpC43CMwtrMHECKsc/ovwN458SRD5g9L9nJPOYvMTgWjswv4fwYs8EBB3k1n0e2tGeEGn9jn1VT8xlSwD5z/h3gWycM",
    "fcbseXnH6hG/ib0xPzS7hMtjgg0IOYXAzlmjEdC2bdyNnWtFxFZ290zm70DipsZhOTAr+HF3lBoxNxbol1/C0THmwQGDejofR1y3GUGMt7Fnbo75",
    "fCmgzxz/DhDhBDo4cr/ZHAQPOSTWxm7H7CrcGxM8IGRoQOfgqHWjecw4G3MmyTEPl6L6zPbvwACn04Mj95vMQfCQQ2Js7HbMrsKpMcEDQoYCeg6O",
    "WveYx4yvMWeSPPNwKarPbP8ODHI6PThyv8kcJA85JbbGbs/sKlwZEzwgZCig5+CodY951Lgac2Q8RjSZ21Nj3qLsqq3TmM6vcp1zO2kstCq/cks0",
    "tlOrnOXc/hkLrcqv3OqM7dQsZ7m3a8ZCy/KrtzBjx1Gat+dQKuCBoJRUHUotYpxHVYPGh50YX3ER9h5EdLEW6yQf3dSWCSmCYpqy+CmUCeABVRZ3",
    "HYpFctiD1pARxFFsv1gISw9kO5krdSYfW2jCuBVNMUxZvBRqBvAAKsi6TuUyPeZha9AIYir2vvgIhwczHOz1Op+PbGnCiBVZMU5PME4gRe0z+9+B",
    "vVn6YGfMnpd3LBvxQ3zF0hkjwmUxdoMhEPbN/B9x7XNnURYDmr9Yxu56Jv8dSNKljjshjXn9RrtR/oi1WN1xIRwXSzYAFsKgzXmjVmuZ34y4mBD+",
    "j0ekGPuM/ncA75c474CZ5yWbfGN+JO5i9ceFcF8s2QAoDIM250dNLWF+NfpiQvg/HpFi7DP63wG8X+K8A2ael2zyjfmRGIzVHxfCibFkA6Bw4+Dm",
    "1OhKK+bNSIxpTiLkESnGPqP/DuAdJg48YPa8ySbhmL/EY6wOuShcGUs2AArhoM35UdtGexqVMSJ9Hnaxu57JfwcSLTUb5htRhI9po1ARm7GKxqVw",
    "aCz1AFEPgzYHR12XmedFaEw1cccjUoz7jP47gHOJyrC+yRrciBtFHXEaqzsuhFtjyQdAehi0OTjqusk8MVpjqok7HpFi3Gf03wGcS1SG9U3W4Ebc",
    "KOqI2VjdcTGcG0s2ABLCoM35UddNzJn7ARUHRm4ssvnHcaQYfUb/dwD0EuWwHDAV/Lg3SiHxGys+LgoXx9IOaHEs0Dk1OurEfDKKY3qn+F1tL8dE",
    "SzEOW+gYYy9OsbarY6xdXNNWO5Zqi0es7e9Y0i7GaUseYzXGKeZ2eoy1jGvcusdShbSWlljHzh454AEWJqwQ8KyogrYw0AfBIRkTBjJ7Qn4RfMcg",
    "5QATWwa6OYujSbXmnXDHmq3BIi8hBfZxAw/gMVFyiWdR1PQdQzwsDuqgkJDZM/LL4D8GaQeY2DLQzVkcTao1b4U/1mwlOPJSUnAfF+ABEBORmXjW",
    "Rk3fGOLD4qAOCg+ZPSK/ED5kkHKAiS0D3ZzF0aRa81Y4ZM3WYJKXkAL2mfPvAN8yYcgzxvM87zIkOTLfQkVmD8kvwo8M8gGmogz0OWs0YtI23sIj",
    "Q4aRIVayu2fyfwcS01SjJ+fMjrrT4Oj4YmGSdUT5JViSwRgDqMRDgOfgyMo3GcQFSdZZEq28RArYZ86/A3zXhFXPGM/zeNeQ6sj/QiSDVxk1GJJB",
    "IQOohAPA5uDIzncYRAZI1lkTVV5CCthnzr8DfNeEUc8Yz/O815DqyP/CI4NXGRXsyKAwA6iEAsBz0MjFlxtEBkfWuRNZXiIF3GfOvwN824SxZ4zP",
    "87xtSHbkH0Mjg2cZFczIoJABlCQCwHNw5OPtGmoDI0N+DLHJjZ4R/g4kZmpsWA/68gzPHDtWfhAehsml8dCmD9R+kjpu3uCYzk5B+abn1UamoaIO",
    "KM8nRfWZ7d+BAU2nBkduL9Ow0sFj8bfKw0D5NJ7X/EGaT6WjTwwO68TcOH/0iKbqjwGNnXIjUsA+c/47QKIJOHgCLW0aJh0MFnGVvBkon8bzmh+k",
    "+azKOTkYbefN6HmthzaS5RMU0yQVQHXHGoNeeRkpoM+c/x0g1QQcPAGWdg2zDoIlOHedCCs/mELAvXuy+UEan7KOmzcYU7NTUf7Q85pZb6xD4EA9",
    "3KG6xrSVx1td1cZ0KEAu0a2+MbWCpa3imA4ebnq4Gw601gQZAeEOHIjGkiL/geLON9AtpsgIGHHfDUSh/16wK2Ds+JBn7kG2G9YwYn7Audd/Gva3",
    "8VgNPEBVsnRY36QWeuyLMi6Y88rRcoTf15hBSGtVzsnBaDUT5Brw5hVclDDAmUcO8AAzk6XD+iK10GNgjMvuFQ0AlAQxTGttTHZ5NUppNzh1U1l1",
    "L0FDVDJTTXYwOWtqTDlQWkl5L1duS2Z2MXB5bjc5YWNwKy80NDQ1MTQ2NzgxNDkxMjE1MzE1NDVdgIL4EmAwCDgEVwxCIBGQCWCCFQKM4JIQU06Q",
    "1QdJ15g+j7eqamN6BuSSWn1jKoG8Las4plIBsS1k9HVA1owK1hw509GEIvJDR4fYaK9X6+aWQZeXqvZuCdS8VBSzEq0P+ry0xXfroOiletSyEl2Z",
    "74KvSqZUwX1zzEwq+j44c8iJVkRm5dx05LZSSddtR7qVpPBagiS/lVa8bk0SrlTvgY0B7aJ4vMQ+8LptRfESq2p/LRmLw0vsiq9bVgQvsbGFJSbJ",
    "vgEt1ELggQPCRU/CMr3Yw9FBC2J2jAhlkbB0YFx4KfLNvDHB+41DxesYzSBVogh1Bzzg7GXrAbOUMHtgHTIhVscOqmwIXw2CUaSO+aSPSr7VBFic",
    "jjmMIiWKUHe/A85eth4wm/NnDKxDCsTo2EWVPcJJMjEGtOoYgGRO51EkWfPS4nPMLk3V8gCkKD6I/Q4wNnFB3A==",
].joined()
