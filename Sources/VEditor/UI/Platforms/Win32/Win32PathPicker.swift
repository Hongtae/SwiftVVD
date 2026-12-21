//
//  File: Win32PathPicker.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if os(Windows)
import Foundation
import Synchronization
import protocol VVD.Window
import struct VVD.WindowEvent
private import WinSDK

@MainActor
func makePlatformPathPicker(for owner: any VVD.Window) -> any PlatformPathPicking {
    Win32PathPicker(owner: owner)
}

private struct Win32PathPicker: PlatformPathPicking {
    weak var owner: (any VVD.Window)?

    func supports(_ request: PathPickerRequest) -> Bool {
        // Clearing FOS_FORCESHOWHIDDEN uses the user's shell preference.
        // It cannot force hidden folders out of the list.
        request != .folder(showsHiddenFolders: false)
    }

    func pick(_ selection: PathPickerSelection) async throws -> URL? {
        guard let owner, owner.isValid, let handle = owner.platformHandle else {
            throw PathPickerError.ownerClosed
        }
        let address = UInt(bitPattern: handle)
        let lifetime = DialogLifetime()
        owner.addEventObserver(lifetime) { (event: WindowEvent) in
            if event.type == .closed { lifetime.stop() }
        }
        defer { owner.removeEventObserver(lifetime) }

        // Show runs a modal message loop. Keep it on a dedicated STA so
        // the main actor can validate, update other windows and cancel.
        let result: URL? = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    let dialog = FileDialog(selection: selection, lifetime: lifetime)
                    continuation.resume(with: Result { try dialog.show(owner: address) })
                }
            }
        } onCancel: {
            lifetime.stop()
        }
        try Task.checkCancellation()
        guard owner.isValid, !lifetime.stopped else { throw PathPickerError.ownerClosed }
        return result
    }
}

private final class DialogLifetime: Sendable {
    private let finished = Mutex(false)

    var stopped: Bool {
        finished.withLock { $0 }
    }

    func stop() {
        finished.withLock { $0 = true }
    }
}

private typealias ShellItem = UnsafeMutablePointer<IShellItem>
private typealias OpenDialog = UnsafeMutablePointer<IFileOpenDialog>

private func requireSuccess(_ status: HRESULT) throws {
    guard status >= 0 else {
        throw NSError(domain: "VEditor.Win32PathPicker", code: Int(status))
    }
}

private func withWideString<T>(
    _ string: String,
    _ body: (UnsafePointer<UInt16>) -> T
) -> T {
    (Array(string.utf16) + [0]).withUnsafeBufferPointer { body($0.baseAddress!) }
}

// All COM calls, event callbacks and timer ticks belong to one apartment.
// The thread-local reference is installed only for the lifetime of Show.
private final class FileDialog {
    private static let key = "VEditor.Win32PathPicker.FileDialog"
    private static var current: FileDialog? {
        Thread.current.threadDictionary[key] as? FileDialog
    }

    private let selection: PathPickerSelection
    private let lifetime: DialogLifetime
    private var owner: HWND?
    private var dialog: OpenDialog!
    private var methods: IFileOpenDialogVtbl { dialog.pointee.lpVtbl.pointee }
    private let events = UnsafeMutablePointer<IFileDialogEvents>.allocate(capacity: 1)
    private let table = UnsafeMutablePointer<IFileDialogEventsVtbl>.allocate(capacity: 1)
    private var references: ULONG = 1
    private var showingError = false
    private var closing = false
    private var pending: Pending?
    private var approvedDismissal: URL?

    private struct Pending {
        let url: URL
        let folder: URL?
        let name: String
    }

