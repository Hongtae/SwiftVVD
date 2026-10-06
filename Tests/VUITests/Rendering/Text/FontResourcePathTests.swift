import Dispatch
import Foundation
import Synchronization
import XCTest
@testable import VUI

final class FontResourcePathTests: XCTestCase {
    private func fixture(files: [String]) throws -> (FontResourceCatalog, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("font-resource-path-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }

        func descriptor(_ file: String) -> [String: Any] {
            ["sources": [["file": file, "faceIndex": 0, "weight": 400]],
             "syntheticWeight": false]
        }
        var fonts = Dictionary(uniqueKeysWithValues: files.enumerated().map {
            ("Font\($0.offset)", descriptor($0.element))
        })
        fonts["Terminal"] = descriptor(try XCTUnwrap(files.first))
        let configuration = try FontFallbackConfiguration(data: JSONSerialization.data(withJSONObject: [
            "version": 2, "fonts": fonts, "defaultLocale": "en",
            "designs": ["default": ["systemFont": "Font0", "locales": ["en": ["Font0"]]]],
            "missingGlyphFont": "Terminal"
        ]))
        return (FontResourceCatalog(configuration: configuration, resourceDirectory: directory), directory)
    }

    private func createFile(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Selection requires availability, not valid font metadata or a realized face.
        try Data([0]).write(to: url)
    }

    func testDeclaredResourcePathsPreserveLiteralSpellingAndCollectionIndices() throws {
        let files = ["Plain.ttf", "space directory/face name.ttf", "한글/글꼴.ttf",
                     "percent %25/face%20name.ttf", "literal%2F.ttf", "axis,wght,wdth.ttf"]
        let (catalog, directory) = try fixture(files: files)
        for file in files {
            let url = directory.standardizedFileURL.appendingPathComponent(file)
            try createFile(url)
            for index in [0, 1, 7, 0xffff] {
                let resource = try XCTUnwrap(catalog.resource(file: file, index: index), file)
                XCTAssertEqual(resource, BundledFontResource(url: url, faceIndex: index), file)
                XCTAssertEqual(resource.url.absoluteString, url.absoluteString, file)
                XCTAssertEqual(resource.url.path, url.path, file)
            }
            for index in [Int.min, -1, 0x10000, Int.max] {
                XCTAssertNil(catalog.resource(file: file, index: index), "\(file): \(index)")
            }
        }
    }

    func testMissingResourceStaysUnavailableForTheCatalogLifetime() throws {
        let files = ["space name.ttf", "한글.ttf", "literal%20name.ttf"]
        let (catalog, directory) = try fixture(files: files)
        for file in files {
            let url = directory.standardizedFileURL.appendingPathComponent(file)
            XCTAssertNil(catalog.resource(file: file, index: 0xffff))
            try createFile(url)
            XCTAssertNil(catalog.resource(file: file, index: 0xffff))
        }
    }

    func testAvailableResourceDoesNotRepeatFileInspection() throws {
        let file = "space 한글 %20.ttf"
        let (catalog, directory) = try fixture(files: [file])
        let url = directory.standardizedFileURL.appendingPathComponent(file)
        try createFile(url)
        let expected = try XCTUnwrap(catalog.resource(file: file, index: 0))
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(catalog.resource(file: file, index: 0), expected)
        XCTAssertEqual(catalog.resource(file: file, index: 7)?.url, expected.url)
        // Actual loading is responsible for rejecting a resource that later fails.
    }

    func testUndeclaredPathsAndEquivalentSpellingsDoNotBecomeAliases() throws {
        let files = ["nested/Font.ttf", "literal%20name.ttf"]
        let (catalog, directory) = try fixture(files: files)
        for file in files + ["Undeclared.ttf", "literal name.ttf"] {
            try createFile(directory.appendingPathComponent(file))
        }
        for file in ["Undeclared.ttf", "literal name.ttf", "nested/./Font.ttf",
                     "nested/../nested/Font.ttf", "nested//Font.ttf", "nested/%46ont.ttf"] {
            XCTAssertNil(catalog.resource(file: file, index: 0), file)
        }
        for file in files {
            XCTAssertEqual(catalog.resource(file: file, index: 0)?.url,
                           directory.standardizedFileURL.appendingPathComponent(file))
        }
    }

    func testConcurrentResourceLookupKeepsCatalogPathsIndependent() throws {
        let file = "same %20 한글.ttf"
        let (first, firstDirectory) = try fixture(files: [file])
        let (second, secondDirectory) = try fixture(files: [file])
        let firstURL = firstDirectory.standardizedFileURL.appendingPathComponent(file)
        let secondURL = secondDirectory.standardizedFileURL.appendingPathComponent(file)
        try createFile(firstURL)
        try createFile(secondURL)
        let indices = [0, 1, 7, 0xffff]
        let expected = indices.flatMap {
            [BundledFontResource(url: firstURL, faceIndex: $0),
             BundledFontResource(url: secondURL, faceIndex: $0)]
        }
        let results = Mutex<[[BundledFontResource?]]>([])
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            let resources = indices.flatMap {
                [first.resource(file: file, index: $0), second.resource(file: file, index: $0)]
            }
            results.withLock { $0.append(resources) }
        }
        let snapshots = results.withLock { $0 }
        XCTAssertEqual(snapshots.count, 24)
        XCTAssertTrue(snapshots.allSatisfy { $0 == expected.map(Optional.some) })
        try FileManager.default.removeItem(at: firstURL)
        XCTAssertEqual(first.resource(file: file, index: 0)?.url, firstURL)
        XCTAssertEqual(second.resource(file: file, index: 0)?.url, secondURL)
    }
}
