//
//  File: VEditorCommands.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VUI

private struct EditorSettingsPresentedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private struct OpenPathKey: FocusedValueKey {
    typealias Value = (EditorPathCommand) -> Void
}

extension FocusedValues {
    var editorSettingsPresented: Binding<Bool>? {
        get { self[EditorSettingsPresentedKey.self] }
        set { self[EditorSettingsPresentedKey.self] = newValue }
    }

    var openPath: ((EditorPathCommand) -> Void)? {
        get { self[OpenPathKey.self] }
        set { self[OpenPathKey.self] = newValue }
    }
}

struct VEditorCommands: Commands {
    @FocusedBinding(\.editorSettingsPresented) private var settingsPresented
    @FocusedValue(\.openPath) private var openPath

    private var canPresent: Bool {
        settingsPresented == false && openPath != nil
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { settingsPresented = true }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!canPresent)
        }
        CommandGroup(replacing: .appTermination) {
            Button("Quit VEditor") {
                Task { @MainActor in
                    _ = await GameEditorApp.requestQuit()
                }
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(after: .newItem) {
            Button("Open File...") { openPath?(.openFile) }
                .disabled(!canPresent)
            Button("Open Folder...") { openPath?(.openFolder) }
                .disabled(!canPresent)
        }
        CommandGroup(after: .undoRedo) {
        }
        CommandGroup(after: .toolbar) {
        }
        CommandMenu("Tools") {
        }
        CommandGroup(after: .windowSize) {
        }
        CommandGroup(after: .help) {
        }
    }
}
