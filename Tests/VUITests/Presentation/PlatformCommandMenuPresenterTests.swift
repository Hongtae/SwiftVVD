import Foundation
import XCTest
@testable import VVD
@testable import VUI

final class PlatformCommandMenuPresenterTests: XCTestCase {
    func testAutomaticPresentationStyleResolvesAtTheRootPresenter() {
#if os(macOS)
        XCTAssertEqual(
            CommandMenuPresentationStyle.automatic.resolvedForRootPresenter,
            .platform
        )
#else
        XCTAssertEqual(
            CommandMenuPresentationStyle.automatic.resolvedForRootPresenter,
            .window
        )
#endif
        XCTAssertEqual(
            CommandMenuPresentationStyle.window.resolvedForRootPresenter,
            .window
        )
        XCTAssertEqual(
            CommandMenuPresentationStyle.platform.resolvedForRootPresenter,
            .platform
        )

        XCTAssertEqual(
            CommandMenuPresentationStyle.window.rootPresenterSelection(
                platformControllerAvailable: nil
            ),
            .window
        )
        XCTAssertEqual(
            CommandMenuPresentationStyle.platform.rootPresenterSelection(
                platformControllerAvailable: nil
            ),
            .pendingPlatformCapability
        )
        XCTAssertEqual(
            CommandMenuPresentationStyle.platform.rootPresenterSelection(
                platformControllerAvailable: true
            ),
            .platform
        )
        XCTAssertEqual(
            CommandMenuPresentationStyle.platform.rootPresenterSelection(
                platformControllerAvailable: false
            ),
            .window
        )
    }

