//
//  File: PathPickerView.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VUI

private struct PathPickerModeKey: EnvironmentKey {
    static let defaultValue = PathPicker.Mode.automatic
}

extension EnvironmentValues {
    var pathPickerMode: PathPicker.Mode {
        get { self[PathPickerModeKey.self] }
        set { self[PathPickerModeKey.self] = newValue }
    }
}

struct PathPickerView: View {
    let browser: PathPickerBrowser
    @State private var snapshot: PathPickerBrowser.Snapshot
    @State private var draft: String?

    init(browser: PathPickerBrowser) {
        self.browser = browser
        _snapshot = State(initialValue: browser.initial)
    }

    private var canOpen: Bool {
        snapshot.canConfirm && draft == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(browser.request.picksFolder ? "Open Folder" : "Open File")
                    .font(.system(.headline))
                Spacer()
                Toggle("Show hidden", isOn: Binding(
                    get: { snapshot.showsHidden },
                    set: { browse(snapshot.directory, showsHidden: $0) }
                ))
            }

            HStack {
                Button("Up") { browse(snapshot.directory.deletingLastPathComponent()) }
                TextField("Folder path", text: Binding(
                    get: { draft ?? snapshot.directory.path },
                    set: { draft = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
                .frame(maxWidth: .infinity)
                Button("Go", action: go)
            }

            Divider()
            contents
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()

            HStack {
                status
                Spacer()
                Button("Cancel") {
                    Task { @MainActor [browser] in browser.cancel() }
                }
                Button("Open") {
                    Task { @MainActor [browser] in browser.confirm() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canOpen)
                .opacity(canOpen ? 1 : 0.45)
            }
        }
        .padding(18)
        .frame(width: 600, height: 428)
        .onAppear {
            let state = $snapshot
            Task { @MainActor [browser] in
                browser.start { state.wrappedValue = $0 }
            }
        }
        .onDisappear {
            Task { @MainActor [browser] in browser.cancel() }
        }
    }

    @ViewBuilder
    private var status: some View {
        if let error = snapshot.error {
            Text(error).foregroundColor(.red)
        } else if snapshot.checking {
            Text("Checking…").foregroundColor(.secondary)
        } else if let selected = snapshot.candidate {
            Text(selected.lastPathComponent).lineLimit(1)
        }
    }

    @ViewBuilder
    private var contents: some View {
        if snapshot.loading {
            Text("Loading…").foregroundColor(.secondary)
        } else if snapshot.entries.isEmpty && snapshot.error == nil {
            Text("No matching files").foregroundColor(.secondary)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(snapshot.entries) { entry in
                        row(entry)
                    }
                }
            }
            .id(snapshot.listingID)
        }
    }

    private func row(_ entry: PathPickerBrowser.Entry) -> some View {
        let url = entry.url
        let current = url == snapshot.directory
        return HStack(spacing: 8) {
            Button {
                if entry.isFolder && !browser.request.picksFolder {
                    browse(url)
                } else {
                    draft = nil
                    Task { @MainActor [browser] in browser.select(url) }
                }
            } label: {
                HStack {
                    Text(current ? "Current folder" : url.lastPathComponent).lineLimit(1)
                    Spacer()
                    if entry.isFolder && !browser.request.picksFolder {
                        Text("Folder").foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if entry.isFolder && browser.request.picksFolder && !current {
                Button("Browse") { browse(url) }
            }
        }
        .background {
            SelectionBackground(url: url, snapshot: $snapshot)
        }
    }

    private struct SelectionBackground: View {
        let url: URL
        @Binding var snapshot: PathPickerBrowser.Snapshot

        var body: some View {
            snapshot.candidate == url ? Color.blue.opacity(0.2) : Color.clear
        }
    }

    private func go() {
        guard let draft, !draft.isEmpty else {
            browse(snapshot.directory)
            return
        }
        let url = URL(fileURLWithPath: draft, isDirectory: true, relativeTo: snapshot.directory)
        browse(url.standardizedFileURL)
    }

    private func browse(_ url: URL, showsHidden: Bool? = nil) {
        draft = nil
        Task { @MainActor [browser] in
            browser.browse(url, showsHidden: showsHidden)
        }
    }
}
