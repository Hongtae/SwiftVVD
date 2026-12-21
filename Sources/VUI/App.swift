//
//  File: App.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

typealias Log = VVD.Log

public typealias Clipboard = VVD.Clipboard
public typealias ClipboardContentType = VVD.ClipboardContentType

public protocol App {
    associatedtype Body: Scene
    /// An optional, stable identifier scoped under the main bundle identifier.
    /// Supply one for applications without a bundle to enable disk caching.
    static var appID: String? { get }
    @SceneBuilder var body: Self.Body { get }

    init()

    /// Called once after app construction. The host creates any omitted
    /// contexts. Throw if a specific device is required but unavailable.
    @MainActor
    func provideSharedDevices() throws -> SharedDeviceContexts

    /// Called with the published contexts before the first evaluation of body.
    /// Throw to abort startup and clean up through willReleaseSharedDevices().
    @MainActor
    mutating func didInitializeSharedDevices(_ devices: SharedDeviceContexts) throws

    /// Stop using the devices and release app-owned resources before shutdown.
    @MainActor
    mutating func willReleaseSharedDevices()
}

public extension App {
    static var appID: String? { nil }

    static var clipboard: (any Clipboard)? {
        sharedApplication()?.clipboard
    }

    @MainActor
    func provideSharedDevices() throws -> SharedDeviceContexts {
        .init()
    }

    @MainActor
    mutating func didInitializeSharedDevices(_ devices: SharedDeviceContexts) throws {}

    @MainActor
    mutating func willReleaseSharedDevices() {}
}

protocol AppContext: AnyObject {
    var graphicsDeviceContext: GraphicsDeviceContext? { get }
    var audioDeviceContext: AudioDeviceContext? { get }
    var clipboard: (any Clipboard)? { get }

    func resourceData(forURL: URL) -> (any DataProtocol)?
    func setResource(data: (any DataProtocol)?, forURL: URL)

    @MainActor func checkWindowStates()
    @MainActor func canQuit() async -> Bool
    @MainActor func requestQuit(force: Bool) async -> Bool

    var appWindowsController: AppWindowsController? { get }

    var isActive: Bool { get }
}

extension AppContext {
    @MainActor
    func checkWindowStates() {}

    @MainActor
    func canQuit() async -> Bool {
        true
    }

    @MainActor
    func requestQuit(force: Bool) async -> Bool {
        false
    }

    var clipboard: (any Clipboard)? {
        sharedApplication()?.clipboard
    }

    var isActive: Bool {
        sharedApplication()?.isActive ?? false
    }
}

nonisolated(unsafe) var appContext: AppContext? = nil

class AppMain<A>: ApplicationDelegate, AppContext where A: App {

    var graphicsDeviceContext: GraphicsDeviceContext?
    var audioDeviceContext: AudioDeviceContext?
    // Independent windows load bundled fonts on their own update lanes.
    // Protect the index only. File I/O and resource destruction stay outside.
    private let resourceLock = NSLock()
    private var resources: [URL: any DataProtocol] = [:]

    func resourceData(forURL url: URL) -> (any DataProtocol)? {
        resourceLock.withLock { resources[url] }
    }
    func setResource(data: (any DataProtocol)?, forURL url: URL) {
        var previous = data
        resourceLock.withLock { swap(&resources[url], &previous) }
    }

    // The platform can retain this delegate while waiting for device services
    // to exit. Release the app itself before returning from finalization.
    private var app: A?
    private enum DevicePhase {
        case pending, preparing, callingApp, published, ready, finished
    }

    @MainActor
    private var devicePhase = DevicePhase.pending
    var appGraph: AppGraph<A>?
    var windowsController: AppWindowsController?
    var appWindowsController: AppWindowsController? { windowsController }
    var terminateAfterLastWindowClosed = true

    var activeWindows: [WindowController] {
        guard let windowsController else { return [] }
        return windowsController.allWindowControllers.filter {
            $0.isValid && $0.window != nil
        }
    }

    @MainActor
    private var isTerminating = false

    @MainActor
    private weak var application: (any Application)?

    @MainActor
    private var isRunning: Bool {
        devicePhase == .ready && !isTerminating && application != nil
    }

    @MainActor
    func canQuit() async -> Bool {
        isRunning
    }

    @MainActor
    func requestQuit(force: Bool) async -> Bool {
        // Even a forced request cannot restart a shutdown in progress.
        beginTermination()
    }

    @MainActor
    func checkWindowStates() {
        guard isRunning, terminateAfterLastWindowClosed,
              activeWindows.isEmpty else { return }
        _ = beginTermination()
    }

    @MainActor
    private func beginTermination() -> Bool {
        guard isRunning else { return false }
        isTerminating = true
        Task { @MainActor [weak self] in
            await WindowContext.cancelAndWaitForAllUpdateTasks()
            guard let self, devicePhase == .ready else { return }
            application?.terminate(exitCode: 0)
        }
        return true
    }

    @MainActor
    func initialize(application: Application) {
        initialize(application: application, makeGraphics: {
            makeGraphicsDeviceContext(required: .colorAttachmentInput,
                                      optional: .rasterOrderColorAttachmentAccess,
                                      pipelineCache: FilePipelineCache(appID: A.appID))
        }, makeAudio: makeAudioDeviceContext)
    }

