import Foundation
import XCTest
import VUI
@testable import VEditor

final class PathPickerTests: XCTestCase {
    @MainActor
    func testAutomaticFileSelectionChecksExtensionBeforeValidation() async throws {
        let files = try PickerFixtures()
        let platform = TestPathPicker()
        let picker = PathPicker(platform: platform)
        platform.candidates = [files.model]
        var validated: [URL] = []
        let result = try await picker.pickFile(allowedExtensions: ["glb", "gltf"]) {
            validated.append($0)
        }
        XCTAssertEqual(platform.requests, [.file(allowedExtensions: ["glb", "gltf"])])
        XCTAssertEqual(result, files.model)
        XCTAssertEqual(validated, [files.model])

        for invalid in [files.model, files.folder, files.missing, files.remote] {
            platform.candidates = [invalid]
            let rejected = try await picker.pickFile(allowedExtensions: ["json"]) {
                validated.append($0)
            }
            XCTAssertNil(rejected)
        }
        XCTAssertEqual(validated, [files.model])
    }

    @MainActor
    func testFolderOptionsAndUserCancellation() async throws {
        let platform = TestPathPicker()
        let picker = PathPicker(platform: platform)
        for showHidden in [nil, true, false] {
            let folder = try await picker.pickFolder(
                mode: .platform,
                showsHiddenFolders: showHidden
            ) { _ in
                XCTFail("Dismissing without selecting a candidate must skip validation")
            }
            XCTAssertNil(folder)
        }
        XCTAssertEqual(platform.requests, [
            .folder(showsHiddenFolders: nil),
            .folder(showsHiddenFolders: true),
            .folder(showsHiddenFolders: false)
        ])
    }

    @MainActor
    func testExplicitPlatformRequiresAnAvailablePicker() async throws {
        let picker = PathPicker(platform: nil)
        do {
            _ = try await picker.pickFolder(mode: .platform)
            XCTFail("An unsupported platform must throw")
        } catch PathPickerError.unsupportedPlatform {}
    }

    @MainActor
    func testAutomaticFallbackPrecedesPresentationAndNeverRetriesCancellation() async throws {
        let platform = TestPathPicker()
        var presented: [PathPickerRequest] = []
        let picker = PathPicker(platform: platform) { browser in
            guard let browser else { return }
            presented.append(browser.request)
            browser.cancel()
        }
        platform.available = false
        do {
            _ = try await picker.pickFolder(mode: .platform, showsHiddenFolders: false)
            XCTFail("An explicit platform request may not silently switch modes")
        } catch PathPickerError.unsupportedOptions {}
        XCTAssertTrue(presented.isEmpty)
        _ = try await picker.pickFolder(showsHiddenFolders: false)
        platform.available = true
        _ = try await picker.pickFile(mode: .vui)
        _ = try await picker.pickFolder()
        XCTAssertEqual(presented, [.folder(showsHiddenFolders: false), .file(allowedExtensions: [])])
        XCTAssertEqual(platform.requests, [.folder(showsHiddenFolders: nil)])
    }

    @MainActor
    func testCommandsLogValidationAndOnlyTheConfirmedResult() async throws {
        let files = try PickerFixtures()
        let platform = TestPathPicker()
        let picker = PathPicker(platform: platform)
        var messages: [String] = []

        platform.candidates = [files.model, files.first]
        try await EditorPathCommand.openFile.run(using: picker) { messages.append($0) }
        XCTAssertEqual(messages, [
            "PathPicker file validation succeeded: \(files.model.path)",
            "PathPicker file validation succeeded: \(files.first.path)",
            "PathPicker result: \"\(files.first.path)\" selected."
        ])
        messages.removeAll()
        platform.candidates = [files.folder]
        try await EditorPathCommand.openFolder.run(using: picker) { messages.append($0) }
        XCTAssertEqual(messages, [
            "PathPicker folder validation succeeded: \(files.folder.path)",
            "PathPicker result: \"\(files.folder.path)\" selected."
        ])
        XCTAssertEqual(platform.requests, [.file(allowedExtensions: []), .folder(showsHiddenFolders: true)])

        messages.removeAll()
        platform.cancel = true
        try await EditorPathCommand.openFolder.run(using: picker) { messages.append($0) }
        XCTAssertEqual(messages, ["PathPicker folder validation succeeded: \(files.folder.path)"])
    }

