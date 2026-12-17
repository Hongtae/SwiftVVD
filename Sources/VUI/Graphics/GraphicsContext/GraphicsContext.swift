//
//  File: GraphicsContext.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

public struct GraphicsContext {

    var storage: Storage

    public var opacity: Double {
        get { Double(storage.opacity) }
        set {
            let value = Float(newValue)
            guard value != storage.opacity else { return }
            copyOnWrite()
            storage.opacity = value
        }
    }

    public var blendMode: BlendMode {
        get { BlendMode(rawValue: storage.blendMode.rawValue) }
        set {
            guard newValue.rawValue != storage.blendMode.rawValue else { return }
            copyOnWrite()
            storage.blendMode = RBBlendMode(rawValue: newValue.rawValue)
        }
    }

    public var environment: EnvironmentValues {
        get { storage.environmentOverride ?? storage.shared._environment }
        set {
            copyOnWrite()
            storage.environmentOverride = newValue
        }
        _modify {
            var environment = self.environment
            // Publish after the inout access ends so aliases can read the prior value.
            defer {
                copyOnWrite()
                storage.environmentOverride = environment
            }
            yield &environment
        }
    }

    public var transform: CGAffineTransform {
        get { storage.state.pointee.transform }
        set {
            let previous = storage.state.pointee.transform
            guard previous != newValue else { return }
            copyOnWrite()
            storage.state.pointee.transform = newValue
        }
    }

    var userToDeviceScale: CGFloat {
        let value = transform
        let x = value.a * value.a + value.b * value.b
        let y = value.c * value.c + value.d * value.d
        let scale = x == 1 && y == 1 ? 1 : (sqrt(x) + sqrt(y)) * 0.5
        return scale * contentScaleFactor
    }

    final class ContentBoundsState {
        var bounds: CGRect = .null
        var compositableBounds: CGRect = .null
        // Bounds include transparent commands for layout metadata. Layer
        // composition separately tracks whether a command can contribute pixels.
        var hasCompositableContent = false

        // A transparent draw still supplies valid pixels to destructive
        // blends and alpha-inverting filters. A cleared target alone doesn't.
        var hasFilterInput: Bool { hasCompositableContent || !bounds.isNull }
        // A layer can contain valid commands that select no visible pixels.
        // Only an explicit paint failure invalidates an otherwise empty input.
        var hasFailedPaint = false

        func rejectPaint() -> Bool {
            hasFailedPaint = true
            return false
        }

        func include(_ visible: CGRect, contributes: Bool, retainsOutsideInk: Bool) {
            if contributes && retainsOutsideInk { hasCompositableContent = true }
            guard !visible.isNull, !visible.isEmpty else { return }
            if contributes {
                hasCompositableContent = true
                compositableBounds = compositableBounds.union(visible)
            }
            bounds = bounds.isNull ? visible : bounds.union(visible)
        }
    }

    init?(sceneResources: SceneResources,
          environment: EnvironmentValues,
          viewport: CGRect,
          contentOffset: CGPoint,
          contentScaleFactor: CGFloat,
          backend: RenderBackend,
          sharingResourcesFrom source: Storage? = nil) {
        let viewport = viewport.standardized
        if viewport.isEmpty || viewport.isInfinite {
            Log.error("Invalid viewport!")
            return nil
        }
        if viewport.width < 1 || viewport.height < 1 {
            Log.error("Invalid viewport size!")
            return nil
        }
        let inputs = DrawingInputs(sceneResources: sceneResources, viewport: viewport,
            contentScaleFactor: contentScaleFactor,
            resourceCommandQueue: backend.commandBuffer.commandQueue)
        let colorSpace = source.map { RBDrawingStateGetDefaultColorSpace($0.state) } ?? .sRGB
        // The drawing state clips in points. The view transform applies the
        // offset and scale, and the GPU viewport supplies the pixel origin.
        let bounds = CGRect(origin: CGPoint(x: -contentOffset.x, y: -contentOffset.y),
                            size: viewport.size / contentScaleFactor)
        let list = RBDisplayList(viewport: bounds, colorSpace: colorSpace)
        self.init(displayList: list, inputs: inputs, backend: backend,
                  environment: environment, sharingResourcesFrom: source)
        storage.destinationList.builder.setProfile(.init(rawValue: 2))
        storage.destinationList.builder.preservesExecutionCommands = true
        self.contentOffset = contentOffset
    }

    public mutating func scaleBy(x: CGFloat, y: CGFloat) {
        self.transform = self.transform.scaledBy(x: x, y: y)
    }

    public mutating func translateBy(x: CGFloat, y: CGFloat) {
        self.transform = self.transform.translatedBy(x: x, y: y)
    }

    public mutating func rotate(by angle: Angle) {
        self.transform = self.transform.rotated(by: angle.radians)
    }

    public mutating func concatenate(_ matrix: CGAffineTransform) {
        self.transform = matrix.concatenating(self.transform)
    }

    public internal(set) var clipBoundingRect: CGRect {
        get {
            if recording != nil {
                return storage.destinationList.builder.clipBounds(storage.state)
            }
            return deviceClipBoundingRect.applying(transform.inverted())
        }
        set { deviceClipBoundingRect = newValue.applying(transform) }
    }

