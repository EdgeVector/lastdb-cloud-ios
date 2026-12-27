import Foundation
import StoreKit
import UIKit

struct StoreKitProductConfiguration: Sendable {
    let identifiers: Set<String>
    let primaryIdentifier: String

    var isUsable: Bool {
        !identifiers.isEmpty && identifiers.contains(primaryIdentifier)
    }
}

struct StoreKitPurchaseContext: Sendable {
    let appAccountToken: UUID
    let approvedIdentifiers: Set<String>
    let accountDisplayLabel: String

    var target: StoreKitReconciliationTarget {
        StoreKitReconciliationTarget(
            appAccountToken: appAccountToken,
            accountDisplayLabel: accountDisplayLabel
        )
    }
}

struct StoreKitReconciliationTarget: Equatable, Sendable {
    let appAccountToken: UUID
    let accountDisplayLabel: String
}

struct StoreKitAuthenticatedTarget: Sendable {
    let target: StoreKitReconciliationTarget
    let generation: UInt64
}

struct StoreKitSignedEvidence: Sendable {
    let transactionJWS: String
}

enum StoreKitReconciliationOutcome: Sendable {
    case accepted
    case alreadyProcessed
    case conflict
    case retryable(StoreKitReconciliationTransientFailure)
    case unverified
    case unknown
}

enum StoreKitReconciliationTransientFailure: Sendable {
    case offline
    case timeout
    case service

    var checkFailure: CloudCheckFailure {
        switch self {
        case .offline: .offline
        case .timeout: .timeout
        case .service: .service
        }
    }
}

struct StoreKitReconciliationReceipt: Sendable {
    let outcome: StoreKitReconciliationOutcome
    let sameAccountUsable: Bool
    let target: StoreKitReconciliationTarget
}

protocol StoreKitReconciliation: Sendable {
    func purchaseContext() async throws -> StoreKitPurchaseContext
    func submit(
        _ evidence: StoreKitSignedEvidence,
        for target: StoreKitReconciliationTarget
    ) async throws -> StoreKitReconciliationReceipt
    func status(
        for receipt: StoreKitReconciliationReceipt,
        target: StoreKitReconciliationTarget
    ) async throws -> StoreKitReconciliationReceipt
}

actor UnconfiguredStoreKitReconciliation: StoreKitReconciliation {
    func purchaseContext() async throws -> StoreKitPurchaseContext {
        throw StoreKitCommerceError.notConfigured
    }

    func submit(
        _ evidence: StoreKitSignedEvidence,
        for target: StoreKitReconciliationTarget
    ) async throws -> StoreKitReconciliationReceipt {
        throw StoreKitCommerceError.notConfigured
    }

    func status(
        for receipt: StoreKitReconciliationReceipt,
        target: StoreKitReconciliationTarget
    ) async throws -> StoreKitReconciliationReceipt {
        throw StoreKitCommerceError.notConfigured
    }
}

struct StoreKitActionAuthorization: Equatable, Sendable {
    let identityEpoch: UInt64
    let targetGeneration: UInt64
    let policyGeneration: UInt64
    let policyReceivedAt: Date
    let target: StoreKitReconciliationTarget
}

enum StoreKitRestoreResult: Equatable {
    case notChecked
    case nothingFound
    case reconciled
    case verificationFailed
    case conflict
    case evidencePending
    case acceptedAwaitingUsable
    case evidenceFailed(CloudCheckFailure)
}

enum StoreKitEvidenceRetryResult: Equatable {
    case contextFailed(CloudCheckFailure)
    case nothingFound
    case reconciled
    case verificationFailed
    case conflict
    case evidencePending(CloudCheckFailure)
    case acceptedAwaitingUsable
    case evidenceFailed(CloudCheckFailure)
}

enum StoreKitCommerceEvent {
    case offeringLoading
    case offeringReady(AppleOffering)
    case offeringApprovalChanged(Bool)
    case offeringUnconfigured
    case productNotReturned
    case offeringLoadFailed(AppleProductLoadFailure)
    case offeringLoadUnknown
    case retryEvidenceAvailabilityChanged(Bool)
    case subscribing(AppleOffering)
    case pending
    case cancelled
    case verificationFailed
    case restoring
    case restoreFinished(StoreKitRestoreResult)
    case evidenceRetryStarted
    case evidenceRetryFinished(StoreKitEvidenceRetryResult)
    case failed
    case reconciling(CloudCheckReason)
    case acceptedAwaitingUsable
    case evidencePending(CloudCheckFailure)
    case conflict
    case reconciliationFailed(CloudCheckFailure)
    case stableEvidenceFailed(transactionID: UInt64, failure: CloudCheckFailure)
    case stableEvidenceResolved(transactionID: UInt64)
    case accepted(CloudCheckReason)
}

struct StoreKitCommerceUpdate {
    let generation: UInt64
    let identityEpoch: UInt64?
    let event: StoreKitCommerceEvent
}

enum StoreKitCommerceError: Error, Equatable {
    case notConfigured
    case invalidAccountLabel
}

enum StoreKitReconciliationError: Error, Equatable {
    case offline
    case timeout
    case service
    case configuration
    case authentication
    case malformedReply
    case unverified
    case conflict
    case unknown

    var isDeclaredTransient: Bool {
        switch self {
        case .offline, .timeout, .service: true
        case .configuration, .authentication, .malformedReply, .unverified,
             .conflict, .unknown: false
        }
    }

    var checkFailure: CloudCheckFailure {
        switch self {
        case .offline: .offline
        case .timeout: .timeout
        case .service, .configuration: .service
        case .authentication: .authentication
        case .malformedReply: .malformedReply
        case .unverified: .verification
        case .conflict: .accountConflict
        case .unknown: .unknown
        }
    }
}

@MainActor
final class StoreKitCommerceClient {
    typealias EventHandler = @MainActor (StoreKitCommerceUpdate) -> Void
    typealias ActionRevalidator = @MainActor (
        StoreKitActionAuthorization
    ) async -> StoreKitActionAuthorization?
    typealias ActionValidator = @MainActor (StoreKitActionAuthorization) -> Bool

