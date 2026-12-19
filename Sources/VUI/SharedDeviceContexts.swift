//
//  File: SharedDeviceContexts.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

/// The device contexts shared for the lifetime of an application.
public struct SharedDeviceContexts: Sendable {
    /// Available after successful device initialization.
    public let graphics: GraphicsDeviceContext?

    /// Absent if no audio device could be opened.
    public let audio: AudioDeviceContext?

    /// When supplying devices, leave a context nil to have the application
    /// create it during startup.
    public init(graphics: GraphicsDeviceContext? = nil,
                audio: AudioDeviceContext? = nil) {
        self.graphics = graphics
        self.audio = audio
    }

    @MainActor
    static func publish(_ devices: Self) {
        // The last owner can run backend teardown. Release it outside the lock.
        var previous = devices
        currentDevices.withLock { swap(&$0, &previous) }
    }
}

private let currentDevices = Mutex(SharedDeviceContexts())

/// A snapshot of the application's current devices. Both fields are nil
/// before startup and after shutdown. Reading this value never opens a device.
public var sharedDevices: SharedDeviceContexts {
    currentDevices.withLock { $0 }
}

/// Posted on the main actor after the app accepts its devices and before
/// its first scene is built. Read `sharedDevices` to obtain the contexts.
public let appDidInitializeSharedDevicesNotification = Notification.Name(
    "VUI.App.didInitializeSharedDevices"
)

/// Posted on the main actor while the shared contexts are still available.
/// Stop work that depends on the devices and release any retained references.
public let appWillReleaseSharedDevicesNotification = Notification.Name(
    "VUI.App.willReleaseSharedDevices"
)

private struct GraphicsDeviceContextKey: EnvironmentKey {
    static let defaultValue: GraphicsDeviceContext? = nil

    static func _valuesEqual(_ lhs: GraphicsDeviceContext?, _ rhs: GraphicsDeviceContext?) -> Bool {
        lhs === rhs
    }
}

private struct AudioDeviceContextKey: EnvironmentKey {
    static let defaultValue: AudioDeviceContext? = nil

    static func _valuesEqual(_ lhs: AudioDeviceContext?, _ rhs: AudioDeviceContext?) -> Bool {
        lhs === rhs
    }
}

extension EnvironmentValues {
    /// The graphics context supplied by the application hosting this view.
    public internal(set) var graphicsDeviceContext: GraphicsDeviceContext? {
        get { self[GraphicsDeviceContextKey.self] }
        set { self[GraphicsDeviceContextKey.self] = newValue }
    }

    /// The application's audio context, if available.
    public internal(set) var audioDeviceContext: AudioDeviceContext? {
        get { self[AudioDeviceContextKey.self] }
        set { self[AudioDeviceContextKey.self] = newValue }
    }
}
