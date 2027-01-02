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

    var additionalPlanBillingClause: String {
        let normalizedDuration = duration
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalizedDuration {
        case "1 month":
            return "for \(localizedPrice) a month"
        case "1 year":
            return "for \(localizedPrice) a year"
        case "1 week":
            return "for \(localizedPrice) a week"
        case "1 day":
            return "for \(localizedPrice) a day"
        case "1 period":
            return "for \(localizedPrice) per period"
        case "", "subscription":
            return "for \(localizedPrice)"
        default:
            return "for \(localizedPrice) every \(normalizedDuration)"
        }
    }
}

struct StoreKitPurchaseConfirmation: Equatable {
    let token: UUID
    let offering: AppleOffering
    let accountLabel: String
    let authorization: StoreKitActionAuthorization
    let additionalPlanNotice: String?

    init(
        token: UUID,
        offering: AppleOffering,
        accountLabel: String,
        authorization: StoreKitActionAuthorization,
        additionalPlanNotice: String? = nil
    ) {
        self.token = token
        self.offering = offering
        self.accountLabel = accountLabel
        self.authorization = authorization
        self.additionalPlanNotice = additionalPlanNotice
    }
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

enum CloudStorageFormatter {
    static let decimal100GBBytes: UInt64 = 100_000_000_000
    static let binary1TBBytes: UInt64 = 1_099_511_627_776
    static let binary1GBBytes: UInt64 = 1_073_741_824
    static let binary100MBBytes: UInt64 = 104_857_600
    private static let binary1MBBytes: UInt64 = 1_048_576
    private static let planAlignmentGCDBytes: UInt64 = 2_048
    private static let maxDecimal100GBPeels = 512

    static func formatBytes(_ bytes: UInt64) -> String {
        if bytes == 0 {
            return "0 GB"
        }
        if bytes % planAlignmentGCDBytes == 0 {
            var remaining = bytes
            var peeledDisplayMB: UInt64 = 0
            var peels = 0
            while remaining >= decimal100GBBytes
                && (remaining % binary1MBBytes) != 0
                && peels < maxDecimal100GBPeels {
                remaining -= decimal100GBBytes
                peeledDisplayMB += 100_000
                peels += 1
            }
            if remaining % binary1MBBytes == 0 {
                let ti = remaining / binary1TBBytes
                let remAfterTi = remaining % binary1TBBytes
                let gi = remAfterTi / binary1GBBytes
                let remAfterGi = remAfterTi % binary1GBBytes
                let mi = remAfterGi / binary1MBBytes
                let displayMB = peeledDisplayMB
                    + (ti * 1_000_000)
                    + (gi * 1_000)
                    + mi
                return formatDisplayMB(displayMB)
            }
        }
        return formatArbitraryBytes(bytes)
    }

    private static func formatDisplayMB(_ displayMB: UInt64) -> String {
        if displayMB >= 1_000_000 {
            if displayMB % 1_000_000 == 0 {
                return "\(displayMB / 1_000_000) TB"
            }
            if displayMB % 100_000 == 0 {
                let whole = displayMB / 1_000_000
                let tenths = (displayMB % 1_000_000) / 100_000
                return "\(whole).\(tenths) TB"
            }
            let hundredthsTotal = (displayMB + 5_000) / 10_000
            let whole = hundredthsTotal / 100
            let hundredths = hundredthsTotal % 100
            if hundredths == 0 {
                return "\(whole) TB"
            }
            if hundredths % 10 == 0 {
                return "\(whole).\(hundredths / 10) TB"
            }
            let fraction = hundredths < 10 ? "0\(hundredths)" : "\(hundredths)"
            return "\(whole).\(fraction) TB"
        }
        if displayMB >= 1_000 {
            if displayMB % 1_000 == 0 {
                return "\(displayMB / 1_000) GB"
            }
            let tenthsTotal = (displayMB + 50) / 100
            if tenthsTotal >= 10_000 {
                return formatTenths(tenthsTotal / 1_000, unit: "TB")
            }
            return formatTenths(tenthsTotal, unit: "GB")
        }
        return "\(displayMB) MB"
    }