    private struct AuthenticatedSession {
        let identityEpoch: UInt64
        let contextGeneration: UInt64
        let targetGeneration: UInt64
        let context: StoreKitPurchaseContext
    }

    private struct ProcessingEntry {
        let token: UUID
        let identityEpoch: UInt64
        let quality: VerificationQuality
        let task: Task<ProcessingResult, Never>
    }

    private struct RetainedProcessingResult {
        let identityEpoch: UInt64
        let quality: VerificationQuality
        let result: ProcessingResult
    }

    private struct AcceptedDisposition {
        let transactionID: UInt64
        let identityEpoch: UInt64
        let quality: VerificationQuality
        let target: StoreKitReconciliationTarget
        let outcome: StoreKitReconciliationOutcome
        let receipt: StoreKitReconciliationReceipt
    }

    private struct FinishKey: Hashable {
        let transactionID: UInt64
        let identityEpoch: UInt64
    }

    private enum ContextFailure: Error {
        case transient(CloudCheckFailure)
        case stable(CloudCheckFailure)
        case authentication
    }

    private enum ContextRefreshResult {
        case available(AuthenticatedSession)
        case failed(ContextFailure)

        var session: AuthenticatedSession? {
            guard case let .available(session) = self else { return nil }
            return session
        }

        var failure: ContextFailure? {
            guard case let .failed(failure) = self else { return nil }
            return failure
        }
    }

    private enum ProcessingMode: Equatable {
        case observation
        case explicitPendingRetry
    }

    private enum VerificationQuality: Equatable {
        case unverified
        case verified
    }

    private let configuration: StoreKitProductConfiguration
    private let reconciliation: any StoreKitReconciliation
    private static let maximumSubmissionAttempts = 3
    private static let retryDelayNanoseconds: UInt64 = 1_000_000_000
    private static let retryJitterNanoseconds: UInt64 = 250_000_000
    private var selectedProduct: Product?
    private var session: AuthenticatedSession?
    private var identityTarget: StoreKitReconciliationTarget?
    private var identityEpoch: UInt64 = 0
    private var contextRequestGeneration: UInt64 = 0
    private var appliedContextGeneration: UInt64 = 0
    private var targetGeneration: UInt64 = 0
    private var offeringRequestGeneration: UInt64 = 0
    private var offeringLoadInFlight = false
    private var eventGeneration: UInt64 = 0
    private var eventHandler: EventHandler?
    private var updatesTask: Task<Void, Never>?
    private var processingTasks: [UInt64: ProcessingEntry] = [:]
    private var retainedProcessingResults: [UInt64: RetainedProcessingResult] = [:]
    private var retryableUnfinishedTransactionIDs: Set<UInt64> = []
    private var finishStarted: Set<FinishKey> = []
    private var activeUserOperation: UUID?

    private init(
        configuration: StoreKitProductConfiguration,
        reconciliation: any StoreKitReconciliation
    ) {
        self.configuration = configuration
        self.reconciliation = reconciliation
    }

    static func unconfigured() -> StoreKitCommerceClient {
        return StoreKitCommerceClient(
            configuration: StoreKitProductConfiguration(
                identifiers: [],
                primaryIdentifier: ""
            ),
            reconciliation: UnconfiguredStoreKitReconciliation()
        )
    }

    static func configured(
        configuration: StoreKitProductConfiguration,
        reconciliation: any StoreKitReconciliation
    ) -> StoreKitCommerceClient {
        return StoreKitCommerceClient(
            configuration: configuration,
            reconciliation: reconciliation
        )
    }

    var isConfigured: Bool { configuration.isUsable }

    func start(eventHandler: @escaping EventHandler) async {
        self.eventHandler = eventHandler
        await loadOffering()
    }

    func retryOffering() async {
        await loadOffering()
    }

    func authenticatedTargetEstablished(identityEpoch: UInt64) async -> StoreKitAuthenticatedTarget? {
        if identityEpoch != self.identityEpoch {
            invalidateIdentity(newEpoch: identityEpoch)
        }
        guard (await refreshContext(for: identityEpoch)).session != nil else {
            return nil
        }
        startObservingUpdates(for: identityEpoch)
        await processExistingTransactions(identityEpoch: identityEpoch)
        guard let current = session,
              current.identityEpoch == identityEpoch,
              identityEpoch == self.identityEpoch,
              current.context.target == identityTarget,
              current.targetGeneration == targetGeneration else { return nil }
        return StoreKitAuthenticatedTarget(
            target: current.context.target,
            generation: current.targetGeneration
        )
    }

    func identityLost(newEpoch: UInt64) {
        invalidateIdentity(newEpoch: newEpoch)
    }

    func foreground(identityEpoch: UInt64) async {
        guard identityEpoch == self.identityEpoch else { return }
        startObservingUpdates(for: identityEpoch)
        await processExistingTransactions(identityEpoch: identityEpoch)
    }

    func retryUnfinishedEvidence(identityEpoch: UInt64) async {
        guard let operation = beginUserOperation() else { return }
        defer { endUserOperation(operation) }
        emit(.evidenceRetryStarted, epoch: identityEpoch)
        guard identityEpoch == self.identityEpoch else { return }
        startObservingUpdates(for: identityEpoch)
        var results: [UInt64: ScanResult] = [:]
        var unfinishedTransactionIDs: Set<UInt64> = []
        for await result in Transaction.unfinished {
            guard identityEpoch == self.identityEpoch else { return }
            unfinishedTransactionIDs.insert(Self.transactionID(result))
            await processScanObservation(
                result,
                reason: .manualRetry,
                identityEpoch: identityEpoch,
                mode: .explicitPendingRetry,
                results: &results
            )
        }
        guard identityEpoch == self.identityEpoch else { return }
        reconcileRetryableEvidence(withUnfinished: unfinishedTransactionIDs)
        emit(
            .evidenceRetryFinished(Self.aggregateEvidenceRetry(results.values.map(\.result))),
            epoch: identityEpoch
        )
    }

