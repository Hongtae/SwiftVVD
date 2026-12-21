import XCTest
import VVD
@testable import VUI

final class AppTerminationTests: XCTestCase {
    @MainActor
    func testQuitChecksTheCurrentHostAndHonorsItsDecision() async {
        let previous = appContext
        defer { appContext = previous }

        let host = QuitPolicyHost()
        appContext = host
        host.policy = { false }
        let denied = await QuitApp.requestQuit()
        XCTAssertFalse(denied)
        XCTAssertTrue(host.requests.isEmpty)

        let replacement = QuitPolicyHost()
        host.policy = {
            await Task.yield()
            appContext = replacement
            return true
        }
        let stale = await QuitApp.requestQuit()
        XCTAssertFalse(stale)
        XCTAssertTrue(host.requests.isEmpty)
        XCTAssertTrue(replacement.requests.isEmpty)

        replacement.result = false
        let refused = await QuitApp.requestQuit()
        XCTAssertFalse(refused)
        replacement.result = true
        let accepted = await QuitApp.requestQuit()
        XCTAssertTrue(accepted)
        XCTAssertEqual(replacement.requests, [false, false])
    }

    @MainActor
    func testExplicitQuitDrainsWindowTasksAndTerminatesOnce() async {
        let previous = appContext
        let host = AppMain<QuitApp>()
        let platform = RenderDeviceLifetimeApplication()
        appContext = host
        defer {
            host.finalize(application: platform)
            appContext = previous
        }

        let early = await QuitApp.requestQuit()
        XCTAssertFalse(early)
        host.terminateAfterLastWindowClosed = false
        host.initialize(application: platform, makeGraphics: {
            GraphicsDeviceContext(device: LifetimeTestDevice(features: .colorAttachmentInput))
        }, makeAudio: { nil })

        let update = Task { @MainActor in
            while !Task.isCancelled { await Task.yield() }
            await Task.yield()
            XCTAssertTrue(platform.exitCodes.isEmpty)
        }
        WindowContext.registerUpdateTask(update)
        host.checkWindowStates()
        let accepted = await QuitApp.requestQuit()
        XCTAssertTrue(accepted)
        let duplicate = await QuitApp.requestQuit()
        XCTAssertFalse(duplicate)
        host.terminateAfterLastWindowClosed = true
        host.checkWindowStates()

        let deadline = ContinuousClock.now + .seconds(2)
        while platform.exitCodes.isEmpty && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertTrue(update.isCancelled)
        XCTAssertEqual(platform.exitCodes, [0])
        host.finalize(application: platform)
        let late = await QuitApp.requestQuit()
        XCTAssertFalse(late)
        XCTAssertEqual(platform.exitCodes, [0])
    }
}

private struct QuitApp: VUI.App {
    var body: some VUI.Scene { _EmptyScene() }
}

private final class QuitPolicyHost: AppMain<QuitApp> {
    @MainActor var policy: @MainActor () async -> Bool = { true }
    @MainActor var result = true
    @MainActor var requests: [Bool] = []

    @MainActor
    override func canQuit() async -> Bool {
        await policy()
    }

    @MainActor
    override func requestQuit(force: Bool) async -> Bool {
        requests.append(force)
        return result
    }
}
