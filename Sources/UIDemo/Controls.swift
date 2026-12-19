import Foundation
import VUI

private struct Pattern {
    enum Shape {
        case wave, arch, ramp
    }

    var shape = Shape.wave
    var height = 80.0
    var count = 25
    var spacing: CGFloat = 3
    var color = Color(red: 0.16, green: 0.46, blue: 0.92)
    var rounded = true

    func barHeight(at index: Int) -> CGFloat {
        let x = Double(index) / Double(count - 1)
        let value = switch shape {
        case .wave: 0.5 - 0.5 * cos(4 * .pi * x)
        case .arch: sin(.pi * x)
        case .ramp: x
        }
        return CGFloat(8 + height * value)
    }
}

struct Controls: View {
    let animateChanges: Bool
    @State private var pattern = Pattern()
    @State private var position = ScrollPosition()

    var body: some View {
        ScrollView { panel }
            .scrollPosition($position)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height <= geometry.containerSize.height
            } action: { _, fits in
                if fits {
                    position.scrollTo(edge: .top)
                }
            }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            preview
            Picker("Pattern", selection: $pattern.shape) {
                Text("Wave").frame(maxWidth: .infinity).tag(Pattern.Shape.wave)
                Text("Arch").frame(maxWidth: .infinity).tag(Pattern.Shape.arch)
                Text("Ramp").frame(maxWidth: .infinity).tag(Pattern.Shape.ramp)
            }
            .pickerStyle(.segmented)

            VStack(spacing: 6) {
                HStack {
                    Text("Height")
                    Spacer()
                    Text("\(Int(pattern.height))%")
                        .foregroundColor(.secondary)
                }
                Slider(value: $pattern.height, in: 0...100, step: 1)
            }

            Stepper {
                HStack {
                    Text("Bars")
                    Spacer()
                    Text("\(pattern.count)")
                }
            } onIncrement: {
                pattern.count = min(pattern.count + 2, 41)
            } onDecrement: {
                pattern.count = max(pattern.count - 2, 5)
            }

            Picker(selection: $pattern.spacing) {
                Text("Tight").tag(CGFloat(1))
                Text("Regular").tag(CGFloat(3))
                Text("Wide").tag(CGFloat(5))
            } label: {
                Text("Spacing").frame(maxWidth: .infinity, alignment: .leading)
            }
            .pickerStyle(.menu)

            ColorPicker("Color", selection: $pattern.color, supportsOpacity: false)
            Toggle(isOn: $pattern.rounded) {
                Text("Round ends").frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(28)
        .frame(maxWidth: 620)
    }

    private var header: some View {
        HStack {
            Text("Pattern studio")
                .font(.system(size: 30, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
            Button {
                pattern = Pattern()
            } label: {
                Text("Reset")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.blue)
                    .frame(width: 70, height: 32)
                    .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
    }

    private var preview: some View {
        let ink = LinearGradient(colors: [pattern.color, pattern.color.opacity(0.55)],
                                 startPoint: .top,
                                 endPoint: .bottom)
        let bar = RoundedRectangle(cornerRadius: pattern.rounded ? 12 : 0)
        let animation: Animation? = animateChanges ? .easeInOut(duration: 0.25) : nil
        return HStack(spacing: pattern.spacing) {
            ForEach(0..<pattern.count, id: \.self) { index in
                bar
                    .fill(ink)
                    .overlay { bar.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
                    .frame(height: pattern.barHeight(at: index))
            }
        }
        .animation(animation, value: pattern.shape)
        .animation(animation, value: pattern.spacing)
        .animation(animation, value: pattern.rounded)
        .frame(height: 140)
        .padding(.horizontal, 18)
        .background(pattern.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }
}
