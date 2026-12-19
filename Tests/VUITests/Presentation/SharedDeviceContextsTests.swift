import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class SharedDeviceContextsTests: XCTestCase {
    @MainActor
    func testIndependentSupplyAndCreationBeforeFirstScene() throws {
        let graphics = GraphicsDeviceContext(device: LifetimeTestDevice(features: .colorAttachmentInput))
        let audio = AudioDeviceContext(device: try XCTUnwrap(AudioDevice(noDevice: true)))
        for supplyGraphics in [false, true] {
            for supplyAudio in [false, true] {
                let log = DeviceLog()
                let supplied = SharedDeviceContexts(graphics: supplyGraphics ? graphics : nil,
                                                    audio: supplyAudio ? audio : nil)
                let host = AppMain(app: DeviceApp(log: log, supplied: supplied))
                let platform = RenderDeviceLifetimeApplication()
                let observers = log.observeNotifications()
                defer {
                    host.finalize(application: platform)
                    observers.forEach { NotificationCenter.default.removeObserver($0) }
                }

                XCTAssertNil(sharedDevices.graphics)
                XCTAssertNil(sharedDevices.audio)
                var graphicsCount = 0
                var audioCount = 0
                host.initialize(application: platform, makeGraphics: {
                    graphicsCount += 1
                    return graphics
                }, makeAudio: {
                    audioCount += 1
                    return audio
                })
                host.initialize(application: platform, makeGraphics: {
                    XCTFail("Unexpected second graphics creation")
                    return nil
                }, makeAudio: {
                    XCTFail("Unexpected second audio creation")
                    return nil
                })
                XCTAssertEqual(graphicsCount, supplyGraphics ? 0 : 1)
                XCTAssertEqual(audioCount, supplyAudio ? 0 : 1)
                XCTAssertTrue(host.graphicsDeviceContext === graphics)
                XCTAssertTrue(host.audioDeviceContext === audio)
                XCTAssertTrue(sharedDevices.graphics === graphics)
                XCTAssertTrue(sharedDevices.audio === audio)
                XCTAssertEqual(log.events.prefix(4), ["provide", "initialize", "did", "body"])
                XCTAssertEqual(log.events.filter { $0 == "body" }.count, 1)
                let roots = try XCTUnwrap(host.windowsController).allWindowControllers
                XCTAssertEqual(roots.count, 2)
                for root in roots {
                    XCTAssertTrue(root.environment.graphicsDeviceContext === graphics)
                    XCTAssertTrue(root.environment.audioDeviceContext === audio)
                    let source = try XCTUnwrap(root.rootCommandsSource)
                    _AGGraph.withCurrent(source.graph) {
                        XCTAssertTrue(source.environment.value.graphicsDeviceContext === graphics)
                        XCTAssertTrue(source.environment.value.audioDeviceContext === audio)
                    }
                    var redraw = false
                    root.updateView(tick: 1,
                                    delta: 1,
                                    date: root.date.addingTimeInterval(1),
                                    contentSize: CGSize(width: 320, height: 240),
                                    redraw: &redraw) { _, _ in }
                }
                XCTAssertTrue(log.events.contains("viewInit"))
                XCTAssertTrue(log.events.contains("viewBody"))
                XCTAssertTrue(log.events.contains("sheetBody"))
                host.finalize(application: platform)
                host.finalize(application: platform)
                XCTAssertEqual(log.events.suffix(2), ["release", "will"])
                XCTAssertEqual(log.events.filter { $0 == "release" }.count, 1)
                XCTAssertEqual(log.events.filter { $0 == "will" }.count, 1)
                XCTAssertTrue(platform.exitCodes.isEmpty)
                assertRetired(host)
            }
        }
    }

    @MainActor
    func testDefaultAppCanLaunchWithoutAudioAndDoesNotRetryOnRead() throws {
        let host = AppMain<DefaultDeviceApp>()
        let platform = RenderDeviceLifetimeApplication()
        defer { host.finalize(application: platform) }
        var attempts = 0
        host.initialize(application: platform, makeGraphics: {
            GraphicsDeviceContext(device: LifetimeTestDevice(features: .colorAttachmentInput))
        }, makeAudio: {
            attempts += 1
            return nil
        })
        XCTAssertNotNil(sharedDevices.graphics)
        XCTAssertNil(sharedDevices.audio)
        let root = try XCTUnwrap(host.windowsController?.allWindowControllers.first)
        XCTAssertTrue(root.environment.graphicsDeviceContext === sharedDevices.graphics)
        XCTAssertNil(root.environment.audioDeviceContext)
        XCTAssertNil(EnvironmentValues().graphicsDeviceContext)
        XCTAssertNil(EnvironmentValues().audioDeviceContext)
        XCTAssertNil(sharedDevices.audio)
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(platform.exitCodes.isEmpty)
    }

    @MainActor
    func testFailureNeverPublishesNotificationsOrBuildsAScene() {
        for failure in StartupFailure.allCases {
            let log = DeviceLog()
            let platform = RenderDeviceLifetimeApplication()
            let observers = log.observeNotifications()
            defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }
            let supplied = SharedDeviceContexts(
                graphics: failure == .unsupported ? GraphicsDeviceContext(device: LifetimeTestDevice()) : nil
            )
            let host = AppMain(app: DeviceApp(log: log, supplied: supplied, failure: failure))
            var graphicsAttempts = 0
            var audioAttempts = 0
            host.initialize(application: platform, makeGraphics: {
                graphicsAttempts += 1
                guard failure != .noGraphics else { return nil }
                return GraphicsDeviceContext(device: LifetimeTestDevice(features: .colorAttachmentInput))
            }, makeAudio: {
                audioAttempts += 1
                return nil
            })
            assertRetired(host)
            host.finalize(application: platform)
            XCTAssertEqual(platform.exitCodes, [1])
            XCTAssertEqual(graphicsAttempts, failure == .noGraphics || failure == .callback ? 1 : 0)
            XCTAssertEqual(audioAttempts, failure == .callback ? 1 : 0)
            XCTAssertEqual(log.events, failure == .callback
                           ? ["provide", "initialize", "release"]
                           : ["provide"])
        }
    }

    @MainActor
    func testTerminationDuringInitializationUnwindsTheUpdatedAppWithoutStartingWindows() {
        let log = DeviceLog()
        let platform = RenderDeviceLifetimeApplication()
        let host = AppMain(app: DeviceApp(log: log))
        let observers = log.observeNotifications()
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }
        log.onInitialize = { [weak host] in
            host?.finalize(application: platform)
            XCTAssertNotNil(sharedDevices.graphics)
        }
        host.initialize(application: platform, makeGraphics: {
            GraphicsDeviceContext(device: LifetimeTestDevice(features: .colorAttachmentInput))
        }, makeAudio: { nil })
        assertRetired(host)
        XCTAssertEqual(log.events, ["provide", "initialize", "release"])
        XCTAssertTrue(platform.exitCodes.isEmpty)
    }

    @MainActor
    func testPlatformTerminationFinishesWindowUpdatesBeforeReleasingDevices() {
        let log = DeviceLog()
        let host = AppMain(app: DeviceApp(log: log))
        let platform = RenderDeviceLifetimeApplication()
        host.initialize(application: platform, makeGraphics: {
            GraphicsDeviceContext(device: LifetimeTestDevice(features: .colorAttachmentInput))
        }, makeAudio: { nil })
        let update = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            XCTAssertNotNil(sharedDevices.graphics)
            log.append("lastUpdate")
        }
        WindowContext.registerUpdateTask(update)
        host.finalize(application: platform)
        XCTAssertTrue(update.isCancelled)
        XCTAssertEqual(log.events.suffix(2), ["lastUpdate", "release"])
        assertRetired(host)
    }

    @MainActor
    func testFinalizationReleasesAppStoredDevicesWhileDelegateRemainsAlive() {
        let host = AppMain<OwningDeviceApp>()
        let platform = RenderDeviceLifetimeApplication()
        host.initialize(application: platform, makeGraphics: { nil }, makeAudio: { nil })
        weak let graphics = sharedDevices.graphics
        XCTAssertNotNil(graphics)
        host.finalize(application: platform)
        assertRetired(host)
        XCTAssertNil(graphics)
    }

    @MainActor
    private func assertRetired<A>(_ host: AppMain<A>) {
        XCTAssertNil(host.appGraph)
        XCTAssertNil(host.windowsController)
        XCTAssertNil(host.graphicsDeviceContext)
        XCTAssertNil(host.audioDeviceContext)
        XCTAssertNil(sharedDevices.graphics)
        XCTAssertNil(sharedDevices.audio)
    }
}

