import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPathPrimitiveAffineTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?

    private struct Reference: Decodable {
        let mode: UInt8
        let join: UInt8?
        let miter: UInt32?
        let kind: String
        let coverage: [UInt32]?
        let strokeWidth: UInt32?
        let basis: [Double]?
        let elements: [[UInt64]]?
    }

    private func references() throws -> [Reference] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_primitive_affine", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            throw NSError(domain: "Invalid path references", code: 1)
        }
        return try JSONDecoder().decode([Reference].self, from: XCTUnwrap(
            stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    func testShapeAdmissionPayloadAndIndependentCopies() throws {
        let references = try references()
        XCTAssertEqual(references.count, 1020)
        for scenario in references.indices {
            let expected = references[scenario]
            for receiving in [CGAffineTransform.identity,
                .init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)] {
                var source: RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>? = .init(
                    coverage: .init(path: affineShape(scenario), style: .init(antialiased: expected.mode == 0)),
                    fill: .init(value: .init(SIMD4(0.3, 0.5, 0.7, 0.8), colorSpace: .sRGB)),
                    transform: receiving, clip: nil)
                source!.alpha = 0.73
                source!.blendMode = .multiply
                weak let retainedPath = source!.coverage.path.context
                let firstBuilder = RBDisplayList.Builder()
                let secondBuilder = RBDisplayList.Builder()
                firstBuilder.setProfile(.init(rawValue: 2))
                secondBuilder.setProfile(.init(rawValue: 2))
                var first: RBDisplayList.Item? = source!.copy(using: firstBuilder)
                var second: RBDisplayList.Item? = first!.copy(using: secondBuilder)
                XCTAssertEqual(source!.headerFlags, 0, "source \(scenario)")
                XCTAssertEqual(first!.headerFlags, 128)
                XCTAssertEqual(second!.headerFlags, 128)
                XCTAssertFalse(source === first)
                XCTAssertFalse(first === second)
                source = nil
                XCTAssertEqual(retainedPath == nil, expected.kind == "primitive", "retained source \(scenario)")
                for item in [first!, second!] {
                    XCTAssertEqual(item.alpha, 0.73)
                    XCTAssertEqual(item.blendMode, .multiply)
                    if expected.kind == "primitive" {
                        let value = try XCTUnwrap(item as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>, "\(scenario)")
                        XCTAssertEqual(value.transform, receiving)
                        let p = value.coverage
                        let values = [p.rect.origin.x, p.rect.origin.y, p.rect.size.x, p.rect.size.y,
                            p.cornerRadii.x, p.cornerRadii.y, p.cornerRadii.z, p.cornerRadii.w,
                            p.aspect, p.strokeWidth, p.blurDistance].map(\.bitPattern) +
                            [UInt32(p.kind), UInt32(p.mode), UInt32(p.flags)]
                        XCTAssertEqual(values, expected.coverage, "primitive \(scenario)")
                    } else if expected.kind == "stroke" {
                        let value = try XCTUnwrap(item as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>, "\(scenario)")
                        XCTAssertEqual(value.transform, receiving)
                        let stroke = value.coverage
                        let t = try XCTUnwrap(stroke.path.transform?.pointee)
                        XCTAssertEqual([t.a, t.b, t.c, t.d, t.tx, t.ty].map(Double.init), expected.basis, "basis \(scenario)")
                        XCTAssertEqual(stroke.path.width.bitPattern, expected.strokeWidth, "width \(scenario)")
                        XCTAssertEqual(stroke.path.phase, 0)
                        XCTAssertTrue(stroke.path.dash.isEmpty)
                        XCTAssertEqual(stroke.mode, expected.mode)
                        XCTAssertEqual(stroke.cap, .round)
                        XCTAssertEqual(stroke.join, expected.join == 0 ? .miter : .round)
                        XCTAssertEqual(stroke.miterLimit.bitPattern, expected.miter)
                        XCTAssertEqual(stroke.flags, 15)
                    } else {
                        let value = try XCTUnwrap(item as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>)
                        XCTAssertEqual(value.transform, receiving)
                    }
                }
                first = nil
                second = nil
                XCTAssertNil(retainedPath, "released copies \(scenario)")
                withExtendedLifetime((firstBuilder, secondBuilder)) {}
            }
        }
    }

    func testUnevenCornerClampingAndContinuousMapping() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_uneven_shapes", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid uneven shape references")
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let references = try JSONDecoder().decode([[[UInt64]]].self, from: data)
        XCTAssertEqual(references.count, 96)
        for scenario in references.indices {
            var elements: [[UInt64]] = []
            affineUnevenShape(scenario).forEach { element in
                func point(_ p: CGPoint) -> [UInt64] { [Double(p.x).bitPattern, Double(p.y).bitPattern] }
                switch element {
                case .move(let p): elements.append([0] + point(p))
                case .line(let p): elements.append([1] + point(p))
                case .quadCurve(let p, let c): elements.append([2] + point(c) + point(p))
                case .curve(let p, let a, let b): elements.append([3] + point(a) + point(b) + point(p))
                case .closeSubpath: elements.append([4])
                }
            }
            XCTAssertEqual(elements, references[scenario], "uneven \(scenario)")
        }
    }

    func testRetainedRoundedShapeMapping() throws {
        let references = try references()
        for scenario in 0..<81 {
            var elements: [[UInt64]] = []
            affineShape(scenario, stroked: false).forEach { element in
                func point(_ p: CGPoint) -> [UInt64] { [Double(p.x).bitPattern, Double(p.y).bitPattern] }
                switch element {
                case .move(let p): elements.append([0] + point(p))
                case .line(let p): elements.append([1] + point(p))
                case .quadCurve(let p, let c): elements.append([2] + point(c) + point(p))
                case .curve(let p, let a, let b): elements.append([3] + point(a) + point(b) + point(p))
                case .closeSubpath: elements.append([4])
                }
            }
            XCTAssertEqual(elements, references[scenario].elements, "elements \(scenario)")
        }
    }
    func testPublicAndCopiedAffineShapesRenderCompleteImages() throws {
        let device = try makeGraphicsTestDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_primitive_affine_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid affine image references")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 108 * 16384)
        for scene in 0..<108 { for transport in 0..<3 {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            let size = CGSize(width: 64, height: 64)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            var receiver = transport == 1 ? context.recordingContext(size: size) : context
            receiver.fill(Path(CGRect(origin: .zero, size: size)),
                with: .color(.init(.sRGB, red: 0.1, green: 0.2, blue: 0.6)),
                style: FillStyle(antialiased: false))
            receiver.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 18, ty: 18))
            if transport == 2 {
                let source = RBDisplayList.GenericItem(coverage: RBCoverage.Path(
                    path: affineShape(affineSceneCase(scene)), style: .init(antialiased: scene < 54)),
                    fill: RBFill.Color(value: .init(SIMD4(0.3, 0.7, 0.5, 0.8), colorSpace: .sRGB)),
                    transform: .identity, clip: nil)
                source.alpha = 0.73
                let builder = RBDisplayList.Builder()
                builder.setProfile(.init(rawValue: 2))
                let item = source.copy(using: builder)
                let layer = RBDisplayList.Layer(flags: 0x100)
                layer.appendItem(item)
                XCTAssertEqual(receiver.drawPreparedRoot(layer, recordsContentBounds: false), .rendered)
                withExtendedLifetime(builder) {}
            } else {
                receiver.opacity = 0.73
                receiver.fill(affineShape(affineSceneCase(scene)),
                    with: .color(.init(.sRGB, red: 0.3, green: 0.7, blue: 0.5, opacity: 0.8)),
                    style: FillStyle(antialiased: scene < 54))
            }
            let contents = receiver.recording?.moveContents()
            contents?.draw(in: context)
            context.finish()
            let done = expectation(description: "Affine completion")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 15)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let expected = reference.subdata(in: scene * 16384..<(scene + 1) * 16384)
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
            if let folder = ProcessInfo.processInfo.environment["VUI_PATH_PRIMITIVE_AFFINE_CAPTURE_DIRECTORY"] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(scene)-\(transport).rgba"))
            }
            withExtendedLifetime(contents) {}
        } }
    }

}
private func affineShape(_ scenario: Int, stroked: Bool = true) -> Path {
    if scenario >= 972 {
        let index = scenario - 972
        var path: Path
        let style: StrokeStyle
        if index < 36 {
            let rect = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)
            path = index % 2 == 0 ? Path(rect) : Path(roundedRect: rect,
                cornerRadii: .init(topLeft: 0, topRight: 4, bottomRight: 3, bottomLeft: 2), style: .circular)
            let threshold = Float(bitPattern: 0x3fb504f3)
            let miter = [threshold.nextDown, threshold, threshold.nextUp][index / 2 % 3]
            let width = [Float(1.5).nextDown, Float(1.5), Float(1.5).nextUp][index / 6 % 3]
            style = StrokeStyle(lineWidth: CGFloat(width), lineCap: .round, lineJoin: .miter, miterLimit: CGFloat(miter))
        } else {
            let coordinate = 32766.5 + Double((index - 36) / 2 % 3) * 0.5
            if index % 2 == 0 { path = Path(CGRect(x: coordinate, y: 4, width: 1, height: 2)) }
            else {
                path = Path()
                path.move(to: CGPoint(x: coordinate, y: 4))
                path.addLine(to: CGPoint(x: coordinate, y: 9))
            }
            style = StrokeStyle(lineWidth: 2, lineCap: .round)
        }
        return stroked ? path.strokedPath(style) : path
    }
    let family = scenario % 9
    let transformIndex = scenario / 9 % 9
    let outer = scenario / 81 % 2 != 0
    let styleIndex = scenario / 162 % 3
    let rect = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)
    let transforms: [CGAffineTransform] = [.identity,
        .init(translationX: 2.5, y: -1.25),
        .init(a: 2, b: 0, c: 0, d: 2, tx: 1, ty: -2),
        .init(a: 0, b: 1, c: -1, d: 0, tx: 2, ty: 3),
        .init(a: -2, b: 0, c: 0, d: 2, tx: 32, ty: -2),
        .init(a: 2, b: 0, c: 0, d: 1, tx: 1, ty: -2),
        .init(a: 1, b: 0.25, c: 0, d: 1, tx: 0, ty: 0),
        .init(rotationAngle: 0.4),
        .init(a: 0, b: 1, c: 1, d: 0, tx: -1, ty: 2)]
    var path: Path
    switch family {
    case 0: path = Path(rect)
    case 1: path = Path(ellipseIn: rect)
    case 2: path = Path(roundedRect: rect, cornerSize: CGSize(width: 2, height: 2), style: .circular)
    case 3: path = Path(roundedRect: rect, cornerSize: CGSize(width: 2, height: 3), style: .circular)
    case 4: path = Path(roundedRect: rect, cornerSize: CGSize(width: 2, height: 3), style: .continuous)
    case 5: path = Path(roundedRect: rect, cornerRadii: .init(topLeft: 1, topRight: 4, bottomRight: 3, bottomLeft: 2), style: .circular)
    case 6:
        path = Path()
        path.move(to: CGPoint(x: 3, y: 4))
        path.addLine(to: CGPoint(x: 17, y: 9))
    case 7: path = Path(ellipseIn: CGRect(x: 3.25, y: 4.5, width: 10.5, height: 10.5))
    case 8: path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 10.5, height: 10.5),
                        cornerSize: CGSize(width: 5.25, height: 5.25), style: .circular)
    default: fatalError()
    }
    if !stroked { return path.applying(transforms[transformIndex]) }
    let style = StrokeStyle(lineWidth: styleIndex == 0 ? 0.5 : 2,
                            lineCap: .round, lineJoin: styleIndex == 1 ? .miter : .round)
    if outer { return path.strokedPath(style).applying(transforms[transformIndex]) }
    return path.applying(transforms[transformIndex]).strokedPath(style)
}