    @MainActor
    func testSnapshotBuilderConvertsItemsAndQueuesActionsOnTheRootHost() throws {
        let counter = PlatformMenuActionCounter()
        let controller = WindowController(
            content: EmptyView(),
            scene: WindowKey(
                namespace: .app,
                sceneID: SceneID(Self.self)
            )
        )
        let withGC: WindowContext.WithGraphicsContext = { _, _ in }
        controller.updateFrame(
            tick: 0,
            delta: 0,
            date: controller.date,
            contentSize: CGSize(width: 200, height: 120),
            shouldDrawFrame: false,
            withGC
        )

        var actionItem = PlatformItemList.Item()
        actionItem.label = NSAttributedString(string: "Run")
        actionItem.platformIdentifier = "run"
        actionItem.toggleState = .mixed
        actionItem.keyboardShortcut = KeyboardShortcut(
            KeyEquivalent("\u{F70B}"),
            modifiers: [.command, .shift]
        )
        actionItem.tooltip = "Run the command"
        actionItem.selectionBehavior = selectionBehavior {
            counter.value += 1
        }

        var submenuChild = PlatformItemList.Item()
        submenuChild.text = NSAttributedString(string: "Unavailable")

        var submenu = PlatformItemList.Item(systemItem: .menu)
        submenu.label = NSAttributedString(string: "More")
        submenu.isEnabled = false
        submenu.wantsPlatformInterfaceValidation = true
        submenu.children = PlatformItemList(items: [submenuChild])

        var sectionChild = PlatformItemList.Item()
        sectionChild.label = NSAttributedString(string: "Section Action")
        sectionChild.selectionBehavior = selectionBehavior {}

        var section = PlatformItemList.Item(systemItem: .section)
        section.label = NSAttributedString(string: "Section")
        section.children = PlatformItemList(items: [sectionChild])

        let input = PendingWindowMenuSnapshot(
            menus: [
                PendingWindowMenu(
                    id: "commands.fixture",
                    title: "Fixture",
                    role: .file,
                    accessKey: "f",
                    items: PlatformItemList(items: [
                        actionItem,
                        PlatformItemList.Item(systemItem: .divider),
                        submenu,
                        section,
                    ])
                ),
            ],
            environment: EnvironmentValues(),
            actionDispatcher: PlatformCommandMenuActionDispatcher(
                owner: controller
            )
        )
        let snapshot = try XCTUnwrap(WindowMenuSnapshotBuilder.build(
            input,
            graphicsDevice: nil
        ))

        let menu = try XCTUnwrap(snapshot.menus.first)
        XCTAssertEqual(menu.id, "commands.fixture")
        XCTAssertEqual(menu.title, "Fixture")
        XCTAssertEqual(menu.role, .file)
        XCTAssertEqual(menu.accessKey, "f")
        XCTAssertEqual(menu.elements.count, 7)

        guard case let .item(run) = menu.elements[0],
              case .separator = menu.elements[1],
              case let .submenu(more) = menu.elements[2],
              case .separator = menu.elements[3],
              case let .item(header) = menu.elements[4],
              case let .item(sectionAction) = menu.elements[5],
              case .separator = menu.elements[6] else {
            return XCTFail("Unexpected platform menu structure")
        }

        XCTAssertEqual(run.id, "commands.fixture/run")
        XCTAssertEqual(run.title, "Run")
        XCTAssertEqual(run.accessKey, "R")
        XCTAssertEqual(run.state, .mixed)
        XCTAssertTrue(run.isEnabled)
        XCTAssertEqual(
            run.shortcut,
            WindowMenu.Shortcut(.f8, modifiers: [.command, .shift])
        )
        XCTAssertEqual(run.toolTip, "Run the command")

        XCTAssertEqual(more.title, "More")
        XCTAssertEqual(more.accessKey, "M")
        XCTAssertTrue(more.isEnabled)
        XCTAssertTrue(more.usesPlatformItemValidation)
        guard case let .item(unavailable) = more.elements.first else {
            return XCTFail("Expected nested menu item")
        }
        XCTAssertFalse(unavailable.isEnabled)
        XCTAssertEqual(unavailable.accessKey, "U")

        XCTAssertEqual(header.title, "Section")
        XCTAssertNil(header.accessKey)
        XCTAssertFalse(header.isEnabled)
        XCTAssertEqual(sectionAction.title, "Section Action")
        XCTAssertEqual(sectionAction.accessKey, "S")
        XCTAssertTrue(sectionAction.isEnabled)

        run.action?()
        XCTAssertEqual(counter.value, 0)
        controller.updateFrame(
            tick: 1,
            delta: 1.0 / 60.0,
            date: controller.date.addingTimeInterval(1.0 / 60.0),
            contentSize: CGSize(width: 200, height: 120),
            shouldDrawFrame: false,
            withGC
        )
        XCTAssertEqual(counter.value, 1)
    }

    func testSnapshotBuilderRendersNamedImagesOffscreen() throws {
        guard let deviceContext = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device is unavailable")
        }

        var item = PlatformItemList.Item()
        item.label = NSAttributedString(string: "Play")
        item.namedResolvedImage = VUI.Image(systemName: "play")
        item.selectionBehavior = selectionBehavior {}

        let input = PendingWindowMenuSnapshot(
            menus: [
                PendingWindowMenu(
                    id: "commands.image",
                    title: "Image",
                    role: .custom,
                    items: PlatformItemList(items: [item])
                ),
            ],
            environment: EnvironmentValues(),
            actionDispatcher: PlatformCommandMenuActionDispatcher(
                owner: WindowController(
                    content: EmptyView(),
                    scene: WindowKey(
                        namespace: .app,
                        sceneID: SceneID(Self.self)
                    )
                )
            )
        )
        let snapshot = try XCTUnwrap(WindowMenuSnapshotBuilder.build(
            input,
            graphicsDevice: deviceContext.device
        ))
        guard case let .item(renderedItem) = try XCTUnwrap(
            snapshot.menus.first?.elements.first
        ) else {
            return XCTFail("Expected a rendered menu item")
        }
        let image = try XCTUnwrap(renderedItem.image)

