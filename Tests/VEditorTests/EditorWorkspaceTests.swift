import Foundation
import XCTest
@testable import VEditor

final class EditorWorkspaceTests: XCTestCase {
    func testSampleWorkspaceInitialSelectionResolvesToEditorAndInspectorFile() {
        let workspace = EditorWorkspace.sample
        let file = workspace.file(id: workspace.initialSelectedFileID)

        XCTAssertEqual(workspace.projectName, "SampleGame")
        XCTAssertEqual(file?.name, "Game.swift")
        XCTAssertEqual(file?.kind, .swiftSource)
        XCTAssertFalse(file?.previewLines.isEmpty ?? true)
    }

    func testUnknownOrEmptySelectionHasNoSelectedFile() {
        let workspace = EditorWorkspace.sample

        XCTAssertNil(workspace.file(id: nil))
        XCTAssertNil(workspace.file(id: "Sources/Missing.swift"))
    }

    func testMeshPreviewResolvesTheBundledModelIndependentlyOfTheScene() throws {
        let workspace = EditorWorkspace.sample
        let scene = try XCTUnwrap(workspace.file(id: "Scenes/Main.scene"))
        XCTAssertEqual(scene.kind, .scene)
        XCTAssertTrue(scene.kind.hasViewport)
        let mesh = try XCTUnwrap(workspace.file(id: "Assets/Duck.mesh"))
        XCTAssertEqual(mesh.name, "Duck.mesh")
        XCTAssertTrue(mesh.kind.hasViewport)
        guard case let .mesh(url) = mesh.kind else { return XCTFail("Expected a mesh source") }
        let bundled = try XCTUnwrap(Bundle.module.url(forResource: "Duck",
                                                       withExtension: "glb",
                                                       subdirectory: "MeshPreview"))
        XCTAssertEqual(url.standardizedFileURL, bundled.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: url).prefix(4), Data("glTF".utf8))
        XCTAssertEqual(workspace.files.filter { $0.kind.hasViewport }.count, 2)
    }
}
