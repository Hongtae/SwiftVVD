import Foundation
import XCTest
@testable import VUI

final class GraphOwnershipLifetimeTests: XCTestCase {
    @MainActor
    func testFittingLayoutDoesNotRebuildMeasuredFallbackOnIdleUpdates() throws {
        final class Counter {
            var builds = 0
        }
        struct Fallback: View {
            let counter: Counter

            var body: some View {
                counter.builds += 1
                return Color.green.frame(height: 15)
            }
        }
        let counter = Counter()
        let content = VStack(spacing: 8) {
            Color.red.frame(height: 40)
            ViewThatFits(in: .vertical) {
                Color.blue.frame(height: 40)
                ScrollView { Fallback(counter: counter) }
            }
        }
        let controller = WindowController(
            content: content,
            scene: WindowKey(namespace: .app, sceneID: SceneID(Self.self))
        )
        var tick: UInt64 = 0
        func update(height: CGFloat, drawing: Bool) throws -> [CGFloat] {
            controller.updateFrame(tick: tick,
                                   delta: 1.0 / 60,
                                   date: controller.date.addingTimeInterval(1.0 / 60),
                                   contentSize: CGSize(width: 560, height: height),
                                   shouldDrawFrame: drawing) { _, _ in }
            tick += 1
            return try controller.viewGraph.data.withCurrent {
                let list = try XCTUnwrap(controller.viewGraph.rootDisplayList?.value)
                return list.items.map { $0.frame.height }
            }
        }
        // The stack measures the fallback for its minimum even though the
        // final proposal fits the first candidate.
        for height: CGFloat in [620, 87, 620] {
            let expected: [CGFloat] = [40, height == 87 ? 15 : 40]
            XCTAssertEqual(try update(height: height, drawing: true), expected)
            XCTAssertEqual(try update(height: height, drawing: false), expected)
            let builds = counter.builds
            XCTAssertGreaterThan(builds, 0)
            for _ in 0..<6 {
                XCTAssertEqual(try update(height: height, drawing: false), expected)
            }
            XCTAssertEqual(counter.builds, builds, "Height \(height)")
        }
    }

