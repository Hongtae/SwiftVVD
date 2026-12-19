//
//  File: AppWindowsController.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

// AppWindowsController manages statically declared scene WindowControllers for the app.
// Dynamic presentation children such as popovers, modals, and sheets are owned
// directly by their parent WindowController, not by this static-scene registry.
class AppWindowsController: @unchecked Sendable {

    private struct WindowLifetimeEntry: @unchecked Sendable {
        var controller: WeakBox<WindowController>
        var viewGraph: WeakBox<ViewGraph>
        var graph: WeakBox<_AGGraph>
        var sceneResources: WeakBox<SceneResources>
    }

    private struct RootCommandFocusState: @unchecked Sendable {
        var activeRoot: ObjectIdentifier?
        var values: [ObjectIdentifier: FocusedValues] = [:]
    }

    private let rootCommandFocusState = Mutex(RootCommandFocusState())
    private let windowLifetimeEntries = Mutex<[WindowLifetimeEntry]>([])

    // WindowGroup: array because openWindow() can open multiple instances per key.
    var mainWindowControllers: [WindowKey: [WindowController]] = [:]

    // Window scene: single instance per key.
    var singleWindowControllers: [WindowKey: WindowController] = [:]

    // Reserved for statically declared auxiliary scenes.
    var auxiliaryWindowControllers: [WindowKey: WindowController] = [:]

    // Settings scene — at most one app-wide.
    var settingsWindowController: WindowController? = nil

    // Controllers that have been closed but may be restored.
    var dismissedWindowControllers: [WindowController] = []

    // Tracks the number of open windows per key (for openWindow action).
    var windowCounts: [WindowKey: UInt32] = [:]

    // Cascade offset per key — applied when opening successive windows of the same type.
    var cascadeNumbers: [WindowKey: UInt32] = [:]
    var auxiliaryCascadeNumber: UInt32 = 0

    // All currently live static-scene controllers (flattened across all registries).
    // Dynamic children (sheets, popovers, modals) are NOT included here — they are
    // owned by their parent WindowController.
    var allWindowControllers: [WindowController] {
        var result: [WindowController] = []
        mainWindowControllers.values.forEach { result.append(contentsOf: $0) }
        singleWindowControllers.values.forEach { result.append($0) }
        auxiliaryWindowControllers.values.forEach { result.append($0) }
        if let s = settingsWindowController { result.append(s) }
        return result
    }

    func registerForAppTermination(_ controller: WindowController) {
        let viewGraph = controller.viewGraph
        let graph = viewGraph.data.graph
        windowLifetimeEntries.withLock { entries in
            entries.removeAll {
                $0.graph.base == nil || $0.graph.base === graph
            }
            entries.append(WindowLifetimeEntry(
                controller: WeakBox(controller),
                viewGraph: WeakBox(viewGraph),
                graph: WeakBox(graph),
                sceneResources: WeakBox(controller.sceneResources)
            ))
        }
    }

    @MainActor
    func invalidateForAppTermination() {
        // Dynamic presentation controllers leave their parent's active child
        // list when dismissed. Keep only weak app-lifetime records so terminal
        // cleanup can still reach a graph retained by one of its own nodes.
        let lifetimeEntries = windowLifetimeEntries.withLock { entries in
            defer { entries.removeAll() }
            return entries
        }
        var seen: Set<ObjectIdentifier> = []
        let registeredControllers = lifetimeEntries.compactMap {
            $0.controller.base
        }
        let controllers = (
            allWindowControllers +
            dismissedWindowControllers +
            registeredControllers
        )
            .filter { seen.insert(ObjectIdentifier($0)).inserted }

        for controller in controllers {
            controller.invalidateForAppTermination()
        }

        // A controller or ViewGraph may already have been released while its
        // raw graph remains in a graph-owned closure cycle. Tear down each
        // surviving layer independently; all operations are terminal and
        // idempotent for application shutdown.
        for entry in lifetimeEntries {
            entry.viewGraph.base?.invalidate()
            if let graph = entry.graph.base {
                _AGGraph.withCurrent(graph) {
                    graph.invalidateAllNodes()
                }
            }
            entry.sceneResources.base?.purgeResources(reason: .appTermination)
        }

        mainWindowControllers.removeAll()
        singleWindowControllers.removeAll()
        auxiliaryWindowControllers.removeAll()
        settingsWindowController = nil
        dismissedWindowControllers.removeAll()
        windowCounts.removeAll()
        cascadeNumbers.removeAll()
        auxiliaryCascadeNumber = 0
        rootCommandFocusState.withLock {
            $0 = RootCommandFocusState()
        }
    }

