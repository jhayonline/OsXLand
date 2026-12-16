import SwiftUI

enum NotchOnboardingCommand: Equatable {
    case next
    case skip
}

struct NotchOnboardingRow: View {
    let onboarding: NotchOnboarding
    let onCommand: (NotchOnboardingCommand) -> Void

    var body: some View {
        let page = onboarding.current
        HStack(alignment: .center, spacing: 18) {
            Image(systemName: page.symbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.45, green: 0.75, blue: 1),
                                                         Color(red: 0.75, green: 0.5, blue: 1)],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .id(page.symbol)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            VStack(alignment: .leading, spacing: 6) {
                Text(page.title)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(page.text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        ForEach(NotchOnboarding.pages.indices, id: \.self) { index in
                            Capsule()
                                .fill(Color.white.opacity(index == onboarding.page ? 0.9 : 0.25))
                                .frame(width: index == onboarding.page ? 14 : 5, height: 5)
                        }
                    }
                    Spacer(minLength: 0)
                    if !onboarding.isLast {
                        Button("Skip") { onCommand(.skip) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    Button { onCommand(.next) } label: {
                        Text(onboarding.isLast ? "Done" : "Next")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .frame(height: 24)
                            .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .id(onboarding.page)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .opacity))
        }
        .padding(.horizontal, 28)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: onboarding.page)
    }
}
