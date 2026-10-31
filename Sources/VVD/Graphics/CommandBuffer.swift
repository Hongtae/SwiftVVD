//
//  File: CommandBuffer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

public protocol CommandBuffer {
    func makeRenderCommandEncoder(descriptor: RenderPassDescriptor) -> RenderCommandEncoder?
    func makeComputeCommandEncoder() -> ComputeCommandEncoder?
    func makeCopyCommandEncoder() -> CopyCommandEncoder?

    // Encodes a command that blocks all subsequent passes until the event is signaled.
    // The command buffer state must be ready.
    func encodeWaitEvent(_ event: GPUEvent)
    func encodeSignalEvent(_ event: GPUEvent)

    // Encodes a command that blocks all subsequent passes until the semaphore equals or exceeds a value.
    // The command buffer state must be ready.
    func encodeWaitSemaphore(_ semaphore: GPUSemaphore, value: UInt64)
    func encodeSignalSemaphore(_ semaphore: GPUSemaphore, value: UInt64)

    func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer) -> Void)

    /// Registers a handler for each completed submission of this recording.
    /// A nil error indicates successful execution. The error belongs to that
    /// submission even if a handler commits the recording again. Registrations
    /// remain active across submissions; a rejected commit calls no handlers.
    /// Handlers run on an unspecified execution context.
    func addCompletedHandler(
        _ handler: @escaping @Sendable (CommandBuffer, CommandBufferError?) -> Void
    )
    
    /// Submits this recording, throwing any error detected during preparation
    /// or submission. A normal return does not imply successful GPU execution;
    /// the completed handlers receive that submission's final execution result.
    /// A thrown submission error produces no additional completion callback.
    /// A thrown error does not guarantee that no GPU work executed.
    func commit() throws(CommandBufferError)

    var status: CommandBufferStatus { get }
    var commandQueue: CommandQueue { get }
    var device: GraphicsDevice { get }
}

public enum CommandBufferStatus: Sendable {
    case ready
    case encoding
    case committed
}

/// A failure detected while submitting or executing a command buffer recording.
/// Messages preserve diagnostic details and should not be parsed for control
/// flow. Backends report only the distinctions their execution APIs provide.
public enum CommandBufferError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The recording is encoding or already has a submission in flight.
    case invalidState(message: String)
    /// Submission failed without a more specific backend error classification.
    case submissionFailed(message: String)
    /// The backend identified an internal failure.
    case internalError(message: String)
    case deviceLost(message: String)
    case outOfMemory(message: String)
    /// Execution was terminated, rather than a host wait expiring.
    case timeout(message: String)
    case pageFault(message: String)
    case invalidResource(message: String)
    case accessDenied(message: String)
    /// Previously granted access to the device was withdrawn.
    case accessRevoked(message: String)
    /// Internal resources for memoryless attachments were exhausted.
    case memorylessLimitExceeded(message: String)
    case stackOverflow(message: String)
    /// Execution failed without a recognized backend error classification.
    case executionFailed(message: String)

    public var description: String {
        switch self {
        case let .invalidState(message), let .submissionFailed(message),
             let .internalError(message),
             let .deviceLost(message), let .outOfMemory(message),
             let .timeout(message), let .pageFault(message),
             let .invalidResource(message), let .accessDenied(message),
             let .accessRevoked(message), let .memorylessLimitExceeded(message),
             let .stackOverflow(message), let .executionFailed(message):
            return message
        }
    }
}