    // One source can feed multiple roots, so schedule each shared source once.
    func scheduleRootCommandsRefreshForKeyBindings() {
        var sources: [
            ObjectIdentifier: WindowController.RootCommandsSource
        ] = [:]
        for root in allWindowControllers {
            guard let source = root.rootCommandsSource,
                  source.owner === self else {
                continue
            }
            sources[ObjectIdentifier(source)] = source
        }
        for source in sources.values {
            source.scheduleRefreshForRoots()
        }
    }

    // Synchronizes the controller registries against the current SceneList,
    // and applies runtime window configuration overrides to all live controllers.
    // Must be called from outside an AG context; internally activates `graph`
    // to pull-evaluate the AG nodes.
    func syncWindowControllers(
        sceneListAttr: Attribute<[SceneList.Item]>?,
        commandsListAttr: Attribute<CommandsList>?,
        rootEnvironmentAttr: Attribute<EnvironmentValues>,
        focusedValuesAttr: Attribute<FocusedValues>,
        configurationOverrideAttr: Attribute<WindowConfiguration.Override>? = nil,
        in graph: _AGGraph
    ) {
        guard let attr = sceneListAttr else { return }

        let rootCommandsSource = WindowController.RootCommandsSource(
            owner: self,
            graph: graph,
            commandsList: commandsListAttr,
            environment: rootEnvironmentAttr,
            focusedValues: focusedValuesAttr
        )

        _AGGraph.withCurrent(graph) {
            let items = attr.value
            let activeKeys = Set(items.map { $0.windowKey })

            // Open: create a controller for each newly-appearing item.
            for item in items {
                let makeWC = {
                    let wc = item.makeController(item.environment)
                    wc.sceneConfiguration = item.sceneConfiguration
                    return wc
                }
                switch item.kind {
                case .main:
                    if mainWindowControllers[item.windowKey] == nil {
                        mainWindowControllers[item.windowKey] = [makeWC()]
                    }
                case .single:
                    if singleWindowControllers[item.windowKey] == nil {
                        singleWindowControllers[item.windowKey] = makeWC()
                    }
                case .settings:
                    if settingsWindowController == nil {
                        settingsWindowController = makeWC()
                    }
                case .auxiliary:
                    if auxiliaryWindowControllers[item.windowKey] == nil {
                        auxiliaryWindowControllers[item.windowKey] = makeWC()
                    }
                }
            }

            // Close: remove controllers whose window keys disappeared.
            mainWindowControllers      = mainWindowControllers.filter      { activeKeys.contains($0.key) }
            singleWindowControllers    = singleWindowControllers.filter    { activeKeys.contains($0.key) }
            auxiliaryWindowControllers = auxiliaryWindowControllers.filter { activeKeys.contains($0.key) }
            if !items.contains(where: { $0.kind == .settings }) {
                settingsWindowController = nil
            }

            // An absent preference removes any override left by a previous sync.
            let configurationOverride = configurationOverrideAttr?.value ?? .init()
            for windowController in allWindowControllers {
                if let item = items.first(where: {
                    $0.windowKey == windowController.scene
                }) {
                    windowController.sceneConfiguration = item.sceneConfiguration
                    windowController.setRootSceneEnvironment(item.environment)
                }
                windowController.setRootCommandsSource(rootCommandsSource)
                windowController.configurationOverride = configurationOverride
            }

            let liveRootIDs = Set(
                allWindowControllers.map(ObjectIdentifier.init)
            )
            rootCommandFocusState.withLock { state in
                state.values = state.values.filter {
                    liveRootIDs.contains($0.key)
                }
                if let activeRoot = state.activeRoot,
                   !liveRootIDs.contains(activeRoot) {
                    state.activeRoot = nil
                }
            }
        }
    }

    func rootWindowDidActivate(_ root: WindowController) {
        guard root.parentWindow == nil,
              let source = root.rootCommandsSource,
              source.owner === self else {
            return
        }
        let values = root.resolvedFocusedValues
        rootCommandFocusState.withLock { state in
            let id = ObjectIdentifier(root)
            state.activeRoot = id
            state.values[id] = values
        }
        publishRootCommandFocus(values, through: source)
    }

