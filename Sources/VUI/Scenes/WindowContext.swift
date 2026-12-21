//
//  File: WindowContext.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

typealias PlatformWindow = VVD.Window
typealias PlatformWindowStyle = VVD.WindowStyle

// WindowContext  OS-level window, SwapChain, and render loop.
// Does not know about View content, AG graph, or aux/modal windows.
// Completely decoupled from WindowController: no back-reference.
class WindowContext: @unchecked Sendable {
    private(set) var window: (any PlatformWindow)?
    private var task: Task<Void, Never>?

    struct State {
        var visible = false
        var activated = false
        var suspended = false  // render loop paused; window/swapChain kept alive
        var contentScaleFactor: CGFloat = 1.0
        var frame: CGRect = .zero
        var bounds: CGRect = .zero
        var surfaceRevision: Int = 0
    }

    private struct Storage {
        var state = State()
        var sceneConfiguration = WindowSceneConfiguration()
        var baseConfiguration = WindowConfiguration()
        var configurationOverride = WindowConfiguration.Override()

        var configuration: WindowConfiguration {
            baseConfiguration.applying(configurationOverride)
        }
    }

    var state: State {
        storage.withLock { $0.state }
    }
    var sceneConfiguration: WindowSceneConfiguration {
        get { storage.withLock { $0.sceneConfiguration } }
        set { storage.withLock { $0.sceneConfiguration = newValue } }
    }
    var baseConfiguration: WindowConfiguration {
        get { storage.withLock { $0.baseConfiguration } }
        set { storage.withLock { $0.baseConfiguration = newValue } }
    }
    var configurationOverride: WindowConfiguration.Override {
        get { storage.withLock { $0.configurationOverride } }
        set { storage.withLock { $0.configurationOverride = newValue } }
    }
    var configuration: WindowConfiguration {
        storage.withLock { $0.configuration }
    }

    private let storage: Mutex<Storage>

    // Set by WindowController.makeWindow(); shared with all GraphicsContexts created in drawFrame.
    let sceneResources: SceneResources

    // Called each frame from the render loop.

    enum GraphicsContextRequest {
        case resources
        case drawing(clearColor: BackendColor?)
    }

    typealias WithGraphicsContext = (GraphicsContextRequest, (GraphicsContext) -> Void) -> Void
    var updateFrame: ((UInt64, Double, Date,    // tick, delta, date
                       CGSize, Bool,            // contentSize, shouldDrawFrame
                       WithGraphicsContext) -> Void)?
    // Called while the render task is waiting for the next frame. The hook owns
    // its own yield/wait policy; when nil, the render loop yields directly.
    var onIdle: (() async -> Void)?
    // Returns a host-requested frame interval after view graph update work has
    // refreshed scheduling state for the current frame.
    var preferredFrameInterval: (() -> Double?)?
    // Called once when the render task exits, using the latest hook observed
    // while the WindowContext was still retained by the loop.
    var onFinalize: (() -> Void)?

    init(
        sceneResources: SceneResources,
        sceneConfiguration: WindowSceneConfiguration = .init(),
        baseConfiguration: WindowConfiguration = .init(),
        configurationOverride: WindowConfiguration.Override = .init()
    ) {
        self.sceneResources = sceneResources
        self.storage = Mutex(Storage(
            sceneConfiguration: sceneConfiguration,
            baseConfiguration: baseConfiguration,
            configurationOverride: configurationOverride
        ))
    }

    deinit {
        self.task?.cancel()
    }

