import SwiftUI

struct SoundView: View {
    let player: Player

    var body: some View {
        ViewThatFits(in: .vertical) {
            SoundControls(player: player)
            ScrollView { SoundControls(player: player) }.scrollIndicators(.never)
        }
        .glassEffect(.regular.tint(.black.opacity(0.4)), in: .rect(cornerRadius: 20))
    }
}

struct SoundControls: View {
    let player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 6) {
                preset("Normal", .normal)
                preset("Slowed", .slowed)
                preset("Slowed + reverb", .slowedAndReverb)
            }
            LevelSlider(title: "Speed", value: player.effects.speed, range: 0.5...2, middle: 1, step: 0.05,
                        text: "\(player.effects.speed.formatted(.number.precision(.fractionLength(0...2))))×") { speed in
                change { $0.speed = speed }
            }
            Toggle(isOn: Binding(get: { player.effects.pitchFollowsSpeed }, set: { on in change { $0.pitchFollowsSpeed = on } })) {
                Text("Pitch follows speed").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("On, slower also sounds deeper. Off, the voice and key stay the same.")
            LevelSlider(title: "Reverb", value: player.effects.reverb, range: 0...1, middle: nil, step: 0.05,
                        text: player.effects.reverb == 0 ? "Off" : "\(Int((player.effects.reverb * 100).rounded()))%") { reverb in
                change { $0.reverb = reverb }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .padding(16)
        .contentShape(.rect)
    }

    private func change(_ edit: (inout SoundEffects) -> Void) {
        var effects = player.effects
        edit(&effects)
        player.set(effects)
    }

    private func preset(_ title: String, _ effects: SoundEffects) -> some View {
        let isOn = player.effects == effects
        return Button { player.set(effects) } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).frame(height: 30)
                .foregroundStyle(isOn ? .black : .white)
                .background(.white.opacity(isOn ? 0.92 : 0.12), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct LevelSlider: View {
    let title: String
    let value: Float
    let range: ClosedRange<Float>
    let middle: Float?
    let step: Float
    let text: String
    let set: (Float) -> Void

    static func position(of value: Float, in range: ClosedRange<Float>, middle: Float?) -> Float {
        guard let middle else { return (value - range.lowerBound) / (range.upperBound - range.lowerBound) }
        return value <= middle ? 0.5 * (value - range.lowerBound) / (middle - range.lowerBound)
            : 0.5 + 0.5 * (value - middle) / (range.upperBound - middle)
    }

    static func value(at position: Float, in range: ClosedRange<Float>, middle: Float?, step: Float) -> Float {
        let place = min(1, max(0, position))
        let raw: Float = if let middle {
            place <= 0.5 ? range.lowerBound + (middle - range.lowerBound) * place * 2
                : middle + (range.upperBound - middle) * (place - 0.5) * 2
        } else {
            range.lowerBound + (range.upperBound - range.lowerBound) * place
        }
        let steps = (raw / step).rounded()
        return min(range.upperBound, max(range.lowerBound, steps / (1 / step).rounded()))
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(text).monospacedDigit().opacity(0.8)
            }
            GeometryReader { space in
                let width = space.size.width - 16
                let place = CGFloat(Self.position(of: value, in: range, middle: middle))
                let origin: CGFloat = middle == nil ? 0 : 0.5
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22)).frame(height: 4)
                    Capsule().fill(.white)
                        .frame(width: abs(place - origin) * width + (middle == nil ? 8 : 4), height: 4)
                        .offset(x: middle == nil ? 0 : 6 + min(place, origin) * width)
                    if middle != nil {
                        Capsule().fill(.white.opacity(0.5)).frame(width: 2, height: 10).offset(x: 7 + width / 2)
                    }
                    Circle().fill(.white).frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: place * width)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    let next = Self.value(at: Float(($0.location.x - 8) / width), in: range, middle: middle, step: step)
                    if next != value { set(next) }
                })
            }
            .frame(height: 22)
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(text)
        .accessibilityAdjustableAction { set(min(range.upperBound, max(range.lowerBound, value + ($0 == .increment ? step : -step)))) }
    }
}
