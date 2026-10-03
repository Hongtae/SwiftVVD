//
//  File: Platform.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVDHelper

public protocol PlatformFactory {
    func sharedApplication() -> Application?
    @MainActor
    func runApplication(delegate: ApplicationDelegate?) -> Int
    @MainActor
    func makeWindow(name: String, style: WindowStyle, delegate: WindowDelegate?, data: [String: Any]) -> (any Window)?

    func supportedWindowStyles(_ style: WindowStyle) -> WindowStyle
}

typealias UUID = Foundation.UUID

@MainActor
var detachedServiceTasks: [UUID: Task<Void, Never>] = [:]

@MainActor
func appFinalize() {
    let timeout = DispatchTimeInterval.milliseconds(2500)
    var timestamp = DispatchTime.now()

    while true {
        let next = RunLoop.main.limitDate(forMode: .default)
        if let next = next, next.timeIntervalSinceNow <= 0.0 {
            continue
        }

        let tasks = detachedServiceTasks
        if tasks.isEmpty == false {
            if DispatchTime.now() > timestamp + timeout {
                Log.info("Waiting for system service threads to finish. (\(tasks.count))")
                tasks.forEach { uuid, task in
                    Log.debug(" -- Task: \(task.name ?? uuid.uuidString)")
                }
                timestamp = DispatchTime.now()
            }
            Platform.threadYield()
            continue
        }
        break
    }
}

public class Platform {
    public static let headlessMode: Bool = {
        CommandLine.arguments.contains { $0.lowercased() == "--headless" }
    }()

    public class var factory: PlatformFactory {
        if headlessMode {
            return PlatformFactoryHeadless()
        }

#if ENABLE_APPKIT
        return PlatformFactoryAppKit()
#elseif ENABLE_UIKIT
        return PlatformFactoryUIKit()
#elseif ENABLE_WIN32
        return PlatformFactoryWin32()
#elseif ENABLE_WAYLAND
        return PlatformFactoryWayland()
#else
#warning("Unknown platform, headless mode will be used")
        return PlatformFactoryHeadless()
#endif
    }

    @MainActor
    public class func makeWindow(name: String, style: WindowStyle, delegate: WindowDelegate?, data: [String: Any]) -> (any Window)? {
        factory.makeWindow(name: name, style: style, delegate: delegate, data: data)
    }
    @MainActor
    public class func runApplication(delegate: ApplicationDelegate?) -> Int {
        factory.runApplication(delegate: delegate)
    }
    public class func sharedApplication() -> Application? {
        factory.sharedApplication()
    }
}

extension Platform {
    /// Identifies a thread within the current process, not a persistent identity.
    public typealias ThreadID = UInt

    /// Requests that the calling thread yield execution to the platform scheduler.
    public static func threadYield() {
        VVDThreadYield()
    }

    /// Returns the identity of the current thread.
    public static func currentThreadID() -> ThreadID {
        return VVDThreadCurrentId()
    }
}

package enum ThreadLocalStorage {
    package static func get(_ key: UnsafeRawPointer) -> UnsafeMutableRawPointer? {
        VVDThreadLocalGet(key)
    }

    package static func set(_ key: UnsafeRawPointer, _ value: UnsafeMutableRawPointer?) {
        VVDThreadLocalSet(key, value)
    }
}

extension DispatchQueue {
    private static let _mainKey: DispatchSpecificKey<()> = {
        let key = DispatchSpecificKey<()>()
        DispatchQueue.main.setSpecific(key: key, value: ())
        return key
    }()

    public static var isMain: Bool {
        return DispatchQueue.getSpecific(key: _mainKey) != nil
    }
}

public func isMainQueue() -> Bool {
    DispatchQueue.isMain
}

/// Executes the block synchronously when already on the main queue.
/// Otherwise, dispatches it asynchronously to the main queue.
public func runOnMainQueue(_ block: @escaping @MainActor () -> Void) {
    if DispatchQueue.isMain {
        MainActor.assumeIsolated {
            block()
        }
    } else {
        DispatchQueue.main.async {
            block()
        }
    }
}

public func runOnMainQueueSync<T>(_ block: @MainActor () -> T) -> T where T: Sendable {
    if DispatchQueue.isMain {
        return MainActor.assumeIsolated {
            block()
        }
    } else {
        return DispatchQueue.main.sync {
            block()
        }
    }
}