        XCTAssertEqual(image.width, 32)
        XCTAssertEqual(image.height, 32)
        XCTAssertEqual(image.pixelFormat, .rgba8)
        XCTAssertTrue(
            stride(from: 3, to: image.data.count, by: 4).contains {
                image.data[$0] > 0
            }
        )
    }

    func testSnapshotImageResolutionDoesNotBorrowFrameResources() throws {
        let device = try makeGraphicsTestDeviceContext()
        let provider = MenuImageResolutionObserver()
        var item = PlatformItemList.Item()
        item.namedResolvedImage = VUI.Image(provider: provider)
        var environment = EnvironmentValues()
        environment.displayScale = 3
        environment.colorScheme = .dark
        let output = try menuImage(item, device: device, environment: environment)
        XCTAssertNil(output)
        XCTAssertEqual(provider.calls, 1)
        XCTAssertTrue(provider.wasRecording)
        XCTAssertFalse(provider.hadBackend)
        XCTAssertEqual(provider.displayScale, 3)
        XCTAssertEqual(provider.contentScale, 2)
        XCTAssertEqual(provider.colorScheme, .dark)
        XCTAssertNil(provider.storage)
    }

    func testSnapshotImagesPreserveCompletePixelsAndFit() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = SceneResources()
        resources.contentScaleFactor = 2
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        var environment = EnvironmentValues()
        environment.displayScale = 3
        environment.colorScheme = .dark
        let resolver = GraphicsContext(recording: RBDisplayList(viewport: bounds),
            environment: environment, inputs: .init(sceneResources: resources,
                viewport: bounds, contentScaleFactor: 2, resourceCommandQueue: queue))
        let texture = try XCTUnwrap(VVD.Image(width: 2, height: 2, pixelFormat: .rgba8,
            data: Data([255, 0, 0, 255, 0, 255, 0, 255,
                        0, 0, 255, 255, 255, 255, 255, 255])).makeTexture(commandQueue: queue))
        var items: [PlatformItemList.Item] = []
        for index in 0..<6 {
            var item = PlatformItemList.Item()
            let image = VUI.Image(decorative: texture, scale: index == 3 ? 0.0625 : 1,
                                  orientation: index == 4 ? .right : .up)
            item.resolvedImage = resolver.resolveImageDrawing(image)
            if index == 1 { item.tint = .green }
            if index == 2 {
                item.resolvedImage?.shading = .linearGradient(Gradient(colors: [.red, .blue]),
                    startPoint: .zero, endPoint: CGPoint(x: 16, y: 16))
            }
            if index == 5 { item.resolvedImage?.image.scale = 0 }
            items.append(item)
        }
        var generated = PlatformItemList.Item()
        generated.namedResolvedImage = VUI.Image(size: CGSize(width: 40, height: 7)) { child in
            XCTAssertNil(child.storage.backend)
            XCTAssertEqual(child.environment.displayScale, 3)
            XCTAssertEqual(child.environment.colorScheme, .dark)
            child.fill(Path(CGRect(x: 0, y: 0, width: 40, height: 7)), with: .color(.red))
            child.fill(Path(CGRect(x: 8, y: 1, width: 20, height: 4)), with: .color(.blue))
        }
        items.append(generated)
        var symbol = PlatformItemList.Item()
        symbol.namedResolvedImage = VUI.Image(systemName: "play")
        symbol.tint = .blue
        items.append(symbol)
        items.append(PlatformItemList.Item())
        for (index, item) in items.enumerated() {
            let actual = try menuImage(item, device: device, environment: environment)
            var resolved = item.namedResolvedImage.map(resolver.resolveImageDrawing) ?? item.resolvedImage
            if let tint = item.tint { resolved?.shading = .color(tint) }
            guard let resolved, resolved.size.width.isFinite, resolved.size.height.isFinite,
                  resolved.size.width > 0, resolved.size.height > 0 else {
                XCTAssertNil(actual, "Input \(index)")
                continue
            }
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let receiver = try XCTUnwrap(GraphicsContext(sceneResources: resources,
                environment: environment, viewport: bounds, contentOffset: .zero,
                contentScaleFactor: 2, resolution: bounds.size, commandBuffer: commands))
            let factor = min(1, 16 / max(resolved.size.width, resolved.size.height))
            let size = resolved.size * factor
            receiver.clear(with: .clear)
            receiver.draw(resolved, in: CGRect(x: (16 - size.width) / 2, y: (16 - size.height) / 2,
                                               width: size.width, height: size.height))
            // Reading backdrop finishes encoding before submission.
            let target = receiver.backdrop
            let done = expectation(description: "Menu reference completed")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            let expected = try readGraphicsRGBA8(target, device: device)
            let image = try XCTUnwrap(actual, "Input \(index)")
            XCTAssertEqual(image.width, 32)
            XCTAssertEqual(image.height, 32)
            XCTAssertEqual(image.pixelFormat, .rgba8)
            XCTAssertTrue(Array(image.data) == expected, "Complete pixels for input \(index)")
            if let directory = ProcessInfo.processInfo.environment["VUI_MENU_IMAGE_CAPTURE_DIRECTORY"] {
                let url = URL(fileURLWithPath: directory)
                try image.data.write(to: url.appendingPathComponent("menu-\(index).rgba"))
                try Data(expected).write(to: url.appendingPathComponent("reference-\(index).rgba"))
            }
        }
    }

    private func menuImage(_ item: PlatformItemList.Item, device: GraphicsDeviceContext,
                           environment: EnvironmentValues) throws -> VVD.Image? {
        let input = PendingWindowMenuSnapshot(
            menus: [PendingWindowMenu(id: "commands.image", title: "Image", role: .custom,
                                      items: PlatformItemList(items: [item]))],
            environment: environment,
            actionDispatcher: PlatformCommandMenuActionDispatcher(owner: WindowController(
                content: EmptyView(), scene: WindowKey(namespace: .app, sceneID: SceneID(Self.self)))))
        let snapshot = try XCTUnwrap(WindowMenuSnapshotBuilder.build(input, graphicsDevice: device.device))
        guard case let .item(rendered) = try XCTUnwrap(snapshot.menus.first?.elements.first) else {
            XCTFail("Expected image item")
            return nil
        }
        return rendered.image
    }

    @MainActor
    func testControllerRefreshReturnsThroughTheRootUpdateLane() async throws {
        let controller = WindowController(
            content: EmptyView(),
            scene: WindowKey(
                namespace: .app,
                sceneID: SceneID(Self.self)
            )
        )
        let withGC: WindowContext.WithGraphicsContext = { _, _ in }
        controller.updateFrame(
            tick: 0,
            delta: 0,
            date: controller.date,
            contentSize: CGSize(width: 200, height: 120),
            shouldDrawFrame: false,
            withGC
        )

        let identifier = MainMenuItem.Identifier.custom(UUID())
        let presenter = PlatformCommandMenuPresenter(owner: controller)
        controller.platformCommandMenuPresenter = presenter
        presenter.update(
            items: [
                MainMenuItem(
                    name: "Refresh",
                    id: identifier,
                    groups: [
                        CommandAccumulator.Result(
                            viewContent: AnyView(Button("Action") {})
                        ),
                    ]
                ),
            ],
            environment: EnvironmentValues()
        )

        let menuController = PlatformMenuControllerRecorder()
        presenter.attach(to: menuController)
        presenter.update(at: Time(seconds: 0))
        try await waitUntil { menuController.menu != nil }
        XCTAssertEqual(menuController.menu?.menus.first?.title, "Refresh")
        let initialSetMenuCount = menuController.setMenuCount

        menuController.requestRefresh(
            menuID: "commands.custom." + identifier.customID.uuidString
        )
        presenter.update(at: Time(seconds: 1))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(menuController.setMenuCount, initialSetMenuCount)

        controller.updateFrame(
            tick: 1,
            delta: 1.0 / 60.0,
            date: controller.date.addingTimeInterval(1.0 / 60.0),
            contentSize: CGSize(width: 200, height: 120),
            shouldDrawFrame: false,
            withGC
        )
        presenter.update(at: Time(seconds: 1))
        try await waitUntil {
            menuController.setMenuCount == initialSetMenuCount + 1
        }

        presenter.invalidate()
        await Task.yield()
        XCTAssertNil(menuController.menu)
        XCTAssertNil(menuController.delegate)
    }

    func testSemanticPlatformPresenterHandlesPresentationShortcut() {
        let counter = PlatformMenuActionCounter()
        let controller = WindowController(
            content: EmptyView(),
            scene: WindowKey(
                namespace: .app,
                sceneID: SceneID(Self.self)
            )
        )
        let presenter = PlatformCommandMenuPresenter(owner: controller)
        presenter.update(
            items: [
                MainMenuItem(
                    name: "Edit",
                    id: .edit,
                    groups: [
                        CommandAccumulator.Result(
                            viewContent: AnyView(
                                Button("Run") {
                                    counter.value += 1
                                }
                                .keyboardShortcut(
                                    "r",
                                    modifiers: [.control, .shift]
                                )
                            )
                        ),
                    ]
                ),
            ],
            environment: EnvironmentValues()
        )

        XCTAssertTrue(presenter.handleShortcutKeyboardEvent(KeyboardEvent(
            type: .keyDown,
            window: nil,
            deviceID: 11,
            key: .r,
            text: "r",
            modifiers: [.control, .shift]
        )))
        XCTAssertEqual(counter.value, 1)
        XCTAssertTrue(presenter.handleShortcutKeyboardEvent(KeyboardEvent(
            type: .keyUp,
            window: nil,
            deviceID: 11,
            key: .r,
            text: "r",
            modifiers: [.control, .shift]
        )))
    }

    private func selectionBehavior(
        action: @escaping () -> Void
    ) -> PlatformItemList.Item.SelectionBehavior {
        PlatformItemList.Item.SelectionBehavior(
            isMomentary: true,
            isContainerSelection: true,
            yieldsToContainerSelection: false,
            isPickerOption: false,
            visualStyle: .plain,
            onSelect: action,
            onDeselect: nil,
            springLoadingBehavior: .automatic
        )
    }

    @MainActor
    private func waitUntil(
        _ condition: () -> Bool,
        timeout: Duration = .seconds(2)
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < deadline else {
                return XCTFail("Timed out waiting for a platform menu update")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class PlatformMenuActionCounter: @unchecked Sendable {
    var value = 0
}

@MainActor
private final class PlatformMenuControllerRecorder: WindowMenuController {
    weak var delegate: (any WindowMenuControllerDelegate)?
    private(set) var menu: WindowMenu?
    private(set) var setMenuCount = 0

    func setMenu(_ menu: WindowMenu?) {
        self.menu = menu
        setMenuCount += 1
    }

    func requestRefresh(menuID: WindowMenu.ID?) {
        delegate?.windowMenuController(self, needsUpdateMenu: menuID)
    }
}

private extension MainMenuItem.Identifier {
    var customID: UUID {
        guard case let .custom(id) = self else {
            fatalError("Expected a custom menu identifier")
        }
        return id
    }
}

private final class MenuImageResolutionObserver: AnyImageProviderBox, @unchecked Sendable {
    var calls = 0
    var wasRecording = false
    var hadBackend = false
    var displayScale: CGFloat = 0
    var contentScale: CGFloat = 0
    var colorScheme: ColorScheme = .light
    weak var storage: GraphicsContext.Storage?

    override func resolveImage(in context: GraphicsContext) -> VUI.Image.Resolved {
        calls += 1
        wasRecording = context.recording != nil
        hadBackend = context.storage.backend != nil
        displayScale = context.environment.displayScale
        contentScale = context.contentScaleFactor
        colorScheme = context.environment.colorScheme
        storage = context.storage
        return VUI.Image.Resolved(image: GraphicsImage(texture: nil, scale: 1), decorative: true)
    }
}
