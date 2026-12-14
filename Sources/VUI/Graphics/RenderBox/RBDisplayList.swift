//
//  File: RBDisplayList.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct RBBlendMode: RawRepresentable, Equatable {
    var rawValue: Int32
    static let normal = Self(rawValue: 0)
}

typealias RBDrawingState = UnsafeMutablePointer<RBDisplayList.State>

final class RBDisplayList: RBDisplayListContents {
    struct State {
        var next: RBDrawingState?
        unowned let list: RBDisplayList
        var layerIdentifier: UInt32 = 1
        let childFrameSerial: UInt32?
        var defaultColorSpace: RBColorSpace
        var transform: CGAffineTransform = .identity {
            didSet { cropBoundsSerial = .max }
        }
        var cachedCropBounds = RBRect(.zero)
        var cropBoundsSerial: UInt32 = .max
        var clipBoundingRect: CGRect
        var viewTransform: CGAffineTransform = .identity
        var contentOffset: CGPoint = .zero
        var maskTexture: Texture?
        // Conservative GPU mask coverage in normalized destination coordinates.
        // This is independent of public user-space content/clip bounds.
        var maskCoverageRect: CGRect?
        // Exact pixel-aligned destination clipping, independent of mask textures.
        var clipScissorRect: CGRect?
        var style: Style? {
            didSet { cropBoundsSerial = .max }
        }
        var isRecording = false
        var clip: ClipNode? {
            didSet { cropBoundsSerial = .max }
        }
        var recordedClips: [GraphicsContext.DrawingClip] { clip?.commands ?? [] }
        var recordedClipValues: [Clip] { clip?.values ?? [] }

        mutating func receiveClip(_ source: ClipNode?) {
            guard let source else {
                clip = nil
                return
            }
            let transform = CachedTransform(builder: list.builder)
            clip = transform.transformClip(source, includeOuter: false)
        }

        // Raster lowering can draw a simpler mask while retaining the original
        // Clip as its recorded operand. Replace only that new head; the existing
        // immutable prefix and its registered fields remain shared.
        mutating func replaceLastClip(with source: Clip) {
            precondition(clip != nil, "Clip replacement requires an existing head")
            let transform = CachedTransform(builder: list.builder)
            clip = transform.transformClip(source, tail: clip?.next)
        }
        var contentBoundsState = GraphicsContext.ContentBoundsState()

        init(list: RBDisplayList, viewport: CGRect,
             colorSpace: RBColorSpace) {
            self.list = list
            self.childFrameSerial = nil
            self.defaultColorSpace = colorSpace
            self.clipBoundingRect = viewport
        }

        init(layerIdentifier: UInt32, frameSerial: UInt32, source: State, bounds: CGRect) {
            self.list = source.list
            self.layerIdentifier = layerIdentifier
            self.childFrameSerial = frameSerial
            self.defaultColorSpace = source.defaultColorSpace
            self.transform = source.transform
            self.clipBoundingRect = bounds
            self.viewTransform = source.viewTransform
            self.contentOffset = source.contentOffset
            self.isRecording = true
        }

        mutating func addStyle(_ style: Style) {
            style.transform = transform
            style.clip = clip
            style.hasClip = clip != nil
            style.next = self.style
            clip = nil
            self.style = style
            list.builder.heap.ownObject(style)
        }

        // Execution adapters have already installed their input basis and Clip
        // fields. Link/register that header without recapturing public State.
        mutating func installPreparedStyle(_ style: Style) {
            style.next = self.style
            self.style = style
            list.builder.heap.ownObject(style)
        }

        mutating func push(_ command: GraphicsContext.DrawingClip, source: RBShapeData? = nil) {
            let builder = list.builder
            if command.transform == .identity, command.effect.isEmpty,
               case let .layer(contents, opacity, options) = command.contents,
               contents is RBLayerExecutionView, options.subtracting(.inverse).isEmpty,
               let layer = contents.rootLayer,
               builder.clipLayer(layer, in: &self, opacity: Float(opacity),
                                 mode: options.contains(.inverse) ? 1 : 0) { return }
            let value = Clip.make(command, heap: list.builder.heap,
                                  prepared: list.builder.profile.rawValue != 0, source: source)
            push(value)
        }

