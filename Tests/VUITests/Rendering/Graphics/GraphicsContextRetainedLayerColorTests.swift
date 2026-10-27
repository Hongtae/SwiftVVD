import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextRetainedLayerColorTests: XCTestCase {
    private let size = CGSize(width: 24, height: 24)
    private var retainedDeviceResources: AnyObject?

    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testRepeatedFilteredLayerReplayPreservesRetainedPaint() throws {
        let device = try makeGraphicsTestDeviceContext()
        for count in [1, 2] {
            for linear in [false, true] {
                let list = RBDisplayList(viewport: CGRect(origin: .zero, size: size))
                var recorder = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(),
                                  viewport: CGRect(origin: .zero, size: size),
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                recorder.addFilter(.colorMultiply(Color(.sRGB, red: 0.5, green: 0.75, blue: 0.25)),
                                   options: linear ? .linearColor : [])
                recorder.drawLayer { child in
                    for index in 0..<count {
                        child.fill(Path(CGRect(x: 2 + index * 10, y: 4, width: 8, height: 8)),
                                   with: .color(.white), style: .init(antialiased: false))
                    }
                }
                let contents = list.moveContents()
                let group = try XCTUnwrap(contents.items.first)
                guard case let .layer(child, _) = group.contents else {
                    return XCTFail("Expected a retained public layer")
                }
                let originals = try child.items.map { item in
                    try XCTUnwrap(item as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                }
                let colors = originals.map { $0.fill.value.components }
                let key = "\(count)-\(linear)"
                let unfiltered = try render(child, device: device, name: "\(key)-unfiltered")
                let first = try render(contents, device: device, name: "\(key)-first")
                let second = try render(contents, device: device, name: "\(key)-second")
                let message = "items=\(count), linear=\(linear)"
                XCTAssertNotEqual(first, unfiltered, "Filter must affect the output: \(message)")
                assertSamePixels(first, second, "Repeated replay: \(message)")
                XCTAssertEqual(originals.map { $0.color!.components }, colors, "Recorded paint: \(message)")
                XCTAssertEqual(originals.map { $0.fill.value.components }, colors, "Prepared paint: \(message)")
                assertSamePixels(try render(child, device: device, name: "\(key)-reused"), unfiltered,
                                 "Unfiltered reuse: \(message)")
            }
        }
    }

    private func assertSamePixels(_ actual: [UInt8], _ expected: [UInt8], _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, message, file: file, line: line)
        let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertEqual(maximum, 0, message, file: file, line: line)
    }

    private func render(_ contents: any RBLayerExecutionContents,
                        device: GraphicsDeviceContext, name: String) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        contents.draw(in: context)
        context.finish()
        let done = expectation(description: "Retained layer color readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let folder = ProcessInfo.processInfo.environment["VUI_RETAINED_LAYER_COLOR_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent("\(name).rgba"))
        }
        return pixels
    }
}
