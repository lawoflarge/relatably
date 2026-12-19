import SwiftUI

// A full listener page may omit less popular answers.
struct LiveCounter: View {

    let count: Int
    let lowerBound: Bool

    /// Locale-grouped label; pinned to en (§10: 1234 → "1,234 VOTES AND COUNTING").
    static func voteLabel(for count: Int, lowerBound: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        let number = formatter.string(from: NSNumber(value: count)) ?? String(count)
        return count == 1 && !lowerBound ? "1 VOTE" : "\(number)\(lowerBound ? "+" : "") VOTES"
    }

    static func label(for count: Int, lowerBound: Bool = false) -> String {
        guard count > 0 else { return "VOTING IS OPEN" }
        return voteLabel(for: count, lowerBound: lowerBound) + " AND COUNTING"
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
