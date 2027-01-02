import SwiftUI

struct CompatibleAppsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState private var focusedActionID: String?
    @State private var catalogEvaluatedAt = Date.now

    let state: CompatibleAppCatalogState
    let policy: CompatibleAppPolicy
    let actions: CompatibleAppActions

    init(
        state: CompatibleAppCatalogState = .notConfigured,
        policy: CompatibleAppPolicy = .initial,
        actions: CompatibleAppActions = .unavailable
    ) {
        self.state = state
        self.policy = policy
        self.actions = actions
    }

    var body: some View {
        NavigationStack {
            List {
                content
            }
            .navigationTitle("Compatible apps")
        }
        .task(id: catalogExpiry) {
            await expireCatalogAtDeadline()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                catalogEvaluatedAt = .now
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .notConfigured:
            catalogUnavailable(
                title: "App catalog unavailable",
                detail: "No signed catalog source is configured in this version.",
                systemImage: "square.grid.2x2"
            )
            .accessibilityIdentifier("apps.catalog.not-configured")
        case .loading:
            Section { CatalogProgressRow(title: "Checking compatible apps…") }
        case let .offline(lastVerified):
            catalogUnavailable(
                title: "You’re offline",
                detail: "Compatible apps can’t be confirmed right now.",
                systemImage: "wifi.slash",
                lastVerified: lastVerified
            )
        case let .failed(lastVerified):
            catalogUnavailable(
                title: "Couldn’t check compatible apps",
                detail: "No app was enabled. Try again when the catalog is available.",
                systemImage: "exclamationmark.icloud",
                lastVerified: lastVerified
            )
        case .signatureInvalid:
            catalogUnavailable(
                title: "Catalog couldn’t be verified",
                detail: "No app or download link is available from this response.",
                systemImage: "exclamationmark.shield"
            )
        case let .verified(snapshot):
            if catalogIsFresh(snapshot, at: catalogEvaluatedAt) {
                verifiedCatalog(snapshot)
            } else {
                expiredCatalog(snapshot)
            }
        }
    }

    @ViewBuilder
    private func verifiedCatalog(_ snapshot: CompatibleAppCatalogSnapshot) -> some View {
        if snapshot.apps.isEmpty {
            Section {
                CatalogStatusRow(
                    title: "No compatible apps listed",
                    detail: "The signed catalog is current, but it has no apps to show.",
                    systemImage: "square.grid.2x2"
                )
            }
        } else {
            ForEach(snapshot.apps) { app in
                appSection(app, snapshot: snapshot)
            }
        }
        Section {
            LabeledContent("Catalog generated") {
                Text(snapshot.generatedAt, format: .dateTime.year().month().day().hour().minute())
            }
            Text("Only a current signed catalog can offer an action.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func expiredCatalog(_ snapshot: CompatibleAppCatalogSnapshot) -> some View {
        Section {
            CatalogStatusRow(
                title: "Catalog expired",
                detail: "This signed catalog is no longer current. No app or link is available.",
                systemImage: "clock.badge.exclamationmark"
            )
            Text("The catalog expired at \(snapshot.expiresAt.formatted(date: .abbreviated, time: .shortened)).")
                .font(.footnote)
                .foregroundStyle(.secondary)
            CatalogActionButton("Try again", action: actions.retry)
        }
    }

    @ViewBuilder
    private func appSection(_ app: CompatibleApp, snapshot: CompatibleAppCatalogSnapshot) -> some View {
        let support = policy.support(for: app)
        let managedAction = CompatibleAppHandoff.managedSetupAction(
            for: app,
            support: support,
            continueSetup: actions.continueManagedSetup
        )
        Section {
            switch support {
            case .managedViaDevices:
                if let managedAction {
                    CatalogStatusRow(
                        title: "Managed setup available",
                        detail: "Continue to the supported Devices setup for this app.",
                        systemImage: "iphone.and.arrow.forward"
                    )
                    CatalogActionButton(
                        "Continue setup",
                        systemImage: "iphone.gen3",
                        action: {
                            guard catalogIsFresh(snapshot) else {
                                catalogEvaluatedAt = .now
                                return
                            }
                            focusedActionID = "managed-\(app.id)"
                            managedAction()
                        }
                    )
                    .accessibilityFocused($focusedActionID, equals: "managed-\(app.id)")
                    .accessibilityHint("Continues to the supported managed setup for this app.")
                } else if app.id == "lastcorp" {
                    CatalogStatusRow(
                        title: "Connects in LastCorp through Devices",
                        detail: "Your Mac creates this phone’s separate LastCorp node and trial access with one code. LastDB keeps its own Cloud identity untouched.",
                        systemImage: "iphone.and.arrow.forward"
                    )
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connect using LastCorp")
                            .font(.headline)
                        Text("On your Mac, open LastCorp and choose Connect a phone. On your iPhone, open LastCorp and choose Scan the code, or Paste a code if the camera isn’t available. Check the connection in LastCorp.")
                        Text("The displayed code expires after five minutes, while trial access granted during setup can last until LastCorp confirms the phone’s arrival or the trial expires. Closing the screen or replacing the code does not immediately revoke an active trial.")
                        Text("If LastCorp offers Connect again, read its confirmation carefully: it removes this phone’s saved LastCorp identity and conversations.")
                    }
                    .font(.subheadline)
                } else {
                    CatalogStatusRow(
                        title: "Managed setup not connected",
                        detail: "This version can’t continue setup for this app.",
                        systemImage: "iphone.and.arrow.forward"
                    )
                }
            case .nativeOnly:
                CatalogStatusRow(
                    title: "Available as a native app",
                    detail: "Use a publisher-provided link below.",
                    systemImage: "arrow.up.forward.app"
                )
            case .incompatible:
                CatalogStatusRow(
                    title: "Not compatible with this phone",
                    detail: "This app can’t be enabled here.",
                    systemImage: "nosign"
                )
            case .unknown:
                CatalogStatusRow(
                    title: "Compatibility unknown",
                    detail: "The signed catalog does not offer a supported action for this app.",
                    systemImage: "questionmark.diamond"
                )
            }

            if support != .incompatible {
                ForEach(app.nativeApps) { link in
                    CatalogActionButton(
                        nativeActionTitle(link.platform),
                        systemImage: link.platform == "ios" ? "apple.logo" : "arrow.up.forward.app",
                        action: {
                            guard catalogIsFresh(snapshot) else {
                                catalogEvaluatedAt = .now
                                return
                            }
                            focusedActionID = "native-\(app.id)-\(link.platform)"
                            let open = actions.openSignedNativeApp ?? { url in
                                openURL(url)
                            }
                            CompatibleAppHandoff.nativeAppAction(for: link, open: open)()
                        }
                    )
                    .accessibilityFocused(
                        $focusedActionID,
                        equals: "native-\(app.id)-\(link.platform)"
                    )
                    .accessibilityHint(nativeActionHint(link.platform))
                }
            }
        } header: {
            Text(verbatim: app.name)
        } footer: {
            if support != .incompatible && !app.nativeApps.isEmpty {
                Text("The publisher set these links. LastDB does not download or verify the linked app.")
            }
        }
    }

    @ViewBuilder
    private func catalogUnavailable(
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        systemImage: String,
        lastVerified: CompatibleAppCatalogSnapshot? = nil
    ) -> some View {
        Section {
            CatalogStatusRow(title: title, detail: detail, systemImage: systemImage)
            if let lastVerified {
                Text("A previously verified catalog was generated at \(lastVerified.generatedAt.formatted(date: .abbreviated, time: .shortened)), but saved status does not enable an app.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            CatalogActionButton("Try again", action: actions.retry)
        }
    }

    private var catalogExpiry: Date? {
        guard case let .verified(snapshot) = state else { return nil }
        return snapshot.expiresAt
    }

    @MainActor
    private func expireCatalogAtDeadline() async {
        catalogEvaluatedAt = .now
        guard case let .verified(snapshot) = state else { return }

        while !Task.isCancelled {
            let remaining = snapshot.expiresAt.timeIntervalSinceNow
            guard remaining > 0 else {
                catalogEvaluatedAt = .now
                return
            }
            let sleepSeconds = min(remaining, 24 * 60 * 60)
            try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
        }
    }

    private func catalogIsFresh(
        _ snapshot: CompatibleAppCatalogSnapshot,
        at date: Date = .now
    ) -> Bool {
        date < snapshot.expiresAt
    }

    private func nativeActionTitle(_ platform: String) -> LocalizedStringKey {
        switch platform {
        case "ios": "Open App Store"
        case "macos": "Open Mac download"
        default: "Open publisher link"
        }
    }

    private func nativeActionHint(_ platform: String) -> LocalizedStringKey {
        switch platform {
        case "ios": "Opens the publisher’s signed App Store link outside LastDB."
        case "macos": "Opens the publisher’s signed Mac download link outside LastDB."
        default: "Opens the publisher’s signed link outside LastDB."
        }
    }
}

private struct CatalogActionButton: View {
    let title: LocalizedStringKey
    let systemImage: String?
    let action: (() -> Void)?

    init(_ title: LocalizedStringKey, systemImage: String? = nil, action: (() -> Void)?) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button { action?() } label: {
            if let systemImage { Label(title, systemImage: systemImage) } else { Text(title) }
        }
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .disabled(action == nil)
    }
}

private struct CatalogProgressRow: View {
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().accessibilityHidden(true)
            Text(title)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct CatalogStatusRow: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let systemImage: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Catalog unavailable") {
    CompatibleAppsView()
}
