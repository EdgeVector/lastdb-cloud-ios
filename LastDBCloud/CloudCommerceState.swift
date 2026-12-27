import Foundation

struct CloudCommerceState {
    var identity: CloudIdentityState
    var apple: AppleCommerceObservation
    var reconciliation: CloudReconciliationState
    var privacyPolicy: CloudPrivacyPolicyState = .notConfigured

    static let notConfigured = CloudCommerceState(
        identity: .signedOut,
        apple: .offeringUnavailable,
        reconciliation: .idle
    )

}

enum CloudIdentityState {
    case signedOut
    case connecting
    case signedIn(accountID: String, accountLabel: String)
    case connectionFailed

    var accountID: String? {
        guard case let .signedIn(accountID, _) = self,
              !accountID.isEmpty else {
            return nil
        }
        return accountID
    }

    var accountLabel: String? {
        guard case let .signedIn(_, accountLabel) = self else {
            return nil
        }
        return accountLabel
    }
}

struct AppleOffering: Equatable {
    let displayName: String
    let duration: String
    let localizedPrice: String
    let renewalDescription: String
}

enum AppleCommerceObservation: Equatable {
    case offeringLoading
    case offeringReady(AppleOffering)
    case offeringUnavailable
    case subscribing(AppleOffering)
    case pending
    case verificationFailed
    case cancelled(returningTo: AppleCommerceStableObservation)
    case restoring
    case nothingToRestore
    case failed

    var presentationState: AppleCommerceObservation {
        switch self {
        case let .cancelled(.offeringReady(offering)):
            return .offeringReady(offering)
        case .cancelled(.offeringUnavailable):
            return .offeringUnavailable
        default:
            return self
        }
    }
}

enum AppleCommerceStableObservation: Equatable {
    case offeringReady(AppleOffering)
    case offeringUnavailable
}

enum CloudPrivacyPolicyState: Equatable {
    case available(URL)
    case notConfigured
}

enum CloudCheckReason: Equatable {
    case appleUpdate
    case foreground
    case manualRetry
    case subscribe
    case restore
}

enum CloudCheckFailure: Equatable {
    case offline
    case timeout
    case service
    case malformedReply
    case unknown
}

enum CloudReconciliationState: Equatable {
    case idle
    case checking(accountLabel: String, reason: CloudCheckReason)
    case awaitingServer(lastReceived: CloudPaymentStatusObservation?)
    case failed(kind: CloudCheckFailure, lastReceived: CloudPaymentStatusObservation?)
    case received(CloudPaymentStatusObservation, reason: CloudCheckReason)
}

struct CloudPaymentStatusObservation: Equatable {
    let response: CloudPaymentStatusResponse
    let receivedAt: Date
}

/// Field-only mirror of the canonical `PaymentStatusResponse` at
/// https://github.com/EdgeVector/lastdb/blob/0b6b5c743341c88cb97c1d29b74c585ba4055119/contracts/lastdb_cloud_api/src/auth.rs#L253-L279
struct CloudPaymentStatusResponse: Equatable {
    let accountID: String
    let configured: Bool
    let status: String
    let canCheckout: Bool
    let canManage: Bool
    let reviewRequired: Bool
    let paymentFailed: Bool
    let billingAfterMilliseconds: UInt64
    let freeUntilMilliseconds: UInt64
}

struct CloudCommerceActions {
    var connect: (() -> Void)?
    var subscribe: (() -> Void)?
    var manage: (() -> Void)?
    var restore: (() -> Void)?
    var dismissAppleNotice: (() -> Void)?
    var retryApple: (() -> Void)?
    var retryCloud: (() -> Void)?

    static let unavailable = CloudCommerceActions()
}
