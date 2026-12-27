import SwiftUI

struct DatabaseSyncView: View {
    let state: DatabaseSyncState

    init(state: DatabaseSyncState = .unconfigured) {
        self.state = state
    }

    var body: some View {
        NavigationStack {
            List {
                content
            }
            .navigationTitle("Database sync")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state.availability {
        case .unconfigured:
            Section("Direct Sync") {
                SyncStatusRow(
                    title: "Sync status unavailable",
                    detail: "No approved status adapter is connected in this production app.",
                    systemImage: "externaldrive.badge.questionmark"
                )
                .accessibilityIdentifier("cloud.direct-sync.unconfigured")
                .reportProofStageOnAppearance(.directSyncUnconfigured)

                Text("No database or service was contacted to produce this state.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .configured:
            if let refusal = state.nodeRefusal {
                sharedRefusal(refusal)
            }
            if state.databases.isEmpty {
                Section("Databases") {
                    SyncStatusRow(
                        title: "No database status",
                        detail: "The adapter did not report any databases.",
                        systemImage: "questionmark.circle"
                    )
                }
            } else {
                ForEach(state.databases) { database in
                    databaseSection(database, isPaused: state.nodeRefusal != nil)
                }
            }
            Section {
                Text("Up to \(DatabaseSyncState.maximumConcurrentTurns) databases can take independent turns at once.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sharedRefusal(_ refusal: DatabaseSyncState.NodeRefusal) -> some View {
        Section("This node") {
            switch refusal {
            case .wrongBuild:
                SyncStatusRow(
                    title: "Sync refused for this build",
                    detail: "Every database is paused until this node runs an accepted build.",
                    systemImage: "exclamationmark.shield"
                )
            case .identity:
                SyncStatusRow(
                    title: "Sync identity refused",
                    detail: "Every database is paused until this node has an accepted identity.",
                    systemImage: "person.crop.circle.badge.exclamationmark"
                )
            case .connection:
                SyncStatusRow(
                    title: "Sync connection refused",
                    detail: "Every database is paused until this node has an accepted connection.",
                    systemImage: "wifi.exclamationmark"
                )
            }
        }
    }

    private func databaseSection(
        _ database: DatabaseSyncState.Database,
        isPaused: Bool
    ) -> some View {
        Section {
            if isPaused {
                SyncStatusRow(
                    title: "Paused by node refusal",
                    detail: "Current phase, driver, deadline, and retry details are hidden while this node is refused.",
                    systemImage: "pause.circle"
                )
            } else {
                phaseRow(database)
                slotRows(database.slot)
            }
        } header: {
            Text(verbatim: database.displayName)
        } footer: {
            if !isPaused {
                Text("A problem here does not stop another database.")
            }
        }
    }

    @ViewBuilder
    private func phaseRow(_ database: DatabaseSyncState.Database) -> some View {
        switch database.phase {
        case let .connecting(step):
            SyncStatusRow(
                title: "Connecting",
                detail: connectingDetail(step),
                systemImage: "arrow.triangle.2.circlepath"
            )
        case .ready:
            SyncStatusRow(
                title: "Ready",
                detail: "This database completed its latest independent turn.",
                systemImage: "checkmark.circle"
            )
        case .retry:
            if let retry = database.slot.retry {
                SyncStatusRow(
                    title: "Waiting to retry",
                    detail: retryDetail(retry),
                    systemImage: "clock.arrow.circlepath"
                )
            } else {
                SyncStatusRow(
                    title: "Retry status unreported",
                    detail: "The adapter reported a retry phase without a retry schedule.",
                    systemImage: "questionmark.circle"
                )
            }
        case let .error(failure):
            SyncStatusRow(
                title: "Sync needs attention",
                detail: failureDetail(failure),
                systemImage: "exclamationmark.triangle"
            )
        case .unknown:
            SyncStatusRow(
                title: "Status unknown",
                detail: "The adapter did not report a current state for this database.",
                systemImage: "questionmark.circle"
            )
        }
    }

    @ViewBuilder
    private func slotRows(_ slot: DatabaseSyncState.Slot) -> some View {
        LabeledContent("Driver") {
            Text(slot.driver == .connected ? "Connected" : "Not connected")
        }
        if let deadline = slot.deadline {
            LabeledContent("Turn deadline") {
                Text(deadline, format: .dateTime.hour().minute().second())
            }
        }
        if let retry = slot.retry {
            LabeledContent("Retry attempt") {
                Text(verbatim: "\(retry.attempt)")
            }
            LabeledContent("Next retry") {
                Text(retry.nextAttemptAt, format: .dateTime.hour().minute().second())
            }
        }
    }

    private func connectingDetail(_ step: DatabaseSyncState.ConnectionStep) -> String {
        switch step {
        case .stagingLocalFirstSnapshot:
            "Staging the local first snapshot before this database is served."
        case .waitingForFirstTurn:
            "Waiting for this database’s own first turn."
        case .openingDriver:
            "Opening this database’s own sync driver."
        }
    }

    private func retryDetail(_ retry: DatabaseSyncState.Retry) -> String {
        return "Attempt \(retry.attempt) is scheduled for \(retry.nextAttemptAt.formatted(date: .omitted, time: .standard))."
    }

    private func failureDetail(_ failure: DatabaseSyncState.DatabaseFailure) -> String {
        switch failure {
        case .cloneConflict:
            "This database has a writer clone conflict. Its staged writes remain local."
        case .closedStore:
            "This database’s local store is closed."
        case .badShareLink:
            "This database’s share link is not valid for Direct Sync."
        case .defaultDatabaseFailure:
            "The default database failed without stopping the other databases."
        case .retryExhausted:
            "This database used its retry allowance without stopping the other databases."
        }
    }
}

private struct SyncStatusRow: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
