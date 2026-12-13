import XCTest
@testable import VVD
@testable import VUI

final class SheetPresentationStateTests: XCTestCase {
    @MainActor
    func testProgrammaticDismissalCanMutateStateWithoutRewritingTheBinding() throws {
        for useItem in [false, true] {
            var present: ((Bool) -> Void)?
            var result: Binding<Int>?
            var writes = 0
            let view = DismissalContent(
                useItem: useItem,
                capture: {
                    present = $0
                    result = $1
                },
                didWrite: { writes += 1 }
            )
            let controller = WindowController(
                content: view,
                scene: WindowKey(namespace: .app, sceneID: SceneID(DismissalContent.self))
            )
            let graph = controller.viewGraph
            graph.updateOutputs(at: Time(seconds: 0))
            let show = try XCTUnwrap(present)
            show(true)
            graph.updateOutputs(at: Time(seconds: 1))
            show(false)
            graph.updateOutputs(at: Time(seconds: 2))
            graph.updateOutputs(at: Time(seconds: 3))
            XCTAssertEqual(writes, 0)
            XCTAssertEqual(result?.wrappedValue, 1)
        }
    }

    func testStateDrivenSheetPresentationEnqueuesModalAfterBindingSet() async throws {
        try await runStateDrivenSheetPresentationEnqueuesModalAfterBindingSet()
    }

    func testStateDrivenSheetPresentationSurvivesInactiveSiblingSheetBranch() async throws {
        try await runStateDrivenSheetPresentationSurvivesInactiveSiblingSheetBranch()
    }

    func testStateDrivenSheetPresentationSurvivesInactiveRootChainedSheet() async throws {
        try await runStateDrivenSheetPresentationSurvivesInactiveRootChainedSheet()
    }
}

@MainActor
private func runStateDrivenSheetPresentationEnqueuesModalAfterBindingSet() throws {
    var capturedBinding: Binding<Bool>?
    let view = StateDrivenSheetProbe { binding in
        capturedBinding = binding
    }
    let controller = WindowController(
        content: view,
        scene: WindowKey(namespace: .app, sceneID: SceneID(StateDrivenSheetProbe.self))
    )
    let fakeWindow = try XCTUnwrap(
        TestWindow(name: "test", style: [], delegate: nil, data: [:])
    )

    XCTAssertTrue(controller.shouldClose(window: fakeWindow))
    controller.viewGraph.updateOutputs(at: Time(seconds: 0))
    capturedBinding?.wrappedValue = true
    controller.viewGraph.updateOutputs(at: Time(seconds: 1))

    XCTAssertFalse(controller.shouldClose(window: fakeWindow))
}

@MainActor
private func runStateDrivenSheetPresentationSurvivesInactiveSiblingSheetBranch() throws {
    var capturedFirstBinding: Binding<Bool>?
    var capturedSecondBinding: Binding<Bool>?
    let view = TwoSheetProbe { first, second in
        capturedFirstBinding = first
        capturedSecondBinding = second
    }
    let controller = WindowController(
        content: view,
        scene: WindowKey(namespace: .app, sceneID: SceneID(TwoSheetProbe.self))
    )
    let fakeWindow = try XCTUnwrap(
        TestWindow(name: "test", style: [], delegate: nil, data: [:])
    )

    XCTAssertTrue(controller.shouldClose(window: fakeWindow))
    controller.viewGraph.updateOutputs(at: Time(seconds: 0))
    capturedFirstBinding?.wrappedValue = true
    XCTAssertEqual(capturedSecondBinding?.wrappedValue, false)
    controller.viewGraph.updateOutputs(at: Time(seconds: 1))

    XCTAssertFalse(controller.shouldClose(window: fakeWindow))
}

