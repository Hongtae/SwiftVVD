//
//  File: PlatformPathPicking.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum PathPickerRequest: Equatable, Sendable {
    case file(allowedExtensions: [String])
    case folder(showsHiddenFolders: Bool?)

    var picksFolder: Bool {
        if case .folder = self { return true }
        return false
    }

    func allowsFile(_ url: URL) -> Bool {
        guard case let .file(extensions) = self else { return false }
        return extensions.isEmpty || extensions.contains {
            $0.caseInsensitiveCompare(url.pathExtension) == .orderedSame
        }
    }

    // A format filter may accept aliases or a manually entered path.
    // Test the actual item before running the caller's validation.
    @concurrent
    func check(_ url: URL) async throws {
        guard url.isFileURL, picksFolder || allowsFile(url) else {
            throw PathPickerError.invalidSelection
        }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
              directory.boolValue == picksFolder else {
            throw PathPickerError.invalidSelection
        }
    }
}

@MainActor
protocol PlatformPathPicking {
    func supports(_ request: PathPickerRequest) -> Bool

    // Validate while the dialog is open. Only the user can confirm a selection.
    func pick(_ selection: PathPickerSelection) async throws -> URL?
}

extension PlatformPathPicking {
    func supports(_ request: PathPickerRequest) -> Bool { true }
}
