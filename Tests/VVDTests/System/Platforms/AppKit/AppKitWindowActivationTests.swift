#if os(macOS)
import AppKit
import XCTest
@testable import VVD

final class AppKitWindowActivationTests: XCTestCase {
    @MainActor
    func testActivatingPopupShowsItWithoutTakingKeyFocus() throws {
        try checkActivation(style: [.popupWindow])
    }

    @MainActor
    func testActivatingTitledWindowReportsActualKeyState() throws {
        try checkActivation(style: [.title])
    }

    @MainActor
    private func checkActivation(style: WindowStyle) throws {
        _ = NSApplication.shared
        let window = try XCTUnwrap(
            makeWindow(name: "AppKitWindowActivationTests",
                       style: style,
                       delegate: nil) as? AppKitWindow
        )
        defer { window.close() }
        let native = try XCTUnwrap(window.view?.window)
        let observer = NSObject()
        var events: [WindowEventType] = []
        window.addEventObserver(observer) { (event: WindowEvent) in
            guard event.type == .shown || event.type == .activated else { return }
            events.append(event.type)
            XCTAssertEqual(event.window?.activated, native.isKeyWindow)
            XCTAssertEqual(event.window?.visible, native.isVisible)
        }
        defer { window.removeEventObserver(observer) }

        window.activate()

        XCTAssertTrue(native.isVisible)
        if style.contains(.popupWindow) {
            XCTAssertFalse(native.isKeyWindow)
        }
        // A background application's titled window can be ordered front
        // without becoming key. Only AppKit can confirm the transition.
        XCTAssertEqual(events, native.isKeyWindow ? [.activated] : [.shown])
        XCTAssertEqual(window.activated, native.isKeyWindow)
        XCTAssertEqual(window.visible, native.isVisible)
    }
}
#endif
