import SwiftUI

// A full listener page may omit less popular answers.
struct LiveCounter: View {

    let count: Int
    let lowerBound: Bool

    /// Keep a truncated listener count visibly distinct from an exact total.
    static func voteLabel(for count: Int, lowerBound: Bool) -> String {
        if count == 1 && !lowerBound { return String(localized: "1 VOTE") }
        let number = count.formatted() + (lowerBound ? "+" : "")
        return String(localized: "\(number) VOTES")
    }

    static func voteCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 vote") : String(localized: "\(count.formatted()) votes")
    }

    static func label(for count: Int, lowerBound: Bool = false) -> String {
        guard count > 0 else { return String(localized: "VOTING IS OPEN") }
        let votes = voteLabel(for: count, lowerBound: lowerBound)
        return String(localized: "\(votes) AND COUNTING")
    }

    var body: some View {
        Text(Self.label(for: count, lowerBound: lowerBound))
            .font(Fonts.spaceSemiBold(Typography.label.size)) // 11
            .kerning(1.4)
            .foregroundColor(Palette.inkSoft)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}