        mutating func append(_ source: ClipNode?, inverse: Bool) {
            guard let source else { return }
            let builder = list.builder
            if inverse {
                let transform = CachedTransform(builder: builder)
                var node: ClipNode? = source
                while let current = node {
                    var copies = current.clip.copy(using: transform, tail: nil, inverse: true)
                    while let copied = copies {
                        builder.heap.ownObject(copied.value)
                        clip = ClipNode(clip: copied.value, next: clip, heap: builder.heap)
                        copies = copied.next
                    }
                    node = current.next
                }
            } else {
                clip = builder.joinClipLists(clip, source)
            }
        }

        mutating func push(_ value: Clip) {
            if list.builder.profile.rawValue != 0,
               ClipNode.elideAppend(&clip, clip: value) {
                value.release()
                return
            }
            clip = ClipNode(clip: value, next: clip, heap: list.builder.heap)
            list.builder.heap.ownObject(value)
        }
    }

    let builder = Builder()
    var drawingState: RBDrawingState { builder.drawingState }
    var defaultColorSpace: RBColorSpace {
        get { RBDrawingStateGetDefaultColorSpace(drawingState) }
        set { RBDrawingStateSetDefaultColorSpace(drawingState, newValue) }
    }
    var ownedStateCount: Int { builder.ownedStateCount }
    var items: [Item] { builder.contents?.rootLayer.items ?? [] }
    var boundingRect: CGRect { builder.contents?.rootLayer.boundingRect ?? .null }
    var isEmpty: Bool { builder.contents?.rootLayer.isEmpty ?? true }

    init(viewport: CGRect, colorSpace: RBColorSpace = .sRGB) {
        builder.initializeState(State(list: self, viewport: viewport, colorSpace: colorSpace))
    }

    func draw(in context: GraphicsContext) {
        if let contents = builder.contents {
            withExtendedLifetime(contents) {
                context.replay(contents)
            }
        }
    }

    func moveContents() -> RBMovedDisplayListContents {
        RBMovedDisplayListContents(contents: builder.moveContents())
    }

}

// The command executor accepts either a transferred list owner or a view of
// a child Layer. This adapter adds no allocation or destruction authority.
protocol RBLayerExecutionContents: RBDisplayListContents {
    var rootLayer: RBDisplayList.Layer? { get }
    var profile: RBDisplayList.Contents.Profile { get }
}

extension RBLayerExecutionContents {
    var linkedItems: RBDisplayList.Layer.LinkedItems { .init(self) }
    var items: [RBDisplayList.Item] { Array(linkedItems) }
    var singleItem: RBDisplayList.Item? { rootLayer?.singleItem }
    var boundingRect: CGRect { rootLayer?.boundingRect ?? .null }
    var clipBounds: RBRect {
        if rootLayer?.firstFilter == nil, let item = singleItem,
           let shadow = item.style as? RBDisplayList.ShadowStyle,
           shadow.options == [.shadowOnly, .invertsAlpha], shadow.radius == 0,
           shadow.next == nil, shadow.clip == nil, item.clip == nil {
            // A command list can retain the Style until replay. Its inverse
            // coverage already contributes outside the recorded primitive.
            return .infinite
        }
        return RBRect(boundingRect)
    }
    var isEmpty: Bool { rootLayer?.isEmpty ?? true }
    var hasCompositableContent: Bool {
        if let filter = rootLayer?.singleOperationColorMatrixFilter,
           filter.filter.function.colorMatrix(options: filter.filter.options).a5 > 0 { return true }
        return linkedItems.contains { $0.hasCompositableContent }
    }

    // Public groups can erase the destination even when all their paint is
    // transparent. Keep command presence separate from pixel contribution.
    var hasLayerContents: Bool {
        linkedItems.contains { item in
            if item.recording == nil, item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                guard item.alpha != 0 ||
                    [.copy, .sourceOut, .destinationAtop].contains(item.blendMode) else { return false }
                return item.blendMode != .clear || item.hasCompositableContent
            }
            guard Float16(item.state.opacity) != 0 ||
                  [.copy, .sourceOut, .destinationAtop].contains(item.state.blendMode) else { return false }
            if item.state.blendMode == .clear { return item.hasCompositableContent }
            if case let .layer(contents, frame: nil) = item.contents {
                return contents.hasLayerContents
            }
            return true
        }
    }

    // The bounded raster adapter lowers known primitive/bitmap groups. Other
    // coverage owners stay on the existing full-resolution layer path.
    var blurInputMinimumScale: Float? {
        var minimum: Float = 0
        for item in linkedItems {
            guard let value = item.blurInputMinimumScale else { return nil }
            minimum = max(minimum, value)
        }
        return minimum
    }

    func draw(in context: GraphicsContext) {
        withExtendedLifetime(self) {
            if let rootLayer {
                context.replay(rootLayer)
            }
        }
    }
}