    func purchase(
        authorization: StoreKitActionAuthorization,
        revalidate: @escaping ActionRevalidator,
        validate: @escaping ActionValidator
    ) async {
        guard let operation = beginUserOperation() else { return }
        defer { endUserOperation(operation) }
        guard let product = selectedProduct else {
            emit(.productNotReturned)
            return
        }
        guard let established = (await refreshContext(for: authorization.identityEpoch)).session,
              operation == activeUserOperation,
              established.context.target == authorization.target,
              established.targetGeneration == authorization.targetGeneration,
              established.context.approvedIdentifiers.contains(product.id),
              let freshAuthorization = await revalidate(authorization),
              freshAuthorization.identityEpoch == authorization.identityEpoch,
              freshAuthorization.targetGeneration == authorization.targetGeneration,
              freshAuthorization.target == authorization.target,
              let finalContext = (await refreshContext(for: authorization.identityEpoch)).session,
              finalContext.context.target == authorization.target,
              finalContext.targetGeneration == authorization.targetGeneration,
              finalContext.context.approvedIdentifiers.contains(product.id),
              validate(freshAuthorization),
              operation == activeUserOperation else { return }

        emit(.subscribing(Self.offering(for: product)), epoch: authorization.identityEpoch)
        do {
            let result = try await product.purchase(
                options: [.appAccountToken(finalContext.context.appAccountToken)]
            )
            guard operation == activeUserOperation,
                  authorization.identityEpoch == identityEpoch else { return }
            switch result {
            case let .success(verification):
                _ = await processCoalesced(
                    verification,
                    reason: .subscribe,
                    identityEpoch: authorization.identityEpoch
                )
            case .pending:
                emit(.pending, epoch: authorization.identityEpoch)
            case .userCancelled:
                emit(.cancelled, epoch: authorization.identityEpoch)
            @unknown default:
                emit(.failed, epoch: authorization.identityEpoch)
            }
        } catch {
            emit(.failed, epoch: authorization.identityEpoch)
        }
    }

    func restore(identityEpoch: UInt64) async {
        guard let operation = beginUserOperation() else { return }
        defer { endUserOperation(operation) }
        emit(.restoring, epoch: identityEpoch)
        guard identityEpoch == self.identityEpoch else { return }
        do {
            try await AppStore.sync()
            guard operation == activeUserOperation, identityEpoch == self.identityEpoch else { return }
            var results: [UInt64: ScanResult] = [:]
            var unfinishedTransactionIDs: Set<UInt64> = []
            for await result in Transaction.unfinished {
                guard identityEpoch == self.identityEpoch else { return }
                unfinishedTransactionIDs.insert(Self.transactionID(result))
                await processScanObservation(
                    result,
                    reason: .restore,
                    identityEpoch: identityEpoch,
                    results: &results
                )
            }
            guard operation == activeUserOperation, identityEpoch == self.identityEpoch else { return }
            reconcileRetryableEvidence(withUnfinished: unfinishedTransactionIDs)
            for await result in Transaction.currentEntitlements {
                guard identityEpoch == self.identityEpoch else { return }
                await processScanObservation(
                    result,
                    reason: .restore,
                    identityEpoch: identityEpoch,
                    results: &results
                )
            }
            emit(
                .restoreFinished(Self.aggregateRestore(results.values.map(\.result))),
                epoch: identityEpoch
            )
        } catch {
            emit(.failed, epoch: identityEpoch)
        }
    }

