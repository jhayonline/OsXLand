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