private enum StartupFailure: Error, CaseIterable {
    case provider, unsupported, noGraphics, callback
}

private final class DeviceLog: Sendable {
    private let storage = Mutex<[String]>([])
    @MainActor var onInitialize: (@MainActor () -> Void)? = nil

    var events: [String] { storage.withLock { $0 } }
    func append(_ event: String) { storage.withLock { $0.append(event) } }

    func observeNotifications() -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        return [
            center.addObserver(forName: VUI.appDidInitializeSharedDevicesNotification,
                               object: nil, queue: nil) { [self] _ in
                XCTAssertNotNil(VUI.sharedDevices.graphics)
                append("did")
            },
            center.addObserver(forName: VUI.appWillReleaseSharedDevicesNotification,
                               object: nil, queue: nil) { [self] _ in
                XCTAssertNotNil(VUI.sharedDevices.graphics)
                append("will")
            }
        ]
    }
}

private struct DeviceApp: VUI.App {
    var log = DeviceLog()
    var supplied = SharedDeviceContexts()
    var failure: StartupFailure?
    var initialized = false

    func provideSharedDevices() throws -> SharedDeviceContexts {
        XCTAssertNil(sharedDevices.graphics)
        log.append("provide")
        if failure == .provider { throw StartupFailure.provider }
        return supplied
    }

