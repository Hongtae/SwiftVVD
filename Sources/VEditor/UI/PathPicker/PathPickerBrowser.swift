//
//  File: PathPickerBrowser.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

@MainActor
final class PathPickerBrowser: Identifiable {
    // Resolve the user's folders once per picker. They can live outside Home.
    struct Locations: Sendable {
        var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        var documents = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask).first
        var downloads = FileManager.default.urls(for: .downloadsDirectory,
                                                 in: .userDomainMask).first
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let url: URL
        let isFolder: Bool
        var id: URL { url }
    }

    struct Snapshot: Sendable {
        enum Navigation: Sendable, Equatable {
            case enter(URL)
            case up
        }

        // Each directory read has its own rows and scroll position.
        // Selection and validation updates keep the same listing.
        let listingID = UUID()
        var directory: URL
        var entries: [Entry] = []
        var candidate: URL?
        var showsHidden: Bool
        var loading = false
        var checking = false
        var canConfirm = false
        var error: String?
        var navigation: Navigation?

        // Navigating a folder in a file picker never makes it an Open candidate.
        var highlightedRow: URL? {
            if case .enter(let url) = navigation { return url }
            return candidate
        }

        func navigation(to url: URL) -> Navigation? {
            if url == parentDirectory { return .up }
            if entries.contains(where: { $0.isFolder && $0.url == url }) {
                return .enter(url)
            }
            return nil
        }

        // Parent navigation is independent of the filtered, selectable rows.
        var parentDirectory: URL? {
            let url = directory.absoluteURL
            let path = url.path(percentEncoded: false)
            guard !path.isEmpty, path != "/" else { return nil }
#if os(Windows)
            // Stay inside the current drive or UNC share. A UNC server may
            // appear in the URL host or in the first segment of its path.
            let parts = path.split(separator: "/")
            if path.hasPrefix("//") {
                guard parts.count > 2 else { return nil }
            } else if url.host?.isEmpty == false || parts.first?.hasSuffix(":") == true {
                guard parts.count > 1 else { return nil }
            }
#endif
            return url.deletingLastPathComponent()
        }
    }

    nonisolated let request: PathPickerRequest
    nonisolated let locations: Locations
    nonisolated let initial: Snapshot
    private(set) var snapshot: Snapshot {
        didSet { update?(snapshot) }
    }

    private let selection: PathPickerSelection
    private var completion: CheckedContinuation<URL?, Error>?
    private var update: ((Snapshot) -> Void)?
    private var listing: Task<Void, Never>?

    init(selection: PathPickerSelection,
         directory: URL? = nil,
         locations: Locations = Locations()) {
        self.selection = selection
        self.locations = locations
        request = selection.request
        let showHidden: Bool
        switch request {
        case .file: showHidden = false
        case .folder(let visible): showHidden = visible ?? false
        }
        initial = Snapshot(directory: directory ?? locations.home,
                           showsHidden: showHidden,
                           loading: true)
        snapshot = initial
    }

    func pick(present: PathPicker.Present) async throws -> URL? {
        defer { present(nil) }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                present(self)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func start(update: @escaping (Snapshot) -> Void) {
        guard completion != nil else { return }
        self.update = update
        browse(snapshot.directory)
    }

    func browse(_ directory: URL, showsHidden: Bool? = nil) {
        guard completion != nil else { return }
        listing?.cancel()
        // A visibility change can retain the selected row and its check.
        // Moving to a different directory always invalidates both.
        let retained = directory == snapshot.directory ? snapshot.candidate : nil
        if retained == nil { selection.select(nil) }
        let hidden = showsHidden ?? snapshot.showsHidden
        var highlightUntil: ContinuousClock.Instant?
        if let navigation = snapshot.navigation(to: directory) {
            // Keep the current rows and scroll position while reading the next page.
            var current = snapshot
            current.navigation = navigation
            current.loading = true
            current.candidate = nil
            current.canConfirm = false
            current.checking = false
            current.error = nil
            snapshot = current
            // A file picker enters a folder on the first click. Give the
            // highlight time to appear while directory enumeration runs.
            if case .enter = navigation, !request.picksFolder {
                highlightUntil = .now + .milliseconds(110)
            }
        } else {
            snapshot = Snapshot(directory: directory, candidate: retained,
                                showsHidden: hidden, loading: true)
        }
        listing = Task { [weak self, request, highlightUntil] in
            var next = Snapshot(directory: directory, showsHidden: hidden)
            do {
                next.entries = try await Self.contents(of: directory,
                                                       request: request,
                                                       showsHidden: hidden)
            } catch {
                next.error = error.localizedDescription
            }
            if let highlightUntil {
                try? await Task.sleep(until: highlightUntil, clock: .continuous)
            }
            guard !Task.isCancelled, let self, completion != nil else { return }
            snapshot = next
            if let retained, next.entries.contains(where: { $0.url == retained }) {
                select(retained)
            } else {
                selection.select(nil)
            }
        }
    }

    @concurrent
    private static func contents(of directory: URL, request: PathPickerRequest,
                                 showsHidden: Bool) async throws -> [Entry] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: showsHidden ? [] : [.skipsHiddenFiles]
        )
        var entries: [Entry] = []
        for url in urls {
            try Task.checkCancellation()
            guard let isFolder = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory,
                  isFolder || request.allowsFile(url) else { continue }
            entries.append(Entry(url: url, isFolder: isFolder))
        }
        entries.sort {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            let order = $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent)
            return order == .orderedAscending
        }
        return entries
    }

    func select(_ url: URL) {
        guard completion != nil, !snapshot.loading else { return }
        guard snapshot.entries.contains(where: {
            $0.url == url && $0.isFolder == request.picksFolder
        }) else { return }
        selection.select(url) { [weak self] in self?.refreshSelection(url) }
        refreshSelection(url)
    }

    private func refreshSelection(_ url: URL) {
        guard completion != nil, !snapshot.loading,
              let status = selection.status(for: url) else { return }
        var next = snapshot
        next.candidate = url
        next.canConfirm = status == .approved
        next.checking = status == .checking
        if case let .rejected(reason) = status {
            next.error = reason
        } else {
            next.error = nil
        }
        snapshot = next
    }

    func confirm() {
        guard snapshot.canConfirm, let url = snapshot.candidate,
              selection.confirm(url) == .approved else { return }
        finish(url)
    }

    func cancel() {
        finish(nil)
    }

    private func finish(_ result: URL?) {
        guard let completion else { return }
        self.completion = nil
        update = nil
        listing?.cancel()
        if result == nil { selection.select(nil) }
        completion.resume(returning: result)
    }
}
