//
//  File: GraphicsContext+Storage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    // Resolution inputs can outlive a frame without retaining its render targets,
    // command buffer, bindings or upload arena. A queue is needed only when an
    // image provider creates a GPU resource; geometry and vector text need none.
    struct DrawingInputs {
        let sceneResources: SceneResources
        let viewport: CGRect
        let contentScaleFactor: CGFloat
        let resourceCommandQueue: CommandQueue?
        // A recording carries its caller's logical Device into generated
        // image production; physical GPU identity does not select that owner.
        var renderDevice: RBDevice? = nil
    }

    final class Storage {
        final class Shared {
            let list: RBDisplayList
            var symbols: GraphicsContextSymbols?
            let shape = RBShape()
            let fill = RBFill()
            var _fillStyle: AnyShapeStyleBox?
            let _environment: EnvironmentValues
            let colorSpace: RBColorSpace

            init(list: RBDisplayList, environment: EnvironmentValues) {
                self.list = list
                self._environment = environment
                self.colorSpace = list.defaultColorSpace
            }

            func setShading(_ shading: Shading, in context: GraphicsContext) -> Shading {
                switch shading.storage {
                case .backdrop, .resolved(.backdrop):
                    return shading
                case let .gradient(value, geometry, options):
                    if case let .gradient(gradient) = value, gradient.stops.count <= 1 {
                        setColor(gradient.stops.first?.color ?? .clear, in: context.environment)
                        if case let .color(color) = fill.contents {
                            // Preserve the receiving geometry while carrying the
                            // color already selected by the shared builder.
                            let resolved = ResolvedGradient(
                                stops: [.init(color: color.base, location: 0)],
                                colorSpace: .device, headroom: color.headroom)
                            return Shading(storage: .resolved(.gradient(resolved, geometry, options)))
                        }
                        return fill.shading(in: colorSpace)
                    }
                    var gradient = value.resolve(in: context.environment)
                    if case .gradient = value {
                        gradient.colorSpace = .device
                    } else if gradient.stops.isEmpty {
                        // An empty provider does not invoke a paint setter.
                        return fill.shading(in: colorSpace)
                    }
                    if gradient.stops.count <= 1, let color = gradient.constantColor {
                        setColor(color)
                        // Snapshot resolved components while retaining the
                        // gradient geometry used to select a line receiver.
                        return Shading(storage: .resolved(.gradient(gradient, geometry, options)))
                    } else {
                        fill.setGradient(gradient, geometry: geometry, options: options)
                        _fillStyle = nil
                    }
                    return fill.shading(in: colorSpace)
                case let .resolved(.gradient(gradient, geometry, options)):
                    if let color = gradient.constantColor {
                        setColor(color)
                    } else {
                        fill.setGradient(gradient, geometry: geometry, options: options)
                        _fillStyle = nil
                    }
                    return shading
                case let .color(color):
                    setColor(color, in: context.environment)
                case .shader, .resolved(.shader):
                    // Shader preparation replaces paint without changing the
                    // last Color provider. A later identity hit uses this paint.
                    fill.contents = shading.resolve(in: context.storage, levels: 1)
                case let .resolved(value):
                    fill.contents = value
                    _fillStyle = nil
                default:
                    fill.contents = shading.resolve(in: context.storage, levels: 1)
                    _fillStyle = nil
                }
                return fill.shading(in: colorSpace)
            }

            func setColor(_ color: Color, in environment: EnvironmentValues) {
                guard _fillStyle !== color.provider else { return }
                fill.setColor(color.resolveHDR(in: environment))
                _fillStyle = color.provider
            }

            func setColor(_ color: Color.ResolvedHDR) {
                fill.setColor(color)
                _fillStyle = nil
            }
        }

        let shared: Shared
        let state: RBDrawingState
        // Backend layer targets keep separate command lists even when their
        // preparation resources are shared. Retain the borrowed state's list
        // independently of Shared's original destination.
        let destinationList: RBDisplayList
        // Execution resources belong to live contexts, not retained list contents.
        let inputs: DrawingInputs
        let backend: RenderBackend?
        var environmentOverride: EnvironmentValues?
        var opacity: Float = 1
        var blendMode: RBBlendMode = .normal
        var shapeDistance: CGFloat = .nan
        enum StateSource {
            case root, layer, copy
        }
        private let stateSource: StateSource
        var ownsState: Bool { stateSource == .copy }

        init(shared: Shared, state: RBDrawingState, inputs: DrawingInputs,
             backend: RenderBackend?, stateSource: StateSource) {
            self.shared = shared
            self.state = state
            self.destinationList = state.pointee.list
            self.inputs = inputs
            self.backend = backend
            self.stateSource = stateSource
        }

        deinit {
            switch stateSource {
            case .root: break
            case .layer: destinationList.builder.deleteState(state)
            case .copy: RBDrawingStateDestroy(state)
            }
        }
    }

    init(storage: Storage) {
        self.storage = storage
    }

    init(displayList: RBDisplayList, inputs: DrawingInputs,
         backend: RenderBackend?, environment: EnvironmentValues,
         sharingResourcesFrom source: Storage? = nil) {
        var inputs = inputs
        if let owner = backend?.device.wrapper { inputs.renderDevice = owner }
        let shared: Storage.Shared
        if let source, source.shared.colorSpace == displayList.defaultColorSpace {
            shared = source.shared
        } else {
            shared = Storage.Shared(list: displayList, environment: environment)
        }
        storage = Storage(
            shared: shared,
            state: displayList.drawingState,
            inputs: inputs,
            backend: backend,
            stateSource: .root
        )
    }

    mutating func copyOnWrite() {
        guard !isKnownUniquelyReferenced(&storage) else { return }
        let original = storage
        let state = RBDrawingStateInit(original.state)
        let shared: Storage.Shared
        if original.shared.colorSpace == RBDrawingStateGetDefaultColorSpace(state) {
            shared = original.shared
        } else {
            shared = Storage.Shared(
                list: state.pointee.list,
                environment: original.shared._environment
            )
        }
        // The override belongs to this value. Keep it separate from the
        // base environment even if the new color space needs its own Shared.
        let copy = Storage(shared: shared, state: state, inputs: original.inputs,
                           backend: original.backend, stateSource: .copy)
        copy.environmentOverride = original.environmentOverride
        copy.opacity = original.opacity
        copy.blendMode = original.blendMode
        storage = copy
    }

    var symbols: GraphicsContextSymbols? {
        get { storage.shared.symbols }
        set { storage.shared.symbols = newValue }
    }

    var recording: RBDisplayList? {
        storage.state.pointee.isRecording ? storage.destinationList : nil
    }

    // Each node contributes exactly one command. Presence checks do not
    // need to reverse the list or materialize the drawing commands.
    var hasRecordedClips: Bool { storage.state.pointee.clip != nil }
    var recordedClipCount: Int { storage.state.pointee.clip?.count ?? 0 }
    var recordedClips: [DrawingClip] { storage.state.pointee.recordedClips }
    var recordedClipValues: [RBDisplayList.Clip] { storage.state.pointee.recordedClipValues }

    mutating func receiveClip(_ clip: RBDisplayList.ClipNode?) {
        copyOnWrite()
        storage.state.pointee.receiveClip(clip)
    }

    mutating func pushClip(_ clip: DrawingClip, source: RBShapeData? = nil) {
        copyOnWrite()
        storage.state.pointee.push(clip, source: source)
    }

    var filters: [(Filter, FilterOptions)] {
        storage.state.pointee.style?.executionFilters ?? []
    }

    var hasFilters: Bool { storage.state.pointee.style != nil }

    var maskTexture: Texture {
        get { storage.state.pointee.maskTexture ?? drawingBackend.deviceResources.defaultMaskTexture }
        set {
            setMaskPreservingClipBounds(newValue)
            storage.state.pointee.maskCoverageRect = nil
            storage.state.pointee.clipScissorRect = nil
        }
    }

    // Multiplying coverage cannot widen the previous mask or its scissor.
    mutating func setMaskPreservingClipBounds(_ texture: Texture) {
        copyOnWrite()
        storage.state.pointee.maskTexture = texture
    }

    var viewTransform: CGAffineTransform {
        get { storage.state.pointee.viewTransform }
        set {
            guard newValue != storage.state.pointee.viewTransform else { return }
            copyOnWrite()
            storage.state.pointee.viewTransform = newValue
        }
    }

    var contentOffset: CGPoint {
        get { storage.state.pointee.contentOffset }
        set {
            copyOnWrite()
            storage.state.pointee.contentOffset = newValue
            let scale = viewport.size / contentScaleFactor
            let offset = CGAffineTransform(translationX: newValue.x, y: newValue.y)
            let normalize = CGAffineTransform(scaleX: 1 / scale.width, y: 1 / scale.height)
            let clipSpace = CGAffineTransform(scaleX: 2, y: -2)
                .concatenating(CGAffineTransform(translationX: -1, y: 1))
            storage.state.pointee.viewTransform = offset
                .concatenating(normalize)
                .concatenating(clipSpace)
        }
    }

    var contentBoundsState: ContentBoundsState { storage.state.pointee.contentBoundsState }
    var drawingBackend: RenderBackend {
        guard let backend = storage.backend else {
            preconditionFailure("A recording context cannot encode GPU commands.")
        }
        return backend
    }
    var sceneResources: SceneResources { storage.inputs.sceneResources }
    var viewport: CGRect { storage.inputs.viewport }
    var contentScaleFactor: CGFloat { storage.inputs.contentScaleFactor }
    var resourceCommandQueue: CommandQueue {
        guard let queue = storage.inputs.resourceCommandQueue else {
            preconditionFailure("Creating image resources requires a resource command queue.")
        }
        return queue
    }
    var renderTargets: RenderTargetSet { drawingBackend.renderTargets }
    var commandBuffer: CommandBuffer { drawingBackend.commandBuffer }
    var deviceResources: RenderDeviceResources { drawingBackend.deviceResources }
    var uploadBufferArena: RenderUploadBufferArena { drawingBackend.uploadBufferArena }
    var pathGeometryScratch: StencilPathGeometryScratch { drawingBackend.pathGeometryScratch }
    var bindingSet1: ShaderBindingSet { drawingBackend.bindingSet1 }
    var bindingSet2: ShaderBindingSet { drawingBackend.bindingSet2 }


}

@available(*, unavailable)
extension GraphicsContext.Storage: Sendable {}