    @MainActor
    func initialize(application: Application,
                    makeGraphics: () -> GraphicsDeviceContext?,
                    makeAudio: () -> AudioDeviceContext?) {
        guard devicePhase == .pending, var app else { return }
        devicePhase = .preparing
        self.application = application
        let devices: SharedDeviceContexts
        do {
            let supplied = try app.provideSharedDevices()
            guard devicePhase == .preparing else { return }
            guard let graphics = supplied.graphics ?? makeGraphics(),
                  graphics.device.features.contains(.colorAttachmentInput) else {
                Log.error("VUI requires a graphics device with single-sample color attachment input support.")
                finalize(application: application)
                application.terminate(exitCode: 1)
                return
            }
            devices = SharedDeviceContexts(graphics: graphics,
                                           audio: supplied.audio ?? makeAudio())
            guard devicePhase == .preparing else { return }
            graphicsDeviceContext = devices.graphics
            audioDeviceContext = devices.audio
            devicePhase = .callingApp
            SharedDeviceContexts.publish(devices)
            // Even a throwing hook can have installed app-owned resources.
            // Restore the mutated value before handling a pending shutdown.
            defer {
                self.app = app
                devicePhase = .published
            }
            try app.didInitializeSharedDevices(devices)
        } catch {
            guard devicePhase != .finished else { return }
            Log.error("App device initialization failed: \(error)")
            finalize(application: application)
            application.terminate(exitCode: 1)
            return
        }
        if isTerminating {
            finalize(application: application)
            return
        }
        devicePhase = .ready
        NotificationCenter.default.post(name: appDidInitializeSharedDevicesNotification, object: nil)
        guard devicePhase == .ready else { return }

        let graph = AppGraph(app: app, devices: devices)
        guard devicePhase == .ready else { return }
        let wc = AppWindowsController()
        wc.syncWindowControllers(sceneListAttr: graph.sceneListAttr,
                                 commandsListAttr: graph.commandsListAttr,
                                 rootEnvironmentAttr: graph.rootEnvironmentAttr,
                                 focusedValuesAttr: graph.focusedValuesAttr,
                                 configurationOverrideAttr: graph.windowConfigurationOverrideAttr,
                                 in: graph.graph)
        self.appGraph = graph
        self.windowsController = wc

        if wc.allWindowControllers.isEmpty == false {
            application.activationPolicy = .regular
        }
        Task { @MainActor [weak self] in
            guard let self, isRunning else { return }
            for window in windowsController?.allWindowControllers ?? [] {
                if let win = window.makeWindow() {
                    win.activate()
                }
            }
        }
    }

    @MainActor
    func finalize(application: Application) {
        isTerminating = true
        let phase = devicePhase
        guard phase != .finished, phase != .callingApp else { return }
        devicePhase = .finished
        self.application = nil
        let hasPublishedDevices = phase == .ready || phase == .published
        WindowContext.finishUpdateTasksForAppTermination()
        if hasPublishedDevices {
            app?.willReleaseSharedDevices()
            if phase == .ready {
                NotificationCenter.default.post(name: appWillReleaseSharedDevicesNotification,
                                                object: nil)
            }
        }
        windowsController?.invalidateForAppTermination()
        AppLifetimeResource.purgeAllResources(reason: .appTermination)
        RBDevice.purgeSharedDevices()
        self.appGraph = nil
        self.windowsController = nil
        self.app = nil
        if hasPublishedDevices {
            SharedDeviceContexts.publish(.init())
        }
        self.graphicsDeviceContext = nil
        self.audioDeviceContext = nil
        var retired: [URL: any DataProtocol] = [:]
        resourceLock.withLock { swap(&resources, &retired) }
    }

    init(app: A = A()) {
        self.app = app
    }
}

enum ResourcePurgeReason: Sendable {
    case lowMemory
    case appTermination
}

class AppLifetimeResource: @unchecked Sendable {
    init() {
        Self._appResources.withLock { resources in
            var res = resources.filter { $0.value != nil }
            res.append(WeakObject(self))
            resources = res
        }
    }

    func purgeResources(reason: ResourcePurgeReason) {
    }

    private static let _appResources = Mutex<[WeakObject<AppLifetimeResource>]>([])

    fileprivate static func purgeAllResources(reason: ResourcePurgeReason = .appTermination) {
        let res = _appResources.withLock { resources in
            let live = resources.compactMap { $0.value }
            if reason == .appTermination {
                resources.removeAll()
            } else {
                resources = resources.filter { $0.value != nil }
            }
            return live
        }
        res.reversed().forEach { $0.purgeResources(reason: reason) }
    }
}

extension App {
    // A policy check can suspend. Never send its approval to a replacement host.
    @MainActor
    package static func requestQuit() async -> Bool {
        guard let context = appContext, await context.canQuit(),
              context === appContext, !Task.isCancelled else { return false }
        return await context.requestQuit(force: false)
    }

    @MainActor
    public static func main() {
        let app = AppMain<Self>()
        appContext = app
        defer { appContext = nil }
        _ = runApplication(delegate: app)
    }
}