    func manageSubscriptions(
        authorization: StoreKitActionAuthorization,
        revalidate: @escaping ActionRevalidator,
        validate: @escaping ActionValidator
    ) async {
        guard let operation = beginUserOperation() else { return }
        defer { endUserOperation(operation) }
        guard let established = (await refreshContext(for: authorization.identityEpoch)).session,
              operation == activeUserOperation,
              established.context.target == authorization.target,
              established.targetGeneration == authorization.targetGeneration,
              let freshAuthorization = await revalidate(authorization),
              let finalContext = (await refreshContext(for: authorization.identityEpoch)).session,
              finalContext.context.target == authorization.target,
              finalContext.targetGeneration == authorization.targetGeneration,
              validate(freshAuthorization),
              operation == activeUserOperation else { return }
        guard !ProcessInfo.processInfo.isiOSAppOnMac,
              let scene = UIApplication.shared.connectedScenes
                  .compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.activationState == .foregroundActive }) else {
            emit(.failed, epoch: authorization.identityEpoch)
            return
        }
        do {
            try await AppStore.showManageSubscriptions(in: scene)
        } catch {
            emit(.failed, epoch: authorization.identityEpoch)
        }
    }

    private func loadOffering() async {
        guard !offeringLoadInFlight else { return }
        offeringLoadInFlight = true
        offeringRequestGeneration &+= 1
        let requestGeneration = offeringRequestGeneration
        defer {
            if requestGeneration == offeringRequestGeneration {
                offeringLoadInFlight = false
            }
        }
        selectedProduct = nil
        emit(.offeringLoading)
        guard configuration.isUsable else {
            emit(.offeringUnconfigured)
            return
        }
        do {
            let loadedProducts = try await Product.products(for: configuration.identifiers)
            guard requestGeneration == offeringRequestGeneration else { return }
            guard let product = loadedProducts.first(where: {
                $0.id == configuration.primaryIdentifier
            }) else {
                emit(.productNotReturned)
                return
            }
            selectedProduct = product
            emit(.offeringReady(Self.offering(for: product)))
            reportOfferingApproval()
        } catch {
            guard requestGeneration == offeringRequestGeneration else { return }
            if let failure = Self.appleLoadFailure(error) {
                emit(.offeringLoadFailed(failure))
            } else {
                emit(.offeringLoadUnknown)
            }
        }
    }

    private func processExistingTransactions(identityEpoch: UInt64) async {
        var results: [UInt64: ScanResult] = [:]
        var unfinishedTransactionIDs: Set<UInt64> = []
        for await result in Transaction.unfinished {
            guard identityEpoch == self.identityEpoch else { return }
            unfinishedTransactionIDs.insert(Self.transactionID(result))
            await processScanObservation(
                result,
                reason: .foreground,
                identityEpoch: identityEpoch,
                results: &results
            )
        }
        guard identityEpoch == self.identityEpoch else { return }
        reconcileRetryableEvidence(withUnfinished: unfinishedTransactionIDs)
        for await result in Transaction.currentEntitlements {
            guard identityEpoch == self.identityEpoch else { return }
            await processScanObservation(
                result,
                reason: .foreground,
                identityEpoch: identityEpoch,
                results: &results
            )
        }
    }

    private func refreshContext(for expectedEpoch: UInt64) async -> ContextRefreshResult {
        guard expectedEpoch == identityEpoch else {
            return .failed(.authentication)
        }
        contextRequestGeneration &+= 1
        let requestGeneration = contextRequestGeneration
        do {
            let context = try await reconciliation.purchaseContext()
            guard expectedEpoch == identityEpoch, !Task.isCancelled else {
                return .failed(.authentication)
            }
            let labelIsValid = Self.validAccountLabel(context.accountDisplayLabel)
            guard requestGeneration >= appliedContextGeneration else {
                return session.map(ContextRefreshResult.available)
                    ?? .failed(.stable(.unknown))
            }
            guard labelIsValid else {
                appliedContextGeneration = requestGeneration
                session = nil
                reportOfferingApproval()
                emit(.reconciliationFailed(.malformedReply), epoch: expectedEpoch)
                return .failed(.stable(.malformedReply))
            }
            if let identityTarget, identityTarget != context.target {
                rejectChangedIdentityTarget(expectedEpoch: expectedEpoch)
                return .failed(.authentication)
            }
            appliedContextGeneration = requestGeneration
            if identityTarget == nil {
                identityTarget = context.target
                targetGeneration &+= 1
            }
            let established = AuthenticatedSession(
                identityEpoch: expectedEpoch,
                contextGeneration: requestGeneration,
                targetGeneration: targetGeneration,
                context: context
            )
            session = established
            reportOfferingApproval()
            return .available(established)
        } catch let error as StoreKitReconciliationError {
            guard expectedEpoch == identityEpoch else { return .failed(.authentication) }
            guard requestGeneration >= appliedContextGeneration else {
                return session.map(ContextRefreshResult.available)
                    ?? .failed(.stable(.unknown))
            }
            appliedContextGeneration = requestGeneration
            session = nil
            reportOfferingApproval()
            emit(.reconciliationFailed(error.checkFailure), epoch: expectedEpoch)
            if error == .authentication {
                return .failed(.authentication)
            }
            return .failed(
                error.isDeclaredTransient
                    ? .transient(error.checkFailure)
                    : .stable(error.checkFailure)
            )
        } catch let error as StoreKitCommerceError {
            guard expectedEpoch == identityEpoch else { return .failed(.authentication) }
            guard requestGeneration >= appliedContextGeneration else {
                return session.map(ContextRefreshResult.available)
                    ?? .failed(.stable(.unknown))
            }
            appliedContextGeneration = requestGeneration
            session = nil
            let failure: CloudCheckFailure = error == .notConfigured ? .service : .malformedReply
            reportOfferingApproval()
            emit(.reconciliationFailed(failure), epoch: expectedEpoch)
            return .failed(.stable(failure))
        } catch {
            guard expectedEpoch == identityEpoch else { return .failed(.authentication) }
            guard requestGeneration >= appliedContextGeneration else {
                return session.map(ContextRefreshResult.available)
                    ?? .failed(.stable(.unknown))
            }
            appliedContextGeneration = requestGeneration
            session = nil
            reportOfferingApproval()
            emit(.reconciliationFailed(.unknown), epoch: expectedEpoch)
            return .failed(.stable(.unknown))
        }
    }

    private func startObservingUpdates(for epoch: UInt64) {
        updatesTask?.cancel()
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard !Task.isCancelled else { return }
                guard let self, epoch == self.identityEpoch else { return }
                _ = await self.processCoalesced(
                    result,
                    reason: .appleUpdate,
                    identityEpoch: epoch
                )
            }
        }
    }

    private func invalidateIdentity(newEpoch: UInt64) {
        identityEpoch = newEpoch
        contextRequestGeneration &+= 1
        appliedContextGeneration = contextRequestGeneration
        targetGeneration &+= 1
        session = nil
        identityTarget = nil
        activeUserOperation = nil
        updatesTask?.cancel()
        updatesTask = nil
        for entry in processingTasks.values { entry.task.cancel() }
        processingTasks.removeAll()
        retainedProcessingResults.removeAll()
        updateRetryableEvidence { $0.removeAll() }
        finishStarted.removeAll()
        reportOfferingApproval()
    }

    private func rejectChangedIdentityTarget(expectedEpoch: UInt64) {
        guard expectedEpoch == identityEpoch else { return }
        session = nil
        identityTarget = nil
        targetGeneration &+= 1
        activeUserOperation = nil
        updatesTask?.cancel()
        updatesTask = nil
        for entry in processingTasks.values { entry.task.cancel() }
        processingTasks.removeAll()
        retainedProcessingResults.removeAll()
        updateRetryableEvidence { $0.removeAll() }
        finishStarted.removeAll()
        reportOfferingApproval()
        emit(.reconciliationFailed(.authentication), epoch: expectedEpoch)
    }

    private func reportOfferingApproval() {
        let approved = selectedProduct.map {
            session?.context.approvedIdentifiers.contains($0.id) == true
        } ?? false
        emit(.offeringApprovalChanged(approved), epoch: session?.identityEpoch)
    }

    private enum ProcessingResult {
        case irrelevant
        case contextFailed(CloudCheckFailure)
        case unverified
        case reconciled
        case acceptedAwaitingUsable(AcceptedDisposition)
        case acceptedStableFailure(AcceptedDisposition, CloudCheckFailure)
        case conflict
        case evidencePending(CloudCheckFailure)
        case evidenceFailed(CloudCheckFailure)

        var shouldRetain: Bool {
            switch self {
            case .irrelevant: false
            case .contextFailed, .unverified, .reconciled, .acceptedAwaitingUsable,
                 .acceptedStableFailure, .conflict,
                 .evidencePending, .evidenceFailed: true
            }
        }
    }

    private struct ScanResult {
        let quality: VerificationQuality
        let result: ProcessingResult
    }

    private func processScanObservation(
        _ result: VerificationResult<Transaction>,
        reason: CloudCheckReason,
        identityEpoch: UInt64,
        mode: ProcessingMode = .observation,
        results: inout [UInt64: ScanResult]
    ) async {
        let identifier = Self.transactionID(result)
        let incomingQuality = Self.verificationQuality(result)
        if let retained = results[identifier],
           retained.quality == .verified || incomingQuality == .unverified {
            return
        }
        let processed = await processCoalesced(
            result,
            reason: reason,
            identityEpoch: identityEpoch,
            mode: mode
        )
        results[identifier] = ScanResult(quality: incomingQuality, result: processed)
    }

    private func processCoalesced(
        _ result: VerificationResult<Transaction>,
        reason: CloudCheckReason,
        identityEpoch: UInt64,
        mode: ProcessingMode = .observation
    ) async -> ProcessingResult {
        let identifier = Self.transactionID(result)
        let incomingQuality = Self.verificationQuality(result)
        var acceptedDisposition: AcceptedDisposition?
        guard identityEpoch == self.identityEpoch else { return .irrelevant }
        while let existing = processingTasks[identifier] {
            if existing.identityEpoch != identityEpoch {
                existing.task.cancel()
            }
            let processed = await existing.task.value
            if processingTasks[identifier]?.token == existing.token {
                processingTasks[identifier] = nil
                retain(
                    processed,
                    for: identifier,
                    epoch: existing.identityEpoch,
                    quality: existing.quality
                )
            }
            if existing.identityEpoch == identityEpoch,
               existing.quality == .verified || incomingQuality == .unverified {
                if mode == .explicitPendingRetry,
                   incomingQuality == .verified,
                   case .evidencePending = processed {
                    // Continue into the retained pending entry below.
                } else {
                    return processed
                }
            }
            guard identityEpoch == self.identityEpoch else { return .irrelevant }
        }
        if let retained = retainedProcessingResults[identifier] {
            guard retained.identityEpoch == identityEpoch else {
                retainedProcessingResults[identifier] = nil
                return .irrelevant
            }
            switch mode {
            case .explicitPendingRetry:
                guard retained.quality == .verified,
                      incomingQuality == .verified else {
                    return retained.result
                }
                switch retained.result {
                case let .acceptedAwaitingUsable(disposition):
                    acceptedDisposition = disposition
                    retainedProcessingResults[identifier] = nil
                case .contextFailed, .evidencePending:
                    retainedProcessingResults[identifier] = nil
                default:
                    return retained.result
                }
            case .observation:
                if retained.quality == .verified || incomingQuality == .unverified {
                    switch retained.result {
                    case .contextFailed:
                        retainedProcessingResults[identifier] = nil
                    case let .acceptedAwaitingUsable(disposition)
                        where incomingQuality == .verified:
                        acceptedDisposition = disposition
                        retainedProcessingResults[identifier] = nil
                    default:
                        return retained.result
                    }
                } else {
                    retainedProcessingResults[identifier] = nil
                }
            }
        } else if mode == .explicitPendingRetry {
            return .irrelevant
        }
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return ProcessingResult.irrelevant }
            if let acceptedDisposition {
                return await self.continueAccepted(
                    result,
                    disposition: acceptedDisposition,
                    reason: reason
                )
            }
            return await self.process(result, reason: reason, identityEpoch: identityEpoch)
        }
        processingTasks[identifier] = ProcessingEntry(
            token: token,
            identityEpoch: identityEpoch,
            quality: incomingQuality,
            task: task
        )
        let processed = await task.value
        if processingTasks[identifier]?.token == token {
            processingTasks[identifier] = nil
            retain(
                processed,
                for: identifier,
                epoch: identityEpoch,
                quality: incomingQuality
            )
        }
        return processed
    }

    private func retain(
        _ result: ProcessingResult,
        for identifier: UInt64,
        epoch: UInt64,
        quality: VerificationQuality
    ) {
        guard epoch == identityEpoch, result.shouldRetain else { return }
        if let retained = retainedProcessingResults[identifier],
           retained.identityEpoch == epoch,
           retained.quality == .verified,
           quality == .unverified {
            return
        }
        updateRetryEligibility(for: identifier, result: result, quality: quality)
        retainedProcessingResults[identifier] = RetainedProcessingResult(
            identityEpoch: epoch,
            quality: quality,
            result: result
        )
    }

    private func retainAcceptedDisposition(_ disposition: AcceptedDisposition) {
        guard disposition.identityEpoch == identityEpoch else { return }
        updateRetryableEvidence { identifiers in
            _ = identifiers.insert(disposition.transactionID)
        }
        retainedProcessingResults[disposition.transactionID] = RetainedProcessingResult(
            identityEpoch: disposition.identityEpoch,
            quality: disposition.quality,
            result: .acceptedAwaitingUsable(disposition)
        )
    }

    private func updateRetryEligibility(
        for identifier: UInt64,
        result: ProcessingResult,
        quality: VerificationQuality
    ) {
        switch result {
        case .contextFailed where quality == .verified,
             .evidencePending, .acceptedAwaitingUsable:
            updateRetryableEvidence { identifiers in
                _ = identifiers.insert(identifier)
            }
        case .contextFailed, .unverified, .reconciled, .acceptedStableFailure,
             .conflict, .evidenceFailed:
            updateRetryableEvidence { identifiers in
                identifiers.remove(identifier)
            }
        case .irrelevant:
            break
        }
    }

    private func reconcileRetryableEvidence(withUnfinished identifiers: Set<UInt64>) {
        updateRetryableEvidence { retryable in
            retryable.formIntersection(identifiers)
        }
    }

    private func updateRetryableEvidence(
        _ mutation: (inout Set<UInt64>) -> Void
    ) {
        let wasAvailable = !retryableUnfinishedTransactionIDs.isEmpty
        mutation(&retryableUnfinishedTransactionIDs)
        let isAvailable = !retryableUnfinishedTransactionIDs.isEmpty
        guard wasAvailable != isAvailable else { return }
        emit(.retryEvidenceAvailabilityChanged(isAvailable), epoch: identityEpoch)
    }

    private func process(
        _ result: VerificationResult<Transaction>,
        reason: CloudCheckReason,
        identityEpoch expectedEpoch: UInt64
    ) async -> ProcessingResult {
        switch result {
        case let .unverified(transaction, _):
            guard configuration.identifiers.contains(transaction.productID) else {
                return .irrelevant
            }
            let contextResult = await refreshContext(for: expectedEpoch)
            guard let current = contextResult.session else {
                return processingFailure(
                    for: contextResult,
                    transactionID: transaction.id,
                    epoch: expectedEpoch
                )
            }
            guard current.context.target == identityTarget,
                  current.context.approvedIdentifiers.contains(transaction.productID),
                  expectedEpoch == identityEpoch,
                  !Task.isCancelled else { return .irrelevant }
            emit(.verificationFailed, epoch: expectedEpoch)
            emit(
                .stableEvidenceFailed(
                    transactionID: transaction.id,
                    failure: .verification
                ),
                epoch: expectedEpoch
            )
            return .unverified
        case let .verified(transaction):
            guard configuration.identifiers.contains(transaction.productID) else {
                return .irrelevant
            }
            let initialResult = await refreshContext(for: expectedEpoch)
            guard let initialContext = initialResult.session else {
                return processingFailure(
                    for: initialResult,
                    transactionID: transaction.id,
                    epoch: expectedEpoch
                )
            }
            guard initialContext.context.target == identityTarget,
                  initialContext.context.approvedIdentifiers.contains(transaction.productID),
                  expectedEpoch == identityEpoch,
                  !Task.isCancelled else { return .irrelevant }
            let target = initialContext.context.target
            emit(.reconciling(reason), epoch: expectedEpoch)
            let evidence = StoreKitSignedEvidence(transactionJWS: result.jwsRepresentation)
            for attempt in 1...Self.maximumSubmissionAttempts {
                let currentResult = await refreshContext(for: expectedEpoch)
                guard let current = currentResult.session else {
                    return processingFailure(
                        for: currentResult,
                        transactionID: transaction.id,
                        epoch: expectedEpoch
                    )
                }
                guard current.identityEpoch == expectedEpoch,
                      current.context.target == target,
                      current.context.approvedIdentifiers.contains(transaction.productID),
                      expectedEpoch == identityEpoch,
                      !Task.isCancelled else { return .irrelevant }
                do {
                    let receipt = try await reconciliation.submit(evidence, for: target)
                    guard expectedEpoch == identityEpoch,
                          !Task.isCancelled else { return .irrelevant }
                    guard receipt.target == target else {
                        emit(.conflict, epoch: expectedEpoch)
                        emit(
                            .stableEvidenceFailed(
                                transactionID: transaction.id,
                                failure: .accountConflict
                            ),
                            epoch: expectedEpoch
                        )
                        return .conflict
                    }
                    switch receipt.outcome {
                    case .accepted, .alreadyProcessed:
                        let disposition = AcceptedDisposition(
                            transactionID: transaction.id,
                            identityEpoch: expectedEpoch,
                            quality: .verified,
                            target: target,
                            outcome: receipt.outcome,
                            receipt: receipt
                        )
                        retainAcceptedDisposition(disposition)
                        return await continueAccepted(
                            result,
                            disposition: disposition,
                            reason: reason
                        )
                    case .conflict:
                        emit(.conflict, epoch: expectedEpoch)
                        emit(
                            .stableEvidenceFailed(
                                transactionID: transaction.id,
                                failure: .accountConflict
                            ),
                            epoch: expectedEpoch
                        )
                        return .conflict
                    case let .retryable(failure):
                        guard attempt < Self.maximumSubmissionAttempts,
                              await waitBeforeRetry(attempt: attempt) else {
                            emit(.evidencePending(failure.checkFailure), epoch: expectedEpoch)
                            return .evidencePending(failure.checkFailure)
                        }
                    case .unverified:
                        emit(.verificationFailed, epoch: expectedEpoch)
                        emit(
                            .stableEvidenceFailed(
                                transactionID: transaction.id,
                                failure: .verification
                            ),
                            epoch: expectedEpoch
                        )
                        return .unverified
                    case .unknown:
                        emit(
                            .stableEvidenceFailed(
                                transactionID: transaction.id,
                                failure: .unknown
                            ),
                            epoch: expectedEpoch
                        )
                        return .evidenceFailed(.unknown)
                    }
                } catch let error as StoreKitReconciliationError {
                    guard expectedEpoch == identityEpoch else { return .irrelevant }
                    guard error.isDeclaredTransient else {
                        if error == .conflict {
                            emit(.conflict, epoch: expectedEpoch)
                            emit(
                                .stableEvidenceFailed(
                                    transactionID: transaction.id,
                                    failure: .accountConflict
                                ),
                                epoch: expectedEpoch
                            )
                            return .conflict
                        }
                        if error == .unverified {
                            emit(.verificationFailed, epoch: expectedEpoch)
                        }
                        emit(
                            .stableEvidenceFailed(
                                transactionID: transaction.id,
                                failure: error.checkFailure
                            ),
                            epoch: expectedEpoch
                        )
                        return error == .unverified
                            ? .unverified
                            : .evidenceFailed(error.checkFailure)
                    }
                    guard attempt < Self.maximumSubmissionAttempts,
                          await waitBeforeRetry(attempt: attempt) else {
                        emit(.evidencePending(error.checkFailure), epoch: expectedEpoch)
                        return .evidencePending(error.checkFailure)
                    }
                } catch let error as StoreKitCommerceError {
                    let failure: CloudCheckFailure = error == .notConfigured
                        ? .service
                        : .malformedReply
                    emit(
                        .stableEvidenceFailed(
                            transactionID: transaction.id,
                            failure: failure
                        ),
                        epoch: expectedEpoch
                    )
                    return .evidenceFailed(failure)
                } catch {
                    emit(
                        .stableEvidenceFailed(
                            transactionID: transaction.id,
                            failure: .unknown
                        ),
                        epoch: expectedEpoch
                    )
                    return .evidenceFailed(.unknown)
                }
            }
            return .evidenceFailed(.unknown)
        }
    }

    private func processingFailure(
        for result: ContextRefreshResult,
        transactionID: UInt64,
        epoch: UInt64,
        accepted disposition: AcceptedDisposition? = nil
    ) -> ProcessingResult {
        guard let failure = result.failure else { return .contextFailed(.unknown) }
        switch failure {
        case let .transient(checkFailure):
            if let disposition {
                emit(.acceptedAwaitingUsable, epoch: epoch)
                return .acceptedAwaitingUsable(disposition)
            }
            return .contextFailed(checkFailure)
        case let .stable(checkFailure):
            emit(
                .stableEvidenceFailed(
                    transactionID: transactionID,
                    failure: checkFailure
                ),
                epoch: epoch
            )
            if let disposition {
                return .acceptedStableFailure(disposition, checkFailure)
            }
            return .evidenceFailed(checkFailure)
        case .authentication:
            return .contextFailed(.authentication)
        }
    }

    private func continueAccepted(
        _ result: VerificationResult<Transaction>,
        disposition: AcceptedDisposition,
        reason: CloudCheckReason
    ) async -> ProcessingResult {
        guard case let .verified(transaction) = result,
              transaction.id == disposition.transactionID,
              disposition.identityEpoch == identityEpoch,
              disposition.quality == .verified,
              disposition.receipt.target == disposition.target else {
            return .irrelevant
        }
        switch disposition.outcome {
        case .accepted, .alreadyProcessed:
            break
        case .conflict, .retryable, .unverified, .unknown:
            return .acceptedStableFailure(disposition, .unknown)
        }
        let contextResult = await refreshContext(for: disposition.identityEpoch)
        guard let current = contextResult.session else {
            return processingFailure(
                for: contextResult,
                transactionID: disposition.transactionID,
                epoch: disposition.identityEpoch,
                accepted: disposition
            )
        }
        guard current.identityEpoch == disposition.identityEpoch,
              current.context.target == disposition.target,
              current.context.approvedIdentifiers.contains(transaction.productID),
              !Task.isCancelled else { return .irrelevant }

        var usableDisposition = disposition
        if !disposition.receipt.sameAccountUsable {
            do {
                let receipt = try await reconciliation.status(
                    for: disposition.receipt,
                    target: disposition.target
                )
                guard disposition.identityEpoch == identityEpoch,
                      !Task.isCancelled else { return .irrelevant }
                guard receipt.target == disposition.target else {
                    emit(.conflict, epoch: disposition.identityEpoch)
                    emit(
                        .stableEvidenceFailed(
                            transactionID: disposition.transactionID,
                            failure: .accountConflict
                        ),
                        epoch: disposition.identityEpoch
                    )
                    return .acceptedStableFailure(disposition, .accountConflict)
                }
                switch receipt.outcome {
                case .accepted, .alreadyProcessed:
                    usableDisposition = AcceptedDisposition(
                        transactionID: disposition.transactionID,
                        identityEpoch: disposition.identityEpoch,
                        quality: disposition.quality,
                        target: disposition.target,
                        outcome: receipt.outcome,
                        receipt: receipt
                    )
                    retainAcceptedDisposition(usableDisposition)
                case .conflict:
                    emit(.conflict, epoch: disposition.identityEpoch)
                    emit(
                        .stableEvidenceFailed(
                            transactionID: disposition.transactionID,
                            failure: .accountConflict
                        ),
                        epoch: disposition.identityEpoch
                    )
                    return .acceptedStableFailure(disposition, .accountConflict)
                case .retryable:
                    emit(.acceptedAwaitingUsable, epoch: disposition.identityEpoch)
                    return .acceptedAwaitingUsable(disposition)
                case .unverified:
                    emit(
                        .stableEvidenceFailed(
                            transactionID: disposition.transactionID,
                            failure: .verification
                        ),
                        epoch: disposition.identityEpoch
                    )
                    return .acceptedStableFailure(disposition, .verification)
                case .unknown:
                    emit(
                        .stableEvidenceFailed(
                            transactionID: disposition.transactionID,
                            failure: .unknown
                        ),
                        epoch: disposition.identityEpoch
                    )
                    return .acceptedStableFailure(disposition, .unknown)
                }
            } catch let error as StoreKitReconciliationError {
                if error == .authentication {
                    emit(.reconciliationFailed(.authentication), epoch: disposition.identityEpoch)
                    return .contextFailed(.authentication)
                }
                if error.isDeclaredTransient {
                    emit(.acceptedAwaitingUsable, epoch: disposition.identityEpoch)
                    return .acceptedAwaitingUsable(disposition)
                }
                emit(
                    .stableEvidenceFailed(
                        transactionID: disposition.transactionID,
                        failure: error.checkFailure
                    ),
                    epoch: disposition.identityEpoch
                )
                return .acceptedStableFailure(disposition, error.checkFailure)
            } catch let error as StoreKitCommerceError {
                let failure: CloudCheckFailure = error == .notConfigured
                    ? .service
                    : .malformedReply
                emit(
                    .stableEvidenceFailed(
                        transactionID: disposition.transactionID,
                        failure: failure
                    ),
                    epoch: disposition.identityEpoch
                )
                return .acceptedStableFailure(disposition, failure)
            } catch {
                emit(
                    .stableEvidenceFailed(
                        transactionID: disposition.transactionID,
                        failure: .unknown
                    ),
                    epoch: disposition.identityEpoch
                )
                return .acceptedStableFailure(disposition, .unknown)
            }
        }

        guard usableDisposition.receipt.sameAccountUsable else {
            emit(.acceptedAwaitingUsable, epoch: disposition.identityEpoch)
            return .acceptedAwaitingUsable(usableDisposition)
        }
        let finishKey = FinishKey(
            transactionID: disposition.transactionID,
            identityEpoch: disposition.identityEpoch
        )
        guard finishStarted.insert(finishKey).inserted else { return .reconciled }
        await transaction.finish()
        guard disposition.identityEpoch == identityEpoch else { return .irrelevant }
        emit(
            .stableEvidenceResolved(transactionID: disposition.transactionID),
            epoch: disposition.identityEpoch
        )
        emit(.accepted(reason), epoch: disposition.identityEpoch)
        return .reconciled
    }

    private func waitBeforeRetry(attempt: Int) async -> Bool {
        let backoff = Self.retryDelayNanoseconds * UInt64(1 << (attempt - 1))
        let jitter = UInt64.random(in: 0...Self.retryJitterNanoseconds)
        do {
            try await Task.sleep(nanoseconds: backoff + jitter)
            return true
        } catch {
            return false
        }
    }

    private func beginUserOperation() -> UUID? {
        guard activeUserOperation == nil else { return nil }
        let operation = UUID()
        activeUserOperation = operation
        return operation
    }

    private func endUserOperation(_ operation: UUID) {
        guard operation == activeUserOperation else { return }
        activeUserOperation = nil
    }

    private func emit(_ event: StoreKitCommerceEvent, epoch: UInt64? = nil) {
        eventGeneration &+= 1
        eventHandler?(
            StoreKitCommerceUpdate(
                generation: eventGeneration,
                identityEpoch: epoch,
                event: event
            )
        )
    }

    private static func transactionID(_ result: VerificationResult<Transaction>) -> UInt64 {
        switch result {
        case let .verified(transaction), let .unverified(transaction, _): transaction.id
        }
    }

    private static func verificationQuality(
        _ result: VerificationResult<Transaction>
    ) -> VerificationQuality {
        switch result {
        case .verified: .verified
        case .unverified: .unverified
        }
    }

    private static func aggregateRestore<S: Sequence>(_ results: S) -> StoreKitRestoreResult
    where S.Element == ProcessingResult {
        let values = Array(results)
        if values.contains(where: { if case .unverified = $0 { true } else { false } }) {
            return .verificationFailed
        }
        if values.contains(where: { if case .conflict = $0 { true } else { false } }) {
            return .conflict
        }
        if let failure = values.compactMap({ result -> CloudCheckFailure? in
            if case let .evidenceFailed(failure) = result { return failure }
            if case let .acceptedStableFailure(_, failure) = result { return failure }
            return nil
        }).first {
            return .evidenceFailed(failure)
        }
        if values.contains(where: { if case .evidencePending = $0 { true } else { false } }) {
            return .evidencePending
        }
        if values.contains(where: {
            if case .acceptedAwaitingUsable = $0 { return true }
            return false
        }) {
            return .acceptedAwaitingUsable
        }
        if values.contains(where: { if case .reconciled = $0 { true } else { false } }) {
            return .reconciled
        }
        if values.contains(where: {
            if case .contextFailed = $0 { return true }
            return false
        }) {
            return .notChecked
        }
        return .nothingFound
    }

    private static func aggregateEvidenceRetry<S: Sequence>(
        _ results: S
    ) -> StoreKitEvidenceRetryResult where S.Element == ProcessingResult {
        let values = Array(results)
        if values.contains(where: { if case .unverified = $0 { true } else { false } }) {
            return .verificationFailed
        }
        if values.contains(where: { if case .conflict = $0 { true } else { false } }) {
            return .conflict
        }
        if let failure = values.compactMap({ result -> CloudCheckFailure? in
            if case let .evidenceFailed(failure) = result { return failure }
            if case let .acceptedStableFailure(_, failure) = result { return failure }
            return nil
        }).first {
            return .evidenceFailed(failure)
        }
        if let failure = values.compactMap({ result -> CloudCheckFailure? in
            if case let .contextFailed(failure) = result { return failure }
            return nil
        }).first {
            return .contextFailed(failure)
        }
        if let failure = values.compactMap({ result -> CloudCheckFailure? in
            if case let .evidencePending(failure) = result { return failure }
            return nil
        }).first {
            return .evidencePending(failure)
        }
        if values.contains(where: {
            if case .acceptedAwaitingUsable = $0 { return true }
            return false
        }) {
            return .acceptedAwaitingUsable
        }
        if values.contains(where: { if case .reconciled = $0 { true } else { false } }) {
            return .reconciled
        }
        return .nothingFound
    }

    private static func validAccountLabel(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifierCharacters = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
        let resemblesRawIdentifier = label.count >= 16
            && label.unicodeScalars.allSatisfy { identifierCharacters.contains($0) }
        return !trimmed.isEmpty
            && trimmed == label
            && label.count <= 80
            && !label.contains("@")
            && !label.contains("://")
            && !resemblesRawIdentifier
            && label.unicodeScalars.allSatisfy {
                !CharacterSet.controlCharacters.contains($0)
            }
    }

    private static func appleLoadFailure(_ error: Error) -> AppleProductLoadFailure? {
        let offlineCodes: Set<Int> = [
            URLError.notConnectedToInternet.rawValue,
            URLError.networkConnectionLost.rawValue,
            URLError.dataNotAllowed.rawValue,
        ]
        var current: NSError? = error as NSError
        for _ in 0..<4 {
            guard let candidate = current else { break }
            if candidate.domain == NSURLErrorDomain {
                return offlineCodes.contains(candidate.code) ? .offline : .service
            }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let topLevel = error as NSError
        return topLevel.domain.localizedCaseInsensitiveContains("storekit")
            ? .service
            : nil
    }

    private static func offering(for product: Product) -> AppleOffering {
        let period = product.subscription?.subscriptionPeriod
        return AppleOffering(
            displayName: product.displayName,
            duration: period.map(duration) ?? "Subscription",
            localizedPrice: product.displayPrice,
            renewalDescription: period.map {
                "Renews automatically every \(duration($0).lowercased()) until canceled."
            } ?? "Apple provides renewal details before purchase."
        )
    }

    private static func duration(_ period: Product.SubscriptionPeriod) -> String {
        let unit: String
        switch period.unit {
        case .day: unit = period.value == 1 ? "day" : "days"
        case .week: unit = period.value == 1 ? "week" : "weeks"
        case .month: unit = period.value == 1 ? "month" : "months"
        case .year: unit = period.value == 1 ? "year" : "years"
        @unknown default: unit = "period"
        }
        return "\(period.value) \(unit)"
    }
}
