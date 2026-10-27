import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class GraphicsContextBrightnessContrastTests: XCTestCase {
    @MainActor
    func testPublicColorChainCopiesKeepPreparedFunctionOwners() async throws {
        let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
            forResource: "bounded_color", withExtension: "spv")))
        let library = ShaderLibrary(data: source)
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 20)
        for order in 0..<2 {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            if order == 0 {
                context.addFilter(.brightness(0.2))
                context.addFilter(.contrast(1.25))
            } else {
                context.addFilter(.contrast(1.25))
                context.addFilter(.brightness(0.2))
            }
            context.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 12)), with: .shader(VUI.Shader(
                function: ShaderFunction(library: library, name: "bounded_color"),
                arguments: [.float(0.25), .float(0.125)])), style: .init(antialiased: false))
            let contents = list.moveContents()
            let root = try XCTUnwrap(contents.rootLayer)
            let original = try XCTUnwrap(root.singleItem)
            XCTAssertNil(original.style)
            let firstBuilder = RBDisplayList.Builder()
            firstBuilder.setProfile(.init(rawValue: 2))
            let secondBuilder = RBDisplayList.Builder()
            secondBuilder.setProfile(.init(rawValue: 2))
            let copies = [root.copy(using: firstBuilder), root.copy(using: secondBuilder)]
            var heads: [RBColorMatrixFn] = []
            for copy in [root] + copies {
                guard let wrapper = copy.singleItem as? RBDisplayList.LayerItem,
                      let layer = wrapper.layer,
                      let filter = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix> else {
                    XCTFail("The public chain did not prepare one retained color filter, order=\(order)")
                    continue
                }
                XCTAssertNil(wrapper.style)
                XCTAssertNil(filter.next)
                XCTAssertEqual(filter.filter.options, [])
                XCTAssertEqual(layer.colorInfo, RBColorInfo())
                let head = filter.filter.function
                let next = try XCTUnwrap(head.next)
                XCTAssertNil(next.next)
                if order == 0 {
                    XCTAssertTrue(head is RBColorStyle.MatrixFn<RBColorStyle.Contrast>)
                    XCTAssertTrue(next is RBColorStyle.MatrixFn<RBColorStyle.Brightness>)
                } else {
                    XCTAssertTrue(head is RBColorStyle.MatrixFn<RBColorStyle.Brightness>)
                    XCTAssertTrue(next is RBColorStyle.MatrixFn<RBColorStyle.Contrast>)
                }
                heads.append(head)
            }
            if heads.count == 3 {
                XCTAssertFalse(heads[0] === heads[1])
                XCTAssertFalse(heads[0] === heads[2])
                XCTAssertFalse(heads[1] === heads[2])
                XCTAssertFalse(heads[0].next === heads[1].next)
                XCTAssertFalse(heads[0].next === heads[2].next)
                XCTAssertFalse(heads[1].next === heads[2].next)
            }
            XCTAssertTrue(root.singleItem === original)
            XCTAssertNil(original.style)
            withExtendedLifetime((firstBuilder, secondBuilder, contents)) {}
        }
    }

    @MainActor
    func testPublicCustomPaintKeepsBothColorFunctionOrders() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "bounded_color", withExtension: "spv")))
            let libraries = (0..<2).map { _ in ShaderLibrary(data: source) }
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "brightness_contrast_chain", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete color-chain reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(references.count, 3840)
            for order in 0..<2 {
                let size = CGSize(width: 24, height: 20)
                let library = libraries[order]
                var calls = 0
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { preconditionFailure("Missing Canvas symbol") }
                    receiver.draw(symbol, in: CGRect(origin: .zero, size: size))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        var paint = context
                        if order == 0 {
                            paint.addFilter(.brightness(0.2))
                            paint.addFilter(.contrast(1.25))
                        } else {
                            paint.addFilter(.contrast(1.25))
                            paint.addFilter(.brightness(0.2))
                        }
                        let shader = VUI.Shader(function: ShaderFunction(library: library, name: "bounded_color"),
                            arguments: [.float(0.25), .float(0.125)])
                        paint.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 12)),
                            with: .shader(shader), style: FillStyle(antialiased: false))
                    }.frame(width: size.width, height: size.height).tag(0)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let texture = context.backdrop
                XCTAssertTrue(texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .rgba16Float)
                let raw = try read(texture, queue: queue)
                let bytesPerPixel = texture.pixelFormat.bytesPerPixel
                for y in 0..<20 {
                    XCTAssertEqual(raw.subdata(in: (y * 256 + 24 * bytesPerPixel)..<((y + 1) * 256)),
                                   Data(count: 256 - 24 * bytesPerPixel))
                }
                var actual = raw
                if texture.pixelFormat == .rgba16Float {
                    actual = Data(count: raw.count)
                    for y in 0..<20 {
                        for x in 0..<24 {
                            func value(_ channel: Int) -> Float {
                                let offset = y * 256 + x * 8 + channel * 2
                                return Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8))
                            }
                            let alpha = min(max(value(3), 0), 1)
                            for channel in 0..<4 {
                                let component = channel == 3 ? alpha : min(max(value(channel), 0), alpha)
                                actual[y * 256 + x * 4 + channel] = UInt8((component * 255).rounded())
                            }
                        }
                    }
                }
                let expected = references.subdata(in: (order * 1920)..<((order + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(raw.subdata(in: 5120..<raw.count), Data(count: raw.count - 5120))
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "order=\(order)")
                if let folder = ProcessInfo.processInfo.environment["VUI_BRIGHTNESS_CONTRAST_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(order).rgba"))
                    try raw.write(to: root.appendingPathComponent("\(order).raw"))
                    try JSONSerialization.data(withJSONObject: ["order": order, "calls": calls,
                        "maximum": maximum, "format": String(describing: texture.pixelFormat),
                        "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(order).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private func complete(_ commands: CommandBuffer) throws {
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<CommandBufferError?>(nil)
        commands.addCompletedHandler { _, error in
            failure.withLock { $0 = error }
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
        XCTAssertNil(failure.withLock { $0 })
    }

    private func read(_ texture: Texture, queue: CommandQueue) throws -> Data {
        let output = try XCTUnwrap(queue.device.makeBuffer(length: 256 * texture.height + 4096,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let pointer = try XCTUnwrap(output.contents())
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
        output.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            to: output, destinationOffset: .init(offset: 0, imageWidth: 256 / texture.pixelFormat.bytesPerPixel,
                                               imageHeight: texture.height),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
        try complete(commands)
        return Data(bytes: pointer, count: output.length)
    }
}
