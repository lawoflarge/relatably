import SwiftUI
import UIKit

// The server requires three seconds of reading time per question, including
// after withdrawing and resubmitting. Tie eligibility to that exact start.
struct SubmitButton: View {

    /// MIN_DWELL_MS — anti-bot dwell before the button unlocks.
    static let minDwellMs: Double = 3000

    let hasText: Bool
    let startedAt: Date
    let sending: Bool
    let onPress: () -> Void

    @State private var unlockedStart: Date?
    private var dwellMet: Bool { unlockedStart == startedAt }

    /// Boundary is inclusive: elapsed >= 3000 ⇒ met (§10).
    static func dwellSatisfied(startedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(startedAt) * 1000 >= minDwellMs
    }

    static func isEnabled(dwellMet: Bool, hasText: Bool) -> Bool {
        dwellMet && hasText
    }

    private var enabled: Bool { Self.isEnabled(dwellMet: dwellMet, hasText: hasText) }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onPress()
        } label: {
            Text(sending ? String(localized: "SENDING…") : hasText && !dwellMet ? String(localized: "ONE MOMENT…") : String(localized: "DROP IT"))
                .font(Fonts.bagel(22)) // h3 family, fontSize 22 via style override
                .multilineTextAlignment(.center)
                .foregroundColor(enabled ? Palette.ink : Palette.inkSoft)
                // RN paddings (18 / 28) sit INSIDE the 3pt border box.
                .padding(.vertical, Spacing.sp4 + 2 + 3)
                .padding(.horizontal, Spacing.sp5 + Spacing.sp1 + 3)
                .background(
                    RoundedRectangle(cornerRadius: Radii.l)
                        .fill(enabled ? Palette.pink : Palette.cream2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radii.l)
                        .strokeBorder(Palette.ink, lineWidth: 3)
                )
                .hardShadow(enabled ? Shadows.l : Shadows.s, shape: RoundedRectangle(cornerRadius: Radii.l))
                .opacity(enabled ? 1 : 0.92)
        }
        .buttonStyle(SubmitPressStyle())
        .disabled(!enabled)
        .accessibilityAddTraits(.isButton)
        .task(id: startedAt) {
            guard !dwellMet else { return }
            if Self.dwellSatisfied(startedAt: startedAt, now: Date()) {
                unlockedStart = startedAt
                return
            }
            let remaining = Self.minDwellMs / 1000 - Date().timeIntervalSince(startedAt)
            try? await Task.sleep(nanoseconds: UInt64(max(0, remaining) * 1_000_000_000))
            if !Task.isCancelled {
                unlockedStart = startedAt
            }
        }
    }
}

/// −2° → 0° + (2, 2)pt translation on press-in over 120 ms ease-out;
/// back over 200 ms (motion.tap / motion.spring, ms → s).
private struct SubmitPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .rotationEffect(.degrees(pressed ? 0 : -2))
            .offset(x: pressed ? 2 : 0, y: pressed ? 2 : 0)
            .animation(
                .easeOut(duration: (pressed ? Motion.Tap.duration : Motion.Spring.duration) / 1000),
                value: pressed
            )
    }
}
