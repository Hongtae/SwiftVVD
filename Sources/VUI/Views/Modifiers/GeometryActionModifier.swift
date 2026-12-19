//
//  File: GeometryActionModifier.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Observation
import VVD

extension View {
    @preconcurrency nonisolated public func onGeometryChange<T: Equatable & Sendable>(
        for type: T.Type,
        of transform: @escaping @Sendable (GeometryProxy) -> T,
        action: @escaping (_ newValue: T) -> Void
    ) -> some View {
        modifier(_GeometryActionModifier(value: transform, action: action))
    }

    @preconcurrency nonisolated public func onGeometryChange<T: Equatable & Sendable>(
        for type: T.Type,
        of transform: @escaping @Sendable (GeometryProxy) -> T,
        action: @escaping (_ oldValue: T, _ newValue: T) -> Void
    ) -> some View {
        modifier(_GeometryActionModifier2(value: transform, action: action))
    }
}

@preconcurrency public struct _GeometryActionModifier<Value: Equatable & Sendable>: ViewModifier, ~Sendable {
    public typealias Body = Never
    public var value: @Sendable (GeometryProxy) -> Value
    public var action: (Value) -> Void

    public init(value: @escaping @Sendable (GeometryProxy) -> Value,
                action: @escaping (Value) -> Void) {
        self.value = value
        self.action = action
    }

    public static func _makeView(
        modifier: _GraphValue<Self>,
        inputs: _ViewInputs,
        body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
    ) -> _ViewOutputs {
        GeometryActionBinder(provider: modifier._attribute, inputs: inputs).install()
        return body(_Graph(), inputs)
    }
}

@preconcurrency public struct _GeometryActionModifier2<Value: Equatable & Sendable>: ViewModifier, ~Sendable {
    public typealias Body = Never
    private var _value: @Sendable (GeometryProxy) -> Value
    public var value: @Sendable (GeometryProxy) -> Value {
        get { _value }
        set { _value = newValue }
    }
    public var action: (Value, Value) -> Void

    public init(value: @escaping @Sendable (GeometryProxy) -> Value,
                action: @escaping (Value, Value) -> Void) {
        self._value = value
        self.action = action
    }

    public static func _makeView(
        modifier: _GraphValue<Self>,
        inputs: _ViewInputs,
        body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
    ) -> _ViewOutputs {
        GeometryActionBinder(provider: modifier._attribute, inputs: inputs).install()
        return body(_Graph(), inputs)
    }
}

protocol GeometryActionProvider {
    associatedtype Value: Equatable

    func value(geometry: GeometryProxy) -> Value
    func action(oldValue: Value, newValue: Value)
}

extension _GeometryActionModifier: GeometryActionProvider, PrimitiveViewModifier, UnaryViewModifier {
    func value(geometry: GeometryProxy) -> Value { value(geometry) }

    func action(oldValue: Value, newValue: Value) { action(newValue) }
}

extension _GeometryActionModifier2: GeometryActionProvider, PrimitiveViewModifier, UnaryViewModifier {
    func value(geometry: GeometryProxy) -> Value { value(geometry) }

    func action(oldValue: Value, newValue: Value) { action(oldValue, newValue) }
}

struct GeometryInputs {
    let _size: Attribute<ViewSize>
    let _environment: Attribute<EnvironmentValues>
    let _transform: Attribute<ViewTransform>
    let _position: Attribute<CGPoint>
    let _safeAreaInsets: OptionalAttribute<SafeAreaInsets>

    init(_ inputs: _ViewInputs) {
        _size = inputs.size
        _environment = inputs.base.cachedEnvironment.value.environment
        _transform = inputs.transform
        _position = inputs.position
        _safeAreaInsets = inputs.safeAreaInsets
    }
}

struct GeometryActionBinder<Provider: GeometryActionProvider>: StatefulRule, AsyncAttribute {
    typealias Value = Void

