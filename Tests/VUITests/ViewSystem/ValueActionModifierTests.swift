import XCTest
@testable import VUI

final class ValueActionModifierTests: XCTestCase {
    func testDispatcherQueuesChangedOldAndNewValuesAfterEvaluation() {
        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)

        ref.withCurrent {
            var events: [(Int, Int)] = []
            let modifier = graph.makeInput(
                value: _ValueActionModifier2(value: 1) {
                    events.append(($0, $1))
                }
            )
            let phase = graph.makeInput(value: _GraphInputs.Phase())
            let dispatcher = graph.makeStatefulRule(
                ValueActionDispatcher(modifier: modifier, phase: phase)
            )
            dispatcher.flags = [.transactional]

            _ = dispatcher.value
            XCTAssertEqual(events.count, 0)

            modifier.setValue(_ValueActionModifier2(value: 2) {
                events.append(($0, $1))
            })
            Update.begin()
            _ = dispatcher.value
            XCTAssertEqual(Update.queuedActionReasons, [.onChange])
            XCTAssertEqual(events.count, 0)
            Update.end()
            XCTAssertEqual(events.map { [$0.0, $0.1] }, [[1, 2]])

            modifier.setValue(_ValueActionModifier2(value: 2) {
                events.append(($0, $1))
            })
            _ = dispatcher.value
            XCTAssertEqual(events.map { [$0.0, $0.1] }, [[1, 2]])
        }
    }

    func testDispatcherRebasesWithoutActionWhenPhaseResetSeedChanges() {
        let graph = _AGGraph()
        let ref = _AGGraphContext(graph: graph)

        ref.withCurrent {
            var events: [(Int, Int)] = []
            let modifier = graph.makeInput(
                value: _ValueActionModifier2(value: 1) {
                    events.append(($0, $1))
                }
            )
            let phase = graph.makeInput(value: _GraphInputs.Phase())
            let dispatcher = graph.makeStatefulRule(
                ValueActionDispatcher(modifier: modifier, phase: phase)
            )

            _ = dispatcher.value
            modifier.setValue(_ValueActionModifier2(value: 3) {
                events.append(($0, $1))
            })
            var nextPhase = phase.value
            nextPhase.resetSeed = 1
            phase.setValue(nextPhase)
            _ = dispatcher.value
            XCTAssertEqual(events.count, 0)

            modifier.setValue(_ValueActionModifier2(value: 4) {
                events.append(($0, $1))
            })
            _ = dispatcher.value
            XCTAssertEqual(events.map { [$0.0, $0.1] }, [[3, 4]])
        }
    }
}
