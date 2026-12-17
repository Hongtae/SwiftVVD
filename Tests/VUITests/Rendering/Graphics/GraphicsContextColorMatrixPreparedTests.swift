import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextColorMatrixPreparedTests: XCTestCase {
    private struct Input: Decodable {
        let scene: Int
        let scale: Int
        let color: [Double]
        let alpha: Double
        let linear: Bool
        let empty: Bool
        let columns: [Float]
        let threshold: Bool
        let premultiplied: Bool
        let reference: String
        let state: UInt32
        let matrix: String
    }

    private func decoded(_ text: String) throws -> Data {
        let stream = OutputStream.toMemory()
        let data = try XCTUnwrap(Data(base64Encoded: text, options: .ignoreUnknownCharacters))
        guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
        else { throw CocoaError(.fileReadCorruptFile) }
        return try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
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

    private func paint(_ original: inout GraphicsContext, input: Input) {
        original.addFilter(.colorMatrix(matrix(input.columns),
            isPremultiplied: input.premultiplied), options: input.linear ? .linearColor : [])
        original.drawLayer { child in
            if input.threshold {
                child.addFilter(.alphaThreshold(min: 0.2, max: 1,
                    color: Color(.sRGB, red: 0.125, green: 0.375,
                                 blue: 0.625, opacity: 0.625)))
            }
            if !input.empty {
                child.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 4)),
                    with: .color(Color(.sRGB, red: input.color[0],
                        green: input.color[1], blue: input.color[2], opacity: input.alpha)),
                    style: FillStyle(antialiased: false))
            }
        }
    }

    private func checkPreparedConstants(_ commands: RenderPassCountingCommandBuffer,
                                        context: GraphicsContext, input: Input,
                                        expectedMatrix: Data) throws {
        let bindings = try XCTUnwrap(context.deviceResources.imageTransferBindings)
        let table = ObjectIdentifier(bindings as AnyObject)
        var matrices: [Data] = []
        for encoder in commands.encoders {
            for (data, bindings) in zip(encoder.drawFragmentConstantUpdates, encoder.drawBindings) {
                // Five Half4 values precede the draw state and pass space.
                // Other fragment programs can also write 48 bytes.
                guard let data, data.count == 48 else { continue }
                let state = data.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self)
                }
                if state & 0xffff == 28 {
                    matrices.append(data)
                    XCTAssertEqual(bindings[0], table)
                }
            }
        }
        XCTAssertEqual(matrices.count, 1)
        if let constants = matrices.first {
            XCTAssertEqual(constants.prefix(expectedMatrix.count), expectedMatrix)
            let state = constants.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self) }
            XCTAssertEqual(state, input.state)
            // The operation can be linear while the receiver is encoded.
            XCTAssertEqual(constants.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 44, as: UInt32.self)
            }, 0)
        }
    }

    @MainActor func testOriginalMatricesUsePreparedOperationSpacesAndPreserveReplay() async throws {
        let inputs = try JSONDecoder().decode([Input].self, from: decoded(colorMatrixReferences))
        XCTAssertEqual(inputs.count, 180)
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            var retainedResources: AnyObject?
            defer { retainedResources = nil }
            for input in inputs {
                let size = CGSize(width: 8 * input.scale, height: 8 * input.scale)
                let expected = try decoded(input.reference)
                let expectedMatrix = try XCTUnwrap(Data(base64Encoded: input.matrix))
                XCTAssertEqual(expected.count, Int(size.width * size.height) * 4)
                var first: Data?
                for replay in [false, true] {
                    for _ in 0..<2 {
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                        commands.captureVertices = true
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: .init(), viewport: CGRect(origin: .zero, size: size),
                            contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                            commandBuffer: commands))
                        retainedResources = context.deviceResources
                        context.clear(with: .clear)
                        if replay {
                            var source = context.recordingContext(size: size)
                            source.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                            paint(&source, input: input)
                            let contents = source.recording!.moveContents()
                            let root = try XCTUnwrap(contents.rootLayer)
                            let items = root.items
                            let child = (items.first as? RBDisplayList.LayerItem)?.layer
                            let style = items.first?.style
                            let admitted = context.drawPreparedRoot(root, sourceProfile: contents.profile)
                            XCTAssertEqual(admitted, .rendered)
                            if admitted == .rejected { contents.draw(in: context) }
                            XCTAssertEqual(root.items.map(ObjectIdentifier.init), items.map(ObjectIdentifier.init))
                            XCTAssertTrue((root.items.first as? RBDisplayList.LayerItem)?.layer === child)
                            XCTAssertTrue(root.items.first?.style === style)
                        } else {
                            context.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                            paint(&context, input: input)
                        }
                        context.finish()
                        try checkPreparedConstants(commands, context: context, input: input,
                                                   expectedMatrix: expectedMatrix)
                        let done = expectation(description: "prepared color matrix")
                        commands.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done], timeout: 20)
                        let pixels = Data(try readGraphicsRGBA8(context.backdrop, device: device,
                                                               clampsRGBToAlpha: false))
                        XCTAssertEqual(pixels.count, expected.count)
                        let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max()!
                        XCTAssertLessThanOrEqual(maximum, 2, "scene \(input.scene), scale \(input.scale), replay \(replay)")
                        if let first { XCTAssertEqual(pixels, first) } else { first = pixels }
                    }
                }
            }
        }
    }
}

private let colorMatrixReferences = """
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
OL1++l9/MjUCcAUI+AE=
"""
