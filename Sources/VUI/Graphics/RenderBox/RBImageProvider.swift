//
//  File: RBImageProvider.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

// A generated image keeps its production owner even when no backing can be
// published. Recording, execution and the public header have separate lives.
final class RBImageProvider: @unchecked Sendable {
    enum Phase: Int {
        case initial = 0
        case rendering = 1
        case scheduled = 2
        case retryRequested = 3
        case retryRendering = 4
        case retryScheduled = 5
        case completed = 6
    }

    // The condition protects every state field and the phase wait predicate.
    // Contents have already been moved out of the recording builder.
    private struct State: @unchecked Sendable {
        var contents: (any RBDisplayListContents)?
        var phase = Phase.initial
        var failed = false
        var timedOut = false
        var retired = false
        var sourceImage: ImageTexture?
        var targets: RenderTargetSet?
        var originalTargets: (Texture, Texture, Texture, Texture)?
        var texture: Texture?
        var ready: GPUSemaphore?
        var producer: CommandQueue?

        mutating func setPhase(_ next: Phase) {
            if phase.rawValue < next.rawValue { phase = next }
        }
    }

    let device: RBDevice
    let size: CGSize
    let output: RenderBackend.ImageOutput
    private let condition = NSCondition()
    private var state: State
    private static let retryQueue = DispatchQueue(label: "renderbox.image-provider", qos: .userInitiated)
    private struct Pending: ~Copyable, @unchecked Sendable {
        var values = RBVector<0, RBImageProvider>()
    }
    private static let pending = Mutex(Pending())

    init?(contents: any RBDisplayListContents, size: CGSize, device: RBDevice,
          options: RasterizationOptions? = nil) {
        let size = CGSize(width: size.width.rounded(), height: size.height.rounded())
        let published = (contents as? RBMovedDisplayListContents)?.contents
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              size.width < CGFloat(Int.max), size.height < CGFloat(Int.max),
              let output = RenderBackend.ImageOutput(info: published?.rootLayer.colorInfo,
                                                    headroomLimit: 0, options: options) else { return nil }
        self.device = device
        self.size = size
        self.output = output
        self.state = State(contents: contents)
    }

    var texture: Texture? {
        guard wait(for: .scheduled) else { return nil }
        return withStateLock { $0.texture }
    }

    // Published job inputs are immutable. The job, pending list and command
    // completion independently retain the provider until their work retires.
    private final class Job: @unchecked Sendable {
        let provider: RBImageProvider
        let inputs: GraphicsContext.DrawingInputs
        let environment: EnvironmentValues
        let commandQueue: CommandQueue
        let prefersMask: Bool

        init(provider: RBImageProvider, inputs: GraphicsContext.DrawingInputs,
             environment: EnvironmentValues, commandQueue: CommandQueue, prefersMask: Bool) {
            self.provider = provider
            self.inputs = inputs
            self.environment = environment
            self.commandQueue = commandQueue
            self.prefersMask = prefersMask
        }

        func run() {
            provider.renderDevice(job: self)
            provider.withStateLock { $0.retired = true }
        }
    }

    private func withStateLock<Result>(_ body: (inout State) -> Result) -> Result {
        condition.lock()
        let previous = state.phase
        defer {
            let delayedPhase = state.timedOut && state.phase != previous ? state.phase : nil
            condition.broadcast()
            condition.unlock()
            if let delayedPhase {
                Log.debug("Image provider reached phase \(delayedPhase.rawValue) after a timed wait expired.")
            }
        }
        return body(&state)
    }

    func startRendering(inputs: GraphicsContext.DrawingInputs,
                        environment: EnvironmentValues,
                        commandQueue: CommandQueue,
                        prefersMask: Bool,
                        asynchronous: Bool = false) {
        let job = Job(provider: self, inputs: inputs, environment: environment,
                      commandQueue: commandQueue, prefersMask: prefersMask)
        startRendering(job: job, asynchronous: asynchronous)
    }

    private func startRendering(job: Job, asynchronous: Bool) {
        let action = withStateLock { state -> (Bool, Bool, (any RBDisplayListContents)?) in
            let retry = state.phase == .retryRequested
            guard retry || state.phase == .initial else { return (false, false, nil) }
            state.setPhase(retry ? .retryRendering : .rendering)
            // Direct image forwarding returns the source bitmap with its own color and alpha.
            if !retry, !job.prefersMask,
               let contents = (state.contents as? RBMovedDisplayListContents)?.contents,
               let source = contents.getImage(size: size, colorSpace: output.mode.workingColorSpace),
               source.pixelSize == size {
                state.sourceImage = source
                state.setPhase(.completed)
                let contents = state.contents
                state.contents = nil
                return (false, false, contents)
            }
            return (true, !retry, nil)
        }
        guard action.0 else {
            withExtendedLifetime(action.2) {}
            return
        }
        if action.1 { Self.pending.withLock { $0.values.append(self) } }
        if asynchronous {
            device.rbDevice.queue.async { job.run() }
        } else {
            device.rbDevice.withQueueContext { job.run() }
        }
    }

    func makeImage() -> ImageTexture? {
        withStateLock {
            if let source = $0.sourceImage { return source }
            guard !$0.failed else { return nil }
            return ImageTexture(provider: self)
        }
    }

