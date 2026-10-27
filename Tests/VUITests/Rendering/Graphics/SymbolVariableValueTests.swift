import Foundation
import VVD
import XCTest
@testable import VUI

final class SymbolVariableValueTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() { retainedDeviceResources = nil }

    private var factories: [(Double?) -> VUI.Image] {
        [
            { Image(systemName: "wifi", variableValue: $0) },
            { Image("fixture", variableValue: $0) },
            { Image("fixture", variableValue: $0, label: Text("label")) },
            { Image(decorative: "fixture", variableValue: $0) },
        ]
    }

    func testVariableImageEqualityPreservesTheInputPrecisionBoundary() {
        let values: [Double?] = [nil, 0, -0.0, Double.leastNonzeroMagnitude, -Double.leastNonzeroMagnitude,
            0.1, Double(Float(0.1)), 0.5, 0.500000001, Double(Float(0.5).nextUp),
            -1, 1, 2, Double.greatestFiniteMagnitude, .infinity, -.infinity, .nan]
        let classes = [0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 5, 6, 7, 8, 8, 9, -1]
        for (factoryIndex, factory) in factories.enumerated() {
            let images = values.map(factory)
            let clones = values.map(factory)
            for a in images.indices {
                for b in clones.indices {
                    XCTAssertEqual(images[a] == clones[b], classes[a] >= 0 && classes[a] == classes[b],
                        "factory \(factoryIndex), inputs \(a), \(b)")
                }
            }
        }
    }

    func testImageCopiesRemainEqualWhenTheirVariableValueIsNaN() {
        for factory in factories {
            let image = factory(.nan)
            let copy = image
            XCTAssertEqual(image, copy)
            XCTAssertNotEqual(image, factory(.nan))
        }
    }

    func testVectorResolutionReceivesTheCanonicalVariableValue() throws {
        let inputs: [(Double, Double)] = [
            (0.1, 0.10000000149011612),
            (0.500000001, 0.5),
            (Double.leastNonzeroMagnitude, 0),
            (-Double.leastNonzeroMagnitude, -0.0),
            (Double.greatestFiniteMagnitude, .infinity),
        ]
        for (input, expected) in inputs {
            let image = Image(systemName: "heart.fill", variableValue: input)
            let symbol = try XCTUnwrap(image.provider.makeVectorSymbol())
            let actual = try XCTUnwrap(symbol.identity.variableValue)
            XCTAssertEqual(actual.bitPattern, expected.bitPattern)
        }
    }

    func testCanvasVariableInputsSurviveImmediateAndRecordedDrawing() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 48, height: 48)
        let inputs = [0.1, Double(Float(0.1)), 0.5, 0.500000001]
        let expected = [0.10000000149011612, 0.10000000149011612, 0.5, 0.5]
        var immediate: [[UInt8]] = []
        for recorded in [false, true] {
            for index in inputs.indices {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                var environment = EnvironmentValues()
                environment.font = .system(size: 24)
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                    environment: environment, viewport: frame, contentOffset: .zero,
                    contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
                retainedDeviceResources = context.deviceResources
                context.clear(with: .clear)
                func paint(_ drawing: inout GraphicsContext) throws {
                    var resolved = drawing.resolve(Image(systemName: "wifi", variableValue: inputs[index]))
                    let symbol = try XCTUnwrap(resolved.resolved.symbol)
                    XCTAssertEqual(symbol.identity.variableValue, expected[index])
                    resolved.shading = .color(.white)
                    drawing.draw(resolved, at: CGPoint(x: 24, y: 24))
                }
                if recorded {
                    var recorder = context.recordingContext(size: frame.size)
                    try paint(&recorder)
                    try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
                } else { try paint(&context) }
                let complete = expectation(description: "variable image rendering")
                commands.addCompletedHandler { _ in complete.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [complete], timeout: 10)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                XCTAssertTrue(pixels.contains { $0 > 0 })
                if recorded { XCTAssertTrue(pixels == immediate[index]) }
                else { immediate.append(pixels) }
            }
        }
        XCTAssertTrue(immediate[0] == immediate[1])
        XCTAssertTrue(immediate[2] == immediate[3])
    }
}