    func updateWindowFocus(
        _ root: WindowController,
        values: FocusedValues
    ) {
        guard root.parentWindow == nil,
              let source = root.rootCommandsSource,
              source.owner === self else {
            return
        }
        let shouldPublish = rootCommandFocusState.withLock { state in
            let id = ObjectIdentifier(root)
            state.values[id] = values
            return state.activeRoot == id
        }
        if shouldPublish {
            publishRootCommandFocus(values, through: source)
        }
    }

    func rootWindowDidClose(_ root: WindowController) {
        guard root.parentWindow == nil,
              let source = root.rootCommandsSource,
              source.owner === self else {
            return
        }
        let replacement: FocusedValues? = rootCommandFocusState.withLock {
            state in
            let id = ObjectIdentifier(root)
            state.values.removeValue(forKey: id)
            guard state.activeRoot == id else { return nil }

            let replacement = allWindowControllers.first { controller in
                controller !== root
                    && controller.windowContext?.state.activated == true
            }
            state.activeRoot = replacement.map(ObjectIdentifier.init)
            if let replacement {
                let replacementID = ObjectIdentifier(replacement)
                let values = state.values[replacementID]
                    ?? replacement.resolvedFocusedValues
                state.values[replacementID] = values
                return values
            }
            return FocusedValues()
        }
        if let replacement {
            publishRootCommandFocus(replacement, through: source)
        }
    }

    var activeRootToolbarCommandContext: RootToolbarCommandContext? {
        rootCommandFocusState.withLock { state in
            guard let activeRoot = state.activeRoot else { return nil }
            return state.values[activeRoot]?.rootToolbarCommandContext
        }
    }

    var activeRootSidebarCommandContext: RootSidebarCommandContext? {
        rootCommandFocusState.withLock { state in
            guard let activeRoot = state.activeRoot else { return nil }
            return state.values[activeRoot]?.rootSidebarCommandContext
        }
    }

    func performRootToolbarCommand(_ command: RootToolbarCommand) {
        // A Commands body is app-owned. Resolve its fallback action against the
        // currently active static root instead of retaining whichever root last
        // materialized the shared menu.
        let activeRoot = activeRootWindowController()
        guard let activeRoot else { return }

        activeRoot.enqueueInputAction { [weak activeRoot] in
            activeRoot?.performRootToolbarCommand(command)
        }
        activeRoot.requestUpdate(after: 0)
    }

    func performRootSidebarCommand() {
        let activeRoot = activeRootWindowController()
        guard let activeRoot else { return }

        activeRoot.enqueueInputAction { [weak activeRoot] in
            activeRoot?.resolvedFocusedValues
                .rootSidebarCommandContext?
                .toggleSidebar()
        }
        activeRoot.requestUpdate(after: 0)
    }

    func canPerformRootTextEditingCommand(
        _ command: TextEditingCommand
    ) -> Bool {
        activeRootWindowController()?
            .canPerformTextEditingCommand(command) == true
    }

    func performRootTextEditingCommand(_ command: TextEditingCommand) {
        guard let activeRoot = activeRootWindowController() else { return }

        // The menu belongs to the app graph. Resolve both the active root and
        // its focused responder again on the input lane so a stale menu item
        // cannot retain a responder from a previously active window.
        activeRoot.enqueueInputAction { [weak activeRoot] in
            activeRoot?.performTextEditingCommand(command)
        }
        activeRoot.requestUpdate(after: 0)
    }

    func performRootTextFormattingCommand(_ command: TextFormattingCommand) {
        guard let activeRoot = activeRootWindowController() else { return }

        // The app Commands graph owns the menu snapshot. Resolve the active
        // root and its focused formatting responder again on selection.
        activeRoot.enqueueInputAction { [weak activeRoot] in
            activeRoot?.performTextFormattingCommand(command)
        }
        activeRoot.requestUpdate(after: 0)
    }

    private func activeRootWindowController() -> WindowController? {
        let activeRootID = rootCommandFocusState.withLock(\.activeRoot)
        return activeRootID.flatMap { activeRootID in
            allWindowControllers.first {
                ObjectIdentifier($0) == activeRootID
            }
        } ?? allWindowControllers.first {
            $0.parentWindow == nil
                && $0.windowContext?.state.activated == true
        }
    }

    private func publishRootCommandFocus(
        _ values: FocusedValues,
        through source: WindowController.RootCommandsSource
    ) {
        source.updateFocusedValues(values)
        source.scheduleRefreshForRoots()
    }
}
