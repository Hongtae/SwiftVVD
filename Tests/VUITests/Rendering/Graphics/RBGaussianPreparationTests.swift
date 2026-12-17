import Foundation
import XCTest
@testable import VUI

final class RBGaussianPreparationTests: XCTestCase {
    func testCanvasPrimitiveBlurPreservesReducedSourceAndReceivingCopy() throws {
        let size = CGSize(width: 32, height: 32)
        let bounds = [CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
                      CGRect(x: 3.25, y: 11.5, width: 24.5, height: 6.75),
                      CGRect(x: 11.5, y: 3.25, width: 6.75, height: 24.5)]
        for scene in [3, 27, 28, 29, 63, 64, 65] {
            for clipped in [false, true] {
                let list = RBDisplayList(viewport: CGRect(origin: .zero, size: size))
                list.builder.setProfile(.init(rawValue: 1))
                var context = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: CGRect(origin: .zero, size: size),
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                if clipped {
                    context.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                }
                context.opacity = scene < 36 ? 1 : 0.5
                if scene != 3 {
                    context.concatenate(CGAffineTransform(a: 0.85, b: 0.125, c: -0.15, d: 0.9, tx: 4, ty: 0.75))
                }
                context.addFilter(.blur(radius: 7))
                context.fill(Path(ellipseIn: bounds[scene % 3]), with: .color(.red.opacity(0.37)))
                let root = try XCTUnwrap(list.builder.contents?.rootLayer)
                let group = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
                let layer = try XCTUnwrap(group.layer)
                let filter = try XCTUnwrap(layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                let sourceScale: Float = scene == 3 ? 0.75 : 0.846713125705719
                let sourceRadii: SIMD2<Float> = scene == 3 ? SIMD2(5.25, 5.25)
                    : SIMD2(5.092127799987793, 5.407872200012207)
                XCTAssertEqual(root.flags, 0x100)
                XCTAssertNil(group.style)
                XCTAssertEqual(group.clip != nil, clipped)
                XCTAssertEqual(group.alpha, scene < 36 ? 1 : 0.5)
                XCTAssertEqual(layer.flags, 0x480)
                XCTAssertEqual(layer.scale, sourceScale)
                XCTAssertEqual(filter.filter.radii, sourceRadii)
                XCTAssertNil(filter.next)
                XCTAssertEqual(layer.singleItem?.alpha, 1)
                XCTAssertNil(layer.singleItem?.clip)
                let receiver = RBDisplayList.Builder()
                let copy = layer.copy(using: receiver)
                copy.applyTransform(RBDisplayList.CachedTransform(builder: receiver, transform: .identity))
                let received = try XCTUnwrap(copy.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertFalse(copy === layer)
                XCTAssertFalse(received === filter)
                XCTAssertEqual(copy.scale, scene == 3 ? 0.75 : 0.8219950199127197)
                XCTAssertEqual(received.filter.radii, scene == 3 ? SIMD2(5.25, 5.25) : SIMD2(4.943472862243652, 5.25))
                XCTAssertEqual(layer.scale, sourceScale)
                XCTAssertEqual(filter.filter.radii, sourceRadii)
                withExtendedLifetime((context, list, receiver)) {}
            }
        }
    }

    private func item(_ rect: CGRect, hard: Bool = false) throws -> RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color> {
        var coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(rect)))
        coverage.mode = hard ? 1 : 0
        return RBDisplayList.GenericItem(coverage: coverage,
            fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0))),
            transform: .identity, clip: nil)
    }

    private func values(_ bounds: RBBounds) -> [Int32] {
        [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
    }

    func testNativeAffineScaleAndPreparedRadii() {
        let inputs: [([Double], Float, SIMD2<Float>)] = [
            ([1,0,0,1,8,-4], 1, SIMD2(2,4)),
            ([2,0,0,2,0.375,-0.625], 2, SIMD2(4,8)),
            ([2,0,0,3,11,13], 2.5, SIMD2(4,12)),
            ([0,-2,2,0,-0.375,0.625], 2, SIMD2(4,8)),
            ([0,-2,-2,0,3,5], 2, SIMD2(4,8)),
            ([2,3,5,7,11,13], 6.103938102722168, SIMD2(7.211102485656738,34.4093017578125)),
            ([1.000000017,0,0,1.000000029,0,0], 1, SIMD2(2,4)),
            ([-0.125,0,0,-0.125,-8,4], 0.125, SIMD2(0.25,0.5))
        ]
        let builder = RBDisplayList.Builder()
        for (input, scale, radii) in inputs {
            let affine = RBAffineTransform(x: SIMD2(input[0],input[1]),
                y: SIMD2(input[2],input[3]), origin: SIMD2(input[4],input[5]))
            let cached = RBDisplayList.CachedTransform(builder: builder, transform: affine.cgAffineTransform)
            var filter = RBFilter.GaussianBlur(radius: 2, options: [])
            filter.radii.y = 4
            filter.applyTransform(cached)
            XCTAssertEqual(filter.radii, radii)
            XCTAssertEqual(cached.transformScale().bitPattern, scale.bitPattern)
            XCTAssertEqual(cached.transformScale().bitPattern, scale.bitPattern)
        }
    }

    func testDerivedTransformDropsOuterStyleAndSeparatesScales() {
        let builder = RBDisplayList.Builder()
        let outer = RBDisplayList.FilterStyle(builder: builder,
            filter: RBFilter.GaussianBlur(radius: 2, options: []),
            transform: .identity, hasClip: false, filterOptions: [])
        builder.heap.ownObject(outer)
        let original = CGAffineTransform(a: 2, b: 3, c: 5, d: 7, tx: 11, ty: 13)
        let source = RBDisplayList.CachedTransform(builder: builder, transform: original, outerStyle: outer)
        let derived = RBDisplayList.CachedTransform(source, geometryScale: 0.5, outputScale: 0.25)
        XCTAssertEqual(derived.clipTransform, CGAffineTransform(a: 1, b: 1.5, c: 2.5, d: 3.5, tx: 2.75, ty: 3.25))
        XCTAssertEqual(source.clipTransform, original)
        XCTAssertTrue(source.transformStyle(nil) === outer)
        XCTAssertNil(derived.transformStyle(nil))
    }

    func testGaussianCopyAppendAndAnisotropicROI() {
        let builder = RBDisplayList.Builder()
        let original = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 2, options: []))
        let copy = original.copy(using: builder) as! RBDisplayList.GenericFilter<RBFilter.GaussianBlur>
        copy.applyTransform(RBDisplayList.CachedTransform(builder: builder,
            transform: CGAffineTransform(scaleX: 2, y: 3)))
        XCTAssertEqual(original.filter.radii, SIMD2(2,2))
        XCTAssertEqual(copy.filter.radii, SIMD2(4,6))
        var output = RBRect(origin: SIMD2(7.625,4.875), size: SIMD2(21.5,19.25))
        copy.roi(&output)
        XCTAssertEqual(output, RBRect(origin: SIMD2(-4.375,-12.125), size: SIMD2(45.5,53.25)))
        var first = RBFilter.GaussianBlur(radius: 2, options: [])
        first.radii.y = 4
        var second = RBFilter.GaussianBlur(radius: 3, options: [])
        second.radii.y = 5
        XCTAssertTrue(first.append(second))
        XCTAssertEqual(first.radii, SIMD2(3.605551242828369,6.4031243324279785))
        let retained = first.radii
        XCTAssertFalse(first.append(RBFilter.GaussianBlur(radius: 2, options: .opaque)))
        XCTAssertEqual(first.radii, retained)
    }

    func testOriginalShadowLayerBoundsAndROI() throws {
        let layer = RBDisplayList.Layer(taking: [try item(CGRect(x: 7.625, y: 4.875, width: 21.5, height: 19.25))])
        layer.appendFilter(RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 2, options: [])))
        var matrix = ColorMatrix()
        matrix.r1 = 1
        matrix.g2 = 1
        matrix.b3 = 1
        matrix.a4 = 1
        layer.appendFilter(RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
            function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix)))))
        XCTAssertEqual(layer.boundingRect, CGRect(x: 1.625, y: -1.125, width: 33.5, height: 31.25))
        var input = RBBounds(origin: .zero, size: SIMD2(31,29))
        var output = RBBounds(origin: .zero, size: .zero)
        var flags: RBDisplayList.Layer.TaskFlag = []
        XCTAssertTrue(layer.computeROI(effect: .init(), input: &input, output: &output, flags: &flags, root: nil))
        XCTAssertEqual(values(input), [0,-2,33,33])
        XCTAssertEqual(values(output), [1,0,30,29])
        XCTAssertEqual(flags.rawValue, 0)
    }

    func testLayerTransformRecomputesScaleBeforeContents() throws {
        let builder = RBDisplayList.Builder()
        let ordinary = try item(CGRect(x: 4, y: 5, width: 6, height: 7))
        let source = RBDisplayList.Layer(taking: [ordinary], flags: 0x400)
        let filter = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 4, options: []))
        source.appendFilter(filter)
        source.applyTransform(RBDisplayList.CachedTransform(builder: builder,
            transform: CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: 4, ty: 6)))
        XCTAssertEqual(source.scale, 0.65625)
        XCTAssertEqual(filter.filter.radii, SIMD2(repeating: 5.25))
        XCTAssertEqual(ordinary.transform, CGAffineTransform(a: 1.3125, b: 0, c: 0, d: 1.3125, tx: 2.625, ty: 3.9375))
        // Equality at a doubled minimum must advance to the next selection.
        let hard = RBDisplayList.Layer(taking: [try item(.init(x: 0, y: 0, width: 8, height: 8), hard: true)],
                                        flags: 0x400, scale: 0.5)
        hard.applyTransform(RBDisplayList.CachedTransform(builder: builder,
            transform: CGAffineTransform(scaleX: 0.125, y: 0.125)))
        XCTAssertEqual(hard.scale, 0.5)
        XCTAssertEqual(hard.minScale(), 1)
        let copied = source.copy(using: builder)
        XCTAssertEqual(copied.scale, source.scale)
        XCTAssertEqual((copied.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)?.filter.radii,
                       SIMD2(repeating: 5.25))
    }

    func testSizedLayerKeepsFrameAndChildMinimumThroughCopy() throws {
        let viewport = CGRect(x: 0, y: 0, width: 64, height: 48)
        let frame = CGRect(x: -1, y: 2, width: 44, height: 22)
        for (hardFill, hardClip) in [(false, false), (true, false), (false, true)] {
            let expected: Float = hardFill || hardClip ? 1 : 0
            let list = RBDisplayList(viewport: viewport)
            let context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            context.drawLayer(in: frame) { layer, _ in
                if hardClip {
                    layer.clip(to: Path(CGRect(x: 2, y: 3, width: 5, height: 5)),
                               style: .init(antialiased: false))
                }
                layer.fill(Path(CGRect(x: 1, y: 2, width: 8, height: 8)),
                           with: .color(.white), style: .init(antialiased: !hardFill))
            }
            let contents = list.moveContents()
            let item = try XCTUnwrap(contents.singleItem)
            let builder = RBDisplayList.Builder()
            for command in [item, item.copy(using: builder)] {
                guard case let .layer(child, retainedFrame) = command.contents else {
                    return XCTFail("Missing sized layer")
                }
                XCTAssertEqual(retainedFrame, frame)
                XCTAssertEqual(command.minScale(), expected)
                XCTAssertEqual(child.rootLayer?.minScale(), expected)
            }
            withExtendedLifetime((contents, builder)) {}
        }
    }

    func testVectorGlyphBlurUsesOutlineAndPaintMinima() throws {
        let viewport = CGRect(x: 0, y: 0, width: 64, height: 48)
        let rect = CGRect(x: 6, y: 4, width: 14, height: 32)
        let glyphs = GraphicsContext.TextDrawing(
            contents: .vectorGlyphs([Path(ellipseIn: rect), Path(rect.offsetBy(dx: 20, dy: 0))]),
            origin: .zero, scale: 1, frame: viewport, snapOrigin: false,
            snappingOrigin: nil, clipBounds: false)
        var image = GraphicsImage(texture: nil, scale: 1)
        image.interpolation = .low
        let paint = RBFill.Image(image: image, transform: .identity,
                                 tint: SIMD4(repeating: 1), usesImageAlpha: false)
        let paints: [(GraphicsContext.Shading, Float)] = [
            (.color(.black), 0),
            (.init(storage: .resolved(.fillImage(paint))), 0.5)
        ]
        for hard in [false, true] {
            var environment = EnvironmentValues()
            environment.disableMSAA = hard
            for (shading, minimum) in paints {
                let list = RBDisplayList(viewport: viewport)
                list.builder.setProfile(.init(rawValue: 1))
                let context = GraphicsContext(recording: list, environment: environment,
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 7))
                    layer.opacity = 0.6
                    layer.draw(glyphs, shading: shading)
                }
                let root = try XCTUnwrap(list.builder.contents?.rootLayer)
                let expected: Float = hard ? 1 : minimum
                XCTAssertEqual(root.minScale(), expected)
                let builder = RBDisplayList.Builder()
                let copy = root.copy(using: builder)
                XCTAssertEqual(copy.minScale(), expected)
                withExtendedLifetime((list, builder)) {}
            }
        }
    }

    func testImageInterpolationMinimumReachesLayerAndCoverage() throws {
        let modes: [(Image.Interpolation, Float)] = [(.none, 1), (.low, 0.5), (.medium, 0), (.high, 0)]
        for (interpolation, minimum) in modes {
            var image = GraphicsImage(texture: nil, scale: 1)
            image.interpolation = interpolation
            let paint = RBFill.Image(image: image, transform: .identity,
                tint: SIMD4(repeating: 1), usesImageAlpha: false)
            for hard in [false, true] {
                var coverage = try XCTUnwrap(RBCoverage.Primitive(path:
                    Path(CGRect(x: 3, y: 4, width: 12, height: 12))))
                coverage.mode = hard ? 1 : 0
                let first = RBDisplayList.GenericItem(coverage: coverage, fill: paint,
                    transform: .identity, clip: nil)
                let second = RBDisplayList.GenericItem(coverage: coverage, fill: paint,
                    transform: CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25), clip: nil)
                let layer = RBDisplayList.Layer(taking: [first, second])
                let expected: Float = hard ? 1 : minimum
                XCTAssertEqual(layer.minScale(), expected, "\(interpolation), hard=\(hard)")
                XCTAssertEqual(layer.minScale(), expected)
                XCTAssertTrue(first.next === second)
                XCTAssertNil(second.next)
            }
        }
    }
}