    // Retain bounds in the display list's fixed coordinate space. Repeated
    // changes of basis must not accumulate axis-aligned bounding-box expansion.
    var deviceClipBoundingRect: CGRect {
        get { storage.state.pointee.clipBoundingRect }
        set {
            guard newValue != storage.state.pointee.clipBoundingRect else { return }
            copyOnWrite()
            storage.state.pointee.clipBoundingRect = newValue
        }
    }

    func isSourceBoundsOutsideDestination(_ bounds: CGRect) -> Bool {
        if recording == nil, !drawingBackend.copiesLayerContents,
           let style = storage.state.pointee.style,
           RBDisplayList.Style.isFiniteInvertible(viewTransform),
           style.executionStyles.allSatisfy({ $0.supportsFiniteSourceSelection }),
           !bounds.isInfinite,
           RBDisplayList.Style.isFiniteInvertible(transform) {
            // Item selection precedes input allocation and lowering. Spatial
            // styles can bring source bounds into their captured output clip;
            // color alpha offsets do not expand the selection domain.
            // Layer copies already own their children and skip selection.
            if bounds.isNull || bounds.isEmpty {
                // A retained empty group can still feed an alpha-producing
                // color filter. Shape entry has its own clear-input pruning.
                return !style.executionStyles.contains {
                    guard let function = $0.colorMatrixFunction else { return false }
                    return function.colorMatrix(options: $0.filterOptions).a5 > 0
                }
            }
            let source = bounds.applying(transform)
            guard [source.minX, source.minY, source.maxX, source.maxY].allSatisfy(\.isFinite) else {
                return false
            }
            let selected = style.bounds(source.intersectionBounds(deviceClipBoundingRect))
            if selected.isNull || selected.isEmpty { return true }
            guard !selected.isInfinite else { return false }
            return !selected.applying(viewTransform).intersects(
                CGRect(x: -1, y: -1, width: 2, height: 2))
        }
        guard let destination = sourceVisibilityRect,
              !bounds.isNull, !bounds.isEmpty,
              !bounds.isInfinite,
              RBDisplayList.Style.isFiniteInvertible(transform),
              RBDisplayList.Style.isFiniteInvertible(viewTransform) else { return false }
        let mapping = transform.concatenating(viewTransform)
        let source = bounds.applying(mapping)
        guard [source.minX, source.minY, source.maxX, source.maxY].allSatisfy(\.isFinite) else {
            return false
        }
        // Include a device pixel for conservative raster sample coverage.
        let coverage = source.insetBy(dx: -2 / viewport.width, dy: -2 / viewport.height)
        return !coverage.intersects(destination)
    }

    func isSourceGeometryOutsideDestination(_ vertices: [Float2]) -> Bool {
        guard opacity.isFinite, let destination = sourceVisibilityRect,
              !vertices.isEmpty else { return false }
        var minX = Float.infinity
        var minY = Float.infinity
        var maxX = -Float.infinity
        var maxY = -Float.infinity
        for (x, y) in vertices {
            guard x.isFinite, y.isFinite else { return false }
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }
        // These are the final clip-space vertices, including tessellation and
        // Float conversion. Keep extrema separate: a wide CGRect can lose an
        // endpoint when its origin and width nearly cancel.
        let marginX = 2 / viewport.width
        let marginY = 2 / viewport.height
        return CGFloat(maxX) + marginX < destination.minX ||
            CGFloat(minX) - marginX > destination.maxX ||
            CGFloat(maxY) + marginY < destination.minY ||
            CGFloat(minY) - marginY > destination.maxY
    }

    private var sourceVisibilityRect: CGRect? {
        // Retained commands must survive for a later destination. Effects and
        // destination-dependent blends can modify pixels beyond source ink.
        guard recording == nil, storage.state.pointee.style == nil,
              blendMode == .normal,
              viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0 else { return nil }
        var destination = CGRect(x: -1, y: -1, width: 2, height: 2)
        // Public clip bounds can omit filtered layer pixels or glyph ink.
        // Use only coverage established while constructing the actual mask.
        if viewport.origin == .zero, viewport.size == resolution,
           let clip = storage.state.pointee.maskCoverageRect {
            destination = destination.intersectionBounds(clip)
        }
        if let clip = storage.state.pointee.clipScissorRect {
            // The scissor is in attachment pixels, including the viewport origin.
            let normalize = RBAffineTransform.clipToPixels(in: viewport).inverted()
            destination = destination.intersectionBounds(clip.applying(normalize))
        }
        return destination
    }

