import XCTest
@testable import VUI

private struct PrimitiveOnlyProbe: PrimitiveView {
    typealias Body = Never

    static func _makeView(
        view: _GraphValue<Self>,
        inputs: _ViewInputs
    ) -> _ViewOutputs {
        _ViewOutputs()
    }
}

private struct UnaryBodyProbe: View, UnaryView {
    var body: EmptyView { EmptyView() }
}

private enum UnaryChildKey: PreferenceKey {
    static var defaultValue: Int { 0 }

    static func reduce(value: inout Int, nextValue: () -> Int) {
        value = nextValue()
    }
}

private struct UnaryStoredInput: GraphInput {
    static var defaultValue: Int { 0 }
}

private struct UnaryIncomingInput: GraphInput {
    static var defaultValue: Int { 0 }
}

private struct UnaryOverrideInput: GraphInput {
    static var defaultValue: Int { 0 }
}

private struct ModifiedInputProbe: PrimitiveViewModifier {
    typealias Body = Never

    var observe: (_ViewInputs) -> Void

    static func _makeView(
        modifier: _GraphValue<Self>,
        inputs: _ViewInputs,
        body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
    ) -> _ViewOutputs {
        modifier._attribute.value.observe(inputs)
        return body(_Graph(), inputs)
    }
}

private struct ModifiedInputPassthroughElements: _ViewList_Elements {
    var count: Int { 1 }

    func makeElements(
        from: inout Int,
        inputs: _ViewInputs,
        indirectMap: IndirectAttributeMap?,
        body: (
            _ViewInputs,
            @escaping (_ViewInputs) -> _ViewOutputs
        ) -> (_ViewOutputs?, Bool)
    ) -> (_ViewOutputs?, Bool) {
        guard from == 0 else {
            from -= 1
            return (nil, true)
        }
        return body(inputs) { _ in _ViewOutputs() }
    }

    func tryToReuseElement(
        at index: Int,
        by other: any _ViewList_Elements,
        at otherIndex: Int,
        indirectMap: IndirectAttributeMap,
        testOnly: Bool
    ) -> Bool {
        false
    }
}

private func makeViewListCountInputs(graph: _AGGraph) -> _ViewListCountInputs {
    _ViewListCountInputs(
        base: _GraphInputs(
            time: graph.makeInput(value: Time(seconds: 0)),
            phase: graph.makeInput(value: _GraphInputs.Phase()),
            environment: graph.makeInput(value: EnvironmentValues()),
            transaction: graph.makeInput(value: Transaction())
        )
    )
}

private func makeViewInputs(graph: _AGGraph) -> _ViewInputs {
    let environment = graph.makeInput(value: EnvironmentValues())
    let base = _GraphInputs(
        time: graph.makeInput(value: Time(seconds: 0)),
        phase: graph.makeInput(value: _GraphInputs.Phase()),
        environment: environment,
        transaction: graph.makeInput(value: Transaction())
    )
    return _ViewInputs(
        base: base,
        customInputs: PropertyList(),
        preferences: PreferencesInputs(
            keys: PreferenceKeys(),
            hostKeys: graph.makeInput(value: PreferenceKeys())
        ),
        transform: graph.makeInput(value: ViewTransform()),
        position: graph.makeInput(value: CGPoint.zero),
        containerPosition: graph.makeInput(value: CGPoint.zero),
        size: graph.makeInput(value: ViewSize(.zero)),
        safeAreaInsets: OptionalAttribute(),
        containerSize: OptionalAttribute(),
        stackOrientation: nil
    )
}

private func isPrimitiveView(_ type: Any.Type) -> Bool {
    type is any PrimitiveView.Type
}

private func isUnaryView(_ type: Any.Type) -> Bool {
    type is any UnaryView.Type
}

