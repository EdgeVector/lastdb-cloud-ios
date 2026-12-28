import Foundation

struct DatabaseSyncState: Equatable, Sendable {
    static let maximumConcurrentTurns = 4

    enum Availability: Equatable, Sendable {
        case unconfigured
        case configured
    }

    enum NodeRefusal: Equatable, Sendable {
        case wrongBuild
        case identity
        case connection
    }

    struct Database: Equatable, Identifiable, Sendable {
        let id: String
        let displayName: String
        let phase: Phase
        let backend: BackendSelection
        let ownerPublication: OwnerPublication
        let authority: Authority
        let supportedRead: SupportedRead
        let slot: Slot
    }

    enum Role: Equatable, Sendable {
        case owner
        case member
        case publicReader
    }

    enum BackendSelection: Equatable, Sendable {
        case relay
        case direct
        case waiting
        case unavailable
        case offline
        case inaccessible
        case unknown
    }

    enum OwnerPublication: Equatable, Sendable {
        case waitingForOwner
        case publishing
        case accepted
        case unavailable
        case offline
        case inaccessible
        case unknown
    }

    enum Authority: Equatable, Sendable {
        case owner
        case activeGrant(Role)
        case noGrant(Role)
        case waiting(Role)
        case unavailable(Role)
        case offline(Role)
        case inaccessible(Role)
        case unknown(Role)
    }

    enum SupportedRead: Equatable, Sendable {
        case confirmed(Role)
        case waiting(Role)
        case unavailable(Role)
        case offline(Role)
        case inaccessible(Role)
        case unknown(Role)
    }

    struct Slot: Equatable, Sendable {
        enum Driver: Equatable, Sendable {
            case notConnected
            case connected
        }

        let driver: Driver
        let deadline: Date?
        let retry: Retry?
    }

    struct Retry: Equatable, Sendable {
        let attempt: Int
        let nextAttemptAt: Date
    }

    enum Phase: Equatable, Sendable {
        case connecting(ConnectionStep)
        case completedTurn
        case retry
        case error(DatabaseFailure)
        case unknown
    }

    enum ConnectionStep: Equatable, Sendable {
        case stagingLocalFirstSnapshot
        case waitingForFirstTurn
        case openingDriver
    }

    enum DatabaseFailure: Equatable, Sendable {
        case cloneConflict
        case closedStore
        case badShareLink
        case defaultDatabaseFailure
        case retryExhausted
    }

    let availability: Availability
    let nodeRefusal: NodeRefusal?
    let databases: [Database]

    static let unconfigured = DatabaseSyncState(
        availability: .unconfigured,
        nodeRefusal: nil,
        databases: []
    )
}
