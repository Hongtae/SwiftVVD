import Foundation
import VUI

struct DemoSettings: View {
    @Binding var darkMode: Bool
    @Binding var animateChanges: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Settings")
                .font(.system(size: 30, weight: .bold))
                .padding(.horizontal, 16)
            Form {
                Section {
                    Toggle(isOn: $darkMode) {
                        Text("Dark Mode").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 6)
                    Toggle(isOn: $animateChanges) {
                        Text("Animate Changes").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("Appearance").font(.headline)
                }
                Section {
                    LabeledContent("Color scheme", value: colorScheme == .dark ? "Dark" : "Light")
                    LabeledContent("Display scale", value: String(format: "%.1f×", displayScale))
                } header: {
                    Text("Environment").font(.headline).padding(.top, 16)
                }
            }
            .formStyle(.grouped)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 12)
        .frame(maxWidth: 620, maxHeight: .infinity, alignment: .topLeading)
    }
}