    // Creates the OS window and SwapChain if not already present.
    // The caller (WindowController) passes itself as delegate and registers
    // its own event observers after this returns.
    @MainActor
    func makeWindow(title: String, style: PlatformWindowStyle, delegate: (any WindowDelegate)?) -> (any PlatformWindow)? {
        if self.window == nil {

            self.task?.cancel()
            self.task = nil

            if let window = VVD.makeWindow(name: title,
                                           style: style,
                                           delegate: delegate) {
                Self.applyInitialSceneConfiguration(
                    self.sceneConfiguration,
                    to: window
                )
                if let graphicsDevice = appContext?.graphicsDeviceContext {
                    if let swapChain = graphicsDevice.renderQueue()?.makeSwapChain(target: window) {
                        let resourcesReady = RenderDeviceResources.cache(in: graphicsDevice, requiredForWindow: true)
                        self.storage.withLock {
                            $0.state.frame = window.windowFrame.standardized
                            $0.state.bounds = window.contentBounds.standardized
                            $0.state.contentScaleFactor = window.contentScaleFactor
                            $0.state.visible = window.visible
                            $0.state.activated = window.activated
                        }
                        self.window = window

                        window.addEventObserver(self) {
                            [weak self](event: WindowEvent) in
                            if let self = self { self.onWindowEvent(event: event) }
                        }

                        self.task = self.runUpdateTask(
                            swapChain: swapChain,
                            pendingResourceCache: resourcesReady ? nil : graphicsDevice)
                    } else {
                        Log.error("Failed to create swapChain.")
                    }
                } else {
                    Log.error("GraphicsDeviceContext is nil")
                }
            }
        }
        return self.window
    }

    @MainActor
    static func applyInitialSceneConfiguration(
        _ configuration: WindowSceneConfiguration,
        to window: any PlatformWindow
    ) {
        if let defaultSize = configuration.defaultSize {
            window.contentSize = defaultSize
        }

        applyInitialScenePosition(configuration, to: window)
    }

    @MainActor
    static func applyInitialScenePosition(
        _ configuration: WindowSceneConfiguration,
        to window: any PlatformWindow
    ) {
        guard let initialPosition = configuration.defaultPosition else {
            window.center()
            return
        }

        guard let screen = window.screen else {
            return
        }

        let visibleFrame = screen.visibleFrame
        let outerSize = window.windowFrame.size
        window.origin = CGPoint(
            x: visibleFrame.minX
                + (visibleFrame.width - outerSize.width) * initialPosition.x,
            y: visibleFrame.minY
                + (visibleFrame.height - outerSize.height) * initialPosition.y
        )
    }