@MainActor
private func runStateDrivenSheetPresentationSurvivesInactiveRootChainedSheet() throws {
    var capturedFirstBinding: Binding<Bool>?
    var capturedSecondBinding: Binding<Bool>?
    let view = RootChainedTwoSheetProbe { first, second in
        capturedFirstBinding = first
        capturedSecondBinding = second
    }
    let controller = WindowController(
        content: view,
        scene: WindowKey(
            namespace: .app,
            sceneID: SceneID(RootChainedTwoSheetProbe.self)
        )
    )
    let fakeWindow = try XCTUnwrap(
        TestWindow(name: "test", style: [], delegate: nil, data: [:])
    )

    XCTAssertTrue(controller.shouldClose(window: fakeWindow))
    controller.viewGraph.updateOutputs(at: Time(seconds: 0))
    capturedFirstBinding?.wrappedValue = true
    XCTAssertEqual(capturedSecondBinding?.wrappedValue, false)
    controller.viewGraph.updateOutputs(at: Time(seconds: 1))

    XCTAssertFalse(controller.shouldClose(window: fakeWindow))
}

private struct DismissalContent: View {
    struct Item: Identifiable {
        let id = 1
    }

    let useItem: Bool
    let capture: (@escaping (Bool) -> Void, Binding<Int>) -> Void
    let didWrite: () -> Void
    @State private var presented = false
    @State private var item: Item?
    @State private var result = 0

    private func observe<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: {
            didWrite()
            binding.wrappedValue = $0
        })
    }

    private func didDismiss() {
        XCTAssertFalse(GraphHost.isUpdating)
        result += 1
    }

    var body: some View {
        let _ = capture({ show in
            if useItem { item = show ? Item() : nil }
            else { presented = show }
        }, $result)
        if useItem {
            EmptyView().sheet(item: observe($item), onDismiss: didDismiss) { _ in
                Text("Item")
            }
        } else {
            EmptyView().sheet(isPresented: observe($presented), onDismiss: didDismiss) {
                Text("Boolean")
            }
        }
    }
}

private struct StateDrivenSheetProbe: View {
    var capture: (Binding<Bool>) -> Void
    @State private var isPresented = false

    var body: some View {
        let _ = capture($isPresented)
        EmptyView()
            .sheet(isPresented: $isPresented) {
                Text("Sheet")
            }
    }
}

private struct TwoSheetProbe: View {
    var capture: (Binding<Bool>, Binding<Bool>) -> Void
    @State private var firstPresented = false
    @State private var secondPresented = false

    var body: some View {
        let _ = capture($firstPresented, $secondPresented)
        VStack {
            Text("First Host")
                .sheet(isPresented: $firstPresented) {
                    Text("First")
                }
            Text("Second Host")
                .sheet(isPresented: $secondPresented) {
                    Text("Second")
                }
        }
    }
}

private struct RootChainedTwoSheetProbe: View {
    var capture: (Binding<Bool>, Binding<Bool>) -> Void
    @State private var firstPresented = false
    @State private var secondPresented = false

    var body: some View {
        let _ = capture($firstPresented, $secondPresented)
        EmptyView()
            .sheet(isPresented: $firstPresented) {
                Text("First")
            }
            .sheet(isPresented: $secondPresented) {
                Text("Second")
            }
    }
}

@MainActor
private final class TestWindow: VVD.Window {
    var activated: Bool = false
    var visible: Bool = false
    var contentBounds: CGRect = .zero
    var windowFrame: CGRect = .zero
    var contentScaleFactor: CGFloat = 1
    var resolution: CGSize = .zero
    var origin: CGPoint = .zero
    var contentSize: CGSize = .zero
    var title: String
    weak var delegate: WindowDelegate?
    var screen: (any VVD.Screen)? { nil }
    var isValid: Bool { true }
    var platformHandle: OpaquePointer? { nil }
    var eventObservers = WindowEventObserverContainer()

    required init?(name: String, style: WindowStyle, delegate: WindowDelegate?, data: [String: Any]) {
        self.title = name
        self.delegate = delegate
    }

    func show() {}
    func hide() {}
    func activate() {}
    func minimize() {}
    func requestToClose() -> Bool { true }
    func close() {}
    func convertPointToScreen(_ point: CGPoint) -> CGPoint { point }
    func convertPointFromScreen(_ point: CGPoint) -> CGPoint { point }
}
