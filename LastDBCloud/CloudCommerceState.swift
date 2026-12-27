import Foundation

struct CloudCommerceState {
    var identity: CloudIdentityState {
        didSet {
            if identity.accountID != oldValue.accountID {
                reconciliation = .idle
            }
        }
    }
    var apple: AppleCommerceObservation
    var reconciliation: CloudReconciliationState
    var privacyPolicy: CloudPrivacyPolicyState = .notConfigured

    static let notConfigured = CloudCommerceState(
        identity: .signedOut,
        apple: .offeringUnavailable,
        reconciliation: .idle
    )

    var authoritativeSnapshot: CloudAccessSnapshot? {
        guard case let .confirmed(snapshot, _) = reconciliation,
              isBoundToCurrentIdentity(snapshot) else {
            return nil
        }
        return snapshot
    }

    var hasAuthoritativeAccess: Bool {
        authoritativeSnapshot?.allowsAccess == true
    }

    func isBoundToCurrentIdentity(_ snapshot: CloudAccessSnapshot) -> Bool {
        guard case let .signedIn(accountID, _) = identity,
              !accountID.isEmpty,
              !snapshot.accountID.isEmpty,
              snapshot.sameAccount else {
            return false
        }
        return snapshot.accountID == accountID
    }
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
    case verifiedUnfinishedAwaitingCloud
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
    case accountMismatch
    case unknown
}

enum CloudReconciliationState: Equatable {
    case idle
    case checking(accountLabel: String, reason: CloudCheckReason)
    case awaitingServer(lastConfirmed: CloudAccessSnapshot?)
    case failed(kind: CloudCheckFailure, lastConfirmed: CloudAccessSnapshot?)
    case confirmed(CloudAccessSnapshot, reason: CloudCheckReason)
}

struct CloudAccessSnapshot: Equatable {
    let accountID: String
    let accountLabel: String
    let sameAccount: Bool
    let status: CloudSubscriptionStatus
    let access: CloudAccessDecision
    let checkedAt: Date
    let configured: Bool
    let canCheckout: Bool
    let canManage: Bool
    let reviewRequired: Bool
    let paymentFailed: Bool
    let billingAfter: Date?
    let freeUntil: Date?

    var allowsAccess: Bool {
        guard sameAccount,
              access == .allowed,
              status == .active || status == .trialing || status == .canceled,
              !reviewRequired,
              !paymentFailed else {
            return false
        }
        return true
    }
}

enum CloudAccessDecision: Equatable {
    case allowed
    case denied
    case unavailable
}

enum CloudSubscriptionStatus: String, Equatable {
    case none
    case pending
    case active
    case trialing
    case pastDue = "past_due"
    case unpaid
    case canceled
    case incomplete
    case incompleteExpired = "incomplete_expired"
    case checkoutExpired = "checkout_expired"
    case unavailable
    case unknown

    init(serverValue: String) {
        self = CloudSubscriptionStatus(rawValue: serverValue) ?? .unknown
    }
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
