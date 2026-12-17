import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextSharedColorIdentityTests: XCTestCase {
    private let size = CGSize(width: 32, height: 24)

    func testSharedColorProviderRetainsPreparedPaintAcrossChildEnvironmentChanges() throws {
        let viewport = CGRect(origin: .zero, size: size)
        var root = GraphicsContext(recording: RBDisplayList(viewport: viewport),
            environment: .init(), inputs: .init(sceneResources: SceneResources(),
                viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: nil))
        var dark = EnvironmentValues()
        dark.colorScheme = .dark
        root.environment = dark
        root.drawLayer { child in
            XCTAssertEqual(child.environment.colorScheme, .dark)
            child.environment.colorScheme = .light
            identityFill(child, .blue)
        }
        XCTAssertEqual(root.environment.colorScheme, .dark)
        identityFill(root, .blue)
        let item = try XCTUnwrap(root.recording?.items.last)
        XCTAssertEqual(try XCTUnwrap(item.color).components,
                       RecordedColor(VUI.Color.blue.resolve(in: EnvironmentValues())).components)
    }

    func testPublicSharedColorIdentityAcrossEnvironmentReplayAndMSAA() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for input in 0..<96 {
            let compressed = try XCTUnwrap(Data(base64Encoded: identityReferences[input]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid identity reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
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
                        identityPaint(&source, input)
                        source.recording!.moveContents().draw(in: root)
                    } else { identityPaint(&root, input) }
                    let target = root.backdrop
                    let done = expectation(description: "identity paint completes")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(target, device: device)
                    XCTAssertEqual(pixels.count, reference.count)
                    let maximum = zip(pixels, reference).map { abs(Int($0)-Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2, "input \(input), recorded \(recorded), msaa \(msaa)")
                    variants.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_SHARED_COLOR_IDENTITY_CAPTURE_DIRECTORY"] {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent(
                            "input-\(input)-recorded-\(recorded)-msaa-\(msaa).rgba"))
                    }
                }
            }
            for pixels in variants.dropFirst() { XCTAssertEqual(pixels, variants[0], "input \(input)") }
        }
    }
}

private func identityFill(_ context: GraphicsContext, _ color: VUI.Color) {
    context.fill(Path(CGRect(x: 4, y: 4, width: 9, height: 7)),
                 with: .color(color), style: .init(antialiased: false))
}
private func identityPaint(_ root: inout GraphicsContext, _ input: Int) {
    let assignment = input / 24
    let operation = input % 24
    root.opacity = 0.75
    switch assignment {
    case 0: root.environment.colorScheme = .dark
    case 1:
        var value = EnvironmentValues()
        value.colorScheme = .dark
        root.environment = value
    case 2:
        var value = root.environment
        value.colorScheme = .dark
        root.environment = value
    default: break
    }
    switch operation {
    case 0: break
    case 1: withExtendedLifetime(root.environment.colorScheme) {}
    case 2: root.drawLayer { _ in }
    case 3: root.drawLayer { identityFill($0, .red.opacity(0.5)) }
    case 4: root.drawLayer { withExtendedLifetime($0.environment.colorScheme) {} }
    case 5: root.clipToLayer { identityFill($0, .red.opacity(0.5)) }
    case 6: withExtendedLifetime(root.resolve(.color(.red))) {}
    case 7: identityFill(root, .red.opacity(0.5))
    case 8: withExtendedLifetime(root.resolve(.color(.blue))) {}
    case 9:
        root.drawLayer { child in
            var value = EnvironmentValues()
            value.colorScheme = .dark
            child.environment = value
        }
    case 10: root.drawLayer { identityFill($0, .blue) }
    case 11: root.clipToLayer { _ in }
    case 12:
        root.drawLayer { identityFill($0, .blue) }
        withExtendedLifetime(root.resolve(.color(.red))) {}
    case 13:
        root.drawLayer { identityFill($0, .blue) }
        root.fill(Path(CGRect(x: 4, y: 4, width: 9, height: 7)),
                  with: root.resolve(.color(.red)), style: .init(antialiased: false))
    case 14:
        root.drawLayer { identityFill($0, .blue) }
        root.fill(Path(CGRect(x: 4, y: 4, width: 9, height: 7)),
                  with: .linearGradient(Gradient(colors: [.red, .green]),
                      startPoint: .zero, endPoint: CGPoint(x: 16, y: 0)),
                  style: .init(antialiased: false))
    case 15:
        root.drawLayer { identityFill($0, .blue) }
        root.fill(Path(CGRect(x: 4, y: 4, width: 9, height: 7)),
                  with: .linearGradient(Gradient(colors: []),
                      startPoint: .zero, endPoint: CGPoint(x: 16, y: 0)),
                  style: .init(antialiased: false))
    case 16:
        root.drawLayer { identityFill($0, .blue) }
        root.fill(Path(CGRect(x: 4, y: 4, width: 9, height: 7)),
                  with: .linearGradient(Gradient(stops: []).colorSpace(.perceptual),
                      startPoint: .zero, endPoint: CGPoint(x: 16, y: 0)),
                  style: .init(antialiased: false))
    case 17:
        root.drawLayer { identityFill($0, .blue) }
        root.fill(Path(CGRect(x: 4, y: 4, width: 9, height: 7)),
                  with: .linearGradient(Gradient(colors: [.blue]),
                      startPoint: .zero, endPoint: CGPoint(x: 16, y: 0)),
                  style: .init(antialiased: false))
    case 18:
        root.drawLayer { identityFill($0, .blue) }
        withExtendedLifetime(root.resolve(.color(.blue))) {}
    case 19:
        root.drawLayer { identityFill($0, .blue) }
        identityFill(root, Color(.sRGB, red: 0.1, green: 0.3, blue: 0.8))
    case 20:
        root.drawLayer { identityFill($0, .blue) }
        var copy = root
        copy.opacity = 0.5
        withExtendedLifetime(copy) {}
    case 21:
        root.drawLayer { identityFill($0, .blue) }
        root.stroke(Path(CGRect(x: 4, y: 4, width: 9, height: 7)),
                    with: .color(.red), lineWidth: 1)
    case 22:
        identityFill(root, .blue)
        var value = EnvironmentValues()
        value.colorScheme = .light
        root.environment = value
    case 23:
        root.drawLayer { identityFill($0, Color.blue.opacity(0.6)) }
    default: fatalError()
    }
    root.fill(Path(CGRect(x: 22, y: 17, width: 3, height: 3)),
              with: .color(operation == 23 ? Color.blue.opacity(0.6) : .blue),
              style: .init(antialiased: false))
}

