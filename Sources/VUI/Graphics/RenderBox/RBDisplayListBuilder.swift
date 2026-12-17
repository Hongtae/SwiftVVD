//
//  File: RBDisplayListBuilder.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList {
    final class Builder {
        final class LayerState {
            var layer: Layer?
            var next: LayerState?
            var bounds = CGRect.null
            var serial: UInt32 = 0
        }

        let drawingState = RBDrawingState.allocate(capacity: 1)
        private var stateIsInitialized = false
        private var initialClipBounds = CGRect.null
        private(set) var freeState: RBDrawingState?
        let rootLayerState = LayerState()
        private(set) var layerState: LayerState?
        private(set) var freeLayerState: LayerState?
        private(set) var serial: UInt32 = 0
        private(set) var layerIdentifier: UInt32 = 0
        private(set) var ownedStateCount = 0
        private(set) var contents: Contents?
        private(set) var profile = Contents.Profile(rawValue: 0)
        // The execution adapter needs original commands until it can admit
        // their complete task input. CPU recording prepares both profiles.
        var preservesExecutionCommands = false
        // Transport copies of a prepared layer must preserve the result of
        // its first-item blend reduction across coordinate spaces.
        var copiesPreparedLayerContents = false

        var heap: RBHeap.Storage {
            ensureContents()
            return contents!.heap
        }

        func setProfile(_ profile: Contents.Profile) {
            guard self.profile != profile else { return }
            self.profile = profile
            contents?.profile = profile
        }

        deinit {
            precondition(ownedStateCount == 0)
            precondition(layerState == nil || layerState === rootLayerState)
            clearCaches()
            if stateIsInitialized { drawingState.deinitialize(count: 1) }
            drawingState.deallocate()
        }

        func initializeState(_ state: State) {
            precondition(!stateIsInitialized)
            drawingState.initialize(to: state)
            initialClipBounds = state.clipBoundingRect
            stateIsInitialized = true
        }

        private func ensureContents() {
            guard contents == nil else { return }
            layerIdentifier &+= 1
            let root = Layer(identifier: layerIdentifier, flags: 0x100)
            contents = Contents(rootLayer: root, profile: profile)
            serial &+= 1
            rootLayerState.layer = root
            if stateIsInitialized {
                rootLayerState.bounds = drawingState.pointee.clipBoundingRect
            }
            rootLayerState.serial = serial
            layerState = rootLayerState
        }

        // Layer copies and new wrappers share the active recording's identifier sequence.
        func makeLayer(flags: UInt32) -> Layer {
            ensureContents()
            layerIdentifier &+= 1
            return Layer(identifier: layerIdentifier, flags: flags)
        }

        func currentLayer(_ state: RBDrawingState) -> Layer {
            precondition(state.pointee.list.builder === self)
            ensureContents()
            // A new recording starts the layer identifiers over. A retained
            // child or its COW copy belongs only to its original frame.
            guard let frame = layerState, let layer = frame.layer,
                  layer.identifier == state.pointee.layerIdentifier,
                  state.pointee.childFrameSerial.map({ $0 == frame.serial }) ?? true else {
                preconditionFailure("Drawing state does not belong to the active layer")
            }
            return layer
        }

        func cullingBounds(_ state: RBDrawingState) -> RBRect? {
            guard profile.rawValue != 0 else { return nil }
            let bounds = cropBounds(state)
            if abs(bounds.size.x) >= .greatestFiniteMagnitude ||
               abs(bounds.size.y) >= .greatestFiniteMagnitude { return nil }
            return bounds
        }

        private func cropBounds(_ state: RBDrawingState) -> RBRect {
            precondition(state.pointee.list.builder === self)
            ensureContents()
            let frame = layerState!
            if state.pointee.cropBoundsSerial != frame.serial {
                var basis = RBAffineTransform.identity
                var bounds = inputBounds(state, bounds: RBRect(frame.bounds), basis: &basis)
                bounds.move(&basis, to: RBAffineTransform(state.pointee.transform))
                state.pointee.cachedCropBounds = bounds
                state.pointee.cropBoundsSerial = frame.serial
            }
            return state.pointee.cachedCropBounds
        }

        private func inputBounds(_ state: RBDrawingState, bounds: RBRect,
                                 basis: inout RBAffineTransform) -> RBRect {
            var bounds = bounds
            state.pointee.style?.roi(&bounds, basis: &basis)
            if let clip = state.pointee.clip {
                bounds.moveIdentity(&basis)
                bounds.intersect(clip.bounds)
            }
            return bounds
        }

        // The command executor still needs its input domain in fixed space.
        // Keep that receiving aid separate from the State's source-basis cache.
        func inputBounds(_ state: RBDrawingState) -> RBRect {
            precondition(state.pointee.list.builder === self)
            ensureContents()
            var basis = RBAffineTransform.identity
            var bounds = inputBounds(state, bounds: RBRect(layerState!.bounds), basis: &basis)
            bounds.moveIdentity(&basis)
            return bounds
        }

        func clipBounds(_ state: RBDrawingState) -> CGRect {
            var bounds = state.pointee.clip?.bounds ?? .infinite
            if bounds.isEmpty { return .null }
            if abs(bounds.size.x) < .greatestFiniteMagnitude,
               abs(bounds.size.y) < .greatestFiniteMagnitude {
                var inverse = RBAffineTransform(state.pointee.transform)
                inverse.invert()
                bounds = bounds.applying(inverse.cgAffineTransform)
            }
            let crop = cropBounds(state)
            if abs(crop.size.x) < .greatestFiniteMagnitude,
               abs(crop.size.y) < .greatestFiniteMagnitude {
                bounds.intersect(crop)
            }
            return bounds.isEmpty ? .null : bounds.cgRect
        }

        func append(_ item: Item, state: RBDrawingState) {
            let layer = currentLayer(state)
            // The immediate adapter still records children before it knows
            // their complete target and task admission. Keep the original
            // Image Style until a receiving copy can own the prepared filter.
            let retainsImageBlur = profile.rawValue == 2 && item.recording != nil &&
                item.style is FilterStyle<RBFilter.GaussianBlur> &&
                (item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                 item is GenericItem1<RBCoverage.Path, RBFill.Image>)
            if profile.rawValue == 0 || retainsImageBlur { layer.appendItem(item) }
            else { draw(item, in: layer) }
        }

        func draw(_ item: Item, in layer: Layer) {
            if profile.rawValue == 0 {
                layer.append(item, using: self)
            } else if let style = item.style {
                item.style = nil
                style.draw(item, in: layer, using: self)
            } else {
                nullStyleDraw(item, in: layer)
            }
        }

        func selectedItems(_ items: [Item], sourceProfile: Contents.Profile?) -> [Item] {
            if profile.rawValue != 0, sourceProfile?.rawValue == 0 {
                return items.filter { !$0.hasNoEffect() }
            }
            return items
        }

        // Copy into the receiving heap before consuming a Style. The caller
        // supplies a snapshot so source and destination may be the same list.
        func draw(_ items: [Item], transform: CachedTransform, in state: RBDrawingState) {
            let preparesStyles = profile.rawValue != 0
            let destination = preparesStyles ? currentLayer(state) : nil
            for item in items {
                let copy = item.copy(using: self)
                copy.applyTransform(transform, applyingOuterState: preparesStyles)
                if copy.recording != nil {
                    copy.recording!.state.deviceClipBoundingRect = copy.recording!.state.deviceClipBoundingRect
                        .intersectionBounds(state.pointee.clipBoundingRect)
                }
                if let destination {
                    draw(copy, in: destination)
                } else {
                    append(copy, state: state)
                }
            }
        }

        func nullStyleDraw(_ item: Item, in layer: Layer) {
            if profile.rawValue != 0, item.alpha == 0, item.blendMode.mayDiscardAlpha {
                item.destroy()
                return
            }
            guard let simplified = item.simplify(using: self) else { return }
            if profile.rawValue != 0, let wrapper = simplified as? LayerItem,
               wrapper.blendMode == .normal || wrapper.blendMode == .copy,
               let child = wrapper.layer, !child.isEmpty,
               child.linkedItems.allSatisfy({ $0.style == nil }) {
                let factor = lowerColorFilters(in: child, extractingAlpha: true)
                if factor != 1 {
                    wrapper.alpha = Float16(Float(wrapper.alpha) * factor)
                    if wrapper.recording != nil { wrapper.recording!.state.opacity = Double(wrapper.alpha) }
                }
                // Periodic Image coordinates interpolate over the child's
                // original vertices. Keep an inherited crop on the layer so
                // Primitive simplification cannot replace those vertices.
                if wrapper.blendMode == .normal, let clip = wrapper.clip, clip.isRectangular,
                   child.firstFilter == nil,
                   let paint = child.singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                   paint.coverage.kind == 2, paint.fill.coordinateMode == 2,
                   !clip.bounds.contains(paint.bounds(flags: []), transform: .identity) {
                    layer.append(wrapper, using: self)
                    return
                }
                // A remaining child Style still owns its input. Moving the group
                // clip onto the child would apply it before the filter.
                if wrapper.blendMode == .normal, wrapper.alpha == 1,
                   wrapper.clip == nil || wrapper.clip?.isRectangular == true,
                   wrapper.effect.isEmpty, child.scale == 0, child.flags & 0x484f == 0,
                   child.firstFilter == nil {
                    if let clip = wrapper.clip {
                        var previous: ClipNode?
                        var joined: ClipNode? = clip
                        for item in child.linkedItems {
                            let source = item.clip
                            if source !== previous {
                                joined = joinClipLists(source, clip)
                                previous = source
                            }
                            item.clip = joined
                        }
                    }
                    layer.appendLayerItems(from: child)
                    wrapper.destroy()
                    return
                }
            }
            if profile.rawValue != 0, let wrapper = simplified as? LayerItem,
               let child = wrapper.layer,
               let merged = mergeLayerItem(child, effect: wrapper.effect,
                                           flags: wrapper.blendMode.mayDiscardAlpha ? 0 : 1) {
                merged.alpha = Float16(Float(merged.alpha) * Float(wrapper.alpha))
                if merged.recording != nil {
                    merged.recording!.state.opacity = Double(merged.alpha)
                }
                merged.blendMode = wrapper.blendMode
                if merged.recording != nil { merged.recording!.state.blendMode = wrapper.blendMode }
                merged.clip = joinClipLists(merged.clip, wrapper.clip)
                layer.append(merged, using: self)
                wrapper.destroy()
                return
            }
            layer.append(simplified, using: self)
        }

        // Admission for the command-to-prepared execution adapter. Other
        // Styles retain their existing raster execution until prepared.
        func canPrepare(_ style: Style?, blendMode: GraphicsContext.BlendMode,
                        includingColorMatrix: Bool = false, includingGaussianBlur: Bool = false) -> Bool {
            if includingGaussianBlur, profile.rawValue != 0, blendMode == .normal,
               let blur = style as? FilterStyle<RBFilter.GaussianBlur>,
               blur.canPrepareImageLayerFilter { return true }
            if includingGaussianBlur, profile.rawValue != 0, blendMode == .normal,
               let style, style.canPrepareLayerFilterChain,
               style.executionStyles.contains(where: { $0 is FilterStyle<RBFilter.GaussianBlur> }) {
                return true
            }
            if includingColorMatrix, profile.rawValue != 0, blendMode == .normal,
               let matrix = style as? ColorMatrixStyle, matrix.next == nil,
               !matrix.isPremultiplied, !matrix.usesDefaultColorSpace,
               matrix.filterOptions.isEmpty, Style.isFiniteInvertible(matrix.transform),
               let function = matrix.colorMatrixFunction,
               function.test(.hasAlphaOffset, flags: .init(options: matrix.filterOptions)) {
                return true
            }
            guard profile.rawValue != 0,
                  let style = style as? GeometryMatrixStyle<RBGeometryStyle.Projection>
            else { return false }
            if blendMode.mayDiscardAlpha && style.geometry.matrix.affineTransform != nil { return true }
            return Style.isFiniteInvertible(style.transform) &&
                style.geometry.matrix.values.allSatisfy(\.isFinite) &&
                style.geometry.matrix.projectionTransform.isInvertible
        }

        // The retained command operators assemble their copied root directly.
        // Transfer that root with the same Heap used by their copy operations.
        func moveContents(taking items: [Item]) -> Contents? {
            ensureContents()
            precondition(contents!.rootLayer.isEmpty)
            for item in items { contents!.rootLayer.appendItem(item) }
            return moveContents()
        }

        func moveContents() -> Contents? {
            precondition(layerState == nil || layerState === rootLayerState)
            if stateIsInitialized {
                // Only the embedded root State is reset. Independently copied
                // States and the published Items keep their recorded values.
                drawingState.pointee.transform = .identity
                drawingState.pointee.clip = nil
                drawingState.pointee.style = nil
                drawingState.pointee.layerIdentifier = 1
                // Finite viewport and eager mask fields carry the clip into
                // the raster adapter; they must not survive a new recording.
                drawingState.pointee.clipBoundingRect = initialClipBounds
                drawingState.pointee.maskTexture = nil
                drawingState.pointee.maskCoverageRect = nil
                drawingState.pointee.clipScissorRect = nil
            }
            let result = contents
            contents = nil
            layerState = nil
            rootLayerState.layer = nil
            layerIdentifier = 0
            return result
        }

        private func allocateState() -> RBDrawingState {
            guard let state = freeState else {
                return RBDrawingState.allocate(capacity: 1)
            }
            let allocation = UnsafeMutableRawPointer(state)
            let link = allocation.assumingMemoryBound(to: RBDrawingState?.self)
            freeState = link.pointee
            link.deinitialize(count: 1)
            return allocation.bindMemory(to: State.self, capacity: 1)
        }

        func deleteState(_ state: RBDrawingState) {
            precondition(state != drawingState && state.pointee.list.builder === self)
            // A free slot contains only its next link. Release Swift-owned
            // payloads before rebinding the allocation as that free-list header.
            state.deinitialize(count: 1)
            UnsafeMutableRawPointer(state)
                .bindMemory(to: RBDrawingState?.self, capacity: 1)
                .initialize(to: freeState)
            freeState = state
        }

        private func clearCaches() {
            while let state = freeState {
                let allocation = UnsafeMutableRawPointer(state)
                let link = allocation.assumingMemoryBound(to: RBDrawingState?.self)
                freeState = link.pointee
                link.deinitialize(count: 1)
                allocation.deallocate()
            }
            while let frame = freeLayerState {
                freeLayerState = frame.next
                frame.next = nil
            }
        }

        func copyState(_ source: RBDrawingState) -> RBDrawingState {
            precondition(source.pointee.list.builder === self)
            let state = allocateState()
            var copy = source.pointee
            copy.next = nil
            state.initialize(to: copy)
            ownedStateCount += 1
            return state
        }

        func destroyState(_ state: RBDrawingState) {
            precondition(state != drawingState && state.pointee.list.builder === self)
            precondition(ownedStateCount > 0)
            deleteState(state)
            ownedStateCount -= 1
        }

        func beginLayer(_ source: RBDrawingState, flags: UInt32 = 0) -> RBDrawingState {
            _ = currentLayer(source)
            let parentBounds = RBRect(layerState!.bounds)
            layerIdentifier &+= 1
            let layer = Layer(identifier: layerIdentifier, flags: flags)
            let frame: LayerState
            if let free = freeLayerState {
                freeLayerState = free.next
                frame = free
            } else {
                frame = LayerState()
            }
            serial &+= 1
            frame.layer = layer
            frame.next = layerState
            frame.serial = serial
            layerState = frame
            var basis = RBAffineTransform.identity
            var bounds = inputBounds(source, bounds: parentBounds, basis: &basis)
            bounds.moveIdentity(&basis)
            frame.bounds = bounds.cgRect
            let state = allocateState()
            // The retained command executor carries its own raster input box.
            // Source crop queries use the LayerState domain above instead.
            state.initialize(to: State(layerIdentifier: layer.identifier, frameSerial: frame.serial,
                                       source: source.pointee, bounds: source.pointee.clipBoundingRect))
            return state
        }

        func endLayer(_ state: RBDrawingState) -> Layer {
            let layer = currentLayer(state)
            guard let frame = layerState, frame !== rootLayerState else {
                preconditionFailure("The root layer is not a child scope")
            }
            layerState = frame.next
            frame.next = freeLayerState
            // Free frames do not own the completed layer's retained commands.
            frame.layer = nil
            freeLayerState = frame
            return layer
        }
    }

}
