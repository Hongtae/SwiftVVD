//
//  File: PathPickerSelection.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

// One session per picker. Native callbacks need a synchronous answer on
// their own UI thread, even while validation is running on the main actor.
final class PathPickerSelection: Sendable {
    enum Status: Equatable, Sendable {
        case checking
        case approved
        case rejected(String)
    }

    private struct Check {
        let generation: UInt64
        var status = Status.checking
        var task: Task<Void, Never>?
    }

    private struct State {
        var generation: UInt64 = 0
        var checks: [URL: Check] = [:]
        var pending: URL?
        var confirmed: URL?
    }

    let request: PathPickerRequest
    private let validation: PathPicker.Validation?
    private let state = Mutex(State())

    init(_ request: PathPickerRequest, validate: PathPicker.Validation?) {
        self.request = request
        self.validation = validate
    }

    func status(for url: URL) -> Status? {
        state.withLock { $0.checks[url]?.status }
    }

    func select(_ url: URL?, onChange: @escaping @MainActor @Sendable () -> Void = {}) {
        select(url.map { [$0] } ?? [], onChange: onChange)
    }

    // Retain work and results only for items still selected. Removing and
    // reselecting a URL must create a distinct check even at the same path.
    func select(_ urls: Set<URL>, onChange: @escaping @MainActor @Sendable () -> Void = {}) {
        let removed = state.withLock { state -> [Task<Void, Never>] in
            guard state.checks.keys.count != urls.count ||
                  !urls.isSubset(of: state.checks.keys) else { return [] }

            state.generation &+= 1
            let generation = state.generation
            state.pending = nil
            state.confirmed = nil
            var removed: [Task<Void, Never>] = []
            for url in state.checks.keys where !urls.contains(url) {
                if let task = state.checks.removeValue(forKey: url)?.task {
                    removed.append(task)
                }
            }
            for url in urls where state.checks[url] == nil {
                let task = Task { @MainActor [weak self, request, validation] in
                    let result: Status
                    do {
                        try Task.checkCancellation()
                        try await request.check(url)
                        try Task.checkCancellation()
                        try await validation?(url)
                        result = .approved
                    } catch {
                        result = .rejected(error.localizedDescription)
                    }
                    guard let self, !Task.isCancelled else { return }
                    let applied = self.state.withLock { state in
                        guard state.checks[url]?.generation == generation else { return false }
                        state.checks[url] = Check(generation: generation, status: result)
                        return true
                    }
                    if applied { onChange() }
                }
                state.checks[url] = Check(generation: generation, task: task)
            }
            return removed
        }
        // Cancellation handlers can call back into the picker.
        for task in removed { task.cancel() }
    }

    func confirm(_ url: URL) -> Status {
        state.withLock { state in
            guard state.checks.count == 1, let check = state.checks[url] else {
                return .rejected(PathPickerError.invalidSelection.localizedDescription)
            }
            state.pending = check.status == .checking ? url : nil
            state.confirmed = check.status == .approved ? url : nil
            return check.status
        }
    }

    // Consume one early confirmation. A validation by itself never closes
    // the picker, and replacing the selection cancels the user's intent.
    func takePendingDecision() -> (url: URL, status: Status)? {
        state.withLock { state in
            guard let url = state.pending, let check = state.checks[url],
                  check.status != .checking else { return nil }
            state.pending = nil
            if check.status == .approved { state.confirmed = url }
            return (url, check.status)
        }
    }

    func isConfirmed(_ url: URL) -> Bool {
        state.withLock { $0.confirmed == url }
    }
}
