//
//  File: PathPicker.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import protocol VVD.Window

enum PathPickerError: LocalizedError, Equatable {
    case unsupportedPlatform
    case ownerClosed
    case invalidSelection
    case unsupportedOptions
    case presentationUnavailable
    case alreadyPresenting

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform: "This system has no platform file picker."
        case .unsupportedOptions: "The platform picker cannot apply these options."
        case .ownerClosed: "The requesting window is closed."
        case .invalidSelection: "Choose an existing item of an allowed type."
        case .presentationUnavailable: "The selection window could not be presented."
        case .alreadyPresenting: "A selection window is already open."
        }
    }
}

@MainActor
final class PathPicker {
    enum Mode: Hashable, Sendable {
        case automatic
        case platform
        case vui
    }

    typealias Validation = @MainActor (URL) async throws -> Void

    typealias Present = @MainActor (PathPickerBrowser?) -> Void

    private let platform: (any PlatformPathPicking)?
    private let defaultMode: Mode
    private let present: Present?
    private var isPresenting = false

    convenience init(for owner: any VVD.Window,
                     defaultMode: Mode = .automatic,
                     present: Present? = nil) {
#if os(macOS) || os(Windows)
        let platform = makePlatformPathPicker(for: owner)
#else
        let platform: (any PlatformPathPicking)? = nil
#endif
        self.init(platform: platform, defaultMode: defaultMode, present: present)
    }

    init(platform: (any PlatformPathPicking)?,
         defaultMode: Mode = .automatic,
         present: Present? = nil) {
        self.platform = platform
        self.defaultMode = defaultMode
        self.present = present
    }

    func pickFile(
        mode: Mode? = nil,
        allowedExtensions: [String] = [],
        validate: Validation? = nil
    ) async throws -> URL? {
        let request = PathPickerRequest.file(allowedExtensions: allowedExtensions)
        return try await pick(request, mode: mode ?? defaultMode, validate: validate)
    }

    func pickFolder(
        mode: Mode? = nil,
        showsHiddenFolders: Bool? = nil,
        validate: Validation? = nil
    ) async throws -> URL? {
        let request = PathPickerRequest.folder(showsHiddenFolders: showsHiddenFolders)
        return try await pick(request, mode: mode ?? defaultMode, validate: validate)
    }

    private func pick(
        _ request: PathPickerRequest,
        mode: Mode,
        validate: Validation?
    ) async throws -> URL? {
        try Task.checkCancellation()
        guard !isPresenting else { throw PathPickerError.alreadyPresenting }
        isPresenting = true
        defer { isPresenting = false }

        let selection = PathPickerSelection(request, validate: validate)
        defer { selection.select(nil) }
        let result: URL?
        if mode != .vui, let platform, platform.supports(request) {
            result = try await platform.pick(selection)
        } else if mode == .platform {
            throw platform == nil ? PathPickerError.unsupportedPlatform : .unsupportedOptions
        } else if let present {
            result = try await PathPickerBrowser(selection: selection).pick(present: present)
        } else {
            throw PathPickerError.presentationUnavailable
        }
        try Task.checkCancellation()
        guard let result else { return nil }
        guard selection.isConfirmed(result) else { throw PathPickerError.invalidSelection }
        return result
    }
}
