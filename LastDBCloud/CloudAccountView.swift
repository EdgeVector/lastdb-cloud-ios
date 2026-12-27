import SwiftUI

struct CloudAccountView: View {
    @Environment(\.scenePhase) private var scenePhase
    let state: CloudCommerceState
    let actions: CloudCommerceActions

    init(
        state: CloudCommerceState = .notConfigured,
        actions: CloudCommerceActions = .unavailable
    ) {
        self.state = state
        self.actions = actions
    }

    var body: some View {
        NavigationStack {
            List {
                identitySection
                appleSection
                cloudSection
                actionSection
                privacySection
            }
            .navigationTitle("LastDB Cloud")
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { actions.foreground?() }
            }
            .confirmationDialog(
                confirmationTitle,
                isPresented: purchaseConfirmationIsPresented,
                titleVisibility: .visible
            ) {
                Button("Subscribe with Apple") { actions.confirmPurchase?() }
                Button("Cancel", role: .cancel) { actions.cancelPurchase?() }
            } message: {
                Text(confirmationMessage)
            }
        }
    }

    private var purchaseConfirmationIsPresented: Binding<Bool> {
        Binding(
            get: {
                if case .confirming = state.apple { return true }
                return false
            },
            set: { isPresented in
                if !isPresented { actions.cancelPurchase?() }
            }
        )
    }

    private var confirmationTitle: String {
        guard case let .confirming(confirmation) = state.apple else {
            return "Confirm Apple subscription"
        }
        return "Subscribe to \(confirmation.offering.displayName)?"
    }

    private var confirmationMessage: String {
        guard case let .confirming(confirmation) = state.apple else { return "" }
        return "Apple will offer \(confirmation.offering.displayName) for \(confirmation.offering.localizedPrice) and attach it to LastDB account \(confirmation.accountLabel)."
    }

    @ViewBuilder
    private var identitySection: some View {
        Section("Account") {
            switch state.identity {
            case .signedOut:
                StatusRow(
                    title: "Not connected",
                    detail: "Connect this device to a LastDB Cloud account.",
                    systemImage: "person.crop.circle"
                )
                .accessibilityIdentifier("cloud.account.not-connected")
                .reportProofStageOnAppearance(.accountNotConnected)
                ActionButton(
                    "Connect account",
                    systemImage: "person.badge.plus",
                    action: actions.connect
                )
                .accessibilityHint("Creates or reconnects this device’s LastDB Cloud account.")
            case .connecting:
                ProgressRow(title: "Connecting to LastDB Cloud…")
            case let .signedIn(accountLabel):
                StatusRow(
                    verbatimTitle: accountLabel ?? "Connected account",
                    detail: "This device is signed in to LastDB Cloud.",
                    systemImage: "person.crop.circle.fill"
                )
            case let .connectionFailed(failure):
                cloudFailure(failure)
                ActionButton("Try connecting again", action: actions.connect)
            }
        }
    }

    @ViewBuilder
    private var appleSection: some View {
        Section {
            switch state.apple.presentationState {
            case .offeringLoading:
                ProgressRow(title: "Loading Apple subscription…")
            case let .offeringReady(offering):
                offeringRows(offering)
                Text("Apple provides the billing details. LastDB Cloud reports payment status separately.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .offeringUnconfigured:
                StatusRow(
                    title: "Apple subscription unavailable",
                    detail: "No Apple subscription is configured in this version.",
                    systemImage: "cart.badge.questionmark"
                )
                .accessibilityIdentifier("cloud.storekit.unconfigured")
                .reportProofStageOnAppearance(.storeKitUnconfigured)
            case .productNotReturned:
                StatusRow(
                    title: "Apple product unavailable",
                    detail: "Apple did not return the configured subscription product.",
                    systemImage: "cart.badge.questionmark"
                )
                ActionButton("Load Apple product again", action: actions.retryApple)
            case let .offeringLoadFailed(failure):
                StatusRow(
                    title: failure == .offline ? "Apple is offline" : "Couldn’t load from Apple",
                    detail: "The configured subscription could not be loaded from Apple.",
                    systemImage: failure == .offline ? "wifi.slash" : "exclamationmark.icloud"
                )
                ActionButton("Load Apple product again", action: actions.retryApple)
            case .offeringLoadUnknown:
                StatusRow(
                    title: "Apple product status unknown",
                    detail: "Apple did not provide a usable product result.",
                    systemImage: "questionmark.diamond"
                )
                ActionButton("Load Apple product again", action: actions.retryApple)
            case let .confirming(confirmation):
                offeringRows(confirmation.offering)
                Text("Confirm this subscription for LastDB account \(confirmation.accountLabel).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case let .subscribing(offering):
                offeringRows(offering)
                ProgressRow(title: "Waiting for Apple…")
            case .pending:
                StatusRow(
                    title: "Waiting for Apple approval",
                    detail: "Apple has not completed the transaction.",
                    systemImage: "clock"
                )
                ActionButton("Done", action: actions.dismissAppleNotice)
            case .verificationFailed:
                StatusRow(
                    title: "Purchase couldn’t be verified",
                    detail: "Apple verification did not complete. Try again or contact support.",
                    systemImage: "exclamationmark.shield"
                )
                ActionButton("Try Apple again", action: actions.retryApple)
            case .cancelled:
                EmptyView()
            case .restoring:
                ProgressRow(title: "Checking Apple purchases…")
            case .nothingToRestore:
                StatusRow(
                    title: "No Apple purchase found",
                    detail: "Apple did not report a restorable purchase.",
                    systemImage: "magnifyingglass"
                )
            case .restoreConflict:
                StatusRow(
                    title: "Apple purchase belongs elsewhere",
                    detail: "Restore did not change an account. Contact support.",
                    systemImage: "person.crop.circle.badge.exclamationmark"
                )
            case .restoreEvidencePending:
                StatusRow(
                    title: "Apple evidence is waiting",
                    detail: "LastDB Cloud has not accepted all restored evidence yet.",
                    systemImage: "arrow.triangle.2.circlepath"
                )
            case .restoreAcceptedAwaitingUsable:
                StatusRow(
                    title: "Accepted purchase is still activating",
                    detail: "LastDB Cloud accepted the restored purchase but has not reported same-account access yet.",
                    systemImage: "clock.arrow.circlepath"
                )
            case let .restoreEvidenceFailed(failure):
                StatusRow(
                    title: "Restored evidence needs support",
                    detail: "LastDB Cloud could not accept all restored Apple evidence. No account access was changed.",
                    systemImage: "exclamationmark.shield"
                )
                cloudFailure(failure)
            case .failed:
                StatusRow(
                    title: "Couldn’t check Apple",
                    detail: "No Apple observation is available from this check.",
                    systemImage: "exclamationmark.triangle"
                )
                ActionButton("Try Apple again", action: actions.retryApple)
            }
        } header: {
            Text("Apple observation")
        } footer: {
            Text("This section reports only what Apple observed.")
        }
    }

    @ViewBuilder
    private var cloudSection: some View {
        Section {
            if let failure = state.transactionEvidenceFailures
                .sorted(by: { $0.key < $1.key })
                .first?.value {
                StatusRow(
                    title: "Apple evidence needs support",
                    detail: "LastDB Cloud could not accept retained Apple transaction evidence. Payment-status checks do not clear this result.",
                    systemImage: "exclamationmark.shield"
                )
                cloudFailure(failure)
                ActionButton("Check payment status separately", action: actions.retryCloud)
            }
            switch state.reconciliation {
            case .idle:
                StatusRow(
                    title: "Cloud status unknown",
                    detail: "No server response has been received.",
                    systemImage: "cloud"
                )
            case .checking:
                ProgressRow(title: "Checking with LastDB Cloud…")
            case let .awaitingServer(lastReceived):
                StatusRow(
                    title: "Waiting for LastDB Cloud",
                    detail: "Server reconciliation has not completed.",
                    systemImage: "arrow.triangle.2.circlepath"
                )
                lastReceivedRow(lastReceived)
                ActionButton("Check again", action: actions.retryCloud)
                ActionButton(
                    "Manage Apple subscription",
                    systemImage: "gearshape",
                    action: actions.manage
                )
            case let .acceptedAwaitingUsable(lastReceived):
                StatusRow(
                    title: "Accepted purchase is still activating",
                    detail: "The evidence was accepted and will not be submitted again. LastDB Cloud has not reported same-account access yet.",
                    systemImage: "clock.arrow.circlepath"
                )
                lastReceivedRow(lastReceived)
                ActionButton("Check accepted purchase", action: actions.retryEvidence)
                ActionButton("Check payment status separately", action: actions.retryCloud)
            case let .evidencePending(lastReceived, failure):
                StatusRow(
                    title: "Apple evidence still needs checking",
                    detail: "The bounded Cloud submission attempts ended. Reconnect and submit unfinished Apple evidence again.",
                    systemImage: "arrow.triangle.2.circlepath"
                )
                cloudFailure(failure)
                lastReceivedRow(lastReceived)
                ActionButton("Submit Apple evidence again", action: actions.retryEvidence)
                ActionButton("Check payment status", action: actions.retryCloud)
            case let .stale(lastReceived, failure):
                cloudFailure(failure)
                lastReceivedRow(lastReceived)
                ActionButton("Check payment status", action: actions.retryCloud)
            case let .failed(kind):
                cloudFailure(kind)
                ActionButton("Check payment status", action: actions.retryCloud)
            case let .received(observation, _):
                paymentStatusRows(observation)
            }
        } header: {
            Text("LastDB Cloud response")
        } footer: {
            Text("Server fields are shown as received, without deriving a subscription state.")
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        actionSectionContent()
    }

    @ViewBuilder
    private func actionSectionContent() -> some View {
        Section("Actions") {
            ActionButton(
                "Subscribe with Apple",
                systemImage: "apple.logo",
                action: actions.subscribe
            )
            .accessibilityHint("Opens Apple’s subscription confirmation when configured.")

            ActionButton(
                "Manage Apple subscription",
                systemImage: "gearshape",
                action: actions.manage
            )
            .accessibilityHint("Opens Apple’s system subscription management when configured.")

            ActionButton(
                "Check status",
                systemImage: "arrow.triangle.2.circlepath",
                action: actions.retryCloud
            )

            ActionButton(
                "Submit retained Apple evidence",
                systemImage: "arrow.up.doc",
                action: actions.retryEvidence
            )
            .accessibilityHint("Retries unfinished Apple evidence retained for this account.")

            ActionButton(
                "Restore Apple purchase",
                systemImage: "arrow.clockwise",
                action: actions.restore
            )
            .accessibilityHint("Checks for an Apple purchase when configured.")
        }
    }

    private var privacySection: some View {
        Section("Privacy") {
            switch state.privacyPolicy {
            case let .available(url):
                Link("Privacy Policy", destination: url)
            case .notConfigured:
                StatusRow(
                    title: "Privacy Policy",
                    detail: "Link not configured in this version.",
                    systemImage: "link.badge.plus"
                )
            }
            Text("Account identifiers, Apple transaction details, receipts, and credentials are not shown here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func offeringRows(_ offering: AppleOffering) -> some View {
        LabeledContent("Subscription") {
            Text(verbatim: offering.displayName)
        }
        LabeledContent("Duration") {
            Text(verbatim: offering.duration)
        }
        LabeledContent("Price") {
            Text(verbatim: offering.localizedPrice)
        }
        Text(verbatim: offering.renewalDescription)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func paymentStatusRows(_ observation: CloudPaymentStatusObservation) -> some View {
        let response = observation.response

        StatusRow(
            title: "Payment status received",
            detail: "The latest raw server fields are shown below.",
            systemImage: "cloud"
        )
        LabeledContent("Configured", value: yesNo(response.configured))
        LabeledContent("Status") {
            Text(verbatim: response.status.displayName)
        }
        LabeledContent("Can checkout", value: yesNo(response.canCheckout))
        LabeledContent("Can manage", value: yesNo(response.canManage))
        LabeledContent("Review required", value: yesNo(response.reviewRequired))
        LabeledContent("Payment failed", value: yesNo(response.paymentFailed))
        cloudDateRow(
            "Earliest cloud deletion eligibility",
            milliseconds: response.billingAfterMilliseconds
        )
        cloudDateRow("Free period ends", milliseconds: response.freeUntilMilliseconds)
        LabeledContent("Received") {
            Text(observation.receivedAt, format: .dateTime.year().month().day().hour().minute())
        }
    }

    @ViewBuilder
    private func cloudDateRow(_ label: LocalizedStringKey, milliseconds: UInt64) -> some View {
        if milliseconds > 0 {
            LabeledContent(label) {
                Text(
                    Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1_000),
                    format: .dateTime.year().month().day().hour().minute()
                )
            }
        } else {
            LabeledContent(label, value: "Not reported")
        }
    }

    private func yesNo(_ value: Bool) -> String {
        value ? "Yes" : "No"
    }

    @ViewBuilder
    private func cloudFailure(_ failure: CloudCheckFailure) -> some View {
        switch failure {
        case .authentication:
            StatusRow(
                title: "Cloud connection expired",
                detail: "LastDB Cloud no longer accepts this device’s saved connection. Connect again.",
                systemImage: "person.crop.circle.badge.exclamationmark"
            )
        case .offline:
            StatusRow(
                title: "You’re offline",
                detail: "No current server response is available.",
                systemImage: "wifi.slash"
            )
        case .timeout, .service:
            StatusRow(
                title: "Couldn’t check LastDB Cloud",
                detail: "The check ended without a new server response.",
                systemImage: "exclamationmark.icloud"
            )
        case .malformedReply:
            StatusRow(
                title: "Couldn’t read the server response",
                detail: "The response did not contain readable payment status fields.",
                systemImage: "questionmark.diamond"
            )
        case .accountConflict:
            StatusRow(
                title: "Apple purchase belongs elsewhere",
                detail: "LastDB Cloud did not attach this purchase. Contact support; no account was changed.",
                systemImage: "person.crop.circle.badge.exclamationmark"
            )
        case .verification:
            StatusRow(
                title: "Purchase couldn’t be verified",
                detail: "LastDB Cloud did not accept the signed Apple evidence. No access was granted.",
                systemImage: "exclamationmark.shield"
            )
        case .unknown:
            StatusRow(
                title: "Cloud status unknown",
                detail: "No usable server observation is available.",
                systemImage: "questionmark.diamond"
            )
        }
    }

    @ViewBuilder
    private func lastReceivedRow(_ observation: CloudPaymentStatusObservation?) -> some View {
        if let observation {
            VStack(alignment: .leading, spacing: 4) {
                Text("Previous server response")
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: observation.response.status.displayName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(observation.receivedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("This is not a response to the current reconciliation.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct ActionButton: View {
    let title: LocalizedStringKey
    let systemImage: String?
    let action: (() -> Void)?

    init(
        _ title: LocalizedStringKey,
        systemImage: String? = nil,
        action: (() -> Void)?
    ) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        actionButtonBody()
    }

    @ViewBuilder
    private func actionButtonBody() -> some View {
        Button {
            action?()
        } label: {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .disabled(action == nil)
    }
}

private struct ProgressRow: View {
    let title: LocalizedStringKey
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct StatusRow: View {
    let title: Text
    let detail: Text
    let systemImage: String

    init(
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        systemImage: String
    ) {
        self.title = Text(title)
        self.detail = Text(detail)
        self.systemImage = systemImage
    }

    init(
        verbatimTitle: String,
        detail: LocalizedStringKey,
        systemImage: String
    ) {
        title = Text(verbatim: verbatimTitle)
        self.detail = Text(detail)
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title
                detail
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Not configured") {
    CloudAccountView()
}

#Preview("Waiting for Cloud") {
    CloudAccountView(
        state: CloudCommerceState(
            identity: .signedIn(accountLabel: "Personal Cloud"),
            apple: .pending,
            reconciliation: .awaitingServer(lastReceived: nil)
        )
    )
}
