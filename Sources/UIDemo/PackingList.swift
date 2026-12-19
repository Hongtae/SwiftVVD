import Foundation
import VUI

private struct PackingItem: Identifiable {
    let id = UUID()
    let name: String
    var packed = false
}

struct PackingList: View {
    var animateChanges = true

    @Environment(\.colorScheme) private var colorScheme
    @State private var items = [
        PackingItem(name: "Train tickets", packed: true),
        PackingItem(name: "Phone charger"),
        PackingItem(name: "Water bottle", packed: true),
        PackingItem(name: "Light rain jacket"),
        PackingItem(name: "Notebook and pen")
    ]
    @State private var draft = ""
    @State private var hidePacked = false
    @State private var position = ScrollPosition()

    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0.26, green: 0.85, blue: 0.75)
            : Color(red: 0.02, green: 0.50, blue: 0.44)
    }

    private let itemTransition = AnyTransition.asymmetric(
        insertion: .offset(y: -12).combined(with: .opacity),
        removal: .offset(x: 16).combined(with: .opacity)
            .animation(.easeOut(duration: 0.14))
    )

    private let emptyTransition = AnyTransition.asymmetric(
        insertion: .move(edge: .bottom).combined(with: .opacity),
        removal: .identity
    )

    private var packedCount: Int { items.filter(\.packed).count }
    private var visibleItems: [PackingItem] {
        hidePacked ? items.filter { !$0.packed } : items
    }
    private var newItemName: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            HStack(spacing: 10) {
                TextField("Add an item", text: $draft)
                    .font(.system(size: 16))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addItem)
                    .frame(maxWidth: .infinity)

                Button(action: addItem) {
                    Text("Add")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(colorScheme == .dark ? .black : .white)
                        .frame(width: 78, height: 32)
                        .background(newItemName.isEmpty ? Color.secondary : accent,
                                    in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(newItemName.isEmpty)
            }
            .frame(minHeight: 38)

            ScrollView {
                VStack(spacing: 0) {
                    if visibleItems.isEmpty {
                        Text(items.isEmpty ? "Add your first item above." : "All packed!")
                            .foregroundColor(.secondary)
                            .padding(.vertical, 36)
                            .transition(animateChanges ? emptyTransition : .identity)
                    }
                    ForEach(visibleItems) { item in
                        VStack(spacing: 0) {
                            row(for: item)
                            Divider()
                        }
                        .transition(animateChanges ? itemTransition : .identity)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($position)

            Toggle("Hide packed items", isOn: $hidePacked)
        }
        .padding(28)
        .frame(maxWidth: 620, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PACKING LIST")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.5)
                .foregroundColor(accent)
            HStack(alignment: .lastTextBaseline) {
                Text("Weekend trip")
                    .font(.system(size: 30, weight: .bold))
                Spacer()
                Text("\(packedCount) of \(items.count) packed")
                    .foregroundColor(.secondary)
            }
            ProgressView(value: Double(packedCount), total: Double(max(1, items.count)))
                .progressViewStyle(LinearProgressViewStyle(tint: accent))
        }
    }

    private func row(for item: PackingItem) -> some View {
        HStack(spacing: 8) {
            Button {
                if let index = items.firstIndex(where: { $0.id == item.id }) {
                    items[index].packed.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.packed ? "checkmark.square" : "square")
                        .resizable()
                        .frame(width: 21, height: 21)
                        .foregroundColor(item.packed ? accent : .secondary)
                    Text(item.name)
                        .font(.system(size: 16))
                        .fixedSize(horizontal: false, vertical: true)
                        .strikethrough(item.packed)
                        .foregroundColor(item.packed ? .secondary : .primary)
                        .padding(.vertical, 7)
                    Spacer()
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            Button {
                withAnimation(animateChanges ? .easeInOut(duration: 0.26) : nil) {
                    items.removeAll { $0.id == item.id }
                }
            } label: {
                Image(systemName: "trash")
                    .resizable()
                    .frame(width: 17, height: 17)
                    .foregroundColor(.secondary)
                    .padding(10)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    private func addItem() {
        let name = newItemName
        guard !name.isEmpty else { return }
        withAnimation(animateChanges ? .easeOut(duration: 0.26) : nil) {
            items.insert(PackingItem(name: name), at: 0)
        }
        draft = ""
        position.scrollTo(edge: .top)
    }
}
