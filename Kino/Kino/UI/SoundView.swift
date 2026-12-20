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