    private static func formatArbitraryBytes(_ bytes: UInt64) -> String {
        let units: [(unit: String, scale: UInt64)] = [
            ("TB", 1_000_000_000_000),
            ("GB", 1_000_000_000),
            ("MB", 1_000_000),
            ("KB", 1_000)
        ]
        for (index, entry) in units.enumerated() where bytes >= entry.scale {
            let tenthsTotal = roundedTenths(bytes, scale: entry.scale)
            if tenthsTotal >= 10_000, index > 0 {
                let higher = units[index - 1]
                return formatTenths(roundedTenths(bytes, scale: higher.scale), unit: higher.unit)
            }
            return formatTenths(tenthsTotal, unit: entry.unit)
        }
        if bytes >= 950 {
            let kbTenths = roundedTenths(bytes, scale: 1_000)
            if kbTenths >= 10 {
                return formatTenths(kbTenths, unit: "KB")
            }
        }
        return "\(bytes) B"
    }

    private static func roundedTenths(_ bytes: UInt64, scale: UInt64) -> UInt64 {
        let whole = bytes / scale
        let remainder = bytes % scale
        return (whole * 10) + (((remainder * 10) + (scale / 2)) / scale)
    }

    private static func formatTenths(_ tenthsTotal: UInt64, unit: String) -> String {
        let whole = tenthsTotal / 10
        let tenths = tenthsTotal % 10
        if tenths == 0 {
            return "\(whole) \(unit)"
        }
        return "\(whole).\(tenths) \(unit)"
    }
}

enum CloudPlanSource: Equatable, Decodable {
    case stripeWeb
    case stripeLegacy1TB
    case developerAlpha
    case appleIOS
    case steamPartiPull
    case partiPullTrial
    case freeProgram
    case legacy1TB
    case unknown(String)

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "stripe_web": self = .stripeWeb
        case "stripe_legacy_1tb": self = .stripeLegacy1TB
        case "developer_alpha": self = .developerAlpha
        case "apple_ios": self = .appleIOS
        case "steam_partipull": self = .steamPartiPull
        case "partipull_trial": self = .partiPullTrial
        case "free_program": self = .freeProgram
        case "legacy_1tb", "legacy:1tb": self = .legacy1TB
        default: self = .unknown(value)
        }
    }

    var displayName: String {
        switch self {
        case .stripeWeb: "Web plan"
        case .stripeLegacy1TB: "Web 1 TB plan"
        case .developerAlpha: "Developer Alpha"
        case .appleIOS: "iPhone plan"
        case .steamPartiPull: "Parti Pull on Steam"
        case .partiPullTrial: "Parti Pull trial"
        case .freeProgram: "Free program"
        case .legacy1TB: "1 TB plan"
        case .unknown: "Cloud plan"
        }
    }

    var billingLocationName: String {
        switch self {
        case .stripeWeb, .stripeLegacy1TB, .developerAlpha:
            "Web (Stripe)"
        case .appleIOS:
            "iPhone (Apple)"
        case .steamPartiPull:
            "Steam"
        case .partiPullTrial:
            "Free trial"
        case .freeProgram:
            "Free offer"
        case .legacy1TB, .unknown:
            "LastDB Cloud"
        }
    }
}

enum CloudPlanStatus: Equatable, Decodable {
    case active
    case trialing
    case pastDue
    case unpaid
    case canceled
    case expired
    case revoked
    case unknown(String)

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "active": self = .active
        case "trialing": self = .trialing
        case "past_due": self = .pastDue
        case "unpaid": self = .unpaid
        case "canceled": self = .canceled
        case "expired": self = .expired
        case "revoked": self = .revoked
        default: self = .unknown(value)
        }
    }

    var displayName: String {
        switch self {
        case .active: "Active"
        case .trialing: "Trial"
        case .pastDue: "Past due"
        case .unpaid: "Unpaid"
        case .canceled: "Canceled"
        case .expired: "Expired"
        case .revoked: "Revoked"
        case .unknown: "Unknown"
        }
    }

    var countsTowardActivePlans: Bool {
        switch self {
        case .active, .trialing, .pastDue:
            true
        case .unpaid, .canceled, .expired, .revoked, .unknown:
            false
        }
    }
}

struct CloudPlanRecord: Equatable, Decodable, Identifiable {
    let planID: String
    let source: CloudPlanSource
    let storageBytes: UInt64
    let status: CloudPlanStatus
    let startedAtMilliseconds: UInt64
    let currentPeriodEndMilliseconds: UInt64
    let endedAtMilliseconds: UInt64?
    let renews: Bool
    let discountEndsAtMilliseconds: UInt64?
    let failedAtMilliseconds: UInt64?

    var id: String { planID }

