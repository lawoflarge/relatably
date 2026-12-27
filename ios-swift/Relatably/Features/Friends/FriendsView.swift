import SwiftUI
import UIKit

struct FriendsView: View {

    @StateObject private var vm: FriendsViewModel
    @StateObject private var authState = AuthState()

    @State private var signInBusy = false
    @State private var pendingProfile: AuthMeResponse?
    /// Non-nil presents the "sign in failed" alert (§4.1 SIWA onError).
    @State private var signInFailureMessage: String?

    let isActive: Bool

    @Environment(\.appSafeAreaInsets) private var insets

    init(
        isActive: Bool = true,
        vm: @autoclosure @escaping () -> FriendsViewModel = FriendsViewModel.live()
    ) {
        self.isActive = isActive
        _vm = StateObject(wrappedValue: vm())
    }

    var body: some View {
        Group {
            if authState.userID == nil {
                signedOutGate
            } else if vm.savingVisibility, vm.currentUserId == authState.userID {
                ProgressView("Updating profile privacy…")
                    .tint(Palette.pink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.loading || vm.currentUserId != authState.userID {
                // RN: ActivityIndicator size large, color pink, centered.
                ProgressView()
                    .controlSize(.large)
                    .tint(Palette.pink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .onChange(of: isActive, initial: true) { _, active in
            pendingProfile = nil
            vm.update(userID: authState.userID, active: active)
            if !active { signInFailureMessage = nil }
        }
        .onChange(of: authState.userID) { _, id in
            pendingProfile = nil
            signInFailureMessage = nil
            vm.update(userID: id, active: isActive)
        }
        .background(FriendsSheetHost(vm: vm))
        .preference(
            key: TabPresentationBusy.self,
            value: isActive && (vm.sheetTarget != nil || vm.alert != nil || signInFailureMessage != nil || pendingProfile != nil || vm.updating)
        )
        .alert(
            pendingProfile?.isPublic == true ? String(localized: "Make your profile private?") : String(localized: "Make your profile public?"),
            isPresented: Binding(
                get: { pendingProfile != nil },
                set: { if !$0 { pendingProfile = nil } }
            ),
            presenting: pendingProfile
        ) { profile in
            Button(profile.isPublic ? String(localized: "Make private") : String(localized: "Make public")) {
                Task { await vm.changeVisibility(for: profile) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text(profile.isPublic
                 ? String(localized: "Your scores will leave the public Board. Friends and requests will be hidden until you make your profile public again.")
                 : String(localized: "Anyone can see your past and future scores, player ID, language, region and any handle on the Board. Players can send friend requests. You can switch back to private here."))
        }
        .alert(
            vm.alert?.title ?? "",
            isPresented: Binding(
                get: { vm.alert != nil },
                set: { if !$0 { vm.alert = nil } }
            )
        ) {
            Button("OK") {}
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

    // MARK: - Signed-out gate

    private var signedOutGate: some View {
        VStack(spacing: Spacing.sp3) { // gap 12 between every child
            Text("your people")
                .typeStyle(Typography.h2) // BagelFatOne 36/44
                .foregroundColor(Palette.ink)
                .multilineTextAlignment(.center)
            Text(FirebaseBootstrap.isConfigured
                 ? String(localized: "Sign in to choose who sees your scores and manage friend requests.")
                 : String(localized: "Sign-in is unavailable right now."))
                .typeStyle(Typography.bodyL) // HankenGrotesk_700 17/24
                .foregroundColor(Palette.inkSoft)
                .multilineTextAlignment(.center)
            if FirebaseBootstrap.isConfigured {
                AppleSignInButton { handleSignIn() }
                    .frame(width: 240, height: 48)
                    .disabled(signInBusy)
            }
        }
        .padding(Spacing.sp5) // padV 24 + padH 24
        .frame(maxWidth: 360)
        .background(RoundedRectangle(cornerRadius: Radii.m).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: Radii.m).strokeBorder(Palette.ink, lineWidth: 3))
        .hardShadow(Shadows.m, shape: RoundedRectangle(cornerRadius: Radii.m))
        // Rotation applies to the whole card INCLUDING its shadow (§7.14).
        .rotationEffect(.degrees(-1.5))
        .padding(.horizontal, Spacing.gutter) // center container padH 22
        .frame(maxWidth: .infinity, maxHeight: .infinity) // centered
    }

    private func handleSignIn() {
        guard FirebaseBootstrap.isConfigured, !signInBusy else { return } // re-entrancy guard, no visual busy state (§7.13)
        signInBusy = true
        Task {
            do {
                _ = try await AuthService.shared.signInWithApple()
            } catch {
                // RN: if (!/canceled/i.test(msg)) Alert.alert("sign in failed", msg).
                // BoardView.signInFailureMessage is the shared native port of
                // that filter (nil on user cancel).
                if isActive { signInFailureMessage = BoardView.signInFailureMessage(for: error) }
            }
            signInBusy = false
        }
    }

    // MARK: - List (§6 state C — FlatList: paddingTop safe-area+24, bottom 120)

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(vm.headerTitle) // "your friends" | "your friends (N)"
                    .typeStyle(Typography.h2)
                    .foregroundColor(Palette.ink)
                    .padding(.horizontal, Spacing.gutter) // 22
                    .padding(.bottom, Spacing.sp3)        // 12
                if let profile = vm.profile {
                    VStack(alignment: .leading, spacing: Spacing.sp2) {
                        Text(profile.isPublic ? String(localized: "Public profile") : String(localized: "Private profile"))
                            .font(Fonts.hankenExtraBold(17))
                            .foregroundColor(Palette.ink)
                        if profile.isPublic, let handle = profile.handle, !handle.isEmpty {
                            Text("On the Board as \(handle)")
                                .font(Fonts.hankenBold(15))
                                .foregroundColor(Palette.ink)
                        }
                        Text(profile.isPublic
                             ? String(localized: "Your scores can appear on the public Board. Look for Add friend beside a player’s score.")
                             : String(localized: "Play privately, or choose a public profile to join the Board and use Friends."))
                            .font(Fonts.hankenBold(15))
                            .foregroundColor(Palette.inkSoft)
                        Button(profile.isPublic ? String(localized: "Make private") : String(localized: "Review public sharing")) {
                            pendingProfile = profile
                        }
                        .buttonStyle(.bordered)
                        .tint(Palette.ink)
                        .disabled(vm.updating)
                    }
                    .padding(.horizontal, Spacing.gutter)
                    .padding(.bottom, Spacing.sp3)
                }
                if vm.friendships.isEmpty, !vm.hasMore, vm.profile?.isPublic != false {
                    Text(vm.loadFailed ? String(localized: "Couldn’t load your settings or friends.") : String(localized: "No friends or requests to show."))
                        .typeStyle(Typography.bodyL)
                        .foregroundColor(Palette.inkSoft)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Spacing.gutter)
                        .padding(.top, Spacing.sp3)
                        .frame(maxWidth: .infinity)
                    Button(vm.loadFailed ? String(localized: "Try again") : String(localized: "Refresh")) { vm.reload() }
                        .buttonStyle(.bordered)
                        .tint(Palette.ink)
                        .padding(.top, Spacing.sp3)
                        .frame(maxWidth: .infinity)
                        .disabled(vm.updating)
                } else {
                    ForEach(vm.friendships, id: \.id) { f in
                        FriendListRow(
                            friendship: f,
                            onAccept: f.showsAccept
                                ? { Task { await vm.accept(f) } }
                                : nil,
                            onActions: { vm.openSheet(f) }
                        )
                        .disabled(vm.updating)
                    }
                }
                if vm.hasMore {
                    Button("More") { Task { await vm.loadMore() } }
                        .buttonStyle(.bordered)
                        .tint(Palette.ink)
                        .accessibilityLabel("Load more friends and requests")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.top, Spacing.sp3)
                        .disabled(vm.updating)
                }
            }
            .padding(.top, insets.top + Spacing.sp5) // safe-area top + 24
            .padding(.bottom, 120)                   // clears the floating tab pill
        }
        .refreshable { await vm.reload().value }
    }
}

// MARK: - Friend row (RN FriendListRow — edge-to-edge, long-press menu)

private struct FriendListRow: View {

    let friendship: Friendship
    let onAccept: (() -> Void)?
    let onActions: () -> Void

    var body: some View {
        HStack(spacing: Spacing.sp2) {
            // Avatar: 32×32 mint circle, ink 2pt border, BagelFatOne 12 initial.
            Text(friendship.avatarInitial)
                .font(Fonts.bagel(12))
                .foregroundColor(Palette.ink)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Palette.mint))
                .overlay(Circle().strokeBorder(Palette.ink, lineWidth: 2))
            VStack(alignment: .leading, spacing: 2) {
                Text(friendship.displayName)
                    .font(Fonts.hankenBold(15))
                    .foregroundColor(Palette.ink)
                    .lineLimit(1)
                Text(friendship.statusTag)
                    .font(Fonts.spaceSemiBold(10))
                    .foregroundColor(Palette.inkSoft)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onAccept {
                Button(action: onAccept) {
                    Text("ACCEPT")
                        .font(Fonts.hankenBold(12))
                        .kerning(1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundColor(Palette.cream)
                        .padding(.horizontal, Spacing.sp4) // 16
                        .padding(.vertical, Spacing.sp2)   // 8
                        .frame(minHeight: 44)              // Apple tap-target minimum
                        .background(Capsule().fill(Palette.pink))
                        .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 2))
                        .hardShadow(Shadows.s, shape: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Accept request from \(friendship.displayName)")
            }
            Button(action: onActions) {
                Text("⋯")
                    .font(Fonts.bagel(22))
                    .foregroundColor(Palette.ink)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Actions for \(friendship.displayName)")
        }
        .padding(Spacing.sp3) // padH 12 + padV 12
        .background(RoundedRectangle(cornerRadius: Radii.m).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: Radii.m).strokeBorder(Palette.ink, lineWidth: 2))
        .hardShadow(Shadows.s, shape: RoundedRectangle(cornerRadius: Radii.m))
        .padding(.vertical, Spacing.sp1) // marginVertical 4 (rows edge-to-edge, §6 note)
        .contentShape(RoundedRectangle(cornerRadius: Radii.m))
        .onLongPressGesture { onActions() }
        .accessibilityHint("Long-press for more actions")
    }
}

// MARK: - Action-sheet host (RN ActionSheetIOS = UIAlertController .actionSheet)

struct FriendsSheetHost: UIViewControllerRepresentable {

    @ObservedObject var vm: FriendsViewModel

    final class Coordinator {
        /// Friendship id a sheet is currently presented for (nil = none).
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

        let sheet = UIAlertController(
            title: target.displayName,
            message: nil,
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: target.removeLabel, style: .destructive) { _ in
            coordinator.presentedFor = nil
            Task { await vm.remove(target) }
        })
        sheet.addAction(UIAlertAction(title: FriendsViewModel.blockLabel, style: .destructive) { _ in
            coordinator.presentedFor = nil
            Task { await vm.block(target) }
        })
        sheet.addAction(UIAlertAction(title: FriendsViewModel.cancelLabel, style: .cancel) { _ in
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