    // GPU consumers need accepted encoding. Once retry has begun, an external
    // consumer waits for the retry's accepted encoding instead. A receiver on
    // the same logical Device's current Frame may use retired work. A queue
    // identity alone does not establish a receiving Frame.
    @discardableResult
    func wait(for requested: Phase) -> Bool {
        condition.lock()
        var expiredAt: Phase?
        defer {
            condition.unlock()
            if let expiredAt {
                Log.error("Image provider wait for phase \(requested.rawValue) expired at phase \(expiredAt.rawValue).")
            }
        }
        let initialTarget = requested == .scheduled && state.phase.rawValue > Phase.scheduled.rawValue
            ? Phase.retryScheduled : requested
        if state.phase.rawValue >= initialTarget.rawValue { return true }

        let sameDevice = RBRenderFrame.current?.device === device.rbDevice
        if requested == .scheduled && sameDevice {
            precondition(state.retired, "Image production must retire before receiving in its Device's current Frame")
            return true
        }
        // These are the default GPU-provider limits. Wakeups and retry phase
        // changes recheck the predicate against the original monotonic budget.
        let limit: Duration = requested == .scheduled ? .milliseconds(250) : .seconds(2)
        let deadline = ContinuousClock.now.advanced(by: limit)
        while true {
            let target = requested == .scheduled && state.phase.rawValue > Phase.scheduled.rawValue
                ? Phase.retryScheduled : requested
            if state.phase.rawValue >= target.rawValue ||
                (sameDevice && state.phase.rawValue >= Phase.retryRequested.rawValue) { return true }
            let remaining = ContinuousClock.now.duration(to: deadline)
            if remaining <= .zero {
                state.timedOut = true
                expiredAt = state.phase
                return false
            }
            let parts = remaining.components
            let seconds = Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
            _ = condition.wait(until: Date(timeIntervalSinceNow: seconds))
        }
    }

    private func renderDevice(job: Job) {
        let commandQueue = job.commandQueue
        let contents = withStateLock { $0.contents! }
        let previous = withStateLock { ($0.targets, $0.originalTargets, $0.texture) }
        guard let targets = previous.0 ?? RenderTargetSet(device: commandQueue.device, resolution: size,
            colorFormat: output.renderFormat, colorSpace: output.mode.workingColorSpace) else {
            finish(failed: true, discardBacking: true)
            return
        }
        if let roles = previous.1 {
            (targets.source, targets.backdrop, targets.composited, targets.temporary) = roles
        } else {
            withStateLock {
                $0.targets = targets
                $0.originalTargets = (targets.source, targets.backdrop, targets.composited, targets.temporary)
            }
        }
        let frame = RBRenderFrame(device: device.rbDevice, commandQueue: commandQueue)
        guard !frame.hasInvalidResults, let commands = frame.commandBuffer,
              let ready = commandQueue.device.makeSemaphore() else {
            finish(failed: true, discardBacking: true)
            return
        }
        guard let rendering = RenderBackend.encodeImage(contents, inputs: job.inputs,
            environment: job.environment, commandBuffer: commands, prefersMask: job.prefersMask,
            output: output, targets: targets, frame: frame, previousOutput: previous.2) else {
            finish(failed: true, discardBacking: true)
            return
        }
        defer { withExtendedLifetime(rendering.receiver) {} }
        guard !frame.hasInvalidResults else {
            do {
                try commands.commit()
            } catch {
                Log.error("Command submission failed: \(error)")
            }
            finish(failed: true, discardBacking: true)
            return
        }
        commands.encodeSignalSemaphore(ready, value: 1)
        withStateLock {
            $0.texture = rendering.texture
            $0.ready = ready
            $0.producer = commandQueue
        }
        // Command recordings own their completion callback. Neither the public
        // header nor the dispatched job must remain alive for GPU completion.
        commands.addCompletedHandler { [job] _, error in
            job.provider.frameCompleted(error: error, job: job)
        }
        do {
            try commands.commit()
        } catch {
            Log.error("Command submission failed: \(error)")
            finish(failed: true, discardBacking: true)
            return
        }
        // The portable queue exposes accepted submission and completion. It
        // does not expose a separate GPU scheduling notification.
        withStateLock {
            if $0.phase == .rendering { $0.setPhase(.scheduled) }
            else if $0.phase == .retryRendering { $0.setPhase(.retryScheduled) }
        }
    }

    private func frameCompleted(error: CommandBufferError?, job: Job) {
        let retry = withStateLock { state in
            guard state.phase != .completed else { return false }
            if let error, state.texture != nil, state.phase.rawValue <= Phase.scheduled.rawValue {
                switch error {
                case .internalError, .timeout:
                    state.setPhase(.retryRequested)
                    return true
                default: break
                }
            }
            return false
        }
        if retry {
            Self.retryQueue.async { [job] in
                job.provider.startRendering(job: job, asynchronous: false)
            }
        } else {
            finish(failed: error != nil, discardBacking: false)
        }
    }

    private func finish(failed: Bool, discardBacking: Bool) {
        let retired = withStateLock { state in
            state.failed = state.failed || failed
            if discardBacking { state.texture = nil }
            state.ready = nil
            state.producer = nil
            state.setPhase(.completed)
            let retired = (state.contents, state.targets, state.originalTargets)
            state.contents = nil
            state.targets = nil
            state.originalTargets = nil
            return retired
        }
        let pending = Self.pending.withLock { pending -> RBImageProvider? in
            for index in 0..<pending.values.count where pending.values[index] === self {
                pending.values.swapAt(index, pending.values.count - 1)
                return pending.values.removeLast()
            }
            return nil
        }
        withExtendedLifetime((retired, pending)) {}
    }

    func texture(for commandBuffer: CommandBuffer) -> Texture? {
        guard wait(for: .scheduled) else { return nil }
        let production = withStateLock { ($0.texture, $0.ready, $0.producer) }
        return ImageTexture.texture(production.0, ready: production.1,
                                    producer: production.2, for: commandBuffer)
    }
}