    init(
        planID: String,
        source: CloudPlanSource,
        storageBytes: UInt64,
        status: CloudPlanStatus,
        startedAtMilliseconds: UInt64 = 0,
        currentPeriodEndMilliseconds: UInt64 = 0,
        endedAtMilliseconds: UInt64? = nil,
        renews: Bool = false,
        discountEndsAtMilliseconds: UInt64? = nil,
        failedAtMilliseconds: UInt64? = nil
    ) {
        self.planID = planID
        self.source = source
        self.storageBytes = storageBytes
        self.status = status
        self.startedAtMilliseconds = startedAtMilliseconds
        self.currentPeriodEndMilliseconds = currentPeriodEndMilliseconds
        self.endedAtMilliseconds = endedAtMilliseconds
        self.renews = renews
        self.discountEndsAtMilliseconds = discountEndsAtMilliseconds
        self.failedAtMilliseconds = failedAtMilliseconds
    }

    fileprivate enum CodingKeys: String, CodingKey {
        case planID = "plan_id"
        case source
        case storageBytes = "storage_bytes"
        case status
        case startedAtMilliseconds = "started_at_ms"
        case currentPeriodEndMilliseconds = "current_period_end_ms"
        case endedAtMilliseconds = "ended_at_ms"
        case renews
        case discountEndsAtMilliseconds = "discount_ends_at_ms"
        case failedAtMilliseconds = "failed_at_ms"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try values.decode(String.self, forKey: .planID)
        try self.init(planID: decodedID, container: values)
    }

    fileprivate init(
        planID: String,
        container values: KeyedDecodingContainer<CodingKeys>
    ) throws {
        self.planID = planID
        source = try values.decode(CloudPlanSource.self, forKey: .source)
        storageBytes = try values.decode(UInt64.self, forKey: .storageBytes)
        status = try values.decode(CloudPlanStatus.self, forKey: .status)
        startedAtMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .startedAtMilliseconds
        ) ?? 0
        currentPeriodEndMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .currentPeriodEndMilliseconds
        ) ?? 0
        endedAtMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .endedAtMilliseconds
        )
        renews = try values.decodeIfPresent(Bool.self, forKey: .renews) ?? false
        discountEndsAtMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .discountEndsAtMilliseconds
        )
        failedAtMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .failedAtMilliseconds
        )
    }
}

private struct CloudPlanDictionaryPayload: Decodable {
    let explicitPlanID: String?
    let record: CloudPlanRecord

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CloudPlanRecord.CodingKeys.self)
        let explicitID = try values.decodeIfPresent(String.self, forKey: .planID)
        explicitPlanID = explicitID
        record = try CloudPlanRecord(planID: explicitID ?? "", container: values)
    }

    func resolved(fallbackKey: String) -> CloudPlanRecord {
        if let explicitPlanID, !explicitPlanID.isEmpty {
            return record
        }
        return CloudPlanRecord(
            planID: fallbackKey,
            source: record.source,
            storageBytes: record.storageBytes,
            status: record.status,
            startedAtMilliseconds: record.startedAtMilliseconds,
            currentPeriodEndMilliseconds: record.currentPeriodEndMilliseconds,
            endedAtMilliseconds: record.endedAtMilliseconds,
            renews: record.renews,
            discountEndsAtMilliseconds: record.discountEndsAtMilliseconds,
            failedAtMilliseconds: record.failedAtMilliseconds
        )
    }
}

private struct CloudPlanMapCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        return nil
    }
}

/// Field-only mirror of the open canonical `PaymentStatusResponse`.
struct CloudPaymentStatusResponse: Equatable, Decodable {
    private static let retentionWindowMilliseconds: UInt64 = 30 * 86_400_000

