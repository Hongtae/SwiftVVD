import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextFilterExecutionBoundaryTests: XCTestCase {
    @MainActor
    func testCompatibleGaussianChainUsesCombinedVariance() async throws {
        try await checkScenes(Array(0..<12))
    }

    @MainActor
    func testPublicLayerRetainsContributingOperationOutsideCapturedClip() async throws {
        try await checkScenes([12, 14, 16, 17])
    }

    @MainActor
    func testDirectDrawOutsideCapturedClipIsRejected() async throws {
        try await checkScenes([13, 15])
    }

    @MainActor
    func testNonpositiveBlurDoesNotGroupDestructiveCoverage() async throws {
        try await checkScenes([18, 19, 21, 22, 23, 24, 25, 26, 27, 29])
    }

    @MainActor
    func testIdentityProjectionRetainsRasterBoundary() async throws {
        try await checkScenes([20, 28])
    }

    @MainActor
    func testSelectionAndLayerNegativeControls() async throws {
        try await checkScenes([30, 31, 32, 33, 34, 35, 36, 38, 39])
    }

    @MainActor
    func testTransparentPrimitiveLayerReplay() async throws {
        try await checkScenes([37])
    }

    @MainActor
    private func checkScenes(_ scenes: [Int]) async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkScenes(scenes, device: device)
        }
    }

    private func checkScenes(_ scenes: [Int], device: GraphicsDeviceContext) throws {
        let size = CGSize(width: 32, height: 32)
        var retainedDeviceResources: AnyObject?
        for scene in scenes {
            let compressed = try XCTUnwrap(Data(base64Encoded: executionBoundaryReferences[scene]!))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid reference")
                return
            }
            let reference = Array(try XCTUnwrap(
                output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(reference.count, 4096)
            var immediate: [UInt8] = []
            for recorded in [false, true] {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var context = try XCTUnwrap(GraphicsContext(
                    sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size),
                    contentOffset: .zero, contentScaleFactor: 1,
                    resolution: size, commandBuffer: commands))
                retainedDeviceResources = context.deviceResources
                context.clear(with: .clear)
                if recorded {
                    var recorder = context.recordingContext(size: size)
                    filterExecutionBoundaryScene(&recorder, scene: scene)
                    recorder.recording!.moveContents().draw(in: context)
                } else {
                    filterExecutionBoundaryScene(&context, scene: scene)
                }
                if scene == 13 && !recorded {
                    // Nonfinite transformed bounds are outside the admitted
                    // selection shortcut. This checks metadata, not GPU ink.
                    var overflow = context
                    overflow.transform = CGAffineTransform(
                        scaleX: CGFloat.greatestFiniteMagnitude, y: 1)
                    XCTAssertFalse(overflow.isSourceBoundsOutsideDestination(
                        CGRect(x: 2, y: 0, width: 2, height: 1)))
                }
                context.finish()
                let done = expectation(description: "filter boundary readback")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let actual = try readGraphicsRGBA8(context.backdrop, device: device)
                if let directory = ProcessInfo.processInfo.environment["VUI_FILTER_BOUNDARY_CAPTURE_DIRECTORY"] {
                    let folder = URL(fileURLWithPath: directory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data(actual).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
                }
                let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertLessThanOrEqual(maximum, 2,
                    "scene \(scene), recorded \(recorded), maximum \(maximum)")
                if recorded { XCTAssertTrue(actual == immediate, "scene \(scene), replay differs") }
                else { immediate = actual }
            }
        }
        withExtendedLifetime(retainedDeviceResources) {}
    }
}

