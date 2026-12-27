import SwiftUI

// Keep the vote count clear of the input's offset shadow and let the whole
// question scroll on compact displays or when using a larger text size.
struct QuestionView: View {

    @ObservedObject var vm: HomeViewModel
    let question: TodayQuestion

    @Environment(\.appSafeAreaInsets) private var insets

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.sp5) {
                if vm.exploringPast {
                    Text("Today's drop hasn't unlocked yet. See how people answered the last question.")
                        .typeStyle(Typography.bodyS)
                        .foregroundColor(Palette.inkSoft)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                } else {
                    Text("TODAY’S QUESTION")
                        .font(Fonts.spaceBold(12))
                        .kerning(1.2)
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, Spacing.sp4)
                        .padding(.vertical, Spacing.sp2)
                        .background(Capsule().fill(Palette.mint))
                        .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 2))
                        .hardShadow(Shadows.s, shape: Capsule())
                        .rotationEffect(.degrees(-3))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                QuestionText(text: question.text)
                Text("Everyone gets the same daily question in English.")
                    .typeStyle(Typography.bodyS)
                    .foregroundStyle(Palette.inkSoft)
                    .multilineTextAlignment(.center)

                if !vm.exploringPast {
                    AnswerInput(text: $vm.text)
                        .disabled(vm.isSubmitting)
                    LiveCounter(count: vm.liveCount, lowerBound: vm.liveCountIsLowerBound)
                }

                if let errorMsg = AnswerLength.message(for: vm.text) ?? vm.displayError {
                    Text(errorMsg)
                        .font(Fonts.hankenBold(Typography.bodyS.size)) // 13, no lineHeight in RN
                        .foregroundColor(Palette.redText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }

                if vm.errorMsg == HomeViewModel.storageError, !vm.exploringPast {
                    Button(vm.checkingStorage ? String(localized: "Checking…") : String(localized: "Retry")) {
                        Task { await vm.retryStorage() }
                    }
                    .buttonStyle(.bordered)
                    .tint(Palette.ink)
                    .frame(minHeight: 44)
                    .disabled(vm.checkingStorage)
                }

                if vm.exploringPast {
                    Button("VIEW ANSWERS") { vm.explorePast() }
                        .font(Fonts.spaceBold(16))
                        .foregroundColor(Palette.cream)
                        .padding(.horizontal, Spacing.sp5)
                        .padding(.vertical, Spacing.sp4)
                        .background(Capsule().fill(Palette.pink))
                        .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 3))
                        .hardShadow(Shadows.s, shape: Capsule())
                        .padding(.vertical, Spacing.sp3)
                    Button("CHECK AGAIN") { vm.checkAgain() }
                        .font(Fonts.spaceSemiBold(13))
                        .foregroundColor(Palette.ink)
                        .frame(minHeight: 44)
                } else {
                    SubmitButton(
                        hasText: !vm.isSubmitting && !vm.checkingStorage && vm.errorMsg != HomeViewModel.storageError
                            && AnswerLength.message(for: vm.text) == nil
                            && !vm.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        startedAt: vm.renderedAt,
                        sending: vm.isSubmitting
                    ) {
                        let answer = vm.text
                        let owner = vm.voteOwner
                        Task {
                            guard vm.voteOwner == owner, vm.question == question, vm.text == answer else { return }
                            await vm.submit(answer: answer)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(vm.isSubmitting || vm.checkingStorage || vm.errorMsg == HomeViewModel.storageError)
                    Text("Answers appear in the public word cloud. Leave out personal details.")
                        .font(Fonts.hankenBold(14))
                        .foregroundStyle(Palette.inkSoft)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 280)
                }
            }
            .padding(.horizontal, Spacing.gutter)          // 22
            .padding(.top, insets.top + Spacing.sp5)       // safe-area top + 24
            .padding(.bottom, insets.bottom + 120)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// RN QuestionText: force-lowercased hero display text (BagelFatOne 52/62, ink).
struct QuestionText: View {
    let text: String

    var body: some View {
        Text(text.lowercased())
            .typeStyle(Typography.hero)
            .foregroundColor(Palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