    @MainActor
    func testPlatformCannotReturnAnUnconfirmedOrSubstitutedCandidate() async throws {
        let files = try PickerFixtures()
        let platform = TestPathPicker()
        let picker = PathPicker(platform: platform)
        platform.candidates = [files.first]
        for other in [files.first, files.second] {
            platform.cancel = other == files.first
            platform.substitute = other
            do {
                _ = try await picker.pickFile()
                XCTFail("The result must be the user's confirmed URL")
            } catch PathPickerError.invalidSelection {}
        }
    }

    @MainActor
    func testRepeatedConfirmationWhileCheckingConsumesOneDecision() async throws {
        let files = try PickerFixtures()
        let gate = ValidationGate()
        let selection = PathPickerSelection(.file(allowedExtensions: []), validate: gate.wait)
        let url = files.first
        selection.select(url)
        try await waitUntil { gate.calls.count == 1 }
        for _ in 0..<3 {
            selection.select(url)
            XCTAssertEqual(selection.confirm(url), .checking)
            XCTAssertNil(selection.takePendingDecision())
        }
        XCTAssertFalse(selection.isConfirmed(url))
        gate.finish(0)
        try await waitUntil { selection.status(for: url) == .approved }
        let accepted = try XCTUnwrap(selection.takePendingDecision())
        XCTAssertEqual(accepted.url, url)
        XCTAssertEqual(accepted.status, .approved)
        XCTAssertTrue(selection.isConfirmed(url))
        XCTAssertNil(selection.takePendingDecision())
        XCTAssertEqual(gate.calls, [url])
    }

    @MainActor
    func testErrorArrivingAfterConfirmIsReusedUntilSelectionChanges() async throws {
        let files = try PickerFixtures()
        let gate = ValidationGate()
        let selection = PathPickerSelection(.file(allowedExtensions: []), validate: gate.wait)
        let url = files.first
        selection.select(url)
        try await waitUntil { gate.calls.count == 1 }
        XCTAssertEqual(selection.confirm(url), .checking)
        gate.finish(0, error: InvalidProject())
        try await waitUntil { selection.status(for: url) != .checking }
        let rejection = PathPickerSelection.Status.rejected("The project is damaged.")
        XCTAssertEqual(selection.takePendingDecision()?.status, rejection)
        XCTAssertNil(selection.takePendingDecision())
        selection.select(url)
        XCTAssertEqual(selection.confirm(url), rejection)
        XCTAssertEqual(gate.calls, [url])
        XCTAssertFalse(selection.isConfirmed(url))
        selection.select(nil)
        XCTAssertNil(selection.status(for: url))
    }

    @MainActor
    func testOnlyRetainedCandidatesKeepValidationAndFailure() async throws {
        let files = try PickerFixtures()
        var calls: [URL: Int] = [:]
        let selection = PathPickerSelection(.file(allowedExtensions: [])) { url in
            calls[url, default: 0] += 1
            if url == files.broken { throw InvalidProject() }
        }
        selection.select([files.first, files.second, files.broken])
        try await waitUntil { calls.count == 3 }
        selection.select([files.model, files.second, files.broken])
        try await waitUntil { calls.count == 4 }
        XCTAssertNil(selection.status(for: files.first))
        XCTAssertEqual(selection.status(for: files.second), .approved)
        XCTAssertEqual(selection.status(for: files.broken), .rejected("The project is damaged."))
        XCTAssertEqual(calls, [files.first: 1, files.second: 1, files.model: 1, files.broken: 1])
        selection.select(files.first)
        try await waitUntil { calls[files.first] == 2 }
        XCTAssertFalse(selection.isConfirmed(files.first))
        XCTAssertEqual(selection.confirm(files.first), .approved)
    }

