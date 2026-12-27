import Foundation

struct CloudCommerceState {
    var identity: CloudIdentityState
    var apple: AppleCommerceObservation
    var reconciliation: CloudReconciliationState
    var transactionEvidenceFailures: [UInt64: CloudCheckFailure] = [:]
    var privacyPolicy: CloudPrivacyPolicyState = .notConfigured

    static let notConfigured = CloudCommerceState(
        identity: .signedOut,
        apple: .offeringUnconfigured,
        reconciliation: .idle,
        transactionEvidenceFailures: [:]
    )

}

enum CloudIdentityState: Equatable {
    case signedOut
    case connecting
    case signedIn(accountLabel: String?)
    case connectionFailed(CloudCheckFailure)

    var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }

    var accountLabel: String? {
        guard case let .signedIn(label) = self else { return nil }
        return label
    }
}

struct AppleOffering: Equatable {
    let displayName: String
    let duration: String
    let localizedPrice: String
    let renewalDescription: String
}

struct StoreKitPurchaseConfirmation: Equatable {
    let token: UUID
    let offering: AppleOffering
    let accountLabel: String
    let authorization: StoreKitActionAuthorization
}

enum AppleCommerceObservation: Equatable {
    case offeringLoading
    case offeringReady(AppleOffering)
    case offeringUnconfigured
    case productNotReturned
    case offeringLoadFailed(AppleProductLoadFailure)
    case offeringLoadUnknown
    case confirming(StoreKitPurchaseConfirmation)
    case subscribing(AppleOffering)
    case pending
    case verificationFailed
    case cancelled(returningTo: AppleCommerceStableObservation)
    case restoring
    case nothingToRestore
    case restoreConflict
    case restoreEvidencePending
    case restoreAcceptedAwaitingUsable
    case restoreEvidenceFailed(CloudCheckFailure)
    case failed

    var presentationState: AppleCommerceObservation {
        switch self {
        case let .cancelled(.offeringReady(offering)):
            return .offeringReady(offering)
        case .cancelled(.offeringUnavailable):
            return .offeringUnconfigured
        default:
            return self
        }
    }
}

enum AppleCommerceStableObservation: Equatable {
    case offeringReady(AppleOffering)
    case offeringUnavailable
}

enum AppleProductLoadFailure: Equatable {
    case offline
    case service
}

enum CloudPrivacyPolicyState: Equatable {
    case available(URL)
    case notConfigured
}

enum CloudCheckReason: Equatable {
    case connect
    case appleUpdate
    case foreground
    case manualRetry
    case subscribe
    case restore
}

enum CloudCheckFailure: Equatable {
    case authentication
    case offline
    case timeout
    case service
    case malformedReply
    case accountConflict
    case verification
    case unknown
}

enum CloudReconciliationState: Equatable {
    case idle
    case checking(reason: CloudCheckReason)
    case awaitingServer(lastReceived: CloudPaymentStatusObservation?)
    case acceptedAwaitingUsable(lastReceived: CloudPaymentStatusObservation?)
    case evidencePending(lastReceived: CloudPaymentStatusObservation?, failure: CloudCheckFailure)
    case stale(CloudPaymentStatusObservation, failure: CloudCheckFailure)
    case failed(kind: CloudCheckFailure)
    case received(CloudPaymentStatusObservation, reason: CloudCheckReason)
}

struct CloudPaymentStatusObservation: Equatable {
    let response: CloudPaymentStatusResponse
    let receivedAt: Date
    let generation: UInt64
    let identityEpoch: UInt64
}