private func filterExecutionBoundaryScene(_ context: inout GraphicsContext, scene: Int) {
    let full = CGRect(x: 0, y: 0, width: 32, height: 32)
    let plain = FillStyle(antialiased: false)
    if scene >= 30 {
        context.fill(Path(full), with: .color(.blue), style: plain)
        context.blendMode = scene == 30 || scene == 34 ? .normal : .copy
        if scene >= 36 && scene <= 38 {
            context.drawLayer { layer in
                if scene == 38 { layer.opacity = 0 }
                if scene != 36 {
                    layer.fill(Path(full), with: .color(scene == 37 ? .clear : .red), style: plain)
                }
            }
            return
        }
        if scene >= 33 {
            context.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 16)), style: plain)
        }
        if scene == 34 || scene == 39 { context.addFilter(.brightness(0)) }
        else if scene == 35 { context.addFilter(.blur(radius: 0)) }
        else { context.addFilter(.projectionTransform(ProjectionTransform(.identity))) }
        let rect = scene == 31 ? CGRect(x: 12.25, y: 12.25, width: 8.5, height: 8.5)
            : scene == 34 || scene == 35 ? CGRect(x: 1, y: 1, width: 4, height: 4)
            : scene == 39 ? CGRect(x: 4, y: 4, width: 24, height: 24)
            : CGRect(x: 12, y: 12, width: 8, height: 8)
        context.fill(Path(rect), with: .color(.red),
                     style: scene == 32 ? FillStyle() : plain)
        return
    }
    if scene < 12 {
        let pair = scene / 2
        let radii: [(CGFloat, CGFloat)] = [(1, 1), (0.5, 0.5), (2, 2), (1, 2), (1, 1), (1, 1)]
        let (first, second) = radii[pair]
        if pair == 5 {
            context.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 16)), style: plain)
        }
        if scene % 2 == 0 {
            context.addFilter(.blur(radius: first))
            context.addFilter(.blur(radius: second))
        } else {
            context.addFilter(.blur(radius: sqrt(first * first + second * second)))
        }
        let rect = pair == 4 ? CGRect(x: 0, y: 12, width: 8, height: 8)
            : CGRect(x: 12, y: 12, width: 8, height: 8)
        context.fill(Path(rect), with: .color(.white))
        return
    }
    context.fill(Path(full), with: .color(.blue), style: plain)
    context.blendMode = .copy
    let small = CGRect(x: 1, y: 1, width: 4, height: 4)
    let large = CGRect(x: 4, y: 4, width: 24, height: 24)
    let clip = CGRect(x: 8, y: 8, width: 16, height: 16)
    if scene == 12 || scene == 16 {
        context.drawLayer { layer in
            layer.clip(to: Path(clip), style: plain)
            layer.addFilter(.brightness(0))
            layer.fill(Path(scene == 12 ? small : large), with: .color(.red), style: plain)
        }
    } else if scene == 13 {
        context.clip(to: Path(clip), style: plain)
        context.addFilter(.brightness(0))
        context.fill(Path(small), with: .color(.red), style: plain)
    } else if scene == 14 || scene == 17 {
        context.clip(to: Path(clip), style: plain)
        context.addFilter(.brightness(0))
        context.drawLayer { layer in
            layer.fill(Path(scene == 14 ? small : large), with: .color(.red), style: plain)
        }
    } else if scene == 15 {
        context.clip(to: Path(clip), style: plain)
        context.addFilter(.colorMatrix(ColorMatrix()))
        context.fill(Path(small), with: .color(.red), style: plain)
    } else {
        if scene == 29 {
            context.clip(to: Path(clip), style: plain)
        }
        switch scene {
        case 18, 29: context.addFilter(.blur(radius: 0))
        case 19: context.addFilter(.blur(radius: -1))
        case 20: context.addFilter(.projectionTransform(ProjectionTransform(.identity)))
        case 21: context.addFilter(.blur(radius: 0.001))
        case 22: context.addFilter(.blur(radius: 0.1))
        case 23: context.addFilter(.blur(radius: 0.249))
        case 24: context.addFilter(.blur(radius: 0.25))
        case 26: context.addFilter(.shadow(color: .clear, radius: 0))
        case 27: context.addFilter(.shadow(color: .clear, radius: 0, options: .shadowOnly))
        case 28: context.addFilter(.projectionTransform(ProjectionTransform(.identity)), options: .linearColor)
        default: break
        }
        context.fill(Path(CGRect(x: 12, y: 12, width: 8, height: 8)), with: .color(.red), style: plain)
    }
}

