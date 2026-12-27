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
        let slot: Slot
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
        case ready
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