    init(selection: PathPickerSelection, lifetime: DialogLifetime) {
        self.selection = selection
        self.lifetime = lifetime
        var callbacks = IFileDialogEventsVtbl()
        callbacks.QueryInterface = { pointer, identifier, output in
            guard let pointer, let identifier, let output, let session = FileDialog.current else {
                return HRESULT(bitPattern: 0x80004003) // E_POINTER
            }
            output.pointee = nil
            guard equalID(identifier.pointee, IID_IUnknown) ||
                  equalID(identifier.pointee, IID_IFileDialogEvents) else {
                return HRESULT(bitPattern: 0x80004002) // E_NOINTERFACE
            }
            session.references += 1
            output.pointee = UnsafeMutableRawPointer(pointer)
            return S_OK
        }
        callbacks.AddRef = { _ in
            guard let session = FileDialog.current else { return 0 }
            session.references += 1
            return session.references
        }
        callbacks.Release = { _ in
            guard let session = FileDialog.current else { return 0 }
            session.references -= 1
            return session.references
        }
        callbacks.OnFolderChanging = { _, _, _ in S_OK }
        callbacks.OnFolderChange = { _, _ in
            FileDialog.current?.selectionChanged()
            return S_OK
        }
        callbacks.OnSelectionChange = { _, _ in
            FileDialog.current?.selectionChanged()
            return S_OK
        }
        callbacks.OnFileOk = { _, _ in FileDialog.current?.confirm() ?? S_FALSE }
        callbacks.OnTypeChange = { _, _ in S_OK }
        callbacks.OnShareViolation = { _, _, _, result in
            result?.pointee = FDESVR_DEFAULT
            return S_OK
        }
        callbacks.OnOverwrite = { _, _, _, result in
            result?.pointee = FDEOR_DEFAULT
            return S_OK
        }
        table.initialize(to: callbacks)
        events.initialize(to: IFileDialogEvents(lpVtbl: table))
    }

    deinit {
        events.deinitialize(count: 1)
        events.deallocate()
        table.deinitialize(count: 1)
        table.deallocate()
    }

    func show(owner address: UInt) throws -> URL? {
        guard !lifetime.stopped, let window = HWND(bitPattern: address),
              IsWindow(window) else { return nil }
        owner = window
        let apartment = COINIT_APARTMENTTHREADED.rawValue | COINIT_DISABLE_OLE1DDE.rawValue
        try requireSuccess(CoInitializeEx(nil, DWORD(apartment)))
        defer { CoUninitialize() }
        Thread.current.threadDictionary[Self.key] = self
        defer { Thread.current.threadDictionary.removeObject(forKey: Self.key) }

        var cls = CLSID_FileOpenDialog
        var iid = IID_IFileOpenDialog
        var raw: UnsafeMutableRawPointer?
        try requireSuccess(CoCreateInstance(&cls, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue),
                                            &iid, &raw))
        guard let raw else { throw PathPickerError.presentationUnavailable }
        dialog = raw.assumingMemoryBound(to: IFileOpenDialog.self)
        defer { _ = methods.Release(dialog) }
        try configure()
        var cookie: DWORD = 0
        try requireSuccess(methods.Advise(dialog, events, &cookie))
        defer { _ = methods.Unadvise(dialog, cookie) }
        let timer = SetTimer(nil, 0, 40, { _, _, _, _ in FileDialog.current?.tick() })
        guard timer != 0 else { throw PathPickerError.presentationUnavailable }
        defer { _ = KillTimer(nil, timer) }

