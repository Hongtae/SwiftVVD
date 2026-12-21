//
//  File: EditorSettings.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VUI

struct EditorSettings {
    var darkMode = false
    var vectorFont = false
    var scale: CGFloat?
    var rendering = FrameRenderingMode.onDemand
    var filePicker = PathPicker.Mode.automatic
    var modalWindows = true
    var menuWindows = true
}

struct EditorSettingsView: View {
    @Binding var settings: EditorSettings
    @Binding var isPresented: Bool
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Settings")
                .font(.system(size: 22, weight: .semibold))

            HStack {
                Text("Content Scale")
                Spacer()
                Text(String(format: "Effective %.1fx", displayScale))
                    .foregroundColor(.secondary)
            }
            Picker(selection: $settings.scale) {
                Text("Default").frame(maxWidth: .infinity).tag(nil as CGFloat?)
                Text("1x").frame(maxWidth: .infinity).tag(Optional<CGFloat>.some(1))
                Text("2x").frame(maxWidth: .infinity).tag(Optional<CGFloat>.some(2))
                Text("3x").frame(maxWidth: .infinity).tag(Optional<CGFloat>.some(3))
            } label: { EmptyView() }
            .pickerStyle(.segmented)

            options("Frame Rendering", selection: $settings.rendering) {
                Text("Continuous")
                    .frame(maxWidth: .infinity)
                    .tag(FrameRenderingMode.continuousWithDisplaySync)
                Text("On Demand")
                    .frame(maxWidth: .infinity)
                    .tag(FrameRenderingMode.onDemand)
            }

            Divider()
            toggle("Dark Mode", isOn: $settings.darkMode)
            toggle("Vector Font", isOn: $settings.vectorFont)
            Divider()

            options("File Picker", selection: $settings.filePicker) {
                Text("Automatic")
                    .frame(maxWidth: .infinity)
                    .tag(PathPicker.Mode.automatic)
                Text("VUI").frame(maxWidth: .infinity).tag(PathPicker.Mode.vui)
            }
            presentation("VUI Modals", inWindow: $settings.modalWindows)
            presentation("Menus & Context Menus", inWindow: $settings.menuWindows)
            HStack {
                Spacer()
                Button {
                    isPresented = false
                } label: {
                    Text("Close").frame(width: 72, height: 24)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 464)
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func presentation(_ title: String, inWindow: Binding<Bool>) -> some View {
        options(title, selection: inWindow) {
            Text("Overlay").frame(maxWidth: .infinity).tag(false)
            Text("Popup").frame(maxWidth: .infinity).tag(true)
        }
    }

    private func options<Value: Hashable, Content: View>(
        _ title: String,
        selection: Binding<Value>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(selection: selection, content: content) { EmptyView() }
                .pickerStyle(.segmented)
                .frame(width: 230)
        }
    }
}