    @MainActor
    func testStaleApprovalsAndFailuresCannotFinishAReselectedURL() async throws {
        let files = try PickerFixtures()
        let gate = ValidationGate()
        let selection = PathPickerSelection(.file(allowedExtensions: []), validate: gate.wait)
        selection.select(files.first)
        try await waitUntil { gate.calls.count == 1 }
        XCTAssertEqual(selection.confirm(files.first), .checking)
        selection.select(files.second)
        try await waitUntil { gate.calls.count == 2 }
        selection.select(files.first)
        try await waitUntil { gate.calls.count == 3 }
        gate.finish(0)
        gate.finish(1, error: InvalidProject())
        try await waitUntil { gate.finished == 2 }
        XCTAssertEqual(selection.status(for: files.first), .checking)
        XCTAssertNil(selection.status(for: files.second))
        XCTAssertNil(selection.takePendingDecision())
        gate.finish(2)
        try await waitUntil { selection.status(for: files.first) == .approved }
        XCTAssertNil(selection.takePendingDecision())
        XCTAssertFalse(selection.isConfirmed(files.first))
        XCTAssertEqual(selection.confirm(files.first), .approved)
    }

    @MainActor
    func testPickerInheritsTheEnvironmentUntilTheCallerSpecifiesAMode() async throws {
        var environment = EnvironmentValues()
        XCTAssertEqual(environment.pathPickerMode, .automatic)
        environment.pathPickerMode = .vui
        environment.modalSessionUsingPlatformWindow = true
        environment.presentationChildUsingPlatformWindow = false
        let platform = TestPathPicker()
        var requests: [PathPickerRequest] = []
        let picker = PathPicker(platform: platform, defaultMode: environment.pathPickerMode) { browser in
            guard let browser else { return }
            requests.append(browser.request)
            browser.cancel()
        }
        _ = try await picker.pickFile()
        _ = try await picker.pickFolder(showsHiddenFolders: true)
        _ = try await picker.pickFolder(mode: .automatic)
        _ = try await picker.pickFile(mode: .platform)
        XCTAssertEqual(requests, [.file(allowedExtensions: []), .folder(showsHiddenFolders: true)])
        XCTAssertEqual(platform.requests, [.folder(showsHiddenFolders: nil), .file(allowedExtensions: [])])
        XCTAssertEqual(environment.modalSessionUsingPlatformWindow, true)
        XCTAssertEqual(environment.presentationChildUsingPlatformWindow, false)
    }