    let accountID: String
    let configured: Bool
    let status: CloudSubscriptionStatus
    let canCheckout: Bool
    let canManage: Bool
    let reviewRequired: Bool
    let paymentFailed: Bool
    let billingAfterMilliseconds: UInt64
    let freeUntilMilliseconds: UInt64
    let storageQuotaBytes: UInt64?
    let storageUsedBytes: UInt64?
    let allPlansEndedAtMilliseconds: UInt64?
    let trialKind: String?
    let grantSource: String?
    let plans: [CloudPlanRecord]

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
        case storageQuotaBytes = "storage_quota_bytes"
        case storageUsedBytes = "storage_used_bytes"
        case allPlansEndedAtMilliseconds = "all_plans_ended_at_ms"
        case trialKind = "trial_kind"
        case grantSource = "grant_source"
        case plans
    }

    init(
        accountID: String,
        configured: Bool,
        status: CloudSubscriptionStatus,
        canCheckout: Bool,
        canManage: Bool,
        reviewRequired: Bool,
        paymentFailed: Bool = false,
        billingAfterMilliseconds: UInt64 = 0,
        freeUntilMilliseconds: UInt64 = 0,
        storageQuotaBytes: UInt64? = nil,
        storageUsedBytes: UInt64? = nil,
        allPlansEndedAtMilliseconds: UInt64? = nil,
        trialKind: String? = nil,
        grantSource: String? = nil,
        plans: [CloudPlanRecord] = []
    ) {
        self.accountID = accountID
        self.configured = configured
        self.status = status
        self.canCheckout = canCheckout
        self.canManage = canManage
        self.reviewRequired = reviewRequired
        self.paymentFailed = paymentFailed
        self.billingAfterMilliseconds = billingAfterMilliseconds
        self.freeUntilMilliseconds = freeUntilMilliseconds
        self.storageQuotaBytes = storageQuotaBytes
        self.storageUsedBytes = storageUsedBytes
        self.allPlansEndedAtMilliseconds = allPlansEndedAtMilliseconds
        self.trialKind = trialKind
        self.grantSource = grantSource
        self.plans = Self.sortPlans(plans)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try values.decode(String.self, forKey: .accountID)
        configured = try values.decode(Bool.self, forKey: CodingKeys.configured)
        status = try values.decode(CloudSubscriptionStatus.self, forKey: .status)
        canCheckout = try values.decode(Bool.self, forKey: .canCheckout)
        canManage = try values.decode(Bool.self, forKey: .canManage)
        reviewRequired = try values.decode(Bool.self, forKey: .reviewRequired)
        paymentFailed = try values.decodeIfPresent(Bool.self, forKey: .paymentFailed) ?? false
        billingAfterMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .billingAfterMilliseconds
        ) ?? 0
        freeUntilMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .freeUntilMilliseconds
        ) ?? 0
        storageQuotaBytes = try values.decodeIfPresent(UInt64.self, forKey: .storageQuotaBytes)
        storageUsedBytes = try values.decodeIfPresent(UInt64.self, forKey: .storageUsedBytes)
        allPlansEndedAtMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .allPlansEndedAtMilliseconds
        )
        trialKind = try values.decodeIfPresent(String.self, forKey: .trialKind)
        grantSource = try values.decodeIfPresent(String.self, forKey: .grantSource)
        plans = try Self.decodePlans(from: values)
    }

    var displayPlans: [CloudPlanRecord] {
        if !plans.isEmpty {
            return plans
        }
        let synthesizedStatus: CloudPlanStatus
        switch status {
        case .active: synthesizedStatus = .active
        case .trialing: synthesizedStatus = .trialing
        case .pastDue: synthesizedStatus = .pastDue
        case .unpaid: synthesizedStatus = .unpaid
        case .canceled: synthesizedStatus = .canceled
        case .none, .pending, .incomplete, .incompleteExpired, .checkoutExpired,
             .unavailable, .unknown:
            return []
        }
        if grantSource == "steam" {
            return [
                CloudPlanRecord(
                    planID: "legacy:steam_partipull",
                    source: .steamPartiPull,
                    storageBytes: storageQuotaBytes ?? CloudStorageFormatter.binary1GBBytes,
                    status: synthesizedStatus,
                    currentPeriodEndMilliseconds: freeUntilMilliseconds,
                    renews: false
                )
            ]
        }
        if trialKind == "partipull" {
            return [
                CloudPlanRecord(
                    planID: "legacy:partipull_trial",
                    source: .partiPullTrial,
                    storageBytes: storageQuotaBytes ?? CloudStorageFormatter.binary100MBBytes,
                    status: synthesizedStatus,
                    currentPeriodEndMilliseconds: freeUntilMilliseconds,
                    renews: false
                )
            ]
        }
        guard let quota = storageQuotaBytes, quota > 0 else {
            return []
        }
        if freeUntilMilliseconds > 0
            && quota >= CloudStorageFormatter.binary1TBBytes {
            return [
                CloudPlanRecord(
                    planID: "legacy:developer_alpha",
                    source: .developerAlpha,
                    storageBytes: quota,
                    status: synthesizedStatus,
                    discountEndsAtMilliseconds: freeUntilMilliseconds
                )
            ]
        }
        if quota >= CloudStorageFormatter.binary1TBBytes {
            return [
                CloudPlanRecord(
                    planID: "legacy:stripe_legacy_1tb",
                    source: .stripeLegacy1TB,
                    storageBytes: quota,
                    status: synthesizedStatus
                )
            ]
        }
        return [
            CloudPlanRecord(
                planID: "legacy:stripe_web",
                source: .stripeWeb,
                storageBytes: quota,
                status: synthesizedStatus,
                discountEndsAtMilliseconds: freeUntilMilliseconds > 0 ? freeUntilMilliseconds : nil
            )
        ]
    }

    var hasActivePlan: Bool {
        if !plans.isEmpty {
            return plans.contains { $0.status.countsTowardActivePlans }
        }
        switch status {
        case .active, .trialing, .pastDue:
            return true
        case .none, .pending, .unpaid, .canceled, .incomplete, .incompleteExpired,
             .checkoutExpired, .unavailable, .unknown:
            return false
        }
    }

    var effectiveStorageQuotaBytes: UInt64? {
        guard hasActivePlan else {
            if configured || storageQuotaBytes != nil || !plans.isEmpty {
                return 0
            }
            return nil
        }
        if let storageQuotaBytes {
            return storageQuotaBytes
        }
        let records = displayPlans
        guard !records.isEmpty else {
            return nil
        }
        return records.reduce(into: UInt64(0)) { total, plan in
            guard plan.status.countsTowardActivePlans else { return }
            let (sum, overflow) = total.addingReportingOverflow(plan.storageBytes)
            total = overflow ? UInt64.max : sum
        }
    }

    var isOverStorageLimit: Bool {
        guard hasActivePlan,
              let used = storageUsedBytes,
              let quota = effectiveStorageQuotaBytes else {
            return false
        }
        return used > quota
    }

    var cloudDeletionEligibleMilliseconds: UInt64 {
        guard !hasActivePlan else { return 0 }
        if let endedAt = allPlansEndedAtMilliseconds, endedAt > 0 {
            let (deadline, overflow) = endedAt.addingReportingOverflow(
                Self.retentionWindowMilliseconds
            )
            return overflow ? UInt64.max : deadline
        }
        return billingAfterMilliseconds
    }

    var additionalPlanPurchaseNotice: String? {
        additionalPlanPurchaseNotice(for: nil)
    }

    func additionalPlanPurchaseNotice(for offering: AppleOffering?) -> String? {
        guard hasActivePlan else { return nil }
        let existingSummary: String
        if let quota = effectiveStorageQuotaBytes, quota > 0 {
            existingSummary = "You already have \(CloudStorageFormatter.formatBytes(quota))."
        } else {
            existingSummary = "You already have an active plan."
        }
        guard let offering else {
            return "\(existingSummary) This adds another 100 GB for $10 a month."
        }
        let addedStorage = CloudStorageFormatter.formatBytes(
            CloudStorageFormatter.decimal100GBBytes
        )
        return "\(existingSummary) This adds another \(addedStorage) \(offering.additionalPlanBillingClause)."
    }

    private static func decodePlans(
        from values: KeyedDecodingContainer<CodingKeys>
    ) throws -> [CloudPlanRecord] {
        guard values.contains(.plans) else { return [] }
        if try values.decodeNil(forKey: .plans) {
            return []
        }
        if (try? values.nestedUnkeyedContainer(forKey: .plans)) != nil {
            let array = try values.decode([CloudPlanRecord].self, forKey: .plans)
            return sortPlans(array)
        }
        if (try? values.nestedContainer(keyedBy: CloudPlanMapCodingKey.self, forKey: .plans)) != nil {
            let dictionary = try values.decode(
                [String: CloudPlanDictionaryPayload].self,
                forKey: .plans
            )
            let mapped = dictionary.map { key, payload in
                payload.resolved(fallbackKey: key)
            }
            return sortPlans(mapped)
        }
        throw DecodingError.typeMismatch(
            [CloudPlanRecord].self,
            DecodingError.Context(
                codingPath: values.codingPath + [CodingKeys.plans],
                debugDescription: "Expected plans array or keyed dictionary."
            )
        )
    }

    private static func sortPlans(_ records: [CloudPlanRecord]) -> [CloudPlanRecord] {
        records.sorted { lhs, rhs in
            if lhs.status.countsTowardActivePlans != rhs.status.countsTowardActivePlans {
                return lhs.status.countsTowardActivePlans && !rhs.status.countsTowardActivePlans
            }
            if lhs.startedAtMilliseconds != rhs.startedAtMilliseconds {
                return lhs.startedAtMilliseconds < rhs.startedAtMilliseconds
            }
            return lhs.planID < rhs.planID
        }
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