private let identityReferences: [String] = [
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBkaYABtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBkaYABtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAv01j7wBtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC30FADLGFyGwNwDME8mldFRZQBzRqnoiz5L40n/v/3FhvxOWgHme8wfXtUML8M4YLeQaiapjokf4OdA6FMrZLBXyQiWDxJ4P4mzizSDddGLD6nipwDsJfgtlhXZ9Djsn3hjpgjJYI6CR1UFL610zABWZbQCkRqUxqCo3/QSSqvoGN3lloKu0AFwP+DcxIM4bd3KzNiASGMAfPC+t5dtBGhATWgAesJE8VcAZHGjRFIPqJQE=",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACw0BADgAiO/vbb+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAACw0BADgAiO/vbb+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAE1XJ7wBtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC+UBAGgAvzE0vwBtv7+/TWPvEYCQW6sBpECVA+qGHNcFauJkWd1gAibMwFR3ONj6h4ADM+3jDV8Hd7JuOUQV/A==",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC/0AACAAQXNzCIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBkaYABtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBkaYABtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAv01j7wBtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC30FADLGFyGwNwDME8mldFRZQBzRqnoiz5L40n/v/3FhvxOWgHme8wfXtUML8M4YLeQaiapjokf4OdA6FMrZLBXyQiWDxJ4P4mzizSDddGLD6nipwDsJfgtlhXZ9Djsn3hjpgjJYI6CR1UFL610zABWZbQCkRqUxqCo3/QSSqvoGN3lloKu0AFwP+DcxIM4bd3KzNiASGMAfPC+t5dtBGhATWgAesJE8VcAZHGjRFIPqJQE=",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACw0BADgAiO/vbb+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAACw0BADgAiO/vbb+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAE1XJ7wBtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC+UBAGgAvzE0vwBtv7+/TWPvEYCQW6sBpECVA+qGHNcFauJkWd1gAibMwFR3ONj6h4ADM+3jDV8Hd7JuOUQV/A==",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC/0AACAAQXNzCIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBkaYABtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBkaYABtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAbb+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAv01j7wBtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC30FADLGFyGwNwDME8mldFRZQBzRqnoiz5L40n/v/3FhvxOWgHme8wfXtUML8M4YLeQaiapjokf4OdA6FMrZLBXyQiWDxJ4P4mzizSDddGLD6nipwDsJfgtlhXZ9Djsn3hjpgjJYI6CR1UFL610zABWZbQCkRqUxqCo3/QSSqvoGN3lloKu0AFwP+DcxIM4bd3KzNiASGMAfPC+t5dtBGhATWgAesJE8VcAZHGjRFIPqJQE=",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACw0BADgAiO/vbb+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAACw0BADgAiO/vbb+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAE1XJ7wBtv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC+UBAGgAvzE0vwBtv7+/TWPvEYCQW6sBpECVA+qGHNcFauJkWd1gAibMwFR3ONj6h4ADM+3jDV8Hd7JuOUQV/A==",
    "KLUv/WAAC/0AACAAbb+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC/0AACAAQXNzCIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAAC/0AACAAZr+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC/0AACAAZr+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAv0Nd7wBmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAACz0FAMQFAJViYu+LaWTvgXBl73h2aO9vfGjvZYRp71uJa+9RkWzvSJdu7wCUYmPvi2hk74FvZu94dmfvboNq71yKa+9SbZViYmVmUpCYlX1p72SUYWXvgm+KlXVpUUlmv78loJFhZYvrWTdgC5kNpFClMVBVnX6CpFNpcNMqARR6gsUgXw4k0wBFg64sn+YtALJb72QeEffkBwyMZQHKqLHT/mD9xZMMKrME",
    "KLUv/WAAC/0AACAAZr+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACw0BADgAgO/vZr+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAACw0BADgAgO/vZr+/CCDwXO6kVJBDgd8pygoMDlYAJ+BxGlThCg==",
    "KLUv/WAAC/0AACAAZr+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAACx0BAEgAE1PJ7wBmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC/0AACAAZr+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC/UBAIgAvyotvwBmv7+/Q13vAGa/vxCgcCu1BtBWplYHpFQ5KTeMda9OnEy1TWXCUH3BXwUcOPnx1kVwepZDVM0P",
    "KLUv/WAAC/0AACAAZr+/CIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
    "KLUv/WAAC/0AACAAPXNzCIBwLRykQJVzldkiLgpVgwNTAZjujjSowA8=",
]