/// Field-only mirror of the open canonical `PaymentStatusResponse`.
struct CloudPaymentStatusResponse: Equatable, Decodable {
    let accountID: String
    let configured: Bool
    let status: CloudSubscriptionStatus
    let canCheckout: Bool
    let canManage: Bool
    let reviewRequired: Bool
    let paymentFailed: Bool
    let billingAfterMilliseconds: UInt64
    let freeUntilMilliseconds: UInt64

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case configured
        case status
        case canCheckout = "can_checkout"
        case canManage = "can_manage"
        case reviewRequired = "review_required"
        case paymentFailed = "payment_failed"
        case billingAfterMilliseconds = "billing_after_ms"
        case freeUntilMilliseconds = "free_until_ms"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try values.decode(String.self, forKey: .accountID)
        configured = try values.decode(Bool.self, forKey: CodingKeys.configured)
        status = try values.decode(CloudSubscriptionStatus.self, forKey: .status)
        canCheckout = try values.decode(Bool.self, forKey: .canCheckout)
        canManage = try values.decode(Bool.self, forKey: .canManage)
        reviewRequired = try values.decode(Bool.self, forKey: .reviewRequired)
        paymentFailed = try values.contains(.paymentFailed)
            ? values.decode(Bool.self, forKey: .paymentFailed)
            : false
        billingAfterMilliseconds = try values.contains(.billingAfterMilliseconds)
            ? values.decode(UInt64.self, forKey: .billingAfterMilliseconds)
            : 0
        freeUntilMilliseconds = try values.contains(.freeUntilMilliseconds)
            ? values.decode(UInt64.self, forKey: .freeUntilMilliseconds)
            : 0
    }
}

enum CloudSubscriptionStatus: Equatable, Decodable {
    case none
    case pending
    case active
    case trialing
    case pastDue
    case unpaid
    case canceled
    case incomplete
    case incompleteExpired
    case checkoutExpired
    case unavailable
    case unknown

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "none": self = .none
        case "pending": self = .pending
        case "active": self = .active
        case "trialing": self = .trialing
        case "past_due": self = .pastDue
        case "unpaid": self = .unpaid
        case "canceled": self = .canceled
        case "incomplete": self = .incomplete
        case "incomplete_expired": self = .incompleteExpired
        case "checkout_expired": self = .checkoutExpired
        case "unavailable": self = .unavailable
        default: self = .unknown
        }
    }

    var displayName: String {
        switch self {
        case .none: "No subscription"
        case .pending: "Pending"
        case .active: "Active"
        case .trialing: "Trial"
        case .pastDue: "Past due"
        case .unpaid: "Unpaid"
        case .canceled: "Canceled"
        case .incomplete: "Incomplete"
        case .incompleteExpired: "Incomplete checkout expired"
        case .checkoutExpired: "Checkout expired"
        case .unavailable: "Unavailable"
        case .unknown: "Unknown"
        }
    }
}

struct CloudCommerceActions {
    var connect: (() -> Void)?
    var subscribe: (() -> Void)?
    var manage: (() -> Void)?
    var restore: (() -> Void)?
    var confirmPurchase: (() -> Void)?
    var cancelPurchase: (() -> Void)?
    var foreground: (() -> Void)?
    var dismissAppleNotice: (() -> Void)?
    var retryApple: (() -> Void)?
    var retryEvidence: (() -> Void)?
    var retryCloud: (() -> Void)?

    init(
        connect: (() -> Void)? = nil,
        subscribe: (() -> Void)? = nil,
        manage: (() -> Void)? = nil,
        restore: (() -> Void)? = nil,
        confirmPurchase: (() -> Void)? = nil,
        cancelPurchase: (() -> Void)? = nil,
        foreground: (() -> Void)? = nil,
        dismissAppleNotice: (() -> Void)? = nil,
        retryApple: (() -> Void)? = nil,
        retryEvidence: (() -> Void)? = nil,
        retryCloud: (() -> Void)? = nil
    ) {
        self.connect = connect
        self.subscribe = subscribe
        self.manage = manage
        self.restore = restore
        self.confirmPurchase = confirmPurchase
        self.cancelPurchase = cancelPurchase
        self.foreground = foreground
        self.dismissAppleNotice = dismissAppleNotice
        self.retryApple = retryApple
        self.retryEvidence = retryEvidence
        self.retryCloud = retryCloud
    }

    static let unavailable = CloudCommerceActions()
}
