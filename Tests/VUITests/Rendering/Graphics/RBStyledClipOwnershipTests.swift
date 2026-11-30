import Foundation
import XCTest
@testable import VUI

final class RBStyledClipOwnershipTests: XCTestCase {
    private final class RetirementCompletion {
        let signal: DispatchSemaphore
        init(_ signal: DispatchSemaphore) { self.signal = signal }
        deinit { signal.signal() }
    }

    private let rectangles = [CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25),
                              CGRect(x: 7.5, y: 6.25, width: 10.25, height: 9.5)]
    private let tint = SIMD4<Float>(0.25, 0.5, 0.75, 0.625)

    private var matrix: ColorMatrix {
        var value = ColorMatrix()
        value.r1 = 0.5
        value.r4 = 0.25
        value.r5 = 0.125
        value.g2 = 0.75
        value.b3 = 0.375
        value.a4 = 0.5
        value.a5 = 0.125
        return value
    }

    private func filter(_ family: Int) -> GraphicsContext.Filter {
        let color = Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.625)
        switch family {
        case 0: return .blur(radius: 2.25)
        case 1: return .shadow(color: color, radius: 1.25, x: -0.5, y: 1.75,
                               blendMode: .multiply, options: .shadowOnly)
        case 2: return .colorMultiply(color)
        case 3: return .alphaMultiply(color)
        case 4, 5: return .colorMatrix(matrix, isPremultiplied: family == 5)
        case 6: return .brightness(0.125)
        case 7: return .contrast(1.25)
        case 8: return .saturation(0.75)
        case 9: return .hueRotation(.degrees(37))
        case 10: return .alphaThreshold(min: 0.25, max: 0.75, color: color)
        case 11:
            var projection = ProjectionTransform()
            projection.m13 = 0.025
            projection.m23 = -0.01
            return .projectionTransform(projection)
        default:
            let shader = Shader(function: ShaderFunction(library: ShaderLibrary(data: Data([0])), name: "recording_payload"),
                                arguments: [.float(0.375), .float2(0.25, 0.5), .float4(0.125, 0.25, 0.5, 0.75)])
            if family == 12 { return .colorShader(shader) }
            let border = CGSize(width: -1.5, height: 2.25)
            return family == 13 ? .distortionShader(shader, maxSampleOffset: border) : .layerShader(shader, maxSampleOffset: border)
        }
    }

    private func checkPayload(_ style: RBDisplayList.Style, family: Int) throws {
        func checkMultiplyColor(_ color: RecordedColor) {
            if style.filterOptions.contains(.linearColor) {
                let resolved = Color.Resolved(red: tint.x, green: tint.y, blue: tint.z, opacity: tint.w)
                let expected = SIMD4<Float16>(Float16(resolved.linearRed), Float16(resolved.linearGreen),
                                              Float16(resolved.linearBlue), Float16(resolved.opacity))
                XCTAssertEqual(color.components, SIMD4<Float>(expected))
                XCTAssertEqual(color.colorSpace, .linearSRGB)
            } else {
                XCTAssertEqual(color.components, tint)
                XCTAssertEqual(color.colorSpace, .sRGB)
            }
        }
        switch family {
        case 0:
            let style = try XCTUnwrap(style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)
            XCTAssertEqual(style.filter.radius, 2.25)
            XCTAssertEqual(style.filter.options, [])
        case 1:
            let style = try XCTUnwrap(style as? RBDisplayList.ShadowStyle)
            XCTAssertEqual(style.color.components, tint)
            XCTAssertEqual(style.color.colorSpace, .sRGB)
            XCTAssertEqual(style.radius, 1.25)
            XCTAssertEqual(style.offset, CGPoint(x: -0.5, y: 1.75))
            XCTAssertEqual(style.blendMode, .multiply)
            XCTAssertEqual(style.options, .shadowOnly)
        case 2:
            let style = try XCTUnwrap(style as? RBDisplayList.ColorFilterStyle<RBColorStyle.ColorMultiply>)
            checkMultiplyColor(style.filter.color)
        case 3:
            let style = try XCTUnwrap(style as? RBDisplayList.ColorFilterStyle<RBColorStyle.AlphaMultiply>)
            checkMultiplyColor(style.filter.color)
        case 4, 5:
            let style = try XCTUnwrap(style as? RBDisplayList.ColorMatrixStyle)
            XCTAssertEqual(style.matrix, matrix)
            XCTAssertEqual(style.isPremultiplied, family == 5)
        case 6:
            let style = try XCTUnwrap(style as? RBDisplayList.ColorFilterStyle<RBColorStyle.Brightness>)
            XCTAssertEqual(style.filter.amount, 0.125)
        case 7:
            let style = try XCTUnwrap(style as? RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast>)
            XCTAssertEqual(style.filter.amount, 1.25)
        case 8:
            let style = try XCTUnwrap(style as? RBDisplayList.ColorFilterStyle<RBColorStyle.Saturation>)
            XCTAssertEqual(style.filter.amount, 0.75)
        case 9:
            let style = try XCTUnwrap(style as? RBDisplayList.ColorFilterStyle<RBColorStyle.HueRotation>)
            XCTAssertEqual(style.filter.radians, Float(Angle.degrees(37).radians))
        case 10:
            let style = try XCTUnwrap(style as? RBDisplayList.AlphaThresholdStyle)
            XCTAssertEqual(style.effect.minimum, 0.25)
            XCTAssertEqual(style.effect.maximum, 0.75)
            XCTAssertEqual(style.effect.color.components, tint)
            XCTAssertEqual(style.effect.color.colorSpace, .sRGB)
            XCTAssertEqual(style.effect.channel, 3)
        case 11:
            let style = try XCTUnwrap(style as? RBDisplayList.GeometryMatrixStyle<RBGeometryStyle.Projection>)
            XCTAssertEqual(style.geometry.matrix.values, [1, 0, 0.025, 0, 1, -0.01, 0, 0, 1])
            XCTAssertFalse(style is RBDisplayList.ProjectionStyle)
        default:
            let closure: RBCustomShader.Closure
            if family == 12 {
                let value = try XCTUnwrap(style as? RBDisplayList.FilterStyle<RBFilter.Custom>).filter
                closure = value.closure
                XCTAssertEqual(value.options, .colorFilter)
            } else {
                let value = try XCTUnwrap(style as? RBDisplayList.CustomEffectStyle)
                closure = value.closure
                XCTAssertEqual(value.options, family == 13 ? .distortionFilter : [])
                XCTAssertEqual(value.border, CGSize(width: -1.5, height: 2.25))
            }
            XCTAssertEqual(closure.function.name, "recording_payload")
            XCTAssertEqual(closure.arguments.map(\.floats), [[0.375], [0.25, 0.5], [0.125, 0.25, 0.5, 0.75]])
        }
    }

    private func check(_ clip: RBDisplayList.LayerClip, scenario: Int,
                       basis: VUI.CGAffineTransform, heap: RBHeap.Storage) throws {
        let layer = try XCTUnwrap(clip.contents.rootLayer)
        XCTAssertEqual(layer.items.count, 2)
        XCTAssertEqual(layer.flags, 0)
        XCTAssertNil(layer.firstFilter)
        let style = try XCTUnwrap(layer.items.first?.style)
        XCTAssertTrue(layer.items.last?.style === style)
        XCTAssertEqual(style.transform, basis)
        XCTAssertNil(style.next)
        XCTAssertNil(style.clip)
        // Alpha thresholds consume alpha without a color-operation option.
        let expectedOptions: GraphicsContext.FilterOptions = scenario / 4 % 12 == 10 || scenario / 48 % 2 == 0 ? [] : .linearColor
        XCTAssertEqual(style.filterOptions, expectedOptions)
        try checkPayload(style, family: scenario / 4 % 12)
        let registrations = heap.withUnsafeMutablePointerToHeader { pointer in
            var result: [UnsafeMutableRawPointer] = []
            var entry = pointer.pointee.head
            while let value = entry {
                if value.pointee.kind == .object { result.append(value.pointee.value) }
                entry = value.pointee.next
            }
            return result
        }
        XCTAssertEqual(registrations.filter { $0 == Unmanaged.passUnretained(style).toOpaque() }.count, 1)
        XCTAssertEqual(registrations.filter { $0 == Unmanaged.passUnretained(clip).toOpaque() }.count, 1)
        for (index, item) in layer.items.enumerated() {
            let item = try XCTUnwrap(item as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
            XCTAssertEqual(item.alpha, Float16(0.73))
            XCTAssertEqual(item.blendMode, .normal)
            XCTAssertEqual(item.transform, basis)
            XCTAssertEqual(item.state.transform, basis)
            XCTAssertEqual(item.coverage.rect.cgRect, rectangles[index])
            XCTAssertEqual(item.coverage.mode, 1)
            XCTAssertNil(item.clip)
        }
        XCTAssertEqual(clip.opacity, Float(0.61))
        XCTAssertEqual(clip.mode, scenario & 2 == 0 ? 0 : 1)
        XCTAssertEqual(clip.flags, 2)
        if clip.mode == 1 { XCTAssertEqual(clip.bounds, .infinite) }
        XCTAssertEqual(clip.command.transform, .identity)
        guard case let .layer(contents, opacity, options) = clip.command.contents else {
            return XCTFail("The command must use the independently copied child")
        }
        XCTAssertTrue(contents.rootLayer === layer)
        XCTAssertEqual(opacity, Double(Float(0.61)))
        XCTAssertEqual(options.contains(.inverse), scenario & 2 != 0)
    }

    func testRecordingStyledClipCopiesRetireIndependentOwners() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for scenario in 0..<96 {
            let basis: VUI.CGAffineTransform = scenario & 1 == 0 ? .identity : affine
            let receiver = RBDisplayList.Builder()
            let retired = DispatchSemaphore(value: 0)
            weak var sourceHeap: RBHeap.Storage?
            weak var sourceLayer: RBDisplayList.Layer?
            @inline(never)
            func prepare() throws -> RBDisplayList.LayerClip? {
                let list = RBDisplayList(viewport: viewport)
                sourceHeap = list.builder.heap
                list.builder.heap.ownObject(RetirementCompletion(retired))
                var drawing = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                drawing.clipToLayer(opacity: 0.61, options: scenario & 2 == 0 ? [] : .inverse) { child in
                    child.opacity = 0.73
                    child.addFilter(filter(scenario / 4 % 12), options: scenario / 48 % 2 == 0 ? [] : .linearColor)
                    child.fill(Path(rectangles[0]), with: .color(.red), style: .init(antialiased: false))
                    child.fill(Path(rectangles[1]), with: .color(.blue), style: .init(antialiased: false))
                }
                let node = try XCTUnwrap(drawing.storage.state.pointee.clip)
                let source = try XCTUnwrap(node.clip as? RBDisplayList.LayerClip)
                sourceLayer = source.contents.rootLayer
                let cache = RBDisplayList.CachedTransform(builder: receiver, transform: basis)
                let copiedNode = try XCTUnwrap(cache.transformClip(node, includeOuter: false))
                XCTAssertTrue(cache.transformClip(node, includeOuter: false) === copiedNode)
                let first = try XCTUnwrap(copiedNode.clip as? RBDisplayList.LayerClip)
                guard first.contents.rootLayer !== source.contents.rootLayer else {
                    XCTFail("Recording Style clip borrows its source Layer, scenario \(scenario)")
                    return nil
                }
                XCTAssertFalse(first.contents.rootLayer?.items.first?.style === source.contents.rootLayer?.items.first?.style)
                for (left, right) in zip(first.contents.rootLayer!.items, source.contents.rootLayer!.items) {
                    XCTAssertFalse(left === right)
                }
                return first
            }
            guard let first = try prepare() else { return }
            XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            XCTAssertNil(sourceHeap)
            XCTAssertNil(sourceLayer)
            try check(first, scenario: scenario, basis: basis, heap: receiver.heap)

            let secondRetired = DispatchSemaphore(value: 0)
            weak var secondHeap: RBHeap.Storage?
            weak var secondLayer: RBDisplayList.Layer?
            @inline(never)
            func copyAndRetireSecond() throws {
                let builder = RBDisplayList.Builder()
                secondHeap = builder.heap
                builder.heap.ownObject(RetirementCompletion(secondRetired))
                let cache = RBDisplayList.CachedTransform(builder: builder, transform: basis)
                let node = RBDisplayList.ClipNode(clip: first, next: nil)
                let second = try XCTUnwrap(cache.transformClip(node, includeOuter: false)?.clip as? RBDisplayList.LayerClip)
                secondLayer = second.contents.rootLayer
                XCTAssertFalse(second.contents.rootLayer === first.contents.rootLayer)
                XCTAssertFalse(second.contents.rootLayer?.items.first?.style === first.contents.rootLayer?.items.first?.style)
                try check(second, scenario: scenario, basis: basis.concatenating(basis), heap: builder.heap)
                withExtendedLifetime((builder, cache, second)) {}
            }
            try copyAndRetireSecond()
            XCTAssertEqual(secondRetired.wait(timeout: .now() + 5), .success)
            XCTAssertNil(secondHeap)
            XCTAssertNil(secondLayer)
            try check(first, scenario: scenario, basis: basis, heap: receiver.heap)
            withExtendedLifetime((receiver, first)) {}
        }
    }

    func testDistinctLayerClipsUseTheIncomingStyleCache() throws {
        // The complete copy body forwards its incoming cache. Build two
        // distinct child owners sharing one source Style to check that boundary.
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        let legacy = VUI.CGAffineTransform(translationX: 1.5, y: -2.25)
        for scenario in 0..<96 {
            for hasLegacyBasis in [false, true] {
                let basis: VUI.CGAffineTransform = scenario & 1 == 0 ? .identity : affine
                let secondBasis = hasLegacyBasis ? legacy.concatenating(basis) : basis
                let receiver = RBDisplayList.Builder()
                let retired = DispatchSemaphore(value: 0)
                weak var sourceHeap: RBHeap.Storage?
                weak var sourceLayer: RBDisplayList.Layer?
                weak var secondSourceLayer: RBDisplayList.Layer?
                @inline(never)
                func prepare() throws -> [RBDisplayList.LayerClip] {
                    let list = RBDisplayList(viewport: viewport)
                    sourceHeap = list.builder.heap
                    list.builder.heap.ownObject(RetirementCompletion(retired))
                    var drawing = GraphicsContext(recording: list, environment: .init(),
                        inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                      contentScaleFactor: 1, resourceCommandQueue: nil))
                    drawing.clipToLayer(opacity: 0.61, options: scenario & 2 == 0 ? [] : .inverse) { child in
                        child.opacity = 0.73
                        child.addFilter(filter(scenario / 4 % 12), options: scenario / 48 % 2 == 0 ? [] : .linearColor)
                        child.fill(Path(rectangles[0]), with: .color(.red), style: .init(antialiased: false))
                        child.fill(Path(rectangles[1]), with: .color(.blue), style: .init(antialiased: false))
                    }
                    let firstSource = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                    let firstLayer = try XCTUnwrap(firstSource.contents.rootLayer)
                    let secondLayer = firstLayer.copy(using: list.builder)
                    sourceLayer = firstLayer
                    secondSourceLayer = secondLayer
                    XCTAssertFalse(firstLayer === secondLayer)
                    XCTAssertTrue(firstLayer.firstItem?.style === secondLayer.firstItem?.style)
                    let contents = RBLayerExecutionView(layer: secondLayer, profile: list.builder.profile)
                    let command = GraphicsContext.DrawingClip(transform: hasLegacyBasis ? legacy : .identity,
                        contents: .layer(contents, Double(firstSource.opacity), firstSource.mode == 1 ? .inverse : []))
                    let secondSource = RBDisplayList.LayerClip(heap: list.builder.heap, contents: contents,
                        opacity: firstSource.opacity, mode: firstSource.mode, command: command)
                    list.builder.heap.ownObject(secondSource)
                    let node = RBDisplayList.ClipNode(clip: firstSource,
                        next: RBDisplayList.ClipNode(clip: secondSource, next: nil))
                    let cache = RBDisplayList.CachedTransform(builder: receiver, transform: basis)
                    let copied = try XCTUnwrap(cache.transformClip(node, includeOuter: false))
                    XCTAssertTrue(cache.transformClip(node, includeOuter: false) === copied)
                    XCTAssertNil(copied.next?.next)
                    let clips = [try XCTUnwrap(copied.clip as? RBDisplayList.LayerClip),
                                 try XCTUnwrap(copied.next?.clip as? RBDisplayList.LayerClip)]
                    XCTAssertFalse(clips[0].contents.rootLayer === firstLayer)
                    XCTAssertFalse(clips[1].contents.rootLayer === secondLayer)
                    XCTAssertFalse(clips[0].contents.rootLayer === clips[1].contents.rootLayer)
                    let left = try XCTUnwrap(clips[0].contents.rootLayer?.firstItem?.style)
                    let right = try XCTUnwrap(clips[1].contents.rootLayer?.firstItem?.style)
                    XCTAssertFalse(left === firstLayer.firstItem?.style)
                    XCTAssertFalse(right === secondLayer.firstItem?.style)
                    XCTAssertEqual(left === right, !hasLegacyBasis,
                                   "Style sharing must follow the incoming transform, scenario \(scenario)")
                    return clips
                }
                let clips = try prepare()
                XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
                XCTAssertNil(sourceHeap)
                XCTAssertNil(sourceLayer)
                XCTAssertNil(secondSourceLayer)
                try check(clips[0], scenario: scenario, basis: basis, heap: receiver.heap)
                try check(clips[1], scenario: scenario, basis: secondBasis, heap: receiver.heap)
                withExtendedLifetime((receiver, clips)) {}
            }
        }
    }

    private func checkRecordingPayload(_ clip: RBDisplayList.LayerClip, scenario: Int,
                                       basis: VUI.CGAffineTransform, heap: RBHeap.Storage) throws {
        let layout = scenario / 120
        let layer = try XCTUnwrap(clip.contents.rootLayer)
        let sourceBasis = VUI.CGAffineTransform(translationX: 1.25, y: -0.75).concatenating(basis)
        let itemBasis = VUI.CGAffineTransform(translationX: layout == 0 ? 1.25 : 1.75,
                                             y: layout == 0 ? -0.75 : 0.25).concatenating(basis)
        XCTAssertEqual(layer.items.count, layout == 2 ? 2 : 1)
        XCTAssertEqual(layer.flags, 0)
        XCTAssertNil(layer.firstFilter)
        XCTAssertEqual(clip.opacity, Float(0.61))
        XCTAssertEqual(clip.mode, scenario & 2 == 0 ? 0 : 1)
        XCTAssertEqual(clip.command.transform, .identity)
        if clip.mode == 1 { XCTAssertEqual(clip.bounds, .infinite) }
        var owned: [AnyObject] = [clip]
        func checkClip(_ node: RBDisplayList.ClipNode?, rect: CGRect,
                       transform: VUI.CGAffineTransform) throws {
            let node = try XCTUnwrap(node)
            let value = try XCTUnwrap(node.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
            XCTAssertNil(node.next)
            XCTAssertEqual(value.mode, 0)
            XCTAssertEqual(value.alpha, 1)
            XCTAssertEqual(value.coverage.rect.cgRect, rect)
            XCTAssertEqual(value.coverage.mode, 1)
            XCTAssertEqual(value.transform, transform)
            XCTAssertEqual(value.bounds, RBRect(rect).applying(transform))
            owned.append(value)
        }
        for (index, item) in layer.items.enumerated() {
            let item = try XCTUnwrap(item as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
            XCTAssertEqual(item.alpha, Float16(0.73))
            XCTAssertEqual(item.blendMode, .normal)
            XCTAssertEqual(item.transform, itemBasis)
            XCTAssertEqual(item.state.transform, itemBasis)
            XCTAssertEqual(item.coverage.rect.cgRect, rectangles[index])
            XCTAssertTrue(item.style === layer.firstItem?.style)
            XCTAssertTrue(item.clip === layer.firstItem?.clip)
            var style = try XCTUnwrap(item.style)
            if layout != 0 {
                let brightness = try XCTUnwrap(style as? RBDisplayList.ColorFilterStyle<RBColorStyle.Brightness>)
                XCTAssertEqual(brightness.filter.amount, -0.0625)
                XCTAssertEqual(brightness.transform, itemBasis)
                XCTAssertNil(brightness.clip)
                XCTAssertEqual(brightness.filterOptions, scenario / 60 % 2 == 0 ? [] : .linearColor)
                owned.append(brightness)
                style = try XCTUnwrap(brightness.next)
                try checkClip(item.clip, rect: CGRect(x: 2, y: 3, width: 16, height: 14), transform: itemBasis)
            } else {
                XCTAssertNil(item.clip)
            }
            try checkPayload(style, family: scenario / 4 % 15)
            XCTAssertEqual(style.transform, sourceBasis)
            XCTAssertNil(style.clip)
            let expectedOptions: GraphicsContext.FilterOptions = scenario / 4 % 15 == 10 || scenario / 60 % 2 == 0 ? [] : .linearColor
            XCTAssertEqual(style.filterOptions, expectedOptions)
            owned.append(style)
            if layout != 0 {
                let contrast = try XCTUnwrap(style.next as? RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast>)
                XCTAssertEqual(contrast.filter.amount, 1.125)
                XCTAssertEqual(contrast.transform, sourceBasis)
                XCTAssertEqual(contrast.filterOptions, [])
                XCTAssertNil(contrast.next)
                owned.append(contrast)
                try checkClip(contrast.clip, rect: CGRect(x: 0, y: 0, width: 24, height: 20), transform: sourceBasis)
            } else {
                XCTAssertNil(style.next)
            }
        }
        let registrations = heap.withUnsafeMutablePointerToHeader { pointer in
            var result: [UnsafeMutableRawPointer] = []
            var entry = pointer.pointee.head
            while let value = entry {
                if value.pointee.kind == .object { result.append(value.pointee.value) }
                entry = value.pointee.next
            }
            return result
        }
        let addresses = Set(owned.map { Unmanaged.passUnretained($0).toOpaque() })
        XCTAssertEqual(addresses.count, layout == 0 ? 2 : 6)
        for address in addresses { XCTAssertEqual(registrations.filter { $0 == address }.count, 1) }
        guard case let .layer(contents, _, _) = clip.command.contents else {
            return XCTFail("The execution command must use the copied Layer")
        }
        XCTAssertTrue(contents.rootLayer === layer)
    }

    func testRecordingStyleChainsOwnCapturedClips() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for scenario in 0..<360 {
            let basis: VUI.CGAffineTransform = scenario & 1 == 0 ? .identity : affine
            let receiver = RBDisplayList.Builder()
            let retired = DispatchSemaphore(value: 0)
            weak var sourceHeap: RBHeap.Storage?
            weak var sourceLayer: RBDisplayList.Layer?
            @inline(never)
            func prepare() throws -> RBDisplayList.LayerClip? {
                let list = RBDisplayList(viewport: viewport)
                sourceHeap = list.builder.heap
                list.builder.heap.ownObject(RetirementCompletion(retired))
                var drawing = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                drawing.clipToLayer(opacity: 0.61, options: scenario & 2 == 0 ? [] : .inverse) { child in
                    child.opacity = 0.73
                    child.translateBy(x: 1.25, y: -0.75)
                    let layout = scenario / 120
                    if layout != 0 {
                        child.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 20)), style: .init(antialiased: false))
                        child.addFilter(.contrast(1.125))
                    }
                    let options: GraphicsContext.FilterOptions = scenario / 60 % 2 == 0 ? [] : .linearColor
                    child.addFilter(filter(scenario / 4 % 15), options: options)
                    if layout != 0 {
                        child.translateBy(x: 0.5, y: 1)
                        child.addFilter(.brightness(-0.0625), options: options)
                        child.clip(to: Path(CGRect(x: 2, y: 3, width: 16, height: 14)), style: .init(antialiased: false))
                    }
                    child.fill(Path(rectangles[0]), with: .color(.red), style: .init(antialiased: false))
                    if layout == 2 {
                        child.fill(Path(rectangles[1]), with: .color(.blue), style: .init(antialiased: false))
                    }
                }
                let node = try XCTUnwrap(drawing.storage.state.pointee.clip)
                let source = try XCTUnwrap(node.clip as? RBDisplayList.LayerClip)
                sourceLayer = source.contents.rootLayer
                let cache = RBDisplayList.CachedTransform(builder: receiver, transform: basis)
                let copied = try XCTUnwrap(cache.transformClip(node, includeOuter: false))
                let first = try XCTUnwrap(copied.clip as? RBDisplayList.LayerClip)
                guard first.contents.rootLayer !== source.contents.rootLayer else {
                    XCTFail("Recording chain borrows its source Layer, scenario \(scenario)")
                    return nil
                }
                XCTAssertFalse(first.contents.rootLayer?.firstItem?.style === source.contents.rootLayer?.firstItem?.style)
                XCTAssertTrue(cache.transformClip(node, includeOuter: false) === copied)
                return first
            }
            guard let first = try prepare() else { continue }
            XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            XCTAssertNil(sourceHeap)
            XCTAssertNil(sourceLayer)
            try checkRecordingPayload(first, scenario: scenario, basis: basis, heap: receiver.heap)
            let secondRetired = DispatchSemaphore(value: 0)
            weak var secondHeap: RBHeap.Storage?
            weak var secondLayer: RBDisplayList.Layer?
            @inline(never)
            func copyAndRetireSecond() throws {
                let builder = RBDisplayList.Builder()
                secondHeap = builder.heap
                builder.heap.ownObject(RetirementCompletion(secondRetired))
                let cache = RBDisplayList.CachedTransform(builder: builder, transform: basis)
                let node = RBDisplayList.ClipNode(clip: first, next: nil)
                let second = try XCTUnwrap(cache.transformClip(node, includeOuter: false)?.clip as? RBDisplayList.LayerClip)
                secondLayer = second.contents.rootLayer
                XCTAssertFalse(second.contents.rootLayer === first.contents.rootLayer)
                XCTAssertFalse(second.contents.rootLayer?.firstItem?.style === first.contents.rootLayer?.firstItem?.style)
                try checkRecordingPayload(second, scenario: scenario, basis: basis.concatenating(basis), heap: builder.heap)
                withExtendedLifetime((builder, cache, second)) {}
            }
            try copyAndRetireSecond()
            XCTAssertEqual(secondRetired.wait(timeout: .now() + 5), .success)
            XCTAssertNil(secondHeap)
            XCTAssertNil(secondLayer)
            try checkRecordingPayload(first, scenario: scenario, basis: basis, heap: receiver.heap)
            withExtendedLifetime((receiver, first)) {}
        }
    }

    func testCustomEffectChildCopiesIntoReceivingArenas() throws {
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        let originalBasis = VUI.CGAffineTransform(translationX: 0.75, y: 0.5)
        let rects = [CGRect(x: 2, y: 3, width: 5, height: 6), CGRect(x: 4, y: 5, width: 6, height: 7)]
        for basis in [VUI.CGAffineTransform.identity, affine] {
            let receiver = RBDisplayList.Builder()
            let sourceDone = DispatchSemaphore(value: 0)
            weak var closure: RBCustomShader.Closure?
            var originalChild: RBDisplayList.Layer?
            @inline(never)
            func prepare() throws -> RBDisplayList.CustomEffectStyle {
                let source = RBDisplayList.Builder()
                source.heap.ownObject(RetirementCompletion(sourceDone))
                let shader = Shader(function: ShaderFunction(library: ShaderLibrary(data: Data([0])),
                    name: "recording_payload"), arguments: [.float(0.375)]).makeRBShader(in: nil)
                closure = shader.closure
                let items = try rects.map { rect in
                    var coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(rect)))
                    coverage.mode = 1
                    let item = RBDisplayList.GenericItem(coverage: coverage,
                        fill: RBFill.Color(value: RecordedColor(SIMD4(0, 1, 0, 1), colorSpace: .sRGB)),
                        transform: originalBasis, clip: nil)
                    item.alpha = 0.5
                    return item
                }
                let child = RBDisplayList.Layer(taking: items)
                originalChild = child
                let style = RBDisplayList.CustomEffectStyle(builder: source, closure: shader.closure,
                    options: [], border: CGSize(width: -1.5, height: 2.25),
                    layer: child, layerBorder: CGSize(width: 3.5, height: -4.25),
                    transform: .init(translationX: 1.25, y: -0.75), hasClip: false, filterOptions: [])
                source.heap.ownObject(style)
                let cache = RBDisplayList.CachedTransform(builder: receiver, transform: basis)
                let copy = try XCTUnwrap(cache.transformStyle(style) as? RBDisplayList.CustomEffectStyle)
                XCTAssertTrue(cache.transformStyle(style) === copy)
                XCTAssertFalse(copy === style)
                XCTAssertFalse(copy.layer === child)
                XCTAssertTrue(copy.closure === shader.closure)
                XCTAssertEqual(items.map(\.transform), [originalBasis, originalBasis])
                withExtendedLifetime(source) {}
                return copy
            }
            let first = try prepare()
            XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
            XCTAssertEqual(originalChild?.items.count, 0)
            func check(_ style: RBDisplayList.CustomEffectStyle, transform: VUI.CGAffineTransform) throws {
                XCTAssertTrue(style.closure === closure)
                XCTAssertEqual(style.closure.arguments.first?.floats, [0.375])
                XCTAssertEqual(style.border, CGSize(width: -1.5, height: 2.25))
                XCTAssertEqual(style.layerBorder, CGSize(width: 3.5, height: -4.25))
                XCTAssertEqual(style.rect.cgRect, .zero)
                XCTAssertEqual(style.options, [])
                XCTAssertEqual(style.transform, VUI.CGAffineTransform(translationX: 1.25, y: -0.75).concatenating(transform))
                let child = try XCTUnwrap(style.layer)
                XCTAssertEqual(child.items.count, 2)
                for (index, value) in child.items.enumerated() {
                    let item = try XCTUnwrap(value as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
                    XCTAssertEqual(item.transform, originalBasis.concatenating(transform))
                    XCTAssertEqual(item.coverage.rect.cgRect, rects[index])
                    XCTAssertEqual(item.alpha, 0.5)
                    XCTAssertNil(item.style)
                    XCTAssertNil(item.clip)
                }
            }
            try check(first, transform: basis)
            let secondDone = DispatchSemaphore(value: 0)
            @inline(never)
            func copySecond() throws -> RBDisplayList.Layer {
                let builder = RBDisplayList.Builder()
                builder.heap.ownObject(RetirementCompletion(secondDone))
                let cache = RBDisplayList.CachedTransform(builder: builder, transform: basis)
                let second = try XCTUnwrap(cache.transformStyle(first) as? RBDisplayList.CustomEffectStyle)
                let child = try XCTUnwrap(second.layer)
                XCTAssertFalse(child === first.layer)
                XCTAssertFalse(child.firstItem === first.layer?.firstItem)
                try check(second, transform: basis.concatenating(basis))
                withExtendedLifetime(builder) {}
                return child
            }
            let secondChild = try copySecond()
            XCTAssertEqual(secondDone.wait(timeout: .now() + 5), .success)
            XCTAssertTrue(secondChild.items.isEmpty)
            try check(first, transform: basis)
            withExtendedLifetime((receiver, first, originalChild, secondChild)) {}
        }
    }

    func testCustomEffectRetiresChildBeforeClosureWithRetainedWrappers() throws {
        final class ObservedItem: RBDisplayList.Item {
            var receive: (() -> Void)?
            override func destroy() { receive?() }
        }
        let done = DispatchSemaphore(value: 0)
        weak var closure: RBCustomShader.Closure?
        var calls: [Int] = []
        @inline(never)
        func prepare() -> (RBDisplayList.CustomEffectStyle, RBDisplayList.Layer, [ObservedItem]) {
            let builder = RBDisplayList.Builder()
            builder.heap.ownObject(RetirementCompletion(done))
            let shader = Shader(function: ShaderFunction(library: ShaderLibrary(data: Data([0])),
                name: "recording_payload"), arguments: []).makeRBShader(in: nil)
            closure = shader.closure
            let items = [ObservedItem(), ObservedItem()]
            let layer = RBDisplayList.Layer(taking: items)
            let style = RBDisplayList.CustomEffectStyle(builder: builder, closure: shader.closure,
                options: [], border: .zero, layer: layer,
                transform: .identity, hasClip: false, filterOptions: [])
            builder.heap.ownObject(style)
            for (index, item) in items.enumerated() {
                item.receive = { [weak style, weak item] in
                    XCTAssertNil(style?.layer)
                    XCTAssertNotNil(closure)
                    XCTAssertNil(item?.next)
                    calls.append(index)
                }
            }
            withExtendedLifetime(builder) {}
            return (style, layer, items)
        }
        let retained = prepare()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(calls, [0, 1])
        XCTAssertTrue(retained.1.items.isEmpty)
        XCTAssertNil(closure)
        retained.1.destroy()
        XCTAssertEqual(calls, [0, 1])
        withExtendedLifetime(retained) {}
    }

}