    func recordContentBounds(_ bounds: CGRect, transparent: Bool = false,
                             after pass: RBRenderPass? = nil) {
        guard self.opacity > 0,
              !bounds.isNull,
              !bounds.isEmpty,
              !self.clipBoundingRect.isNull else {
            return
        }
        let transformedClip = deviceClipBoundingRect
        let styles = (storage.state.pointee.style?.executionStyles ?? [])
            .filter { !$0.isIdentityColorFilter }
        let transformedBounds = Self.filteredContentBounds(
            bounds.applying(self.transform).intersectionBounds(transformedClip),
            styles: styles, limit: transformedClip)
        let visibleBounds = transformedBounds
        let contributes = !transparent && (blendMode != .clear || styles.contains {
            guard case let .shadow(_, _, _, mode, options) = $0.executionFilter.style else { return false }
            return mode != .clear && !options.intersection([.shadowOnly, .disablesGroup]).isEmpty
        })
        // Layer children can retain real ink outside their public bounds.
        // Contribution is separate from the clipped bounds accumulator.
        let retainsOutsideInk = contributes && (storage.state.pointee.style != nil ||
            (recording == nil && drawingBackend.copiesLayerContents &&
             !isSourceBoundsOutsideDestination(bounds)))
        let destination = contentBoundsState
        guard let pass else {
            destination.include(visibleBounds, contributes: contributes, retainsOutsideInk: retainsOutsideInk)
            return
        }

        // Capture the value operands only. A queued pass can outlive its
        // context and must not keep the drawing backend alive through it.
        let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
        drawingBackend.afterEncoding(pass) { restriction in
            if let restriction {
                destination.hasFailedPaint = true
                guard !restriction.isNull else { return }
                let written = visibleBounds.intersectionBounds(restriction.applying(pixels.inverted()))
                destination.include(written, contributes: contributes, retainsOutsideInk: false)
            } else {
                destination.include(visibleBounds, contributes: contributes, retainsOutsideInk: retainsOutsideInk)
            }
        }
    }

    var contentBoundingRect: CGRect {
        guard !self.contentBoundsState.bounds.isNull else { return .null }
        return self.contentBoundsState.bounds.applying(self.transform.inverted())
    }

    var backdrop: Texture {
        finish()
        return renderTargets.backdrop
    }

    var stencilBuffer: Texture { renderTargets.stencilBuffer }
    var sourceTexture: Texture { renderTargets.source }

    var colorFormat: PixelFormat { renderTargets.colorFormat }
    var depthFormat: PixelFormat { renderTargets.depthFormat }

    var resolution: CGSize {
        CGSize(width: renderTargets.width, height: renderTargets.height)
    }

    var commandQueue: CommandQueue { commandBuffer.commandQueue }
}

@available(*, unavailable)
extension GraphicsContext: Sendable {}

extension GraphicsContext {
    @discardableResult
    func drawSource(primitive: FilledPrimitive? = nil, coverage: SourceCoverage = .viewport,
                    pathSource: RenderBackend.PathSource? = nil,
                    colorOperations: Bool = false, extendedColor: Bool = false,
                    colorInput: SIMD4<Float>? = nil, sourceBounds: CGRect? = nil,
                    normalizesSource: Bool = false, sourceIsFiltered: Bool = false) -> Bool {
        let sourceCoverage: Texture?
        if needsSourceCoverage {
            guard let texture = makeSourceCoverage(coverage) else {
                Log.error("GraphicsContext source coverage encoding failed.")
                return false
            }
            sourceCoverage = texture
        } else { sourceCoverage = nil }
        let styles = (storage.state.pointee.style?.executionStyles ?? [])
            .filter { !$0.isIdentityColorFilter }
        if styles.isEmpty {
            if let colorInput { drawingBackend.colorInfo.include(colorInput) }
            // A prepared Effect has consumed its Style but still produces an
            // unclipped texture. Apply its output scissor exactly once here.
            if sourceIsFiltered && !applyMask(to: sourceTexture, scissor: true) { return false }
            return applyBlendMode(applyMask: true, coverage: sourceCoverage,
                           sourceIsMasked: sourceIsFiltered,
                           normalizesSource: normalizesSource && !extendedColor &&
                               drawingBackend.initialColorFormat == .rgba8Unorm)
        }
        // A clear solid input is discarded before effects for blends that
        // preserve the destination when source alpha is zero. Unfiltered
        // composition still normalizes the backend destination's hidden RGB.
        if blendMode.mayDiscardAlpha, colorInput?.w == 0 { return true }
        if styles.contains(where: { $0.colorMatrixFunction != nil }),
           !preserveExtendedColor() { return false }
        let bounds = sourceBounds ?? primitive?.rect.applying(transform) ?? coverage.bounds(in: self)
        if styles.first is RBDisplayList.AlphaThresholdStyle, let clip = storage.state.pointee.clip {
            // Threshold derivatives need the clip evaluated over the actual input geometry.
            let domain = bounds?.intersectionBounds(deviceClipBoundingRect) ?? deviceClipBoundingRect
            guard let input = resolvingClips(clip, primitiveBounds: domain),
                  input.applyMaskToSource() else { return false }
        } else {
            guard applyMaskToSource() else { return false }
        }
        let source = FilteredSource(blendMode: blendMode,
                                    coverage: sourceCoverage,
                                    extendedColor: extendedColor,
                                    bounds: bounds,
                                    colorOperations: colorOperations,
                                    colorInput: colorInput)
        return drawFilteredSource(styles[...], source: source,
                                  primitive: recordedClips.isEmpty ? primitive : nil,
                                  pathSource: pathSource)
    }
}
