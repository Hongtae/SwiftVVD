//
//  File: ContentView.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VUI
import struct VVD.Log

struct ContentView: View {
    @State private var settings: EditorSettings
    @State private var settingsPresented = false
    @Environment(\.setFrameRenderingMode) private var setFrameRenderingMode
    @Environment(\._contentScaleFactorOverride) private var setScale

    init(settings: EditorSettings = EditorSettings()) {
        _settings = State(initialValue: settings)
    }

    var body: some View {
        WorkspaceContent()
            .environment(\.pathPickerMode, settings.filePicker)
            .focusedSceneValue(\.editorSettingsPresented, $settingsPresented)
            .sheet(isPresented: $settingsPresented) {
                EditorSettingsView(settings: $settings,
                                   isPresented: $settingsPresented)
            }
            .environment(\.modalSessionUsingPlatformWindow, settings.modalWindows)
            .environment(\.presentationChildUsingPlatformWindow, settings.menuWindows)
            .environment(\.defaultFontRenderingMode,
                         settings.vectorFont ? .vector() : .bitmap())
            .preferredColorScheme(settings.darkMode ? .dark : .light)
            .onChange(of: settings.rendering) { _, mode in setFrameRenderingMode(mode) }
            .onChange(of: settings.scale) { _, scale in setScale(scale) }
    }
}

private struct WorkspaceContent: View {
    private let workspace = EditorWorkspace.sample
    @State private var selectedFileID =
        EditorWorkspace.sample.initialSelectedFileID
    @State private var logs = EditorWorkspace.sample.logs
    @State private var browser: PathPickerBrowser?
    @State private var selectionTask: Task<Void, Never>?
    @Environment(\.pathPickerMode) private var pathPickerMode
    @Environment(\.presentationWindow) private var presentationWindow

    var body: some View {
        EditorWorkspaceView(
            workspace: workspace,
            logs: logs,
            selectedFileID: $selectedFileID
        )
        .focusedSceneValue(\.openPath, selectionTask == nil ? open : nil)
        .sheet(item: $browser) { browser in
            PathPickerView(browser: browser)
        }
        .onDisappear { selectionTask?.cancel() }
    }

    private func open(_ command: EditorPathCommand) {
        guard selectionTask == nil else { return }
        let owner = presentationWindow
        let mode = pathPickerMode
        let active = $selectionTask
        let sheet = $browser
        let entries = $logs
        selectionTask = Task { @MainActor in
            defer { active.wrappedValue = nil }
            func record(_ message: String, level: EditorLogEntry.Level = .info) {
                if level == .error {
                    Log.error(message)
                } else {
                    Log.info(message)
                }
                let id = (entries.wrappedValue.map(\.id).max() ?? 0) + 1
                let entry = EditorLogEntry(id: id, level: level, message: message)
                entries.wrappedValue.insert(entry, at: 0)
            }
            do {
                guard let window = owner() else { throw PathPickerError.ownerClosed }
                let picker = PathPicker(for: window, defaultMode: mode) {
                    sheet.wrappedValue = $0
                }
                try await command.run(using: picker) { record($0) }
            } catch is CancellationError {
                return
            } catch {
                record(error.localizedDescription, level: .error)
            }
        }
    }
}
