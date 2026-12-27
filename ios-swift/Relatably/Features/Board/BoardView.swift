import AuthenticationServices
import SwiftUI
import UIKit

struct BoardView: View {

    @StateObject private var vm: BoardViewModel
    @StateObject private var authState = AuthState()

    @State private var signInBusy = false
    /// Non-nil presents the "sign in failed" alert (§4.6).
    @State private var signInFailureMessage: String?
    @State private var pendingInvitation: BoardViewModel.Invitation?

    let isActive: Bool
    let onOpenFriends: (() -> Void)?

    @Environment(\.appSafeAreaInsets) private var insets

    init(
        isActive: Bool = true,
        onOpenFriends: (() -> Void)? = nil,
        vm: @autoclosure @escaping () -> BoardViewModel = BoardViewModel.live()
    ) {
        self.isActive = isActive
        self.onOpenFriends = onOpenFriends
        _vm = StateObject(wrappedValue: vm())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("the board ★")
                .typeStyle(Typography.h2) // BagelFatOne 36/44
                .foregroundColor(Palette.ink)
                .padding(.bottom, Spacing.sp4) // marginBottom 16

            // Period pills
            HStack(spacing: Spacing.sp2) { // gap 8
                pill("DAILY", active: vm.period == .daily) { vm.setPeriod(.daily) }
                pill("ALL-TIME", active: vm.period == .alltime) { vm.setPeriod(.alltime) }
            }
            .padding(.bottom, Spacing.sp3) // marginBottom 12

            if FirebaseBootstrap.isConfigured {
                HStack(spacing: Spacing.sp2) {
                    pill("GLOBAL", active: vm.scope == .global) { vm.setScope(.global) }
                    pill(
                        "FRIENDS",
                        active: vm.scope == .friends,
                        disabled: authState.userID == nil
                    ) { vm.setScope(.friends) }
                }
                .padding(.bottom, Spacing.sp3)
            }

            if authState.userID == nil, FirebaseBootstrap.isConfigured {
                signInBlock
                    .padding(.bottom, Spacing.sp4) // marginBottom 16
            }

            if vm.loading || vm.currentUserId != authState.userID {
                Text("loading…")
                    .font(Fonts.spaceSemiBold(14))
                    .foregroundColor(Palette.inkSoft)
                    .padding(Spacing.sp4)
                    .frame(maxWidth: .infinity) // textAlign center
            } else {
                list
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.gutter)          // 22
        .padding(.top, insets.top + Spacing.sp6)       // safe-area top + 32
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: isActive, initial: true) { _, active in
            pendingInvitation = nil
            vm.update(userID: authState.userID, active: active)
            if !active { signInFailureMessage = nil }
        }
        .onChange(of: authState.userID) { _, id in
            pendingInvitation = nil
            signInFailureMessage = nil
            vm.update(userID: id, active: isActive)
        }
        .background(BoardModerationSheetHost(vm: vm))
        .preference(
            key: TabPresentationBusy.self,
            value: vm.sheetTarget != nil || vm.alert != nil || signInFailureMessage != nil
                || pendingInvitation != nil || vm.sendingRequest
        )
        .alert(
            "Send friend request?",
            isPresented: Binding(
                get: { pendingInvitation != nil },
                set: { if !$0 { pendingInvitation = nil } }
            ),
            presenting: pendingInvitation
        ) { invitation in
            Button("Send request") { Task { await vm.sendFriendRequest(invitation) } }
            Button("Cancel", role: .cancel) {}
        } message: { invitation in
            if invitation.score == 1 {
                Text("\(invitation.name) has 1 point. They’ll see your public profile in Friends.")
            } else {
                Text("\(invitation.name) has \(invitation.score.formatted()) points. They’ll see your public profile in Friends.")
            }
        }
        .alert(
            vm.alert?.title ?? "",
            isPresented: Binding(
                get: { vm.alert != nil },
                set: { if !$0 { vm.alert = nil } }
            )
        ) {
            if vm.alert?.canOpenFriends == true, let onOpenFriends {
                Button("Open Friends", action: onOpenFriends)
                Button("Close", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: {
            Text(vm.alert?.message ?? "")
        }
        .alert(
            "sign in failed",
            isPresented: Binding(
                get: { signInFailureMessage != nil },
                set: { if !$0 { signInFailureMessage = nil } }
            )
        ) {
            Button("OK") {}
        } message: {
            Text(signInFailureMessage ?? "")
        }
    }

    // MARK: - List (FlatList: contentPaddingBottom 120 clears the tab pill)

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let notice = vm.scopeNotice, !vm.rows.isEmpty {
                    Text(notice)
                        .font(Fonts.spaceSemiBold(12))
                        .foregroundColor(Palette.inkSoft)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, Spacing.sp2)
                }
                if vm.rows.isEmpty {
                    Text(vm.emptyLabel)
                        .font(Fonts.spaceSemiBold(14))
                        .foregroundColor(Palette.inkSoft)
                        .padding(Spacing.sp4)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Button(vm.loadFailed ? String(localized: "Try again") : String(localized: "Refresh")) { vm.reload() }
                        .buttonStyle(.bordered)
                        .tint(Palette.ink)
                    if !vm.loadFailed {
                        Text(vm.scope == .friends
                             ? String(localized: "Friends scores need a public profile. You can manage yours in Friends.")
                             : String(localized: "When scores appear, tap ⋯ next to a player to block or report them."))
                            .font(Fonts.hankenBold(14))
                            .foregroundColor(Palette.inkSoft)
                            .multilineTextAlignment(.center)
                            .padding(Spacing.sp4)
                    }
                } else {
                    if vm.sendingRequest {
                        ProgressView("Checking request…")
                            .tint(Palette.pink)
                            .padding(.bottom, Spacing.sp2)
                    }
                    if vm.period == .daily {
                        Text("Latest reveal · Global ranks")
                            .font(Fonts.spaceSemiBold(12))
                            .foregroundColor(Palette.inkSoft)
                            .padding(.bottom, Spacing.sp2)
                    }
                    ForEach(vm.rows) { row in
                        LeaderboardRow(
                            rank: row.rank,
                            handle: row.entry.handle,
                            score: row.entry.score,
                            streakDays: row.entry.streakDays ?? 0,
                            isSelf: vm.currentUserId != nil && row.entry.userId == vm.currentUserId,
                            crown: row.rank == 1,
                            onInvite: vm.canInvite(row) ? { pendingInvitation = vm.invitation(for: row) } : nil,
                            onModerate: { vm.openSheet(row) }
                        )
                        .disabled(vm.sendingRequest)
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .refreshable { await vm.reload().value }
    }

    // MARK: - Pills (period + scope share the exact same style fn)

    private func pill(
        _ label: LocalizedStringKey,
        active: Bool,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(Fonts.hankenBold(13))
                .kerning(0.6)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundColor(Palette.ink)
                .opacity(active ? 1 : 0.7)
                // RN paddings (12 / 8) sit INSIDE the 2pt border box.
                .padding(.horizontal, Spacing.sp3 + 2)
                .padding(.vertical, Spacing.sp2 + 2)
                .background(Capsule().fill(active ? Palette.blue : Palette.cream))
                .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 2))
                .hardShadow(Shadows.s, shape: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1) // FRIENDS pill when signed out (§8.6)
    }