    let _provider: Attribute<Provider>
    let _phase: Attribute<_GraphInputs.Phase>
    let geometry: GeometryInputs
    var cycleDetector: ValueCycleDetector<Provider.Value>
    var lastResetSeed: UInt32 = 0
    var proxySeed: UInt32 = 0
    var lastValue: Provider.Value?

    init(provider: Attribute<Provider>, inputs: _ViewInputs) {
        _provider = provider
        _phase = inputs.base.phase
        geometry = GeometryInputs(inputs)
        cycleDetector = ValueCycleDetector()
    }

    func install() {
        guard let graph = _AGGraph.current else {
            fatalError("Geometry actions require a current graph.")
        }
        let binder = graph.makeStatefulRule(self)
        binder.flags = .transactional
    }

    mutating func reset(seed: UInt32) {
        lastResetSeed = seed
        lastValue = nil
        cycleDetector.reset()
    }

    mutating func updateValue() {
        let seed = _phase.value.resetSeed
        if seed != lastResetSeed {
            reset(seed: seed)
        }
        proxySeed &+= 1
        let owner = context.attribute.asWeak()
        let proxy = GeometryProxy(owner: context.attribute.identifier,
                                  size: geometry._size,
                                  environment: geometry._environment,
                                  transform: geometry._transform,
                                  position: geometry._position,
                                  safeAreaInsets: geometry._safeAreaInsets.attribute,
                                  seed: proxySeed)
        let provider = _provider.value
        let inbox = _AGGraph.current?.inbox
        let result = withObservationTracking {
            provider.value(geometry: proxy)
        } onChange: { [weak inbox] in
            let transaction = UnsafeSendableBox(Transaction.current)
            inbox?.enqueue {
                guard let graph = _AGGraph.current, owner.isValid(in: graph) else { return }
                graph.markNeedsEvaluation(owner.toStrong().identifier,
                                          transaction: transaction.value,
                                          propagateTransaction: !transaction.value.isEmpty)
            }
        }
        value = ()
        if let lastValue, lastValue == result { return }

        // The outer optional records first delivery, including when the
        // transform itself returns nil. Keep graph reads out of the action.
        let old = lastValue ?? result
        if dispatch(value: result) {
            Update.enqueueAction {
                provider.action(oldValue: old, newValue: result)
            }
        }
    }

    mutating func dispatch(value: Provider.Value) -> Bool {
        defer { lastValue = value }
        return cycleDetector.dispatch(value: value, label: "onGeometryChange action")
    }
}

struct Stack3<Element: Equatable> {
    private var store: (Element?, Element?, Element?) = (nil, nil, nil)

    func contains(_ value: Element) -> Bool {
        store.0 == .some(value) || store.1 == .some(value) || store.2 == .some(value)
    }

    mutating func push(_ value: Element) {
        store = (value, store.0, store.1)
    }
}

struct ValueCycleDetector<Value: Equatable> {
    let updateSeed: Attribute<UInt32>
    private var lastSeed: UInt32 = .max
    private var hasLogged = false
    private var values = Stack3<Value>()

    init() {
        updateSeed = GraphHost.currentHost.data._updateSeed
    }

    mutating func reset() {
        lastSeed = .max
        values = Stack3()
        hasLogged = false
    }

    mutating func dispatch(value: Value,
                           label: @autoclosure () -> String,
                           isDebug: Bool = false) -> Bool {
        // A change of frame bounds the history. It must not make a stable
        // geometry action depend on every tick of the host.
        let seed = _AGGraph.withoutTracking { updateSeed.value }
        if lastSeed != seed {
            lastSeed = seed
            values = Stack3()
        }
        if values.contains(value) {
            if !hasLogged && !isDebug {
                Log.warning("\(label()) tried to publish a repeated value in one frame.")
            }
            hasLogged = true
            return false
        }
        values.push(value)
        return true
    }
}
