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
    typealias Snapshot = PathPickerBrowser.Snapshot

    // Publish both pages together. Only a move to a parent or child retains
    // the previous listing, and only until the last animation sample.
    struct Pages: Sendable {
        private(set) var current: Snapshot
        private(set) var previous: Snapshot?

        init(_ initial: Snapshot) {
            current = initial
        }

        var listings: [Snapshot] {
            if let previous { return [previous, current] }
            return [current]
        }

        var distance: CGFloat {
            guard let previous else { return 0 }
            return previous.navigation == .up ? -1 : 1
        }

        mutating func update(_ next: Snapshot) {
            if current.listingID != next.listingID {
                previous = current.navigation != nil && !next.loading ? current : nil
            }
            current = next
        }

        mutating func finishTransition(to listingID: UUID) {
            if current.listingID == listingID { previous = nil }
        }
    }

    let browser: PathPickerBrowser
    @State private var pages: Pages
    @State private var draft: String?

    init(browser: PathPickerBrowser) {
        self.browser = browser
        _pages = State(initialValue: Pages(browser.initial))
    }

    private var snapshot: Snapshot { pages.current }
    private var isMoving: Bool { pages.previous != nil }

    private var canOpen: Bool {
        snapshot.canConfirm && draft == nil && !isMoving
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
                .disabled(isMoving)
            }

            HStack {
                HStack(spacing: 4) {
                    let locations = browser.locations
                    shortcut("Home", symbol: "home", directory: locations.home)
                    shortcut("Documents", symbol: "text.document", directory: locations.documents)
                    shortcut("Downloads", symbol: "download", directory: locations.downloads)
                }
                .labelStyle(.iconOnly)
                .padding(.trailing, 4)
                Button("Up") {
                    if let parent = snapshot.parentDirectory { browse(parent) }
                }
                .disabled(snapshot.parentDirectory == nil)
                TextField("Folder path", text: Binding(
                    get: { draft ?? snapshot.directory.path },
                    set: { draft = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
                .frame(maxWidth: .infinity)
                Button("Go", action: go)
            }
            .disabled(isMoving)

            contents
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(6)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1)
                }

            HStack(alignment: .bottom) {
                status
                    .frame(minHeight: 32, alignment: .leading)
                Spacer()
                Button {
                    Task { @MainActor [browser] in browser.cancel() }
                } label: {
                    Text("Cancel").frame(width: 72, height: 24)
                }
                Button {
                    Task { @MainActor [browser] in browser.confirm() }
                } label: {
                    Text("Open").frame(width: 72, height: 24)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canOpen)
                .opacity(canOpen ? 1 : 0.45)
            }
        }
        .padding(18)
        .frame(width: 600, height: 428)
        .onAppear {
            let state = $pages
            Task { @MainActor [browser] in
                browser.start { state.wrappedValue.update($0) }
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
        if snapshot.loading && snapshot.navigation == nil {
            Text("Loading…").foregroundColor(.secondary)
        } else {
            // Clip the moving pages to one viewport. Each directory owns
            // its vertical scroll position independently of its neighbors.
            ScrollView([]) {
                let distance = pages.distance
                let destination = snapshot.listingID
                ZStack(alignment: .topLeading) {
                    ForEach(pages.listings, id: \.listingID) { page in
                        let current = page.listingID == destination
                        listing(page)
                            .overlay(alignment: distance < 0 ? .trailing : .leading) {
                                if current && distance != 0 {
                                    Color.secondary.opacity(0.3).frame(width: 1)
                                }
                            }
                            .modifier(PageOffset(pages: current ? distance : 0))
                    }
                }
                .disabled(snapshot.loading || isMoving)
                .modifier(PageSlide(pages: $pages))
            }
        }
    }

    // Mount the new listing before starting the clock. Directory layout
    // can otherwise consume the first few samples of a short animation.
    private struct PageSlide: ViewModifier {
        @Binding var pages: Pages
        @State private var slideID: UUID?

        func body(content: Content) -> some View {
            let state = $pages
            let destination = pages.current.listingID
            let distance = pages.distance
            let sliding = slideID == destination
            return content
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: slideID) { view, progress in
                    view.modifier(PageOffset(pages: sliding ? -distance * progress : 0))
                        .onChange(of: sliding && progress == 1) { _, finished in
                            if finished { state.wrappedValue.finishTransition(to: destination) }
                        }
                } keyframes: { _ in
                    MoveKeyframe(0)
                    LinearKeyframe(1, duration: 0.22, timingCurve: .easeInOut)
                }
                .onChange(of: destination) { _, id in
                    if distance != 0 { slideID = id }
                }
        }
    }

    private struct PageOffset: GeometryEffect, Equatable {
        let pages: CGFloat

        func effectValue(size: CGSize) -> ProjectionTransform {
            ProjectionTransform(CGAffineTransform(translationX: pages * size.width, y: 0))
        }
    }

    private func listing(_ page: Snapshot) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let parent = page.parentDirectory {
                    Button { browse(parent) } label: {
                        itemLabel("..", symbol: "folder", color: .blue)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(page.entries) { entry in
                    row(entry)
                }
                if !browser.request.picksFolder,
                   page.entries.isEmpty, page.error == nil {
                    Text("No matching files").foregroundColor(.secondary)
                }
            }
        }
    }

    private func row(_ entry: PathPickerBrowser.Entry) -> some View {
        let url = entry.url
        return HStack(spacing: 0) {
            if entry.isFolder && browser.request.picksFolder {
                itemButton(entry)
                    .simultaneousGesture(SpatialEventGesture().onEnded { events in
                        if events.contains(where: {
                            $0.phase == .ended && $0.pointer?.button == .primary &&
                                $0.pointer?.clickCount == 2
                        }) {
                            browse(url)
                        }
                    })
            } else {
                itemButton(entry)
            }
            if entry.isFolder {
                Button { browse(url) } label: {
                    Label {
                        Text("Browse")
                    } icon: {
                        Image(systemName: "arrowtriangle.right.fill")
                            .resizable()
                            .frame(width: 24, height: 24)
                    }
                    .labelStyle(.iconOnly)
                    .frame(width: 36, height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background {
            SelectionBackground(url: url, pages: $pages)
        }
    }

    private func itemButton(_ entry: PathPickerBrowser.Entry) -> some View {
        Button {
            if entry.isFolder && !browser.request.picksFolder {
                browse(entry.url)
            } else {
                draft = nil
                Task { @MainActor [browser] in browser.select(entry.url) }
            }
        } label: {
            itemLabel(entry.url.lastPathComponent,
                      symbol: entry.isFolder ? "folder.fill" : "file",
                      color: entry.isFolder ? .blue : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func itemLabel(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .resizable()
                .frame(width: 20, height: 20)
                .foregroundColor(color)
            Text(verbatim: title).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .contentShape(Rectangle())
    }

    private struct SelectionBackground: View {
        let url: URL
        @Binding var pages: Pages

        var body: some View {
            let selected = pages.previous?.highlightedRow ?? pages.current.highlightedRow
            return selected == url ? Color.blue.opacity(0.2) : Color.clear
        }
    }

    private func shortcut(_ title: LocalizedStringKey,
                          symbol: String,
                          directory: URL?) -> some View {
        Button(title, systemImage: symbol) {
            if let directory { browse(directory) }
        }
        .disabled(directory == nil)
        .opacity(directory == nil ? 0.45 : 1)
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
        guard !isMoving else { return }
        draft = nil
        Task { @MainActor [browser] in
            browser.browse(url, showsHidden: showsHidden)
        }
    }
}