    @MainActor
    func testSwitchingFittingLayoutsReusesDisplayListRules() throws {
        for debug in [false, true] {
            let content = VStack(spacing: 8) {
                Color.red.frame(height: 40)
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 0) {
                        Color.blue.frame(height: 40)
                    }
                    VStack(spacing: 0) {
                        ForEach([1], id: \.self) { _ in
                            Color.green.frame(height: 15)
                        }
                    }
                }
            }
            .environment(\._debugLayout, debug)
            let controller = WindowController(
                content: content,
                scene: WindowKey(namespace: .app, sceneID: SceneID(Self.self))
            )
            let data = controller.viewGraph.data
            var liveAfterWarmup: [Int: Int] = [:]
            for tick in 0..<20 {
                let height = 87 + tick % 2
                let size = CGSize(width: 560, height: height)
                controller.updateFrame(tick: UInt64(tick),
                                       delta: 1.0 / 60,
                                       date: controller.date.addingTimeInterval(1.0 / 60),
                                       contentSize: size,
                                       shouldDrawFrame: true) { _, _ in }
                try data.withCurrent {
                    let list = try XCTUnwrap(controller.viewGraph.rootDisplayList?.value)
                    let selected: CGFloat = height == 87 ? 15 : 40
                    XCTAssertEqual(list.items.map { $0.frame.height }, [40, selected])
                    let borders = list.debugItems.compactMap { $0.record.bounds?.height }
                    XCTAssertEqual(borders.isEmpty, !debug)
                    if debug {
                        XCTAssertTrue(borders.contains(selected))
                        XCTAssertEqual(borders.last, 40 + 8 + selected)
                        XCTAssertEqual(borders.contains(15), selected == 15)
                    }
                    // Compare the same selection after both candidates have
                    // been built. The backing array may contain reusable slots.
                    if tick >= 2 {
                        let live = data.graph.slots.count - data.graph.freeList.count
                        if let baseline = liveAfterWarmup[height] {
                            XCTAssertEqual(live, baseline, "Tick \(tick), debug \(debug)")
                        } else {
                            liveAfterWarmup[height] = live
                        }
                    }
                }
            }
        }
    }

    func testMountedBindingTracksLocationChangesWithoutReplacingItsLocation() {
        let graph = _AGGraph()
        _AGGraph.withCurrent(graph) {
            let location = ImmediateTrackingLocation(1)
            let container = graph.makeInput(
                value: Binding<Int>(location: location)
            )
            var inputs = _GraphInputs(
                time: graph.makeInput(value: Time.zero),
                phase: graph.makeInput(value: _GraphInputs.Phase()),
                environment: graph.makeInput(value: EnvironmentValues()),
                transaction: graph.makeInput(value: Transaction())
            )
            let buffer = _DynamicPropertyBuffer(
                fields: .init(entries: [
                    .init(offset: 0, type: Binding<Int>.self)
                ]),
                container: _GraphValue(_attribute: container),
                inputs: &inputs
            )
            var evaluations = 0
            let resolved: Attribute<Int> = graph.makeRule {
                var binding = container.value
                buffer.applyContexts(to: &binding)
                evaluations += 1
                return binding.wrappedValue
            }

            XCTAssertEqual(resolved.value, 1)
            XCTAssertEqual(evaluations, 1)

            location.setValue(2, transaction: Transaction())
            graph.inbox.drain()

            XCTAssertEqual(resolved.value, 2)
            XCTAssertEqual(evaluations, 2)
            XCTAssertTrue(container.value.location === location)
        }
    }

    func testMountedStateOrBindingBufferDoesNotKeepItsHostOrGraphAlive() {
        weak var hostReference: TestViewRendererHost?
        weak var viewGraphReference: ViewGraph?
        weak var graphReference: _AGGraph?
        func mount() -> (_DynamicPropertyBuffer, StateOrBinding<Int>) {
            let host = TestViewRendererHost()
            let viewGraph = ViewGraph(rootViewType: EmptyView.self,
                content: EmptyView(), rendererHost: host)
            host.storage = viewGraph
            hostReference = host
            viewGraphReference = viewGraph
            graphReference = viewGraph.data.graph
            return viewGraph.data.withCurrent {
                let graph = viewGraph.data.graph
                var state = StateOrBinding(wrappedValue: 6)
                var inputs = _GraphInputs(
                    time: graph.makeInput(value: Time.zero),
                    phase: graph.makeInput(value: _GraphInputs.Phase()),
                    environment: graph.makeInput(value: EnvironmentValues()),
                    transaction: graph.makeInput(value: Transaction()))
                let buffer = _DynamicPropertyBuffer(
                    fields: .init(entries: [.init(offset: 0, type: StateOrBinding<Int>.self)]),
                    container: _GraphValue(_attribute: graph.makeInput(value: state)),
                    inputs: &inputs)
                buffer.applyContexts(to: &state)
                XCTAssertEqual(state.wrappedValue, 6)
                return (buffer, state)
            }
        }
        let mounted = mount()
        withExtendedLifetime(mounted) {
            XCTAssertNil(hostReference)
            XCTAssertNil(viewGraphReference)
            XCTAssertNil(graphReference)
            XCTAssertEqual(mounted.1.wrappedValue, 6)
        }
    }

    func testGraphReferenceRuleUpdatesWithoutKeepingItsGraphAlive() {
        weak var graphReference: _AGGraph?
        func evaluate() {
            let graph = _AGGraph()
            graphReference = graph
            _AGGraph.withCurrent(graph) {
                let graphID = ObjectIdentifier(graph)
                let input = graph.makeInput(value: 3)
                var evaluations = 0
                let output: Attribute<Int> = graph.makeRule { graphRef in
                    XCTAssertEqual(ObjectIdentifier(graphRef.graph), graphID)
                    evaluations += 1
                    return input.value * 2
                }

                XCTAssertEqual(evaluations, 0)
                XCTAssertEqual(output.value, 6)
                XCTAssertEqual(output.value, 6)
                XCTAssertEqual(evaluations, 1)

                input.setValue(7)
                XCTAssertEqual(output.value, 14)
                XCTAssertEqual(evaluations, 2)
            }
        }
        evaluate()
        XCTAssertNil(graphReference)
    }

    func testMountedStateBufferDoesNotKeepItsHostOrGraphAlive() {
        weak var hostReference: TestViewRendererHost?
        weak var viewGraphReference: ViewGraph?
        weak var graphReference: _AGGraph?
        func mount() -> (_DynamicPropertyBuffer, State<Int>) {
            let host = TestViewRendererHost()
            let viewGraph = ViewGraph(rootViewType: EmptyView.self, content: EmptyView(), rendererHost: host)
            host.storage = viewGraph
            hostReference = host
            viewGraphReference = viewGraph
            graphReference = viewGraph.data.graph
            return viewGraph.data.withCurrent {
                let graph = viewGraph.data.graph
                var state = State(wrappedValue: 6)
                var inputs = _GraphInputs(
                    time: graph.makeInput(value: Time.zero),
                    phase: graph.makeInput(value: _GraphInputs.Phase()),
                    environment: graph.makeInput(value: EnvironmentValues()),
                    transaction: graph.makeInput(value: Transaction()))
                let buffer = _DynamicPropertyBuffer(
                    fields: .init(entries: [.init(offset: 0, type: State<Int>.self)]),
                    container: _GraphValue(_attribute: graph.makeInput(value: state)),
                    inputs: &inputs)
                buffer.applyContexts(to: &state)
                XCTAssertNotNil(state._location)
                XCTAssertEqual(state.wrappedValue, 6)
                return (buffer, state)
            }
        }
        let mounted = mount()
        withExtendedLifetime(mounted) {
            XCTAssertNil(hostReference)
            XCTAssertNil(viewGraphReference)
            XCTAssertNil(graphReference)
            XCTAssertEqual(mounted.1.wrappedValue, 6)
        }
    }

    func testPreferenceReductionRulesDoNotKeepTheirGraphAlive() throws {
        for mode in 0..<3 {
            weak var graphReference: _AGGraph?
            func reduce() throws {
                let graph = _AGGraph()
                graphReference = graph
                try _AGGraph.withCurrent(graph) {
                    let first = graph.makeInput(value: ["first"])
                    let second = graph.makeInput(value: ["second"])
                    var firstOutput = PreferencesOutputs()
                    firstOutput.append(LifetimeKey.self, node: first.identifier)
                    var secondOutput = PreferencesOutputs()
                    secondOutput.append(LifetimeKey.self, node: second.identifier)
                    var keys = PreferenceKeys()
                    keys.add(LifetimeKey.self)
                    let inputs = PreferencesInputs(keys: keys, hostKeys: graph.makeInput(value: keys))
                    let result: PreferencesOutputs
                    switch mode {
                    case 0:
                        result = PreferencesOutputs.merge([firstOutput, secondOutput], in: graph)
                    case 1:
                        let firstPlaceholder = inputs.makeIndirectOutputs()
                        let secondPlaceholder = inputs.makeIndirectOutputs()
                        firstOutput.attachIndirectOutputs(to: firstPlaceholder)
                        secondOutput.attachIndirectOutputs(to: secondPlaceholder)
                        result = PreferencesOutputs.merge([firstPlaceholder, secondPlaceholder], in: graph)
                    default:
                        let placeholder = inputs.makeIndirectOutputs()
                        var concrete = firstOutput
                        concrete.append(LifetimeKey.self, node: second.identifier)
                        concrete.attachIndirectOutputs(to: placeholder)
                        result = placeholder
                    }
                    let node = try XCTUnwrap(result.value(for: LifetimeKey.self))
                    XCTAssertEqual(Attribute<[String]>(node).value, ["first", "second"])
                }
            }
            try reduce()
            XCTAssertNil(graphReference, "reduction mode \(mode)")
        }
    }
}

private final class ImmediateTrackingLocation<Value>:
    AnyLocation<Value>,
    @unchecked Sendable
{
    private var storedValue: Value

    init(_ value: Value) {
        storedValue = value
        super.init()
    }

    override func getValue() -> Value {
        storedValue
    }

    override func update() -> (Value, Bool) {
        (storedValue, true)
    }

    override func setValue(_ value: Value, transaction: Transaction) {
        storedValue = value
        notifyChange()
    }
}

private struct LifetimeKey: PreferenceKey {
    static var defaultValue: [String] { ["default"] }
    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value += nextValue()
    }
}
