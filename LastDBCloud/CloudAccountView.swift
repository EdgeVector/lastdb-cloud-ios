import SwiftUI

struct CloudAccountView: View {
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
        }
    }

    @ViewBuilder
    private var identitySection: some View {
        Section("Account") {
            switch state.identity {
            case .signedOut:
                StatusRow(
                    title: "Not connected",
                    detail: "LastDB Cloud account connection is not configured in this version.",
                    systemImage: "person.crop.circle"
                )
                ActionButton(
                    "Connect account",
                    systemImage: "person.badge.plus",
                    action: actions.connect
                )
                .accessibilityHint("Account connection is unavailable in this version.")
            case .connecting:
                ProgressRow(title: "Connecting to LastDB Cloud…")
            case let .signedIn(_, accountLabel):
                StatusRow(
                    verbatimTitle: accountLabel,
                    detail: "Connected LastDB Cloud account",
                    systemImage: "person.crop.circle.fill"
                )
            case .connectionFailed:
                StatusRow(
                    title: "Couldn’t connect",
                    detail: "Your account is unchanged. Check your connection and try again.",
                    systemImage: "wifi.exclamationmark"
                )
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
            case .offeringUnavailable:
                StatusRow(
                    title: "Apple subscription unavailable",
                    detail: "No Apple subscription is configured in this version.",
                    systemImage: "cart.badge.questionmark"
                )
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
            case .verifiedUnfinishedAwaitingCloud:
                StatusRow(
                    title: "Apple confirmed the transaction",
                    detail: "It remains unfinished while server reconciliation is pending.",
                    systemImage: "checkmark.seal"
                )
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
            switch state.reconciliation {
            case .idle:
                StatusRow(
                    title: "Cloud status unknown",
                    detail: "No server response has been received.",
                    systemImage: "cloud"
                )
            case let .checking(accountLabel, _):
                ProgressRow(title: "Checking with LastDB Cloud…", detail: accountLabel)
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
            case let .failed(kind, lastReceived):
                cloudFailure(kind)
                lastReceivedRow(lastReceived)
                ActionButton("Try again", action: actions.retryCloud)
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
        LabeledContent("Account ID") {
            Text(verbatim: response.accountID.isEmpty ? "Not supplied" : "Returned (hidden)")
        }
        LabeledContent("Configured", value: yesNo(response.configured))
        LabeledContent("Status") {
            Text(verbatim: response.status)
        }
        LabeledContent("Can checkout", value: yesNo(response.canCheckout))
        LabeledContent("Can manage", value: yesNo(response.canManage))
        LabeledContent("Review required", value: yesNo(response.reviewRequired))
        LabeledContent("Payment failed", value: yesNo(response.paymentFailed))
        LabeledContent(
            "Billing after (ms)",
            value: optionalMilliseconds(response.billingAfterMilliseconds)
        )
        LabeledContent(
            "Free until (ms)",
            value: optionalMilliseconds(response.freeUntilMilliseconds)
        )
        LabeledContent("Received") {
            Text(observation.receivedAt, format: .dateTime.year().month().day().hour().minute())
        }
    }

    private func yesNo(_ value: Bool) -> String {
        value ? "Yes" : "No"
    }

    private func optionalMilliseconds(_ value: Int64?) -> String {
        value.map(String.init) ?? "Not supplied"
    }

    @ViewBuilder
    private func cloudFailure(_ failure: CloudCheckFailure) -> some View {
        switch failure {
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
                Text(verbatim: observation.response.status)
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
            identity: .signedIn(accountID: "preview-personal", accountLabel: "Personal Cloud"),
            apple: .verifiedUnfinishedAwaitingCloud,
            reconciliation: .awaitingServer(lastReceived: nil)
        )
    )
}