    @MainActor
    func runUpdateTask(
        swapChain initialSwapChain: SwapChain,
        pendingResourceCache: GraphicsDeviceContext?
    ) -> Task<Void, Never> {
        struct PeriodicFrameTiming {
            struct Summary {
                var minimum = 0.0
                var maximum = 0.0
                var average = 0.0
            }

            // Durations are milliseconds; elapsed time and intervals are seconds.
            var latestDuration = 0.0
            var accumulatedDuration = 0.0
            var minimumDuration = Double.infinity
            var maximumDuration = 0.0
            var sampleCount: UInt64 = 0
            var accumulatedTime = 0.0
            var latestSummary = Summary()

            mutating func record(
                duration: Double,
                elapsedTime: Double,
                summaryInterval: Double
            ) {
                latestDuration = duration
                accumulatedDuration += duration
                minimumDuration = min(minimumDuration, duration)
                maximumDuration = max(maximumDuration, duration)
                sampleCount += 1
                accumulatedTime += elapsedTime

                guard accumulatedTime >= summaryInterval else {
                    return
                }

                latestSummary = Summary(
                    minimum: minimumDuration,
                    maximum: maximumDuration,
                    average: accumulatedDuration / Double(sampleCount)
                )
                accumulatedDuration = 0.0
                minimumDuration = Double.infinity
                maximumDuration = 0.0
                sampleCount = 0
                accumulatedTime = 0.0
            }
        }

        let timingSummaryInterval = 1.0

        let task = Task.detached(priority: .userInitiated) { @Sendable [weak self] in
            // Closing a window cancels its task without waiting for an active
            // frame. Keep this window's chain with the task until it finishes.
            var swapChain = initialSwapChain
            var pendingResourceCache = pendingResourceCache
            var onFinalize = self?.onFinalize
            defer {
                onFinalize?()
                Log.info("WindowContext update task is finished.")
            }
            Log.info("WindowContext update task is started.")

            let timestamp = { (start: UInt64) in
                DispatchTime.now().uptimeNanoseconds - start
            }
            var frameTimestamp = timestamp(0)

            var contentSize: CGSize = .zero
            var nativeScaleFactor: CGFloat = 1
            var effectiveScaleFactor: CGFloat = 1
            var renderTargets: RenderTargetSet? = nil

            var surfaceRevision: Int = 0
            var shouldDrawFrame = true
            var additionalDeltaNanoseconds: UInt64 = 0
            var displaySyncEnabled = true
            var wasDrawingContinuously = false
            var retryPresentation = false
            var presentedImages: RBRenderFrame.ImageRevisions?

            var debugFrameCount: UInt64 = 1
            var updateTiming = PeriodicFrameTiming()
            var resourceTiming = PeriodicFrameTiming()
            var drawTiming = PeriodicFrameTiming()
            var presentTiming = PeriodicFrameTiming()

            // Establish the default presentation policy before the first
            // configuration snapshot and render-pass acquisition.
            guard !Task.isCancelled else { return }
            swapChain.displaySyncEnabled = displaySyncEnabled

            mainLoop: while true {
                guard let self = self else { break }
                if Task.isCancelled { break }
                onFinalize = self.onFinalize
                let isRetry = retryPresentation
                retryPresentation = false

                let (state, config) = self.storage.withLock {
                    ($0.state, $0.configuration)
                }

                if nativeScaleFactor != state.contentScaleFactor {
                    nativeScaleFactor = state.contentScaleFactor
                    shouldDrawFrame = true
                }
                precondition(
                    nativeScaleFactor.isFinite && nativeScaleFactor > 0,
                    "The native scale factor must be positive and finite."
                )
                let resolvedScaleFactor =
                    config.contentScaleFactorOverride
                    ?? nativeScaleFactor
                precondition(
                    resolvedScaleFactor.isFinite && resolvedScaleFactor > 0,
                    "The content scale factor must be positive and finite."
                )
                if effectiveScaleFactor != resolvedScaleFactor {
                    effectiveScaleFactor = resolvedScaleFactor
                    sceneResources.contentScaleFactor = effectiveScaleFactor
                    shouldDrawFrame = true
                }
                if surfaceRevision != state.surfaceRevision {
                    surfaceRevision = state.surfaceRevision
                    shouldDrawFrame = true
                }
                if renderTargets == nil || isRetry {
                    shouldDrawFrame = true
                }
                // Present the new policy once when continuous drawing stops.
                // The last continuous frame can still contain an FPS label.
                if config.drawEveryFrames || wasDrawingContinuously {
                    shouldDrawFrame = true
                    presentedImages = nil
                } else if !shouldDrawFrame, presentedImages?.hasChanges == true {
                    shouldDrawFrame = true
                }
                wasDrawingContinuously = config.drawEveryFrames
                if displaySyncEnabled != config.displaySyncEnabled {
                    displaySyncEnabled = config.displaySyncEnabled
                    // Swap-chain presentation policy is render-thread-owned.
                    // Apply changes before acquiring the next drawable or
                    // backend render-pass descriptor.
                    swapChain.displaySyncEnabled = displaySyncEnabled
                    shouldDrawFrame = true
                }

                let elapsedFrameNanoseconds = timestamp(frameTimestamp)
                frameTimestamp += elapsedFrameNanoseconds
                let deltaNanoseconds =
                    elapsedFrameNanoseconds + additionalDeltaNanoseconds
                let delta = Double(deltaNanoseconds) * 0.000_000_001
                let tick = frameTimestamp
                let date = Date(timeIntervalSinceNow: 0)
                additionalDeltaNanoseconds = deltaNanoseconds

                if let deviceContext = pendingResourceCache,
                   RenderDeviceResources.cache(in: deviceContext, requiredForWindow: true) {
                    pendingResourceCache = nil
                }
                if Task.isCancelled { break }
                if pendingResourceCache == nil {
                    // An idle update must not reserve the next drawable. Forced
                    // frames (including resize and scale changes) need its size
                    // before layout. Other updates can use the last known size.
                    let initialPass = shouldDrawFrame
                        ? swapChain.currentRenderPassDescriptor()
                        : nil
                    if let initialPass {
                        contentSize = Self.drawableSize(initialPass) / nativeScaleFactor
                    }
                    let device = swapChain.commandQueue.device
                    let dim = { (tex: Texture) in (tex.width, tex.height, tex.depth) }
                    let renderTargetResolution = contentSize * effectiveScaleFactor
                    let renderWidth = max(
                        1,
                        Int(ceil(renderTargetResolution.width))
                    )
                    let renderHeight = max(
                        1,
                        Int(ceil(renderTargetResolution.height))
                    )

                    if let updateFrame {
                        let debugDrawInfo = config.drawDebugInfo
                        let measureUpdateTiming = debugDrawInfo.contains(.updateTiming)
                        let measureResourceTiming = debugDrawInfo.contains(.resourceTiming)
                        let measureDrawTiming = debugDrawInfo.contains(.drawTiming)
                        let measurePresentTiming = debugDrawInfo.contains(.presentTiming)

                        var present = false
                        var commandBuffer: CommandBuffer? = nil
                        var graphicsContext: GraphicsContext? = nil
                        var isMeasuringUpdateFrame = false
                        var frameResourceNanoseconds: UInt64 = 0
                        var frameDrawNanoseconds: UInt64 = 0

                        let sceneResources = self.sceneResources
                        let inputs = GraphicsContext.DrawingInputs(sceneResources: sceneResources,
                            viewport: CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight),
                            contentScaleFactor: effectiveScaleFactor,
                            resourceCommandQueue: swapChain.commandQueue)
                        let withGC: WithGraphicsContext = { request, handler in
                            let phaseStart = isMeasuringUpdateFrame
                                ? timestamp(0)
                                : nil
                            defer {
                                if let phaseStart {
                                    let duration = timestamp(phaseStart)
                                    switch request {
                                    case .drawing: frameDrawNanoseconds += duration
                                    case .resources: frameResourceNanoseconds += duration
                                    }
                                }
                            }
                            if case .resources = request {
                                var context = GraphicsContext(
                                    recording: RBDisplayList(viewport: inputs.viewport),
                                    environment: EnvironmentValues(), inputs: inputs)
                                context.contentOffset = .zero
                                handler(context)
                                return
                            }
                            let surface = RenderBackend.Surface(inputs: inputs,
                                environment: EnvironmentValues(), draw: handler)
                            if let renderTargets,
                               dim(renderTargets.backdrop) ==
                                (renderWidth, renderHeight, 1) {
                            } else {
                                renderTargets = RenderTargetSet(
                                    device: device,
                                    width: renderWidth,
                                    height: renderHeight)
                            }
                            if let renderTargets {
                                if commandBuffer == nil {
                                    commandBuffer = swapChain.commandQueue.makeCommandBuffer()
                                }
                                if let commandBuffer, graphicsContext == nil {
                                    guard let backend = RenderBackend.makeRoot(renderTargets: renderTargets,
                                                                                commandBuffer: commandBuffer) else {
                                        fatalError("Failed to create drawing backend.")
                                    }
                                    if !config.drawEveryFrames {
                                        backend.renderFrame.imageRevisions = .init()
                                    }
                                    graphicsContext = GraphicsContext(
                                        sceneResources: sceneResources,
                                        environment: EnvironmentValues(),
                                        viewport: CGRect(x: 0, y: 0,
                                                         width: renderWidth,
                                                         height: renderHeight),
                                        contentOffset: .zero,
                                        contentScaleFactor: effectiveScaleFactor,
                                        backend: backend)

                                    if let graphicsContext {
                                        graphicsContext.clear(with: .clear)
                                    } else {
                                        fatalError("Failed to create GraphicsContext.")
                                    }
                                }
                                if let graphicsContext {
                                    if case let .drawing(clearColor) = request, let clearColor {
                                        graphicsContext.clear(with: clearColor)
                                    }
                                    surface.draw(in: graphicsContext)
                                    present = true
                                }
                            }
                        }

                        let timingUpdateStart = measureUpdateTiming
                            ? timestamp(0)
                            : nil
                        isMeasuringUpdateFrame =
                            measureUpdateTiming || measureResourceTiming || measureDrawTiming
                        updateFrame(tick, delta, date, contentSize, shouldDrawFrame, withGC)
                        isMeasuringUpdateFrame = false
                        if let timingUpdateStart {
                            let frameUpdateDuration = timestamp(timingUpdateStart)
                            let excludedPhaseNanoseconds =
                                frameResourceNanoseconds + frameDrawNanoseconds
                            let frameUpdateNanoseconds =
                                frameUpdateDuration >= excludedPhaseNanoseconds
                                    ? frameUpdateDuration - excludedPhaseNanoseconds
                                    : 0
                            updateTiming.record(
                                duration: Double(frameUpdateNanoseconds) / 1_000_000.0,
                                elapsedTime: delta,
                                summaryInterval: timingSummaryInterval
                            )
                        }
                        if measureResourceTiming {
                            resourceTiming.record(
                                duration: Double(frameResourceNanoseconds) / 1_000_000.0,
                                elapsedTime: delta,
                                summaryInterval: timingSummaryInterval
                            )
                        }
                        if measureDrawTiming {
                            drawTiming.record(
                                duration: Double(frameDrawNanoseconds) / 1_000_000.0,
                                elapsedTime: delta,
                                summaryInterval: timingSummaryInterval
                            )
                        }
                        additionalDeltaNanoseconds = 0

                        // The overlay describes a content frame. It must never
                        // request a frame of its own, even to update its counter.
                        if present, !Task.isCancelled, !debugDrawInfo.isEmpty {
                            withGC(.drawing(clearColor: nil)) { context in
                                var debugTexts: [Text] = []
                                let appendText = { (text: Text) in
                                    debugTexts.append(text)
                                }
                                if debugDrawInfo.contains(.frameInfo) {
                                    if config.drawEveryFrames {
                                        let d = max(delta, 0.001001) // up to 999
                                        appendText(Text(String(
                                            format: "%.1f FPS (%f, V-Sync: \(displaySyncEnabled ? "ON" : "OFF"))",
                                            1.0 / d,
                                            delta
                                        )))
                                    } else {
                                        appendText(Text(String(format: "frame: %llu", debugFrameCount)))
                                    }
                                }
                                if debugDrawInfo.contains(.updateTiming) {
                                    appendText(Text(String(
                                        format: "update: %.3f ms (min: %.3f, max: %.3f, avg: %.3f)",
                                        updateTiming.latestDuration,
                                        updateTiming.latestSummary.minimum,
                                        updateTiming.latestSummary.maximum,
                                        updateTiming.latestSummary.average
                                    )))
                                }
                                if debugDrawInfo.contains(.resourceTiming) {
                                    appendText(Text(String(
                                        format: "resource: %.3f ms (min: %.3f, max: %.3f, avg: %.3f)",
                                        resourceTiming.latestDuration,
                                        resourceTiming.latestSummary.minimum,
                                        resourceTiming.latestSummary.maximum,
                                        resourceTiming.latestSummary.average
                                    )))
                                }
                                if debugDrawInfo.contains(.drawTiming) {
                                    appendText(Text(String(
                                        format: "draw: %.3f ms (min: %.3f, max: %.3f, avg: %.3f)",
                                        drawTiming.latestDuration,
                                        drawTiming.latestSummary.minimum,
                                        drawTiming.latestSummary.maximum,
                                        drawTiming.latestSummary.average
                                    )))
                                }
                                if debugDrawInfo.contains(.presentTiming) {
                                    appendText(Text(String(
                                        format: "present: %.3f ms (min: %.3f, max: %.3f, avg: %.3f)",
                                        presentTiming.latestDuration,
                                        presentTiming.latestSummary.minimum,
                                        presentTiming.latestSummary.maximum,
                                        presentTiming.latestSummary.average
                                    )))
                                }
                                if debugDrawInfo.contains(.thread) {
                                    appendText(Text("thread: \(Platform.currentThreadID())"))
                                }
                                if debugDrawInfo.contains(.queue) {
                                    appendText(Text("dispatch-queue: \(isMainQueue() ? "main" : "global")"))
                                }
                                if debugDrawInfo.contains(.appState) {
                                    appendText(Text("app-active: \(appContext?.isActive ?? false)"))
                                }
                                if debugDrawInfo.contains(.windowState) {
                                    appendText(Text("foreground: \(state.activated)"))
                                }

                                let lines = debugTexts.map { text in
                                    let resolvedText = context.resolve(text)
                                    return (
                                        text: resolvedText,
                                        size: resolvedText.measure()
                                    )
                                }
                                let lineFrames = DebugInfoLayout.lineFrames(
                                    for: lines.map { $0.size },
                                    in: CGRect(
                                        origin: .zero,
                                        size: contentSize
                                    ),
                                    placement: config.drawDebugInfoPlacement
                                )
                                for (line, frame) in zip(lines, lineFrames) {
                                    context.draw(
                                        line.text,
                                        at: frame.origin,
                                        anchor: .topLeading
                                    )
                                }
                            }
                        }
                        
                        var nextImages: RBRenderFrame.ImageRevisions?
                        // A close can arrive during the graph update. Finish
                        // work already encoded without acquiring another image
                        // or presenting to the closed window.
                        if present, !Task.isCancelled {
                            // Acquire outside the graph update lock. A resize
                            // can race an update that started with cached bounds.
                            var renderPass = initialPass ?? swapChain.currentRenderPassDescriptor()
                            let deviceResolution = Self.drawableSize(renderPass)
                            shouldDrawFrame = deviceResolution / nativeScaleFactor != contentSize
                            renderPass.colorAttachments[0].clearColor = .clear
                            if let context = graphicsContext {
                                if let rp = context.beginRenderPass(descriptor: renderPass,
                                                                    viewport: CGRect(origin: .zero,
                                                                                     size: deviceResolution)) {
                                    let encoded = context.encodeDrawTextureCommand(
                                        renderPass: rp,
                                        texture: context.backdrop,
                                        frame: state.bounds,
                                        textureFrame: context.viewport,
                                        blendState: .opaque,
                                        color: .white)
                                    rp.end()
                                    if encoded {
                                        nextImages = context.drawingBackend.renderFrame.imageRevisions
                                    }
                                } else {
                                    Log.error("beginRenderPass failed.")
                                }  
                            } else {
                                if let encoder = commandBuffer?.makeRenderCommandEncoder(descriptor: renderPass) {
                                    encoder.endEncoding()
                                }
                            }
                        }
                        if let commandBuffer {
                            do {
                                try commandBuffer.commit()
                            } catch {
                                nextImages = nil
                                Log.error("Command submission failed: \(error)")
                            }
                            if present, !Task.isCancelled {
                                let presentStart = measurePresentTiming
                                    ? timestamp(0)
                                    : nil
                                let didPresent = swapChain.present()
                                if let presentStart {
                                    let presentDuration = timestamp(presentStart)
                                    presentTiming.record(
                                        duration: Double(presentDuration) / 1_000_000.0,
                                        elapsedTime: delta,
                                        summaryInterval: timingSummaryInterval
                                    )
                                }

                                if didPresent {
                                    debugFrameCount += 1
                                    // Only an accepted presentation replaces the
                                    // previous window-local set, including removal.
                                    if let nextImages { presentedImages = nextImages }
                                } else if !config.drawEveryFrames && !isRetry {
                                    // A surface can be replaced during the first
                                    // present. Redraw once without waiting for
                                    // input, then let a new event drive recovery.
                                    retryPresentation = true
                                }
                            }
                        }
                    } else {
                        let clearColor = config.backgroundColor
                        if let commandBuffer = swapChain.commandQueue.makeCommandBuffer() {
                            var renderPass = initialPass ?? swapChain.currentRenderPassDescriptor()
                            renderPass.colorAttachments[0].clearColor = clearColor.anyColor
                            renderPass.colorAttachments[0].loadAction = .clear
                            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) {
                                encoder.endEncoding()
                            }
                            do {
                                try commandBuffer.commit()
                            } catch {
                                Log.error("Command submission failed: \(error)")
                            }
                            if !Task.isCancelled { _ = swapChain.present() }
                        }
                    }
                }

                let configuredFrameInterval = state.activated
                    ? config.activeFrameInterval
                    : config.inactiveFrameInterval
                let frameIntervalSeconds = Self.resolvedFrameInterval(
                    configured: configuredFrameInterval,
                    requested: self.preferredFrameInterval?()
                )
                let scaledFrameInterval =
                    frameIntervalSeconds * 1_000_000_000.0
                let frameIntervalNanoseconds: UInt64
                if scaledFrameInterval.isNaN || scaledFrameInterval <= 0 {
                    frameIntervalNanoseconds = 0
                } else if scaledFrameInterval >= Double(UInt64.max) {
                    frameIntervalNanoseconds = .max
                } else {
                    frameIntervalNanoseconds = UInt64(scaledFrameInterval)
                }
                let busyWaitNanoseconds: UInt64 =
                    state.activated ? 1_000_000 : 0
                let yieldIntervalNanoseconds =
                    frameIntervalNanoseconds > busyWaitNanoseconds
                        ? frameIntervalNanoseconds - busyWaitNanoseconds
                        : 0

                repeat {
                    if Task.isCancelled { break mainLoop }
                    if let onIdle = self.onIdle {
                        await onIdle()
                    } else {
                        await Task.yield()
                    }
                } while timestamp(frameTimestamp) < yieldIntervalNanoseconds

                // busy waiting, remaining time is too short to yield.
                while timestamp(frameTimestamp) < frameIntervalNanoseconds {
                    if Task.isCancelled { break mainLoop }
                    Platform.threadYield()
                }
            }
        }

        Self.registerUpdateTask(task)
        return task
    }

    private static func drawableSize(_ pass: RenderPassDescriptor) -> CGSize {
        let target = pass.colorAttachments[0].renderTarget!
        return CGSize(width: target.width, height: target.height)
    }

    static func resolvedFrameInterval(
        configured: Double,
        requested: Double?
    ) -> Double {
        guard let requested,
              requested.isFinite,
              requested > 0 else {
            return configured
        }
        return min(configured, requested)
    }

    // WindowEvent observer: updates internal OS state only.
    // WindowController receives the same events via its own observer (registered in makeWindow).
    @MainActor
    func onWindowEvent(event: WindowEvent) {
        if event.window !== self.window { return }
        Log.debug("WindowContext.onWindowEvent: \(event)")

        switch event.type {
        case .closed:
            self.task?.cancel()
            self.window?.removeEventObserver(self)
            self.window = nil
            self.task = nil

        case .created:
            self.storage.withLock {
                $0.state.frame = event.windowFrame.standardized
                $0.state.bounds = event.contentBounds.standardized
                $0.state.contentScaleFactor = event.contentScaleFactor
                // Reset to 1 (not +=1) so the render loop, which starts at 0, always sees a mismatch on first frame.
                $0.state.surfaceRevision = 1
            }
        case .hidden:
            self.storage.withLock {
                $0.state.visible = false
                $0.state.activated = false
            }
        case .shown:
            self.storage.withLock {
                $0.state.visible = true
            }
        case .activated:
            self.storage.withLock {
                $0.state.visible = true
                $0.state.activated = true
            }
        case .inactivated:
            self.storage.withLock {
                $0.state.activated = false
            }
        case .minimized:
            self.storage.withLock {
                $0.state.activated = false
                $0.state.visible = false
            }
        case .moved, .resized:
            self.storage.withLock {
                $0.state.frame = event.windowFrame.standardized
                $0.state.bounds = event.contentBounds.standardized
                $0.state.contentScaleFactor = event.contentScaleFactor
                if event.type == .resized {
                    $0.state.surfaceRevision += 1
                }
            }
        case .geometryInvalidated:
            break
        case .resizeBegan, .resizeEnded:
            break
        case .update:
            break
        }
    }

    @MainActor
    private static var runningUpdateTasks: [UUID: Task<Void, Never>] = [:]

    @MainActor
    static func registerUpdateTask(_ task: Task<Void, Never>) {
        let id = UUID()
        runningUpdateTasks[id] = task
        Task { @MainActor in
            await task.value
            runningUpdateTasks.removeValue(forKey: id)
        }
    }

    @MainActor
    static func cancelAndWaitForAllUpdateTasks() async {
        while !runningUpdateTasks.isEmpty {
            let tasks = runningUpdateTasks
            for task in tasks.values { task.cancel() }
            // Keep cancelled tasks visible to platform termination until
            // they finish their last frame and finalization callbacks.
            for (id, task) in tasks {
                await task.value
                runningUpdateTasks.removeValue(forKey: id)
            }
        }
    }

    @MainActor
    static func finishUpdateTasksForAppTermination() {
        // A platform can terminate with open windows. Its delegate callback
        // is synchronous, but a frame can still need the main queue to finish.
        // The completion observer of each task removes it from the registry.
        while !runningUpdateTasks.isEmpty {
            for task in runningUpdateTasks.values { task.cancel() }
            _ = RunLoop.main.limitDate(forMode: .default)
            Platform.threadYield()
        }
    }
}
