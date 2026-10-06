//
//  File: GraphicsImage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

struct GraphicsImage: Equatable {
    enum Contents: Equatable {
        case texture(ImageTexture)
        indirect case vectorGlyph(SymbolImageContents)
        indirect case vectorLayer(VectorImageLayer)
    }

    var contents: Contents?
    var scale: CGFloat
    var unrotatedPixelSize: CGSize
    var orientation: Image.Orientation
    var maskColor: Color.ResolvedHDR?
    var resizingInfo: Image.ResizingInfo?
    var isAntialiased: Bool
    var interpolation: Image.Interpolation
    var allowedDynamicRange: Image.DynamicRange

    init(
        contents: Contents?,
        scale: CGFloat,
        unrotatedPixelSize: CGSize,
        orientation: Image.Orientation = .up,
        isTemplate: Bool = false,
        resizingInfo: Image.ResizingInfo? = nil,
        antialiased: Bool = true,
        interpolation: Image.Interpolation = .low
    ) {
        self.contents = contents
        self.scale = scale
        self.unrotatedPixelSize = unrotatedPixelSize
        self.orientation = orientation
        self.maskColor = isTemplate ? Color.ResolvedHDR(Color.Resolved(
            colorSpace: .sRGBLinear, red: 1, green: 1, blue: 1, opacity: 1
        )) : nil
        self.resizingInfo = resizingInfo
        self.isAntialiased = antialiased
        self.interpolation = interpolation
        self.allowedDynamicRange = .standard
    }

    var size: CGSize {
        guard scale != 0 else { return .zero }
        let pixelSize: CGSize
        switch orientation {
        case .up, .upMirrored, .down, .downMirrored:
            pixelSize = unrotatedPixelSize
        case .left, .leftMirrored, .right, .rightMirrored:
            pixelSize = CGSize(width: unrotatedPixelSize.height,
                               height: unrotatedPixelSize.width)
        }
        return pixelSize * (1 / scale)
    }
}

extension GraphicsImage {
    init(texture: Texture?, scale: CGFloat, orientation: Image.Orientation = .up) {
        let resource = texture.map { ImageTexture($0) }
        self.init(contents: resource.map(Contents.texture), scale: scale,
                  unrotatedPixelSize: resource?.pixelSize ?? .zero,
                  orientation: orientation)
    }

    init(symbol: ResolvedVectorSymbol) {
        self.init(contents: .vectorGlyph(SymbolImageContents(symbol: symbol)), scale: 1 / symbol.intrinsicScale,
                  unrotatedPixelSize: symbol.viewport.size)
    }

    init(symbol: ResolvedVectorSymbol, scale: CGFloat) {
        self.init(contents: .vectorGlyph(SymbolImageContents(symbol: symbol)), scale: scale,
                  unrotatedPixelSize: symbol.viewport.size * (symbol.intrinsicScale * scale))
    }

    init(glyph: SymbolGlyph, variableValue: Double?, catalog: SymbolAssetCatalog, location: Image.Location,
         flipsRightToLeft: Bool = false, resolutionContext: ImageResolutionContext? = nil) {
        let contents = SymbolImageContents(glyph: glyph, variableValue: variableValue, catalog: catalog,
                                          location: location,
                                          flipsRightToLeft: flipsRightToLeft, resolutionContext: resolutionContext)
        let size = contents.animator?.alignmentRect.size ??
            (contents.symbol.viewport.size * contents.symbol.intrinsicScale)
        self.init(contents: .vectorGlyph(contents), scale: glyph.scale,
                  unrotatedPixelSize: size * glyph.scale)
    }

    init(svg: SVG, scale: CGFloat = 1) {
        let layer = VectorImageLayer(SVGImageContents(svg))
        self.init(contents: .vectorLayer(layer), scale: scale,
                  unrotatedPixelSize: layer.size * scale)
    }

    var texture: Texture? {
        guard case let .texture(resource) = contents else { return nil }
        return resource.texture
    }

    var symbol: ResolvedVectorSymbol? {
        guard case let .vectorGlyph(contents) = contents else { return nil }
        return contents.symbol
    }

    var svg: SVG? {
        guard case let .vectorLayer(resource) = contents else { return nil }
        return (resource.contents as? SVGImageContents)?.document
    }

    var vectorID: ObjectIdentifier? {
        guard case let .vectorLayer(resource) = contents else { return nil }
        return ObjectIdentifier(resource.contents)
    }