extension RBDisplayList.Item {
    // ItemClip and Layer commands share this raster-adapter query without
    // constructing another owning Layer around a retained Item.
    var blurInputMinimumScale: Float? {
        guard state.style == nil else { return nil }
        var minimum: Float
        if let image = self as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> {
            // Image coverage can come from a consumed Clip and replay as a
            // fill command. Its sampling/AA requirements belong to the paint
            // and coverage, independently of that command representation.
            guard image.fill.image.hasRasterSource, image.fill.image.interpolation == .low,
                  image.coverage.mode <= 1 else { return nil }
            minimum = max(image.coverage.mode == 0 ? 0 : 1, 0.5)
        } else {
            switch contents {
            case let .fill(path, shading, style):
                guard case .color? = shading.singleProperty,
                      FilledPrimitive(path: path, color: .init(red: 1, green: 1, blue: 1)) != nil
                else { return nil }
                minimum = style.isAntialiased ? 0 : 1
            case let .image(image, _, style):
                guard image.hasRasterSource, image.image.interpolation == .low
                else { return nil }
                minimum = max(style.isAntialiased ? 0 : 1, 0.5)
            case let .layer(contents, _):
                guard let child = contents.blurInputMinimumScale else { return nil }
                minimum = child
            default:
                return nil
            }
        }
        for clip in state.clips {
            switch clip.contents {
            case let .path(path, style, _):
                guard FilledPrimitive(path: path, color: .init(red: 1, green: 1, blue: 1)) != nil
                else { return nil }
                minimum = max(minimum, style.isAntialiased ? 0 : 1)
            case let .layer(contents, _, _):
                guard let child = contents.blurInputMinimumScale else { return nil }
                minimum = max(minimum, child)
            case let .item(clip):
                guard let item = clip.item else { preconditionFailure("ItemClip has retired") }
                guard let child = item.blurInputMinimumScale else { return nil }
                minimum = max(minimum, child)
            case let .glyphs(clip):
                minimum = max(minimum, clip.minScale())
            }
        }
        return minimum
    }
}

final class RBMovedDisplayListContents: RBLayerExecutionContents {
    let contents: RBDisplayList.Contents?
    var rootLayer: RBDisplayList.Layer? { contents?.rootLayer }
    var profile: RBDisplayList.Contents.Profile { contents?.profile ?? .init(rawValue: 0) }

    init(contents: RBDisplayList.Contents?) {
        self.contents = contents
    }

    func draw(in context: GraphicsContext) {
        if let contents {
            withExtendedLifetime(contents) {
                context.replay(contents)
            }
        }
    }
}

// Child commands keep their Layer alive for the legacy executor. The enclosing
// Builder owns allocation and resource entries; retaining it here would cycle
// through its registered Clips. Remove this view when those consumers execute
// typed Layers directly.
final class RBLayerExecutionView: RBLayerExecutionContents {
    let rootLayer: RBDisplayList.Layer?
    let profile: RBDisplayList.Contents.Profile

    init(layer: RBDisplayList.Layer?, profile: RBDisplayList.Contents.Profile) {
        self.rootLayer = layer
        self.profile = profile
    }

    convenience init(taking items: [RBDisplayList.Item], boundingRect: CGRect,
                     profile: RBDisplayList.Contents.Profile) {
        self.init(layer: RBDisplayList.Layer(taking: items, boundingRect: boundingRect), profile: profile)
    }

    convenience init(taking items: [RBDisplayList.Item], profile: RBDisplayList.Contents.Profile) {
        self.init(layer: RBDisplayList.Layer(taking: items), profile: profile)
    }
}

final class RBEmptyDisplayListContents: RBDisplayListContents {
    let boundingRect = CGRect.null
    let isEmpty = true
    func draw(in context: GraphicsContext) {}
}

func RBDrawingStateInit(_ state: RBDrawingState) -> RBDrawingState {
    state.pointee.list.builder.copyState(state)
}

func RBDrawingStateDestroy(_ state: RBDrawingState) {
    state.pointee.list.builder.destroyState(state)
}

func RBDrawingStateGetDefaultColorSpace(_ state: RBDrawingState) -> RBColorSpace {
    state.pointee.defaultColorSpace
}

func RBDrawingStateSetDefaultColorSpace(_ state: RBDrawingState, _ colorSpace: RBColorSpace) {
    state.pointee.defaultColorSpace = colorSpace
}