final class PrimitiveViewTests: XCTestCase {
    func testPrimitiveAndUnaryRolesRemainIndependent() {
        XCTAssertTrue(isPrimitiveView(PrimitiveOnlyProbe.self))
        XCTAssertFalse(isUnaryView(PrimitiveOnlyProbe.self))
        XCTAssertFalse(isPrimitiveView(UnaryBodyProbe.self))
        XCTAssertTrue(isUnaryView(UnaryBodyProbe.self))

        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)
        ref.withCurrent {
            let inputs = makeViewListCountInputs(graph: graph)
            XCTAssertNil(PrimitiveOnlyProbe._viewListCount(inputs: inputs))
            XCTAssertEqual(UnaryBodyProbe._viewListCount(inputs: inputs), 1)
        }
    }

    func testTextAndImageKeepTheirSpecializedSingleItemCounts() {
        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)
        ref.withCurrent {
            let inputs = makeViewListCountInputs(graph: graph)
            XCTAssertEqual(Text._viewListCount(inputs: inputs), 1)
            XCTAssertEqual(Image._viewListCount(inputs: inputs), 1)
        }
    }

    func testConditionalContentReturnsOnlyMatchingKnownBranchCounts() {
        typealias Matching = _ConditionalContent<Text, Image>
        typealias Mismatching = _ConditionalContent<
            Text,
            TupleView<(Text, Text)>
        >
        typealias Unknown = _ConditionalContent<Text, Button<Text>>

        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)
        ref.withCurrent {
            let inputs = makeViewListCountInputs(graph: graph)
            XCTAssertEqual(Matching._viewListCount(inputs: inputs), 1)
            XCTAssertNil(Mismatching._viewListCount(inputs: inputs))
            XCTAssertNil(Unknown._viewListCount(inputs: inputs))
        }
    }

    func testUnaryListHelpersKeepGeneratorSpecializations() throws {
        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)
        try ref.withCurrent {
            let viewInputs = makeViewInputs(graph: graph)
            let listInputs = viewInputs.listInputs
            let source = graph.makeInput(value: EmptyView())

            let typedOutputs = _ViewListOutputs.unaryViewList(
                view: _GraphValue(_attribute: source),
                inputs: listInputs
            )
            guard case .staticList(let typedList) = typedOutputs.views,
                  case .unaryElements(let typedElements) = typedList else {
                return XCTFail("Expected typed unary static-list storage.")
            }
            let typed = try XCTUnwrap(
                typedElements as? UnaryElements<TypedUnaryViewGenerator>
            )
            XCTAssertEqual(
                Mirror(reflecting: typed).children.compactMap(\.label),
                ["body", "baseInputs"]
            )
            XCTAssertEqual(
                typed.body.view.identifier,
                source.identifier.rawValue
            )
            XCTAssertEqual(
                ObjectIdentifier(typed.body.viewType),
                ObjectIdentifier(EmptyView.self)
            )

            let bodyOutputs = _ViewListOutputs.unaryViewList(
                viewType: UnaryBodyProbe.self,
                inputs: listInputs
            ) { _ in
                _ViewOutputs()
            }
            guard case .staticList(let bodyList) = bodyOutputs.views,
                  case .unaryElements(let bodyElements) = bodyList else {
                return XCTFail("Expected body unary static-list storage.")
            }
            let body = try XCTUnwrap(
                bodyElements as? UnaryElements<BodyUnaryViewGenerator>
            )
            XCTAssertEqual(
                Mirror(reflecting: body).children.compactMap(\.label),
                ["body", "baseInputs"]
            )
            XCTAssertEqual(
                ObjectIdentifier(body.body.viewType),
                ObjectIdentifier(UnaryBodyProbe.self)
            )
        }
    }

    func testViewListPlaceholderMaterializesOnceOnFirstOutputRead() throws {
        let graph = _AGGraph()
        try _AGGraph.withCurrent(graph) {
            let parent = AGSubgraph()
            try AGSubgraph.withCurrent(parent) {
                var inputs = makeViewInputs(graph: graph)
                inputs.requestsLayoutComputer = true
                inputs.preferences.keys.add(UnaryChildKey.self)
                let size = CGSize(width: 32, height: 16)
                let layout = graph.makeInput(value: LayoutComputer.fixed(size))
                let value = graph.makeInput(value: 7)
                var calls = 0
                let generator = BodyUnaryViewGenerator(body: { _ in
                    calls += 1
                    var result = _ViewOutputs(layoutComputer: OptionalAttribute(layout))
                    result.preferences.append(UnaryChildKey.self, node: value.identifier)
                    return result
                }, viewType: UnaryBodyProbe.self)
                let elements = UnaryElements(body: generator, baseInputs: inputs.base)
                let item = _ViewList_View(elements: _ViewList_SubgraphElements(base: elements),
                                          id: _ViewList_ID(),
                                          index: 0,
                                          count: 1,
                                          contentSubgraph: nil)
                let view = _GraphValue(_attribute: graph.makeInput(value: item))

                // A fitting pass may discard a candidate before any output is read.
                graph.withGraphUpdateCounterIfNeeded {
                    let candidate = AGSubgraph()
                    AGSubgraph.withCurrent(candidate) {
                        _ = _ViewList_View._makeView(view: view, inputs: inputs)
                    }
                    candidate.invalidate()
                }
                XCTAssertEqual(calls, 0)

                for layoutFirst in [true, false] {
                    calls = 0
                    let outputs = _ViewList_View._makeView(view: view, inputs: inputs)
                    let computer = try XCTUnwrap(outputs._layoutComputer.attribute)
                    let key = try XCTUnwrap(outputs.preferences.value(for: UnaryChildKey.self))
                    let owner = try XCTUnwrap(computer.identifier.indirectDependency)
                    XCTAssertEqual(key.indirectDependency, owner)
                    XCTAssertNil(graph.indirectTarget(computer.identifier))
                    XCTAssertNil(graph.indirectTarget(key))
                    XCTAssertEqual(calls, 0)

                    if layoutFirst {
                        _ = computer.value
                    } else {
                        _ = Attribute<Int>(key).value
                    }
                    XCTAssertEqual(calls, 1)
                    XCTAssertEqual(graph.indirectTarget(computer.identifier), layout.identifier)
                    XCTAssertEqual(graph.indirectTarget(key), value.identifier)
                    XCTAssertEqual(computer.value.sizeThatFits(.unspecified), size)
                    XCTAssertEqual(Attribute<Int>(key).value, 7)
                    XCTAssertEqual(calls, 1)
                }
            }
        }
    }

    func testBodyUnaryElementsMergeStoredAndIncomingInputs() {
        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)
        ref.withCurrent {
            var listInputs = makeViewInputs(graph: graph).listInputs
            listInputs.base[UnaryStoredInput.self] = 11
            listInputs.base[UnaryOverrideInput.self] = 31
            let storedCache = ObjectIdentifier(listInputs.base.cachedEnvironment)

            var observedStored = 0
            var observedIncoming = 0
            var observedOverride = 0
            var observedCache: ObjectIdentifier?
            let outputs = _ViewListOutputs.unaryViewList(
                viewType: UnaryBodyProbe.self,
                inputs: listInputs
            ) { inputs in
                observedStored = inputs.base[UnaryStoredInput.self]
                observedIncoming = inputs.base[UnaryIncomingInput.self]
                observedOverride = inputs.base[UnaryOverrideInput.self]
                observedCache = ObjectIdentifier(inputs.base.cachedEnvironment)
                return _ViewOutputs()
            }
            guard case .staticList(let list) = outputs.views,
                  case .unaryElements(let elements) = list else {
                return XCTFail("Expected unary static-list storage.")
            }

            var incomingInputs = makeViewInputs(graph: graph)
            incomingInputs.base = listInputs.base
            incomingInputs.copyCaches()
            incomingInputs.base[UnaryIncomingInput.self] = 22
            incomingInputs.base[UnaryOverrideInput.self] = 32
            let incomingCache = ObjectIdentifier(incomingInputs.base.cachedEnvironment)
            XCTAssertNotEqual(incomingCache, storedCache)
            XCTAssertNotNil(
                elements.makeOneElement(
                    at: 0,
                    inputs: incomingInputs
                ) { inputs, makeView in
                    makeView(inputs)
                }
            )
            XCTAssertEqual(observedStored, 11)
            XCTAssertEqual(observedIncoming, 22)
            XCTAssertEqual(observedOverride, 32)
            XCTAssertEqual(observedCache, incomingCache)
            XCTAssertNotEqual(observedCache, storedCache)

            var from = 2
            let skipped = elements.makeElements(
                from: &from,
                inputs: incomingInputs,
                indirectMap: nil
            ) { _, _ in
                XCTFail("Skipped unary elements must not materialize a view.")
                return (nil, false)
            }
            XCTAssertNil(skipped.0)
            XCTAssertTrue(skipped.1)
            XCTAssertEqual(from, 1)
        }
    }

    func testModifiedElementsKeepsIncomingInputsAsMergeReceiver() {
        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)
        ref.withCurrent {
            var storedInputs = makeViewInputs(graph: graph)
            storedInputs.base[UnaryStoredInput.self] = 11
            storedInputs.base[UnaryOverrideInput.self] = 31
            let storedCache = ObjectIdentifier(
                storedInputs.base.cachedEnvironment
            )

            var observedStored = 0
            var observedIncoming = 0
            var observedOverride = 0
            var observedCache: ObjectIdentifier?
            let modifier = graph.makeInput(
                value: ModifiedInputProbe { inputs in
                    observedStored = inputs.base[UnaryStoredInput.self]
                    observedIncoming = inputs.base[UnaryIncomingInput.self]
                    observedOverride = inputs.base[UnaryOverrideInput.self]
                    observedCache = ObjectIdentifier(
                        inputs.base.cachedEnvironment
                    )
                }
            )
            let elements = ModifiedElements.make(
                base: ModifiedInputPassthroughElements(),
                modifier: _GraphValue(_attribute: modifier),
                inputs: storedInputs.base
            )

            var incomingInputs = storedInputs
            incomingInputs.copyCaches()
            incomingInputs.base[UnaryIncomingInput.self] = 22
            incomingInputs.base[UnaryOverrideInput.self] = 32
            let incomingCache = ObjectIdentifier(
                incomingInputs.base.cachedEnvironment
            )
            XCTAssertNotEqual(incomingCache, storedCache)

            var from = 0
            let result = elements.makeElements(
                from: &from,
                inputs: incomingInputs,
                indirectMap: nil
            ) { inputs, makeView in
                (makeView(inputs), true)
            }
            XCTAssertNotNil(result.0)
            XCTAssertTrue(result.1)
            XCTAssertEqual(observedStored, 11)
            XCTAssertEqual(observedIncoming, 22)
            XCTAssertEqual(observedOverride, 32)
            XCTAssertEqual(observedCache, incomingCache)
            XCTAssertNotEqual(observedCache, storedCache)
        }
    }
}