    var styleResolverMode: _ShapeStyle_ResolverMode {
        if case let .vectorGlyph(contents) = contents, let animator = contents.animator {
            let mask = animator.styleMask
            var levels: UInt16 = mask & 1 == 0 ? 0 : 1
            for style in 5...8 where mask & (1 << style) != 0 { levels = UInt16(style - 3) }
            return _ShapeStyle_ResolverMode(foregroundLevels: levels,
                options: levels > 1 ? .foregroundPalette : [])
        }
        if let symbol {
            let levels = UInt16(clamping: (symbol.layers.map(\.semanticLevel).max() ?? 0) + 1)
            return _ShapeStyle_ResolverMode(
                foregroundLevels: levels, options: levels > 1 ? .foregroundPalette : [])
        }
        return _ShapeStyle_ResolverMode(foregroundLevels: contents != nil && maskColor != nil ? 1 : 0)
    }

    // Map destination-normalized coordinates back into the unrotated texture.
    var textureTransform: CGAffineTransform {
        switch orientation {
        case .up: .identity
        case .upMirrored: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0)
        case .down: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1, ty: 1)
        case .downMirrored: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1)
        case .left: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1, ty: 0)
        case .leftMirrored: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .right: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1)
        case .rightMirrored: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 1, ty: 1)
        }
    }

    func renderedSize(at size: CGSize) -> CGSize? {
        if let resizingInfo,
           resizingInfo.mode == .tile || resizingInfo.capInsets != EdgeInsets() { return nil }
        let unrotatedSize = orientation.rawValue < Image.Orientation.left.rawValue
            ? size : CGSize(width: size.height, height: size.width)
        let originalSize = scale == 0 ? .zero : unrotatedPixelSize * (1 / scale)
        return unrotatedSize == originalSize ? nil : unrotatedSize
    }

    func render(at size: CGSize, prefersMask: Bool, in context: GraphicsContext) -> ImageTexture? {
        guard size.width > 0, size.height > 0 else { return nil }
        switch contents {
        case let .texture(resource): return resource
        case let .vectorLayer(layer):
            let size = renderedSize(at: size) ?? (scale == 0 ? .zero : unrotatedPixelSize * (1 / scale))
            return layer.image(size: size, imageScale: scale, prefersMask: prefersMask, in: context)
        case let .vectorGlyph(contents):
            return contents.image(at: renderedSize(at: size), imageScale: scale, in: context)
        case nil: return nil
        }
    }

}

// GPU lifetime is shared independently of an image's mutable value metadata.
final class ImageTexture: AppLifetimeResource, @unchecked Sendable, Equatable {
    private let storage: Mutex<(texture: Texture?, ready: GPUSemaphore?, producer: CommandQueue?)>
    let pixelSize: CGSize
    let identity: ObjectIdentifier

    init(_ texture: Texture, ready: GPUSemaphore? = nil, producer: CommandQueue? = nil) {
        self.storage = Mutex((texture, ready, producer))
        self.pixelSize = CGSize(width: texture.width, height: texture.height)
        self.identity = ObjectIdentifier(texture)
        super.init()
    }

    var texture: Texture? { storage.withLock { $0.texture } }

    func texture(for encoder: CommandEncoder) -> Texture? {
        texture(for: encoder.commandBuffer)
    }

    func texture(for commandBuffer: CommandBuffer) -> Texture? {
        let state = storage.withLock { $0 }
        guard let texture = state.texture,
              texture.device as AnyObject === commandBuffer.device as AnyObject else { return nil }
        if let ready = state.ready,
           state.producer as AnyObject? !== commandBuffer.commandQueue as AnyObject {
            // Submit the dependency ahead of this still-uncommitted buffer.
            // This works before encoder creation and while a pass is open.
            guard let dependency = commandBuffer.commandQueue.makeCommandBuffer() else { return nil }
            dependency.encodeWaitSemaphore(ready, value: 1)
            guard dependency.commit() else { return nil }
        }
        return texture
    }

    func completeProduction() {
        storage.withLock { $0.ready = nil; $0.producer = nil }
    }

    override func purgeResources(reason: ResourcePurgeReason) {
        if reason == .appTermination {
            storage.withLock { $0 = (nil, nil, nil) }
        }
    }

    static func == (lhs: ImageTexture, rhs: ImageTexture) -> Bool {
        lhs.identity == rhs.identity
    }
}