    // MARK: - SIWA gate (signed-out state, §1 copy verbatim)

    private var signInBlock: some View {
        VStack(spacing: Spacing.sp3) { // gap 12
            Text("Sign in to manage your profile in Friends.")
                .font(Fonts.spaceSemiBold(12))
                .foregroundColor(Palette.inkSoft)
                .multilineTextAlignment(.center)
            AppleSignInButton { handleSignIn() }
                .frame(width: 240, height: 48)
                .disabled(signInBusy)
        }
        .frame(maxWidth: .infinity) // alignItems center
    }

    private func handleSignIn() {
        guard FirebaseBootstrap.isConfigured, !signInBusy else { return }
        signInBusy = true
        Task {
            do {
                _ = try await AuthService.shared.signInWithApple()
            } catch {
                if isActive { signInFailureMessage = Self.signInFailureMessage(for: error) }
            }
            signInBusy = false
        }
    }

    /// Provider errors can contain private details. Only display app-owned copy.
    static func signInFailureMessage(for error: Error) -> String? {
        if error is CancellationError || (error as? ASAuthorizationError)?.code == .canceled {
            return nil
        }
        return (error as? AuthError)?.errorDescription ?? String(localized: "Sign in with Apple didn’t finish. Please try again.")
    }
}

// MARK: - Native Apple sign-in button
// RN used expo-apple-authentication's AppleAuthenticationButton — a wrapper
// around ASAuthorizationAppleIDButton (Apple HIG requires the official
// button) with a custom onPress. Same wrapper here: the tap runs
// AuthService.signInWithApple(), not the button's own flow.

struct AppleSignInButton: UIViewRepresentable {

    let action: () -> Void

    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(type: .signIn, style: .black)
        button.cornerRadius = 12
        button.addTarget(context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.action = action
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func tapped() { action() }
    }
}

// MARK: - Action-sheet host (RN ActionSheetIOS = UIAlertController .actionSheet)

/// Sibling of ModerationSheetHost (Core/ClusterModeration.swift) with the
/// Board-specific options — same presentation approach, different strings
/// and actions ("Block this user" destructive / "Report this user"; title is
/// the display handle, unquoted). Embed zero-sized via `.background(…)`.
struct BoardModerationSheetHost: UIViewControllerRepresentable {

    @ObservedObject var vm: BoardViewModel

    final class Coordinator {
        /// Target id a sheet is currently presented for (nil = none).
        var presentedFor: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        guard let target = vm.sheetTarget else {
            if context.coordinator.presentedFor != nil {
                context.coordinator.presentedFor = nil
                host.presentedViewController?.dismiss(animated: false)
            }
            return
        }
        guard context.coordinator.presentedFor != target.id,
              host.presentedViewController == nil else { return }
        context.coordinator.presentedFor = target.id

        let vm = vm
        let coordinator = context.coordinator

        // ActionSheetIOS order: destructiveButtonIndex 1 (Block), then
        // Report; Cancel (index 0) renders pinned at the bottom on iOS.
        let sheet = UIAlertController(
            title: SocialAccount.name(target.entry.handle),
            message: nil,
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: BoardViewModel.blockLabel, style: .destructive) { _ in
            coordinator.presentedFor = nil
            Task { await vm.blockUser(target) }
        })
        sheet.addAction(UIAlertAction(title: BoardViewModel.reportLabel, style: .default) { _ in
            coordinator.presentedFor = nil
            Task { await vm.reportUser(target) }
        })
        sheet.addAction(UIAlertAction(title: BoardViewModel.cancelLabel, style: .cancel) { _ in
            coordinator.presentedFor = nil
            if vm.sheetTarget == target { vm.sheetTarget = nil }
        })
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = host.view
            popover.sourceRect = host.view.bounds
            popover.permittedArrowDirections = []
        }
        host.present(sheet, animated: true)
    }
}
