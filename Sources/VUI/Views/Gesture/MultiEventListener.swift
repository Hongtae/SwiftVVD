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
    var eventMask: SpatialEventMask = .contacts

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
        let listener = _listener.value
        let sources = _events.value
        // A long drag can span many short wheel streams. Once a terminal
        // ID leaves the input batch, release its snapshot and binding.
        for id in endedEventIDs where sources[id] == nil {
            latestEvents.removeValue(forKey: id)
            endedEventIDs.remove(id)
        }
        var changed = false
        for (id, source) in sources {
            guard let event = convert(source, including: listener.eventMask) else { continue }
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
        guard changed else {
            // A different event type may reach this graph first.
            if !hasValue {
                value = .possible(nil)
            }
            return
        }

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
            value = listener.allowsFailure ? .failed : .ended(events)
        }
    }

    private func convert(_ event: any EventType, including mask: SpatialEventMask) -> E? {
        // Only the multi-contact listener unifies mouse and touch. A control
        // with separate mouse and touch recognizers must still fire just once.
        guard E.self == TouchEvent.self else { return E(event) }
        if let sample = event as? SpatialPointerEvent {
            guard mask.contains(sample.mask) else { return nil }
            return TouchEvent(pointer: sample,
                              modifiers: sample.modifiers,
                              info: sample.pointer,
                              scroll: sample.scroll) as? E
        }
        guard mask.contains(.contacts) else { return nil }
        if let mouse = event as? MouseEvent {
            return TouchEvent(pointer: mouse,
                              modifiers: mouse.modifiers,
                              info: mouse.pointer,
                              scroll: nil) as? E
        }
        return E(event)
    }
}
