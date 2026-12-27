import Foundation
import SwiftUI
import UIKit

// Wordcloud answers are aggregates. The app can hide or report an answer,
// while the Board provides account blocking for identifiable players.
protocol ClusterModerationStoring {
    func hideCluster(id: String, text: String) throws
}

extension HiddenContentStore: ClusterModerationStoring {}

@MainActor
final class ClusterModeration: ObservableObject {
    struct Target: Identifiable, Equatable {
        let id: String
        let text: String
        let owner: VoteOwner
    }

    struct PendingReport: Equatable {
        let id: String
        let hidden: Bool
        let owner: VoteOwner
    }

    struct ModerationAlert: Equatable {
        let title: String
        let message: String
        var retry: PendingReport?
    }

    static let cancelLabel = String(localized: "Cancel")
    static let hideLabel = String(localized: "Hide this answer")
    static let reportLabel = String(localized: "Report this answer")
    static let blockHelpLabel = String(localized: "How to block a player")

    static func sheetTitle(for text: String) -> String {
        String(localized: "\"\(text)\"")
    }

    @Published private(set) var isReporting = false
    var isBusy: Bool { isReporting || target != nil || alert != nil }

    @Published var target: Target?
    @Published var alert: ModerationAlert?

    /// Fired after every successful local hide so the parent view drops the
    /// bubble from the feed immediately (real-time removal, Guideline 1.2).
    var onHidden: ((String, String) -> Void)?

    private let store: ClusterModerationStoring
    private let deviceTokenProvider: DeviceTokenProvider
    private let currentOwner: @MainActor () -> VoteOwner
    private let report: @MainActor (ReportPayload, VoteOwner) async throws -> Void

    /// nonisolated so `ClusterModeration.live()` can be a default argument of
    /// a (nonisolated) View initializer; only assigns stored properties.
    nonisolated init(
        store: ClusterModerationStoring,
        deviceTokenProvider: DeviceTokenProvider,
        currentOwner: @escaping @MainActor () -> VoteOwner,
        report: @escaping @MainActor (ReportPayload, VoteOwner) async throws -> Void
    ) {
        self.store = store
        self.deviceTokenProvider = deviceTokenProvider
        self.currentOwner = currentOwner
        self.report = report
    }

    func openSheet(id: String, text: String) {
        guard !isBusy else { return }
        target = Target(id: id, text: text, owner: currentOwner())
    }

    private func hideLocally(id: String, text: String) -> Bool {
        do {
            try store.hideCluster(id: id, text: text)
            onHidden?(id, text)
            return true
        } catch {
            return false
        }
    }

    func hide(id: String, text: String) {
        guard !hideLocally(id: id, text: text) else { return }
        alert = ModerationAlert(title: String(localized: "Couldn't hide"), message: String(localized: "Tap the answer to try again."))
    }

    func explainBlock() {
        alert = ModerationAlert(
            title: String(localized: "Block a player"),
            message: String(localized: "An answer can come from several people. To block a player, open the Board, tap ⋯ next to their name, then choose Block this user.")
        )
    }

    func reportAnswer(id: String, text: String, owner: VoteOwner) async {
        guard !isReporting, currentOwner() == owner else { return }
        let hidden = hideLocally(id: id, text: text)
        await sendReport(PendingReport(id: id, hidden: hidden, owner: owner))
    }

    // Retry only the request. Repeating the local hide could override an unhide in Me.
    func sendReport(_ pending: PendingReport) async {
        guard !isReporting else { return }
        guard currentOwner() == pending.owner else {
            alert = ModerationAlert(
                title: String(localized: "Account changed"),
                message: String(localized: "We didn't retry the report. You can contact support in Me.")
            )
            return
        }
        isReporting = true
        defer { isReporting = false }
        let local = pending.hidden
            ? String(localized: "We hid the answer on this device.")
            : String(localized: "We couldn't hide the answer on this device.")
        do {
            try await report(ReportPayload(
                targetType: .cluster,
                targetId: pending.id,
                reason: nil,
                deviceToken: deviceTokenProvider.deviceToken()
            ), pending.owner)
            guard currentOwner() == pending.owner else { return }
            alert = ModerationAlert(
                title: String(localized: "Report sent"),
                message: String(localized: "\(local) We'll review the report within 24 hours.")
            )
        } catch {
            guard currentOwner() == pending.owner else { return }
            alert = ModerationAlert(
                title: String(localized: "Couldn't confirm your report"),
                message: String(localized: "\(local) Try again or contact support in Me."),
                retry: pending
            )
        }
    }
}

extension View {
    @MainActor
    func moderationAlerts(_ moderation: ClusterModeration) -> some View {
        overlay {
            if moderation.isReporting {
                ProgressView("Sending report…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .alert(
            moderation.alert?.title ?? "",
            isPresented: Binding(
                get: { moderation.alert != nil },
                set: { if !$0 { moderation.alert = nil } }
            ),
            presenting: moderation.alert
        ) { alert in
            if let pending = alert.retry {
                Button("Try again") { Task { await moderation.sendReport(pending) } }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { alert in
            Text(alert.message)
        }
    }
}

// UIKit keeps Cancel visible when the action sheet is presented.
struct ModerationSheetHost: UIViewControllerRepresentable {

    @ObservedObject var moderation: ClusterModeration

    final class Coordinator {
        /// Target id a sheet is currently presented for (nil = none).
        var presentedFor: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        guard let target = moderation.target else { return }
        guard context.coordinator.presentedFor != target.id,
              host.presentedViewController == nil else { return }
        context.coordinator.presentedFor = target.id

        let moderation = moderation
        let coordinator = context.coordinator
        let close = {
            coordinator.presentedFor = nil
            moderation.target = nil
        }

        let sheet = UIAlertController(
            title: ClusterModeration.sheetTitle(for: target.text),
            message: String(localized: "Reporting also hides this answer on this device."),
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: ClusterModeration.cancelLabel, style: .cancel) { _ in
            close()
        })
        sheet.addAction(UIAlertAction(title: ClusterModeration.hideLabel, style: .default) { _ in
            close()
            moderation.hide(id: target.id, text: target.text)
        })
        sheet.addAction(UIAlertAction(title: ClusterModeration.reportLabel, style: .default) { _ in
            close()
            Task { await moderation.reportAnswer(id: target.id, text: target.text, owner: target.owner) }
        })
        sheet.addAction(UIAlertAction(title: ClusterModeration.blockHelpLabel, style: .default) { _ in
            close()
            moderation.explainBlock()
        })
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = host.view
            popover.sourceRect = host.view.bounds
        }
        host.present(sheet, animated: true)
    }
}

// MARK: - Production wiring

extension ClusterModeration {
    /// Real dependencies: UserDefaults-backed hidden list, Keychain
    /// device token, APIClient report with the Firebase ID-token provider.
    nonisolated static func live() -> ClusterModeration {
        ClusterModeration(
            store: HiddenContentStore(),
            deviceTokenProvider: DeviceTokenProvider(),
            currentOwner: { VoteOwner(userID: AuthService.shared.currentUserID) },
            report: { payload, owner in
                try await APIClient.forSocialAccount(owner.userID)
                    .reportContent(payload)
            }
        )
    }
}
