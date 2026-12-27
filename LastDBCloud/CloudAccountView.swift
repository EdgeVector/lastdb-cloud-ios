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
                    detail: "Connect a LastDB Cloud account before subscribing.",
                    systemImage: "person.crop.circle"
                )
                ActionButton(
                    "Connect account",
                    systemImage: "person.badge.plus",
                    action: actions.connect
                )
                .accessibilityHint("Establishes the LastDB Cloud account used for Apple billing.")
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
                Text("Apple provides the billing details. LastDB Cloud separately confirms access.")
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
                    detail: "Cloud access stays off while Apple’s decision is pending.",
                    systemImage: "clock"
                )
                ActionButton("Done", action: actions.dismissAppleNotice)
            case .verifiedUnfinishedAwaitingCloud:
                StatusRow(
                    title: "Apple confirmed the transaction",
                    detail: "It remains unfinished until LastDB Cloud accepts it and confirms access.",
                    systemImage: "checkmark.seal"
                )
            case .verificationFailed:
                StatusRow(
                    title: "Purchase couldn’t be verified",
                    detail: "Cloud access stays off. Try again or contact support.",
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
                    detail: "No access change was made.",
                    systemImage: "magnifyingglass"
                )
            case .failed:
                StatusRow(
                    title: "Couldn’t check Apple",
                    detail: "Your LastDB Cloud access is unchanged.",
                    systemImage: "exclamationmark.triangle"
                )
                ActionButton("Try Apple again", action: actions.retryApple)
            }
        } header: {
            Text("Apple observation")
        } footer: {
            Text("Apple status alone never enables LastDB Cloud.")
        }
    }

    @ViewBuilder
    private var cloudSection: some View {
        Section {
            switch state.reconciliation {
            case .idle:
                StatusRow(
                    title: "Cloud status unavailable",
                    detail: "No current server confirmation.",
                    systemImage: "cloud"
                )
            case let .checking(accountLabel, _):
                ProgressRow(title: "Checking with LastDB Cloud…", detail: accountLabel)
            case let .awaitingServer(lastConfirmed):
                StatusRow(
                    title: "Waiting for LastDB Cloud",
                    detail: "Apple reported activity, but Cloud access is not confirmed.",
                    systemImage: "arrow.triangle.2.circlepath"
                )
                lastConfirmedRow(lastConfirmed)
                ActionButton("Check again", action: actions.retryCloud)
                ActionButton(
                    "Manage Apple subscription",
                    systemImage: "gearshape",
                    action: actions.manage
                )
            case let .failed(kind, lastConfirmed):
                cloudFailure(kind)
                lastConfirmedRow(lastConfirmed)
                ActionButton("Try again", action: actions.retryCloud)
            case let .confirmed(snapshot, reason):
                if state.isBoundToCurrentIdentity(snapshot) {
                    if reason == .restore, snapshot.allowsAccess {
                        StatusRow(
                            title: "Restored and confirmed",
                            detail: "LastDB Cloud confirmed access for this account.",
                            systemImage: "checkmark.circle.fill"
                        )
                    }
                    confirmedCloudRows(snapshot)
                } else {
                    StatusRow(
                        title: "Cloud status unavailable",
                        detail: "The saved response is not bound to the signed-in account. Check again.",
                        systemImage: "person.crop.circle.badge.exclamationmark"
                    )
                    ActionButton("Check again", action: actions.retryCloud)
                }
            }
        } header: {
            Text("Authoritative Cloud access")
        } footer: {
            Text("Only a current, same-account LastDB Cloud response can enable access.")
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        Section("Actions") {
            if let snapshot = state.authoritativeSnapshot {
                if !snapshot.configured || snapshot.status == .unavailable {
                    StatusRow(
                        title: "Purchases aren’t available here",
                        detail: "No Apple billing action is available for this account.",
                        systemImage: "cart.badge.questionmark"
                    )
                } else if snapshot.reviewRequired {
                    StatusRow(
                        title: "Account review needed",
                        detail: "Cloud access and new subscriptions stay off during review.",
                        systemImage: "person.text.rectangle"
                    )
                } else if snapshot.canCheckout,
                          state.identity.accountLabel != nil,
                          case .offeringReady = state.apple.presentationState {
                    ActionButton(
                        "Subscribe with Apple",
                        systemImage: "apple.logo",
                        action: actions.subscribe
                    )
                    .accessibilityHint("Opens Apple’s subscription confirmation for this account.")
                }

                if snapshot.canManage {
                    ActionButton(
                        "Manage Apple subscription",
                        systemImage: "gearshape",
                        action: actions.manage
                    )
                    .accessibilityHint("Opens Apple’s system subscription management.")
                }

                ActionButton(
                    "Check status",
                    systemImage: "arrow.triangle.2.circlepath",
                    action: actions.retryCloud
                )
            }

            ActionButton(
                "Restore Apple purchase",
                systemImage: "arrow.clockwise",
                action: actions.restore
            )
            .accessibilityHint("Checks Apple, then asks LastDB Cloud to confirm access for this account.")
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
    private func confirmedCloudRows(_ snapshot: CloudAccessSnapshot) -> some View {
        StatusRow(
            title: cloudTitle(snapshot),
            detail: cloudAccessDetail(snapshot),
            systemImage: snapshot.allowsAccess ? "checkmark.circle.fill" : "cloud.slash"
        )
        if snapshot.sameAccount {
            LabeledContent("Account") {
                Text(verbatim: snapshot.accountLabel)
            }
        }
        LabeledContent("Checked") {
            Text(snapshot.checkedAt, format: .dateTime.year().month().day().hour().minute())
        }

        if snapshot.sameAccount,
           snapshot.paymentFailed || snapshot.status == .pastDue || snapshot.status == .unpaid {
            Text("Payment needs attention. Local copies remain available.")
                .foregroundStyle(.secondary)
            if let billingAfter = snapshot.billingAfter {
                LabeledContent(
                    "Cloud data review after",
                    value: billingAfter.formatted(date: .abbreviated, time: .omitted)
                )
            }
        }

        if snapshot.sameAccount, let freeUntil = snapshot.freeUntil {
            LabeledContent(
                "Current period through",
                value: freeUntil.formatted(date: .abbreviated, time: .omitted)
            )
        }
    }

    private func cloudTitle(_ snapshot: CloudAccessSnapshot) -> LocalizedStringKey {
        if !snapshot.sameAccount {
            return "Cloud status unavailable"
        }
        if snapshot.reviewRequired {
            return "Account review needed"
        }
        if snapshot.paymentFailed {
            return "Payment needs attention"
        }
        if snapshot.access == .unavailable {
            return "Cloud status unavailable"
        }
        if snapshot.allowsAccess {
            return snapshot.status == .trialing ? "Trial active" : "Cloud active"
        }
        switch snapshot.status {
        case .active, .trialing:
            return "Cloud inactive"
        case .pending, .incomplete:
            return "Payment is still being completed"
        case .incompleteExpired, .checkoutExpired:
            return "Purchase wasn’t completed"
        case .pastDue, .unpaid:
            return "Payment needs attention"
        case .none, .canceled:
            return "Cloud inactive"
        case .unavailable, .unknown:
            return "Cloud status unavailable"
        }
    }

    private func cloudAccessDetail(_ snapshot: CloudAccessSnapshot) -> LocalizedStringKey {
        if !snapshot.sameAccount {
            return "The response could not safely confirm this account."
        }
        snapshot.allowsAccess
            ? "Access confirmed by LastDB Cloud."
            : "Cloud access is off."
    }

    @ViewBuilder
    private func cloudFailure(_ failure: CloudCheckFailure) -> some View {
        switch failure {
        case .offline:
            StatusRow(
                title: "You’re offline",
                detail: "Cloud access cannot be confirmed right now.",
                systemImage: "wifi.slash"
            )
        case .timeout, .service:
            StatusRow(
                title: "Couldn’t check LastDB Cloud",
                detail: "The check ended without changing access.",
                systemImage: "exclamationmark.icloud"
            )
        case .malformedReply, .accountMismatch, .unknown:
            StatusRow(
                title: "Cloud status is unavailable",
                detail: "The response could not safely confirm this account.",
                systemImage: "questionmark.diamond"
            )
        }
    }

    @ViewBuilder
    private func lastConfirmedRow(_ snapshot: CloudAccessSnapshot?) -> some View {
        if let snapshot {
            VStack(alignment: .leading, spacing: 4) {
                Text("Last confirmed status")
                    .font(.subheadline.weight(.semibold))
                if state.isBoundToCurrentIdentity(snapshot) {
                    Text(cloudTitle(snapshot))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Saved status is not for the signed-in account.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text(snapshot.checkedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("This saved status does not confirm access for the current check.")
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
            reconciliation: .awaitingServer(lastConfirmed: nil)
        )
    )
}

#Preview("Authoritative access") {
    CloudAccountView(
        state: CloudCommerceState(
            identity: .signedIn(accountID: "preview-personal", accountLabel: "Personal Cloud"),
            apple: .offeringUnavailable,
            reconciliation: .confirmed(
                CloudAccessSnapshot(
                    accountID: "preview-personal",
                    accountLabel: "Personal Cloud",
                    sameAccount: true,
                    status: .active,
                    access: .allowed,
                    checkedAt: .now,
                    configured: true,
                    canCheckout: false,
                    canManage: true,
                    reviewRequired: false,
                    paymentFailed: false,
                    billingAfter: nil,
                    freeUntil: nil
                ),
                reason: .foreground
            )
        )
    )
}
