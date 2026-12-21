//
//  File: AppKitPathPicker.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if os(macOS)
import Foundation
import protocol VVD.Window
private import AppKit
private import UniformTypeIdentifiers

@MainActor
func makePlatformPathPicker(for owner: any VVD.Window) -> any PlatformPathPicking {
    AppKitPathPicker(owner: owner)
}

private struct AppKitPathPicker: PlatformPathPicking {
    weak var owner: (any VVD.Window)?

    func pick(_ selection: PathPickerSelection) async throws -> URL? {
        guard let owner, owner.isValid, let handle = owner.platformHandle else {
            throw PathPickerError.ownerClosed
        }
        // AppKitWindow publishes its content view as the platform handle.
        let view = Unmanaged<NSView>.fromOpaque(UnsafeRawPointer(handle)).takeUnretainedValue()
        guard let window = view.window else { throw PathPickerError.ownerClosed }
        guard window.attachedSheet == nil else { throw PathPickerError.alreadyPresenting }
        return try await OpenPanelSession(selection).run(on: window)
    }
}

@MainActor
private final class OpenPanelSession: NSObject, NSOpenSavePanelDelegate {
    private let panel = NSOpenPanel()
    private let selection: PathPickerSelection
    private var closing = false
    private var approvedDismissal: URL?
    private var ownerClosed = false

    init(_ selection: PathPickerSelection) {
        self.selection = selection
        super.init()
        let request = selection.request
        switch request {
        case .file(let extensions):
            panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        case .folder(let showHidden):
            if let showHidden { panel.showsHiddenFiles = showHidden }
        }
        // Configuring content types can change these flags.
        panel.canChooseDirectories = request.picksFolder
        panel.canChooseFiles = !request.picksFolder
        panel.allowsMultipleSelection = false
        panel.delegate = self
    }

    func run(on window: NSWindow) async throws -> URL? {
        NotificationCenter.default.addObserver(self, selector: #selector(ownerWillClose),
                                               name: NSWindow.willCloseNotification, object: window)
        defer {
            NotificationCenter.default.removeObserver(self)
            panel.delegate = nil
        }
        let response = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return await panel.beginSheetModal(for: window)
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
        try Task.checkCancellation()
        guard !ownerClosed else { throw PathPickerError.ownerClosed }
        guard response != .abort else { throw PathPickerError.presentationUnavailable }
        if response == .OK {
            guard let url = panel.url else { throw PathPickerError.invalidSelection }
            return url
        }
        // A cancelled panel can still contain its last highlighted URL.
        // Only the completion of an early confirmation supplies a result.
        return response == .cancel ? approvedDismissal : nil
    }

    @objc private func ownerWillClose() {
        ownerClosed = true
        cancel()
    }

    private func cancel() {
        closing = true
        approvedDismissal = nil
        selection.select(nil)
        if let alert = panel.attachedSheet { panel.endSheet(alert) }
        panel.cancel(nil)
    }

    private func select(_ url: URL?) {
        guard !closing else { return }
        selection.select(url) { [weak self] in
            self?.finishPendingConfirmation()
        }
    }

    func panelSelectionDidChange(_ sender: Any?) {
        select(panel.url)
    }

    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        select(panel.url)
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard !closing else { throw CocoaError(.userCancelled) }
        // A typed path can reach the delegate without a selection change.
        select(url)
        switch selection.confirm(url) {
        case .approved:
            closing = true
            return
        case .checking:
            // Keep the sheet open without an alert. The pending check
            // completes this confirmation unless the selection changes.
            throw CocoaError(.userCancelled)
        case .rejected(let reason):
            throw Rejection(reason: reason)
        }
    }

    private func finishPendingConfirmation() {
        guard !closing, let (url, decision) = selection.takePendingDecision(),
              panel.urls == [url],
              panel.isVisible, panel.sheetParent != nil else { return }
        switch decision {
        case .approved:
            // AppKit does not allow programmatic ok(_:). Only a still-valid
            // user confirmation may supply a result on this dismissal path.
            closing = true
            approvedDismissal = url
            panel.cancel(nil)
        case .rejected(let reason):
            let alert = NSAlert()
            alert.messageText = reason
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: panel, completionHandler: nil)
        case .checking:
            break
        }
    }

    private struct Rejection: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }
}
#endif