    @MainActor
    mutating func didInitializeSharedDevices(_ devices: SharedDeviceContexts) throws {
        XCTAssertTrue(devices.graphics === sharedDevices.graphics)
        XCTAssertTrue(devices.audio === sharedDevices.audio)
        initialized = true
        log.append("initialize")
        log.onInitialize?()
        if failure == .callback { throw StartupFailure.callback }
    }

    mutating func willReleaseSharedDevices() {
        XCTAssertTrue(initialized)
        XCTAssertNotNil(sharedDevices.graphics)
        initialized = false
        log.append("release")
    }

    var body: some VUI.Scene {
        let _ = XCTAssertTrue(initialized)
        let _ = log.append("body")
        WindowGroup { DeviceView(log: log) }
        Window("Other", id: "other") { EmptyView() }
    }
}

private struct DeviceView: View {
    @Environment(\.graphicsDeviceContext) private var graphics
    @Environment(\.audioDeviceContext) private var audio
    let log: DeviceLog

    init(log: DeviceLog) {
        self.log = log
        XCTAssertNotNil(sharedDevices.graphics)
        XCTAssertNil(graphics)
        XCTAssertNil(audio)
        log.append("viewInit")
    }

    var body: some View {
        let _ = XCTAssertTrue(graphics === sharedDevices.graphics)
        let _ = XCTAssertTrue(audio === sharedDevices.audio)
        let _ = log.append("viewBody")
        Color.clear.sheet(isPresented: .constant(true)) {
            DeviceSheet(log: log)
        }
    }
}

private struct DeviceSheet: View {
    @Environment(\.graphicsDeviceContext) private var graphics
    @Environment(\.audioDeviceContext) private var audio
    let log: DeviceLog

    var body: some View {
        let _ = XCTAssertTrue(graphics === sharedDevices.graphics)
        let _ = XCTAssertTrue(audio === sharedDevices.audio)
        let _ = log.append("sheetBody")
        Color.clear
    }
}

private struct DefaultDeviceApp: VUI.App {
    var body: some VUI.Scene {
        WindowGroup { EmptyView() }
    }
}

private struct OwningDeviceApp: VUI.App {
    let graphics = GraphicsDeviceContext(device: LifetimeTestDevice(features: .colorAttachmentInput))

    func provideSharedDevices() -> SharedDeviceContexts {
        .init(graphics: graphics)
    }

    var body: some VUI.Scene {
        WindowGroup { EmptyView() }
    }
}