private func affineSceneCase(_ scene: Int) -> Int {
    let family = scene % 9, variant = scene / 9 % 6
    let cases = [(0,0,0), (2,0,1), (2,1,2), (3,1,1), (5,1,1), (8,0,1)]
    let (matrix, outer, style) = cases[variant]
    return family + matrix*9 + outer*81 + style*162 + (scene/54)*486
}

private func affineUnevenShape(_ scenario: Int) -> Path {
    let radii: [[CGFloat]] = [[1,4,3,2], [0,4,3,2], [9,8,7,6], [-1,4,-3,2],
                              [0,0,0,0], [8,0,0,0], [100,1,2,3], [5.25,5.25,5.25,5.25]]
    let values = radii[scenario % 8]
    let sign: CGFloat = scenario / 16 % 2 == 0 ? 1 : -1
    let rect = CGRect(x: 3.25, y: 4.5, width: 10.5*sign, height: 8.25*sign)
    let style: RoundedCornerStyle = scenario / 8 % 2 == 0 ? .circular : .continuous
    let transforms: [CGAffineTransform] = [.identity,
        .init(a: 2, b: 0, c: 0, d: 2, tx: 1, ty: -2),
        .init(a: 0, b: 1, c: -1, d: 0, tx: 2, ty: 3)]
    return Path(roundedRect: rect, cornerRadii: .init(topLeft: values[0], topRight: values[1], bottomRight: values[2], bottomLeft: values[3]), style: style).applying(transforms[scenario / 32])
}