    @MainActor
    func testBrowserShowsTheFailureWithoutRemovingTheItemAndWaitsForOpen() async throws {
        let files = try PickerFixtures()
        var calls: [URL] = []
        let selection = PathPickerSelection(.file(allowedExtensions: ["json"])) { url in
            calls.append(url)
            do {
                _ = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: url))
            } catch {
                throw InvalidProject()
            }
        }
        let browser = PathPickerBrowser(selection: selection, directory: files.root)
        let task = Task { try await browser.pick { $0?.start { _ in } } }
        defer { task.cancel() }
        try await waitUntil { !browser.snapshot.entries.isEmpty }
        let items = browser.snapshot.entries
        XCTAssertTrue(try XCTUnwrap(items.first).isFolder)
        // Directory enumeration may resolve a path alias in the temporary
        // directory. Select the actual rows, as a user of the browser does.
        func displayed(_ file: URL) throws -> URL {
            try XCTUnwrap(items.first { $0.url.lastPathComponent == file.lastPathComponent }).url
        }
        let first = try displayed(files.first)
        let second = try displayed(files.second)
        let broken = try displayed(files.broken)
        XCTAssertFalse(items.contains { $0.url.lastPathComponent == files.model.lastPathComponent })
        XCTAssertTrue(calls.isEmpty)

        browser.select(broken)
        browser.confirm()
        XCTAssertFalse(browser.snapshot.canConfirm)
        try await waitUntil { !browser.snapshot.checking }
        XCTAssertEqual(browser.snapshot.candidate, broken)
        XCTAssertEqual(browser.snapshot.error, "The project is damaged.")
        XCTAssertEqual(browser.snapshot.entries, items)
        browser.confirm()
        browser.select(broken)
        XCTAssertFalse(browser.snapshot.canConfirm)
        for url in [first, second] {
            browser.select(url)
            XCTAssertNil(browser.snapshot.error)
            try await waitUntil { browser.snapshot.canConfirm }
            XCTAssertFalse(selection.isConfirmed(url))
        }
        browser.confirm()
        let result = try await task.value
        XCTAssertEqual(result, second)
        XCTAssertEqual(calls, [broken, first, second])
    }

    @MainActor
    func testFolderBrowserOnlyValidatesAnExplicitlySelectedChild() async throws {
        let files = try PickerFixtures()
        var calls: [URL] = []
        let selection = PathPickerSelection(.folder(showsHiddenFolders: true)) { calls.append($0) }
        let browser = PathPickerBrowser(selection: selection, directory: files.root)
        let task = Task { try await browser.pick { $0?.start { _ in } } }
        defer { task.cancel() }
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertFalse(browser.snapshot.canConfirm)
        XCTAssertTrue(browser.snapshot.showsHidden)
        XCTAssertTrue(browser.snapshot.entries.allSatisfy(\.isFolder))
        XCTAssertFalse(browser.snapshot.entries.contains { $0.url == files.root })
        let child = try XCTUnwrap(browser.snapshot.entries.first {
            $0.url.lastPathComponent == files.folder.lastPathComponent
        }?.url)
        XCTAssertTrue(browser.snapshot.entries.contains { $0.url.lastPathComponent == files.hidden.lastPathComponent })
        browser.select(files.root)
        browser.confirm()
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertTrue(calls.isEmpty)
        browser.select(child)
        try await waitUntil { browser.snapshot.canConfirm }
        XCTAssertEqual(browser.snapshot.directory, files.root)
        XCTAssertEqual(browser.snapshot.candidate, child)
        browser.browse(files.root, showsHidden: false)
        try await waitUntil { browser.snapshot.canConfirm }
        XCTAssertFalse(browser.snapshot.showsHidden)
#if !os(Windows)
        // A leading dot alone does not set the Windows hidden attribute.
        XCTAssertFalse(browser.snapshot.entries.contains { $0.url.lastPathComponent == files.hidden.lastPathComponent })
#endif
        XCTAssertEqual(calls, [child])
        browser.browse(child)
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertTrue(browser.snapshot.entries.isEmpty)
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertFalse(browser.snapshot.canConfirm)
        browser.confirm()
        let parent = try XCTUnwrap(browser.snapshot.parentDirectory)
        browser.select(parent)
        XCTAssertNil(browser.snapshot.candidate)
        browser.browse(parent)
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertEqual(calls, [child])
        browser.select(child)
        try await waitUntil { browser.snapshot.canConfirm }
        browser.confirm()
        let result = try await task.value
        XCTAssertEqual(result, child)
        XCTAssertEqual(calls, [child, child])
    }

    @MainActor
    func testFolderShortcutsCanLeaveHomeWithoutConfirmingASelection() async throws {
        let home = try PickerFixtures()
        let documents = try PickerFixtures()
        let downloads = try PickerFixtures()
        let locations = PathPickerBrowser.Locations(home: home.root,
                                                    documents: documents.root,
                                                    downloads: downloads.root)
        var calls: [URL] = []
        let selection = PathPickerSelection(.folder(showsHiddenFolders: true)) { calls.append($0) }
        let browser = PathPickerBrowser(selection: selection, locations: locations)
        let task = Task { try await browser.pick { $0?.start { _ in } } }
        defer { task.cancel() }
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertEqual(browser.snapshot.directory, home.root)
        let selected = try XCTUnwrap(browser.snapshot.entries.first?.url)
        browser.select(selected)
        try await waitUntil { browser.snapshot.canConfirm }

        // These locations are siblings, not children named "Documents" or "Downloads".
        for target in [browser.locations.documents, browser.locations.downloads, browser.locations.home] {
            let directory = try XCTUnwrap(target)
            browser.browse(directory)
            browser.confirm()
            try await waitUntil { !browser.snapshot.loading }
            XCTAssertEqual(browser.snapshot.directory, directory)
            XCTAssertTrue(browser.snapshot.showsHidden)
            XCTAssertNil(browser.snapshot.error)
            XCTAssertNil(browser.snapshot.candidate)
            XCTAssertFalse(browser.snapshot.canConfirm)
            XCTAssertTrue(browser.snapshot.entries.allSatisfy(\.isFolder))
        }
        XCTAssertEqual(calls, [selected])
        browser.cancel()
        let result = try await task.value
        XCTAssertNil(result)
    }

    @MainActor
    func testFilePickerHighlightsTheDepartingRowWithoutValidatingTheFolder() async throws {
        let files = try PickerFixtures()
        var calls: [URL] = []
        let selection = PathPickerSelection(.file(allowedExtensions: ["json"])) { calls.append($0) }
        let browser = PathPickerBrowser(selection: selection, directory: files.root)
        var pages = PathPickerView.Pages(browser.initial)
        let task = Task { try await browser.pick { $0?.start { pages.update($0) } } }
        defer { task.cancel() }
        try await waitUntil { !browser.snapshot.loading }
        let original = browser.snapshot
        XCTAssertNil(pages.previous)
        let folder = try XCTUnwrap(original.entries.first { $0.isFolder }?.url)
        let file = try XCTUnwrap(original.entries.first { !$0.isFolder }?.url)
        browser.select(file)
        try await waitUntil { browser.snapshot.canConfirm }

        browser.browse(folder)
        XCTAssertTrue(browser.snapshot.loading)
        XCTAssertEqual(browser.snapshot.listingID, original.listingID)
        XCTAssertEqual(browser.snapshot.directory, original.directory)
        XCTAssertEqual(browser.snapshot.entries, original.entries)
        XCTAssertEqual(browser.snapshot.highlightedRow, folder)
        XCTAssertEqual(browser.snapshot.navigation, .enter(folder))
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertFalse(browser.snapshot.canConfirm)
        browser.confirm()
        try await waitUntil { !browser.snapshot.loading }
        let childID = browser.snapshot.listingID
        XCTAssertNotEqual(childID, original.listingID)
        XCTAssertEqual(browser.snapshot.directory, folder)
        XCTAssertNil(browser.snapshot.highlightedRow)
        XCTAssertEqual(pages.distance, 1)
        XCTAssertEqual(pages.listings.map(\.listingID), [original.listingID, childID])
        XCTAssertEqual(pages.previous?.highlightedRow, folder)
        pages.finishTransition(to: childID)
        XCTAssertNil(pages.previous)

        browser.browse(try XCTUnwrap(browser.snapshot.parentDirectory))
        XCTAssertEqual(browser.snapshot.navigation, .up)
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertEqual(pages.distance, -1)
        pages.finishTransition(to: childID)
        XCTAssertEqual(pages.previous?.listingID, childID)
        pages.finishTransition(to: browser.snapshot.listingID)
        XCTAssertEqual(pages.distance, 0)
        XCTAssertEqual(pages.listings.count, 1)
        XCTAssertEqual(browser.snapshot.entries, original.entries)
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertEqual(calls, [file])
        browser.cancel()
        let result = try await task.value
        XCTAssertNil(result)
    }

    @MainActor
    func testParentNavigationStaysAvailableWithoutMatchingFiles() async throws {
        let files = try PickerFixtures()
        let selection = PathPickerSelection(.file(allowedExtensions: ["json"])) { _ in
            XCTFail("Navigation must not validate a file")
        }
        let browser = PathPickerBrowser(selection: selection, directory: files.folder)
        let task = Task { try await browser.pick { $0?.start { _ in } } }
        defer { task.cancel() }
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertTrue(browser.snapshot.entries.isEmpty)
        let parent = try XCTUnwrap(browser.snapshot.parentDirectory)
        XCTAssertEqual(parent, files.root)
        browser.browse(parent)
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertFalse(browser.snapshot.canConfirm)
        XCTAssertTrue(browser.snapshot.entries.contains {
            $0.url.lastPathComponent == files.first.lastPathComponent
        })
        browser.cancel()
        let result = try await task.value
        XCTAssertNil(result)
    }

    @MainActor
    func testParentNavigationStopsAtTheRoot() throws {
#if os(Windows)
        let roots = ["file:///C:/", "file://server/share/", "file:////server/share/"]
#else
        let roots = ["file:///"]
#endif
        for root in roots {
            let directory = try XCTUnwrap(URL(string: root))
            var snapshot = PathPickerBrowser.Snapshot(directory: directory, showsHidden: false)
            XCTAssertNil(snapshot.parentDirectory)
            snapshot.directory = directory.appendingPathComponent("subfolder", isDirectory: true)
            XCTAssertEqual(snapshot.parentDirectory, directory)
        }
    }

    @MainActor
    func testTogglingHiddenItemsKeepsTheSelectedFailureAndNavigatingClearsIt() async throws {
        let files = try PickerFixtures()
        var calls: [URL] = []
        let selection = PathPickerSelection(.file(allowedExtensions: ["json"])) { url in
            calls.append(url)
            throw InvalidProject()
        }
        let browser = PathPickerBrowser(selection: selection, directory: files.root)
        let task = Task { try await browser.pick { $0?.start { _ in } } }
        defer { task.cancel() }
        try await waitUntil { !browser.snapshot.loading }
        let initialListing = browser.snapshot.listingID
        let broken = try XCTUnwrap(browser.snapshot.entries.first {
            $0.url.lastPathComponent == files.broken.lastPathComponent
        }?.url)
        browser.select(broken)
        try await waitUntil { browser.snapshot.error != nil }
        XCTAssertEqual(browser.snapshot.listingID, initialListing)
        browser.browse(files.root, showsHidden: true)
        XCTAssertFalse(browser.snapshot.canConfirm)
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertNotEqual(browser.snapshot.listingID, initialListing)
        XCTAssertEqual(browser.snapshot.candidate, broken)
        XCTAssertEqual(browser.snapshot.error, "The project is damaged.")
        XCTAssertEqual(calls, [broken])
        browser.browse(files.folder)
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertNil(browser.snapshot.candidate)
        XCTAssertNil(browser.snapshot.error)
        XCTAssertNil(selection.status(for: broken))
        browser.cancel()
        let result = try await task.value
        XCTAssertNil(result)
    }

    @MainActor
    func testNavigatingDuringValidationDiscardsThePreviousResult() async throws {
        let files = try PickerFixtures()
        let nested = files.folder.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let gate = ValidationGate()
        let selection = PathPickerSelection(.folder(showsHiddenFolders: nil), validate: gate.wait)
        let browser = PathPickerBrowser(selection: selection, directory: files.root)
        let task = Task { try await browser.pick { $0?.start { _ in } } }
        defer { task.cancel() }
        try await waitUntil { !browser.snapshot.loading }
        let folder = try XCTUnwrap(browser.snapshot.entries.first {
            $0.url.lastPathComponent == files.folder.lastPathComponent
        }?.url)
        browser.select(folder)
        try await waitUntil { gate.calls.count == 1 }
        browser.browse(folder)
        try await waitUntil { !browser.snapshot.loading }
        XCTAssertNil(browser.snapshot.candidate)
        let child = try XCTUnwrap(browser.snapshot.entries.first?.url)
        XCTAssertEqual(child.lastPathComponent, nested.lastPathComponent)
        browser.select(child)
        try await waitUntil { gate.calls.count == 2 }
        gate.finish(0, error: InvalidProject())
        try await waitUntil { gate.finished == 1 }
        XCTAssertEqual(browser.snapshot.candidate, child)
        XCTAssertNil(browser.snapshot.error)
        XCTAssertFalse(browser.snapshot.canConfirm)
        gate.finish(1)
        try await waitUntil { browser.snapshot.canConfirm }
        browser.confirm()
        let result = try await task.value
        XCTAssertEqual(gate.calls, [folder, child])
        XCTAssertEqual(result, child)
    }

    @MainActor
    func testPresentationAndTaskCancellationEndTheRequestOnce() async throws {
        var presented: PathPickerBrowser?
        var dismissals = 0
        let picker = PathPicker(platform: nil) { browser in
            presented = browser
            if browser == nil { dismissals += 1 }
        }
        let task = Task { try await picker.pickFile() }
        try await waitUntil { presented != nil }
        let browser = try XCTUnwrap(presented)
        do {
            _ = try await picker.pickFolder()
            XCTFail("An active picker already owns this presentation")
        } catch PathPickerError.alreadyPresenting {}
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Task cancellation must reach the caller")
        } catch is CancellationError {}
        browser.cancel()
        XCTAssertNil(presented)
        XCTAssertEqual(dismissals, 1)
    }
}

