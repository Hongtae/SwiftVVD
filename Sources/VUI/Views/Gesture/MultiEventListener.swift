//
//  File: MultiEventListener.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct MultiEventListener<E: EventType>: Gesture, PrimitiveGesture {
    typealias Value = [EventID: E]
    typealias Body = Never

    var allowsFailure: Bool

    static func _makeGesture(
        gesture: _GraphValue<Self>,
        inputs: _GestureInputs
    ) -> _GestureOutputs<Value> {
        guard let graph = _AGGraph.current else {
            fatalError("MultiEventListener._makeGesture requires AG context")
        }
        let phase = MultiEventListenerPhase(
            _events: inputs.events,
            _position: inputs.position,
            _transform: inputs.transform,
            _resetSeed: inputs.resetSeed,
            _listener: gesture._attribute,
            preconvertedEventLocations: inputs.options.contains(.preconvertedEventLocations),
            allowsIncompleteEventSequences: inputs.options.contains(.allowsIncompleteEventSequences)
        )
        return _GestureOutputs(phase: graph.makeStatefulRule(phase))
    }
}

struct MultiEventListenerPhase<E: EventType>: StatefulRule, ResettableGestureRule {
    typealias PhaseValue = [EventID: E]
    typealias Value = GesturePhase<PhaseValue>

    let _events: Attribute<[EventID: any EventType]>
    let _position: Attribute<CGPoint>
    let _transform: Attribute<ViewTransform>
    let _resetSeed: Attribute<UInt32>
    let _listener: Attribute<MultiEventListener<E>>
    let preconvertedEventLocations: Bool
    let allowsIncompleteEventSequences: Bool
    var latestEvents: [EventID: E] = [:]
    var endedEventIDs: Set<EventID> = []
    var lastResetSeed: UInt32 = 0

    var resetSeed: UInt32 { _resetSeed.value }

    mutating func resetPhase() {
        latestEvents.removeAll()
        endedEventIDs.removeAll()
        value = .possible(nil)
    }

    mutating func updateValue() {
        guard resetIfNeeded() else { return }
        var changed = false
        for (id, source) in _events.value {
            guard let event = convert(source) else { continue }
            if let previous = latestEvents[id] {
                guard previous.binding == event.binding else {
                    value = .failed
                    return
                }
            } else if event.phase != .began && !allowsIncompleteEventSequences {
                // A contact captured outside the view cannot join on a later move.
                continue
            }
            if event.phase == .began {
                endedEventIDs.remove(id)
            }
            latestEvents[id] = event
            changed = true
        }
        guard changed else { return }

        // A partial release belongs to this callback only. Contacts that did
        // not move retain their last sample, including its original timestamp.
        var events = latestEvents.filter { !endedEventIDs.contains($0.key) }
        if !preconvertedEventLocations {
            var transform = _transform.value
            transform.appendPosition(_position.value)
            for (id, event) in events {
                guard var spatial = event as? any SpatialEventType else { continue }
                var points = [spatial.globalLocation]
                transform.convertGlobal(to: .local, points: &points)
                spatial.location = points[0]
                events[id] = E(spatial)
            }
        }
        for (id, event) in events where event.phase.isTerminal {
            endedEventIDs.insert(id)
        }
        let phase = events.values.reduce(EventPhase.failed) { phase, event in
            if phase == .active || !event.phase.isTerminal { return .active }
            if phase == .ended || event.phase == .ended { return .ended }
            return .failed
        }
        switch phase {
        case .active, .began:
            value = .active(events)
        case .ended:
            value = .ended(events)
        case .failed:
            value = _listener.value.allowsFailure ? .failed : .ended(events)
        }
    }

    private func convert(_ event: any EventType) -> E? {
        // Only the multi-contact listener unifies mouse and touch. A control
        // with separate mouse and touch recognizers must still fire just once.
        if E.self == TouchEvent.self, let mouse = event as? MouseEvent {
            return TouchEvent(timestamp: mouse.timestamp,
                              phase: mouse.phase,
                              binding: mouse.binding,
                              location: mouse.location,
                              globalLocation: mouse.globalLocation,
                              radius: 0,
                              force: 0,
                              maximumPossibleForce: 1,
                              modifiers: mouse.modifiers,
                              altitude: .zero,
                              azimuth: .zero,
                              touchType: .indirectPointer) as? E
        }
        return E(event)
    }
}