private let executionBoundaryReferences: [Int: String] = [
    30: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    31: "KLUv/WAAD9UCABQCAAQBAQQcBgccIAcIIADDKy7D3zE03wD/ODz/3zE13zXfFIAwbYG5HCVpC/4PlCMDJtiBAyQs6uBVl7Jsh2essVkD3FjKDmXtDr6wArixlB3KWhcMaj8YAQ==",
    32: "KLUv/WAAD80CABQCAAQBAQQcBgccIAcIIADDKy7D3zE03wD/ODz/3zE13zXfFIAwbYG5HKldCf4HyZAFE+zowQKrNjDVoyzb6RrsbNYIN46yP63dyRhYCDeOsj+tdemg9oMR",
    33: "KLUv/WAADzUDAAQCAIj//wQBAQQcBgccIAcIIMMrLsPfMTTf/zg8/98xNd8agLBj0xwdjA/+wZ1VA2Y1DpJTLr3TGtjB8lYbmNJRVndag51trYGZo8xPC+w0BqsG1xxlPy290xQDU3UyZwLJGvgvCQ==",
    34: "KLUv/WAAD10AACAAiP//AQD5518i",
    35: "KLUv/WAAD10AACAAiP//AQD5518i",
    36: "KLUv/WAAD10AACAAiP//AQD5518i",
    37: "KLUv/WAAD0UAAAgAAQD894EQ",
    38: "KLUv/WAAD10AACAAiP//AQD5518i",
    39: "KLUv/WAAD9UAADgAiP///zg8BQDtToXEDd6HuflAgmkkUF0i",
    0: "KLUv/WAAD50FAEKGFx+wMQHWUv7AaII64Bqvh6BLJDZHhJACR5wryEPJM98D//+fPfhEgeiBj6l1LBECQHE5luLBJU10YpO4gZ8bNERhIKMgLdi8dtGc8QzXitZnaoFYbBFCp6cuK17N5wNoqDA8kJcBIFIOUTwS/69EEqnoGilcb7caPN3hoEnjgyWHB0nrg7lSDeLkg5XPVh8DmQFQKdZgdkmBgSJ4xe9AJnv1C1HbQZ7/FRI4VCCg0DIx",
    1: "KLUv/WAAD50FAEKGFx+wMQHWUv7AaII64Bqvh6BLJDZHhJACR5wryEPJM98D//+fPfhEgeiBj6l1LBECQHE5luLBJU10YpO4gZ8bNERhIKMgLdi8dtGc8QzXitZnaoFYbBFCp6cuK17N5wNoqDA8kJcBIFIOUTwS/69EEqnoGilcb7caPN3hoEnjgyWHB0nrg7lSDeLkg5XPVh8DmQFQKdZgdkmBgSJ4xe9AJnv1C1HbQZ7/FRI4VCCg0DIx",
    2: "KLUv/WAAD00DAJQCAAECAwIBAAEMKzcrDAIrncXIxZ0rAAM2xvn8+cY2AzfI/P/8yDcAAAAvqEA+oBcJhQLRSvxUPJT/kSQOjQEpXctXDpZ44yDpabAUYxD0qp2DxDHIkNKFt/Mr0wwyiEMmA40aKFUlBA==",
    3: "KLUv/WAAD00DAJQCAAECAwIBAAEMKzcrDAIrncXIxZ0rAAM2xvn8+cY2AzfI/P/8yDcAAAAvqEA+oBcJhQLRSvxUPJT/kSQOjQEpXctXDpZ44yDpabAUYxD0qp2DxDHIkNKFt/Mr0wwyiEMmA40aKFUlBA==",
    4: "KLUv/WAAD+0JABJMKSNwsQqcfwSj6BpgLVIS6gzF0sKkjja9CwkmOjCWFNlS8t77Hvr///9HOc1ExtgCNkaWmJOMvZ04EsHCtMbW0DCLIDlJL0MmEhiuhQagLS6DIGIgKx/LQxUQF5ZhF6JAPcvBv+6LDVTNg6WwDrOCmviujSgSogKDOQhQkFSQ1us6qDRPJE1S9DQKdPsrOyQujCMdZomIY91+B0xiAo/X1+V2zavXB4DAqAA+cKGITQAiDr74/x+QACiAggmprmqf4ojdeDD8+CD49oP384N27QfrzQ/Sjw9O2g/K5gflUD+DIgC7GN7bXOokhb3DBgQp+JFBFABAGO9dSxoL8iAqBgiMt2mJ9ZaSt28xUYVC//hXQgJALHWT3NmV5P1PGGEMxtt+70t2alBmFqXb5uBX+iHDFz6EHDio9o8G",
    5: "KLUv/WAAD+0JABJMKSNwsQqcfwSj6BpgLVIS6gzF0sKkjja9CwkmOjCWFNlS8t77Hvr///9HOc1ExtgCNkaWmJOMvZ04EsHCtMbW0DCLIDlJL0MmEhiuhQagLS6DIGIgKx/LQxUQF5ZhF6JAPcvBv+6LDVTNg6WwDrOCmviujSgSogKDOQhQkFSQ1us6qDRPJE1S9DQKdPsrOyQujCMdZomIY91+B0xiAo/X1+V2zavXB4DAqAA+cKGITQAiDr74/x+QACiAggmprmqf4ojdeDD8+CD49oP384N27QfrzQ/Sjw9O2g/K5gflUD+DIgC7GN7bXOokhb3DBgQp+JFBFABAGO9dSxoL8iAqBgiMt2mJ9ZaSt28xUYVC//hXQgJALHWT3NmV5P1PGGEMxtt+70t2alBmFqXb5uBX+iHDFz6EHDio9o8G",
    6: "KLUv/WAADxUIADJJISOQAS4A0HRio1QKCwgTAYCZaMEwWr1sYzvIUG4r3aV8bkqSPf////8HRHGoyroCLquiHAUZ3t5h8aR34SpsPWF7/BX0QgLCtjZBAF1aPBcnk6OBrvQgysxkDcra5EcCkJ7cVAnvYlKXiwP4LjWJjj3KSa1i6ZTxDxIGYhDwvbk3PNfY2QOAmagwOgBwhwQAABIOIoqd+AdiIIIICJocACmvifXAwWCONwisNnh+rkGz+mD5mQbJ2gfrpxqk1Qe/fQkOdZEJtSarTmKPa7E46iKpqMdR6y55SF+YL/pzv4Fj8AjQpPdGcFDGawL0dzgAYZn83tVwQV245RV9lHpYAw==",
    7: "KLUv/WAADxUIADJJISOQAS4A0HRio1QKCwgTAYCZaMEwWr1sYzvIUG4r3aV8bkqSPf////8HRHGoyroCLquiHAUZ3t5h8aR34SpsPWF7/BX0QgLCtjZBAF1aPBcnk6OBrvQgysxkDcra5EcCkJ7cVAnvYlKXiwP4LjWJjj3KSa1i6ZTxDxIGYhDwvbk3PNfY2QOAmagwOgBwhwQAABIOIoqd+AdiIIIICJocACmvifXAwWCONwisNnh+rkGz+mD5mQbJ2gfrpxqk1Qe/fQkOdZEJtSarTmKPa7E46iKpqMdR6y55SF+YL/pzv4Fj8AjQpPdGcFDGawL0dzgAYZn83tVwQV245RV9lHpYAw==",
    8: "KLUv/WAAD3UFACQFAAEABggJCAYDABcfIiMiHxcNBQA7T1hbWE87IQMAaI2eop6NaBYGAQAAjL3U2tS9jE8eCAEAndTt9O3UWSIJAQCi2/X79duiWyMAAAAAAAABAFaoQPqAh4AECHItIRWeEf8PiZmodI0DCDj6n043/AI6aAr5YAl9kAQ+eCe0QXt3kC9NB+OQ12IcoSyvO1l2tJXInpn6mQQEHVugIqGrahSh4OEkGLaT/FsQBQ==",
    9: "KLUv/WAAD3UFACQFAAEABggJCAYDABcfIiMiHxcNBQA7T1hbWE87IQMAaI2eop6NaBYGAQAAjL3U2tS9jE8eCAEAndTt9O3UWSIJAQCi2/X79duiWyMAAAAAAAABAFaoQPqAh4AECHItIRWeEf8PiZmodI0DCDj6n043/AI6aAr5YAl9kAQ+eCe0QXt3kC9NB+OQ12IcoSyvO1l2tJXInpn6mQQEHVugIqGrahSh4OEkGLaT/FsQBQ==",
    10: "KLUv/WAAD50FAEKGFx+wMQHWUv7AaII64Bqvh6BLJDZHhJACR5wryEPJM98D//+fPfhEgeiBj6l1LBECQHE5luLBJU10YpO4gZ8bNERhIKMgLdi8dtGc8QzXitZnaoFYbBFCp6cuK17N5wNoqDA8kJcBIFIOUTwS/69EEqnoGilcb7caPN3hoEnjgyWHB0nrg7lSDeLkg5XPVh8DmQFQKdZgdkmBgSJ4xe9AJnv1C1HbQZ7/FRI4VCCg0DIx",
    11: "KLUv/WAAD50FAEKGFx+wMQHWUv7AaII64Bqvh6BLJDZHhJACR5wryEPJM98D//+fPfhEgeiBj6l1LBECQHE5luLBJU10YpO4gZ8bNERhIKMgLdi8dtGc8QzXitZnaoFYbBFCp6cuK17N5wNoqDA8kJcBIFIOUTwS/69EEqnoGilcb7caPN3hoEnjgyWHB0nrg7lSDeLkg5XPVh8DmQFQKdZgdkmBgSJ4xe9AJnv1C1HbQZ7/FRI4VCCg0DIx",
    12: "KLUv/WAAD60AADAAAP84PP8EAHkFH9oHRgUupz8FbA==",
    13: "KLUv/WAAD10AACAAiP//AQD5518i",
    14: "KLUv/WAAD60AADAAAP84PP8EAHkFH9oHRgUupz8FbA==",
    15: "KLUv/WAAD10AACAAiP//AQD5518i",
    16: "KLUv/WAAD8UAADAA/zg8/wAFAO2gguEGxgdXuelOxKACVw==",
    17: "KLUv/WAAD8UAADAA/zg8/wAFAO2gguEGxgdXuelOxKACVw==",
    18: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    19: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    20: "KLUv/WAAD80CABQCAAQBAQQcBgccIAcIIADDKy7D3zE03wD/ODz/3zE13zXfFIAwbYG5HKldCf4HyZAFE+zowQKrNjDVoyzb6RrsbNYIN46yP63dyRhYCDeOsj+tdemg9oMR",
    21: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    22: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    23: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    24: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    25: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    26: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    27: "KLUv/WAAD10AACAAiP//AQD5518i",
    28: "KLUv/WAAD80CABQCAAQBAQQcBgccIAcIIADDKy7D3zE03wD/ODz/3zE13zXfFIAwbYG5HKldCf4HyZAFE+zowQKrNjDVoyzb6RrsbNYIN46yP63dyRhYCDeOsj+tdemg9oMR",
    29: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
]
