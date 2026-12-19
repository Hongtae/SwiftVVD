import Foundation
import XCTest
@testable import VEditor
@testable import VUI
import VVD

final class EditorWindowTests: XCTestCase {
    func testFirstWorkspaceFrameOnUpdateWorker() async {
        let previous = appContext
        appContext = EditorWindowAppContext()
        defer { appContext = previous }

        var environment = EnvironmentValues()
        environment.defaultFontRenderingMode = .vector()
        let controller = WindowController(
            content: ContentView(),
            environment: environment,
            scene: WindowKey(namespace: .app, sceneID: SceneID(ContentView.self))
        )
        controller.baseConfiguration.drawEveryFrames = false

        // The first read of the lazy panes can measure text while the
        // workspace's split layouts and graph updates are still on the stack.
        let drawings = await Task.detached {
            var drawings = 0
            controller.updateFrame(tick: 0,
                                   delta: 1 / 60,
                                   date: controller.date,
                                   contentSize: CGSize(width: 1280, height: 800),
                                   shouldDrawFrame: true) { request, _ in
                if case .drawing = request { drawings += 1 }
            }
            return drawings
        }.value
        XCTAssertEqual(drawings, 1)
    }
}

private final class EditorWindowAppContext: AppContext {
    let graphicsDeviceContext: GraphicsDeviceContext? = nil
    let audioDeviceContext: AudioDeviceContext? = nil
    var appWindowsController: AppWindowsController? { nil }
    private var resources: [URL: any DataProtocol] = [:]

    func resourceData(forURL url: URL) -> (any DataProtocol)? {
        resources[url]
    }

    func setResource(data: (any DataProtocol)?, forURL url: URL) {
        resources[url] = data
    }
}