@MainActor
private final class TestPathPicker: PlatformPathPicking {
    var requests: [PathPickerRequest] = []
    var candidates: [URL] = []
    var available = true
    var cancel = false
    var substitute: URL?

    func supports(_ request: PathPickerRequest) -> Bool { available }

    func pick(_ selection: PathPickerSelection) async throws -> URL? {
        requests.append(selection.request)
        for url in candidates {
            selection.select(url)
            try await waitUntil { selection.status(for: url) != .checking }
        }
        guard !cancel, let url = candidates.last,
              selection.confirm(url) == .approved else { return substitute }
        return substitute ?? url
    }
}

private struct InvalidProject: LocalizedError {
    var errorDescription: String? { "The project is damaged." }
}

@MainActor
private final class ValidationGate {
    private(set) var calls: [URL] = []
    private(set) var finished = 0
    private var continuations: [CheckedContinuation<Void, Error>] = []

    func wait(_ url: URL) async throws {
        calls.append(url)
        defer { finished += 1 }
        try await withCheckedThrowingContinuation { continuations.append($0) }
    }

    func finish(_ index: Int, error: Error? = nil) {
        if let error {
            continuations[index].resume(throwing: error)
        } else {
            continuations[index].resume()
        }
    }
}

@MainActor
private func waitUntil(_ predicate: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(5)
    while !predicate() {
        try Task.checkCancellation()
        if clock.now >= deadline { throw Timeout() }
        await Task.yield()
    }
}

private struct Timeout: Error {}

private final class PickerFixtures {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    var first: URL { root.appendingPathComponent("Project.json", isDirectory: false) }
    var second: URL { root.appendingPathComponent("Second.json", isDirectory: false) }
    var model: URL { root.appendingPathComponent("Duck.GLB", isDirectory: false) }
    var folder: URL { root.appendingPathComponent("Folder.json", isDirectory: true) }
    var hidden: URL { root.appendingPathComponent(".Hidden", isDirectory: true) }
    var broken: URL { root.appendingPathComponent("Broken.json", isDirectory: false) }
    var missing: URL { root.appendingPathComponent("Missing.json", isDirectory: false) }
    var remote: URL { URL(string: "https://example.invalid/Project.json")! }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: false)
        for url in [first, second, model] {
            try Data(#"{"supported":true}"#.utf8).write(to: url)
        }
        try Data(#"{"supported":tru"#.utf8).write(to: broken)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}
