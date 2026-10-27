import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextTiledImageTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?

    override func setUpWithError() throws { device = try XCTUnwrap(makeGraphicsDeviceContext()) }
    override func tearDownWithError() throws { retainedDeviceResources = nil; device = nil }

    private final class BitmapProvider: AnyImageProviderBox, @unchecked Sendable {
        let image: GraphicsImage
        init(_ image: GraphicsImage) { self.image = image }
        override func resolveImage(in context: GraphicsContext) -> VUI.Image.Resolved {
            VUI.Image.Resolved(image: image, decorative: true)
        }
    }

    private func render(scene: Int, recorded: Bool) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 32, height: 24)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        var pixels = (0..<32).flatMap { i -> [UInt8] in
            if i / 8 < 2 { return i % 8 < 4 ? [255, 0, 0, 255] : [0, 255, 0, 255] }
            return i % 8 < 4 ? [0, 0, 255, 255] : [255, 255, 0, 255]
        }
        if scene == 27 { pixels = pixels.map { $0 == 255 ? 128 : $0 } }
        let texture = try XCTUnwrap(VVD.Image(width: 8, height: 4, pixelFormat: .rgba8,
            data: Data(pixels)).makeTexture(commandQueue: queue))
        context.clear(with: .clear)
        func paint(_ context: inout GraphicsContext) {
            var origin = CGPoint.zero
            var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
            var tileScale: CGFloat = 1
            var imageScale: CGFloat = 1
            var orientation = VUI.Image.Orientation.up
            var interpolation = VUI.Image.Interpolation.none
            switch scene {
            case 1: origin = CGPoint(x: 3, y: -1)
            case 2: rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            case 3: tileScale = 2
            case 4: tileScale = 0.5
            case 5: tileScale = -1
            case 6: imageScale = 2
            case 7: orientation = .right
            case 8: orientation = .upMirrored
            case 9: context.translateBy(x: 2, y: 1)
            case 10: context.scaleBy(x: 2, y: 2)
            case 11: rect = CGRect(x: -0.25, y: -0.25, width: 1, height: 1)
            case 12: rect = CGRect(x: 0.5, y: 0, width: 1, height: 1)
            case 15:
                orientation = .right
                rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            case 16:
                orientation = .upMirrored
                rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            case 17:
                tileScale = -2
                origin = CGPoint(x: 3, y: -1)
                rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            case 18: rect = CGRect(x: 0.75, y: 0.25, width: -0.5, height: 0.5)
            case 19:
                context.translateBy(x: 16, y: 0)
                context.rotate(by: .degrees(90))
            case 13: tileScale = 0
            case 14: rect.size.width = 0
            case 20: context.clip(to: Path(CGRect(x: 5, y: 4, width: 18, height: 12)),
                                  style: FillStyle(antialiased: false))
            case 22: context.opacity = 0.5
            case 23:
                context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 24)), with: .color(.red))
                context.blendMode = .copy
                context.opacity = 0.5
            case 25:
                tileScale = 2
                interpolation = .low
            case 26:
                tileScale = 2
                interpolation = .low
                rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            default: break
            }
            var bitmap = GraphicsImage(texture: texture, scale: imageScale, orientation: orientation)
            bitmap.interpolation = interpolation
            if scene == 24 {
                bitmap.maskColor = .init(Color.Resolved(colorSpace: .sRGBLinear,
                    red: 1, green: 1, blue: 1, opacity: 1))
            }
            let image = scene == 0 ? VUI.Image(decorative: texture, scale: 1) :
                VUI.Image(provider: BitmapProvider(bitmap))
            let shading = GraphicsContext.Shading.tiledImage(image,
                origin: origin, sourceRect: rect, scale: tileScale)
            if scene == 21 {
                var line = Path()
                line.move(to: CGPoint(x: 4, y: 12))
                line.addLine(to: CGPoint(x: 28, y: 12))
                context.stroke(line, with: shading, lineWidth: 4)
            } else {
                context.fill(Path(CGRect(x: -32, y: -24, width: 96, height: 72)), with: shading,
                    style: FillStyle(antialiased: false))
            }
        }
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { paint(&context) }
        let done = expectation(description: "tiled image readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    func testImagePatternRepeatsInImmediateAndRecordedDrawing() throws {
        let colors: [Character: [UInt8]] = [
            "R": [255, 0, 0, 255],
            "G": [0, 255, 0, 255],
            "B": [0, 0, 255, 255],
            "Y": [255, 255, 0, 255],
            "W": [0, 0, 0, 0],
            ".": [128, 0, 0, 128],
            "A": [0, 128, 0, 128],
            "C": [0, 0, 128, 128],
            "D": [128, 128, 0, 128],
            "E": [255, 255, 255, 255],
            "F": [191, 64, 0, 255],
            "H": [64, 191, 0, 255],
            "I": [191, 0, 64, 255],
            "J": [159, 64, 48, 255],
            "K": [96, 191, 16, 255],
            "L": [64, 255, 0, 255],
            "M": [64, 0, 191, 255],
            "N": [96, 64, 143, 255],
            "O": [159, 191, 48, 255],
            "P": [191, 255, 0, 255],
            "Q": [64, 64, 191, 255],
            "S": [191, 191, 64, 255],
            "T": [128, 128, 128, 255],
            "U": [128, 128, 0, 255],
            "V": [128, 255, 0, 255],
            "X": [128, 0, 128, 255],
            "Z": [128, 128, 64, 255],
        ]
        let patterns: [[String]] = [
            ["RRRRGGGG", "RRRRGGGG", "BBBBYYYY", "BBBBYYYY"],
            ["GGGRRRRG", "YYYBBBBY", "YYYBBBBY", "GGGRRRRG"],
            ["YYBB", "GGRR"],
            ["RRRRRRRRGGGGGGGG", "RRRRRRRRGGGGGGGG", "RRRRRRRRGGGGGGGG", "RRRRRRRRGGGGGGGG", "BBBBBBBBYYYYYYYY", "BBBBBBBBYYYYYYYY", "BBBBBBBBYYYYYYYY", "BBBBBBBBYYYYYYYY"],
            ["RRGG", "BBYY"],
            ["YYYYBBBB", "YYYYBBBB", "GGGGRRRR", "GGGGRRRR"],
            ["RRGG", "BBYY"],
            ["BBRR", "BBRR", "BBRR", "BBRR", "YYGG", "YYGG", "YYGG", "YYGG"],
            ["GGGGRRRR", "GGGGRRRR", "YYYYBBBB", "YYYYBBBB"],
            ["YYBBBBYY", "GGRRRRGG", "GGRRRRGG", "YYBBBBYY"],
            ["RRRRRRRRGGGGGGGG", "RRRRRRRRGGGGGGGG", "RRRRRRRRGGGGGGGG", "RRRRRRRRGGGGGGGG", "BBBBBBBBYYYYYYYY", "BBBBBBBBYYYYYYYY", "BBBBBBBBYYYYYYYY", "BBBBBBBBYYYYYYYY"],
            ["RRRRGGRR", "RRRRGGRR", "BBBBYYBB", "RRRRGGRR"],
            ["G", "G", "Y", "Y"],
            ["R"],
            ["R"],
            ["GY", "GY", "RB", "RB"],
            ["BBYY", "RRGG"],
            ["GGGGRRRR", "GGGGRRRR", "YYYYBBBB", "YYYYBBBB"],
            ["YBBY", "GRRG"],
            ["BBRR", "BBRR", "BBRR", "BBRR", "YYGG", "YYGG", "YYGG", "YYGG"],
            ["W", "W", "W", "W", "WWWWWGGGRRRRGGGGRRRRGGGWWWW", "WWWWWGGGRRRRGGGGRRRRGGGWWWW", "WWWWWYYYBBBBYYYYBBBBYYYWWWW", "WWWWWYYYBBBBYYYYBBBBYYYWWWW", "WWWWWGGGRRRRGGGGRRRRGGGWWWW", "WWWWWGGGRRRRGGGGRRRRGGGWWWW", "WWWWWYYYBBBBYYYYBBBBYYYWWWW", "WWWWWYYYBBBBYYYYBBBBYYYWWWW", "WWWWWGGGRRRRGGGGRRRRGGGWWWW", "WWWWWGGGRRRRGGGGRRRRGGGWWWW", "WWWWWYYYBBBBYYYYBBBBYYYWWWW", "WWWWWYYYBBBBYYYYBBBBYYYWWWW", "W", "W", "W", "W"],
            ["W", "W", "W", "W", "W", "W", "W", "W", "W", "W", "WWWWYYYYBBBBYYYYBBBBYYYYBBBB", "WWWWYYYYBBBBYYYYBBBBYYYYBBBB", "WWWWGGGGRRRRGGGGRRRRGGGGRRRR", "WWWWGGGGRRRRGGGGRRRRGGGGRRRR"],
            ["....AAAA", "....AAAA", "CCCCDDDD", "CCCCDDDD"],
            ["....AAAA", "....AAAA", "CCCCDDDD", "CCCCDDDD"],
            ["E"],
            ["RRRRRRRFHGGGGGGG", "RRRRRRRFHGGGGGGG", "RRRRRRRFHGGGGGGG", "IIIIIIIJKLLLLLLL", "MMMMMMMNOPPPPPPP", "BBBBBBBQSYYYYYYY", "BBBBBBBQSYYYYYYY", "BBBBBBBQSYYYYYYY"],
            ["YYYBBBBT", "GGGRRRRU", "GGGRRRRU", "VVVXXXXZ"],
            ["....AAAA", "....AAAA", "CCCCDDDD", "CCCCDDDD"],
        ]
        for (scene, pattern) in patterns.enumerated() {
            let rows = pattern.map(Array.init)
            var expected: [UInt8] = []
            for y in 0..<24 {
                let row = rows[y % rows.count]
                for x in 0..<32 { expected += colors[row[x % row.count]]! }
            }
            for recorded in [false, true] {
                let actual = try render(scene: scene, recorded: recorded)
                let delta = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()
                XCTAssertEqual(actual.count, expected.count)
                XCTAssertEqual(delta, 0, "scene=\(scene) recorded=\(recorded)")
            }
        }
    }
}