        guard !lifetime.stopped, IsWindow(window) else { return nil }
        let response = methods.Show(dialog, window)
        guard !lifetime.stopped, IsWindow(window) else { return nil }
        // A programmatic Close invalidates GetResult. Only an explicit,
        // still-current confirmation can authorize this dismissal.
        if let approvedDismissal { return approvedDismissal }
        if response == HRESULT(bitPattern: 0x800704C7) { return nil }
        try requireSuccess(response)
        guard let result = item(.result) else { throw PathPickerError.invalidSelection }
        return result
    }

    private func configure() throws {
        var options: DWORD = 0
        try requireSuccess(methods.GetOptions(dialog, &options))
        for flag in [FOS_FORCEFILESYSTEM, FOS_PATHMUSTEXIST, FOS_NOCHANGEDIR] {
            options |= DWORD(bitPattern: flag.rawValue)
        }
        switch selection.request {
        case .folder(let hidden):
            options |= DWORD(FOS_PICKFOLDERS.rawValue)
            options &= ~DWORD(FOS_FILEMUSTEXIST.rawValue)
            if hidden == true { options |= DWORD(bitPattern: FOS_FORCESHOWHIDDEN.rawValue) }
        case .file(let extensions):
            options |= DWORD(FOS_FILEMUSTEXIST.rawValue)
            if !extensions.isEmpty {
                let pattern = extensions.map { "*." + $0 }.joined(separator: ";")
                let status = withWideString(pattern) { string in
                    var filter = COMDLG_FILTERSPEC(pszName: string, pszSpec: string)
                    return methods.SetFileTypes(dialog, 1, &filter)
                }
                try requireSuccess(status)
            }
        }
        try requireSuccess(methods.SetOptions(dialog, options))
    }

    private enum Item {
        case current
        case folder
        case result
    }

    private func item(_ kind: Item) -> URL? {
        var value: ShellItem?
        let status: HRESULT
        switch kind {
        case .current: status = methods.GetCurrentSelection(dialog, &value)
        case .folder: status = methods.GetFolder(dialog, &value)
        case .result: status = methods.GetResult(dialog, &value)
        }
        guard status >= 0, let value else { return nil }
        defer { _ = value.pointee.lpVtbl.pointee.Release(value) }
        var path: PWSTR?
        let result = value.pointee.lpVtbl.pointee.GetDisplayName(value, SIGDN_FILESYSPATH, &path)
        guard result >= 0, let path else { return nil }
        defer { CoTaskMemFree(path) }
        return URL(fileURLWithPath: String(decodingCString: path, as: UTF16.self),
                   isDirectory: kind == .folder || selection.request.picksFolder)
    }

    private var fileName: String {
        var name: PWSTR?
        guard methods.GetFileName(dialog, &name) >= 0, let name else { return "" }
        defer { CoTaskMemFree(name) }
        return String(decodingCString: name, as: UTF16.self)
    }

    private var candidate: URL? {
        item(.current) ?? (selection.request.picksFolder ? item(.folder) : nil)
    }

    private func selectionChanged() {
        guard !closing else { return }
        let url = candidate
        if pending?.url != url { pending = nil }
        selection.select(url)
    }

    private func confirm() -> HRESULT {
        guard !closing, !showingError, !lifetime.stopped, IsWindow(owner),
              let url = item(.result) else { return S_FALSE }
        // Typed names can reach OnFileOk without OnSelectionChange.
        selection.select(url)
        pending = nil
        switch selection.confirm(url) {
        case .approved:
            closing = true
            return S_OK
        case .checking:
            pending = Pending(url: url, folder: item(.folder), name: fileName)
        case .rejected(let reason):
            report(reason)
        }
        return S_FALSE
    }

    private func tick() {
        guard !closing else { return }
        if lifetime.stopped || !IsWindow(owner) {
            selection.select(nil)
            dismiss(approved: nil)
            return
        }
        guard !showingError, let pending else { return }

        // The file name field can change without any shell selection event.
        guard pending.name == fileName, pending.folder == item(.folder),
              pending.url == candidate else {
            self.pending = nil
            selection.select(nil)
            return
        }
        guard let (url, decision) = selection.takePendingDecision() else { return }
        self.pending = nil
        guard url == pending.url else { return }
        switch decision {
        case .approved:
            dismiss(approved: url)
        case .rejected(let reason):
            report(reason)
        case .checking:
            break
        }
    }

    private func report(_ reason: String) {
        guard let window = dialogWindow else { return }
        showingError = true
        defer { showingError = false }
        _ = withWideString(reason) { text in
            withWideString("Cannot open this item") { title in
                MessageBoxW(window, text, title, UINT(MB_OK | MB_ICONERROR))
            }
        }
    }

    private var dialogWindow: HWND? {
        var iid = IID_IOleWindow
        var raw: UnsafeMutableRawPointer?
        guard methods.QueryInterface(dialog, &iid, &raw) >= 0, let raw else { return nil }
        let ole = raw.assumingMemoryBound(to: IOleWindow.self)
        defer { _ = ole.pointee.lpVtbl.pointee.Release(ole) }
        var handle: HWND?
        guard ole.pointee.lpVtbl.pointee.GetWindow(ole, &handle) >= 0, let handle,
              GetWindowThreadProcessId(handle, nil) == GetCurrentThreadId() else { return nil }
        return handle
    }

    private func dismiss(approved url: URL?) {
        guard let window = dialogWindow, IsWindowVisible(window) else { return }
        if showingError {
            // Dismiss only this dialog's own alert before closing its parent.
            if let alert = GetLastActivePopup(window), alert != window,
               GetWindowThreadProcessId(alert, nil) == GetCurrentThreadId(),
               GetWindow(alert, UINT(GW_OWNER)) == window {
                _ = PostMessageW(alert, UINT(WM_CLOSE), 0, 0)
            }
            return
        }
        closing = true
        let cancelled = HRESULT(bitPattern: 0x800704C7)
        let status = methods.Close(dialog, url == nil ? cancelled : S_OK)
        // Some shell hosts leave the dialog visible after Close succeeds.
        // Target only our own still-visible picker on this apartment.
        if dialogWindow == window, IsWindowVisible(window) {
            _ = SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        }
        if status >= 0, !lifetime.stopped, IsWindow(owner) {
            approvedDismissal = url
        }
    }
}

private func equalID(_ lhs: GUID, _ rhs: GUID) -> Bool {
    withUnsafeBytes(of: lhs) { first in
        withUnsafeBytes(of: rhs) { second in first.elementsEqual(second) }
    }
}
#endif
