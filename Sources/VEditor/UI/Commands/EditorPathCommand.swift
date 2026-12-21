//
//  File: EditorPathCommand.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum EditorPathCommand: Sendable {
    case openFile
    case openFolder

    @MainActor
    func run(using picker: PathPicker, log: @escaping (String) -> Void) async throws {
        // Checking a candidate must not open or import it. Users may
        // select a different item or cancel after a successful check.
        let result: URL?
        switch self {
        case .openFile:
            result = try await picker.pickFile { url in
                log("PathPicker file validation succeeded: \(url.path)")
            }
        case .openFolder:
            result = try await picker.pickFolder(showsHiddenFolders: true) { url in
                log("PathPicker folder validation succeeded: \(url.path)")
            }
        }
        if let result {
            log("PathPicker result: \"\(result.path)\" selected.")
        }
    }
}
