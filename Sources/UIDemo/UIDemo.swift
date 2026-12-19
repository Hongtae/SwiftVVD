import VUI

@main
struct UIDemo: App {
    var body: some Scene {
        WindowGroup("UI Demo") {
            DemoView()
        }
        .defaultSize(width: 560, height: 620)
        .updateFrameRate(forActiveState: 60,
                         forInactiveState: 30,
                         renderingMode: .onDemand)
        .commands {
            DemoCommands()
        }
    }
}

private enum DemoTab {
    case controls, packingList, settings
}

private struct DemoView: View {
    @State private var selection = DemoTab.controls
    @State private var darkMode = false
    @State private var animateChanges = true

    var body: some View {
        TabView(selection: $selection) {
            Tab("Controls", systemImage: "draw", value: .controls) {
                Controls(animateChanges: animateChanges)
            }
            Tab("Packing List", systemImage: "checkmark.square", value: .packingList) {
                PackingList(animateChanges: animateChanges)
            }
            Tab("Settings", systemImage: "settings", value: .settings) {
                DemoSettings(darkMode: $darkMode, animateChanges: $animateChanges)
            }
        }
        .focusedSceneValue(\.demoTab, $selection)
        .preferredColorScheme(darkMode ? .dark : .light)
    }
}

private struct DemoTabKey: FocusedValueKey {
    typealias Value = Binding<DemoTab>
}

private extension FocusedValues {
    var demoTab: Binding<DemoTab>? {
        get { self[DemoTabKey.self] }
        set { self[DemoTabKey.self] = newValue }
    }
}

private struct DemoCommands: Commands {
    @FocusedBinding(\.demoTab) private var selection

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "settings") {
                selection = .settings
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(selection == nil)
        }
    }
}
