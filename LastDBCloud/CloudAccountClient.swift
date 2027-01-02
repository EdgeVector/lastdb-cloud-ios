import CryptoKit
import Combine
import Foundation
import Security

@MainActor
final class CloudAccountModel: ObservableObject {
    private static let maximumRefreshDrainCount = 3

    @Published private(set) var state = CloudCommerceState.notConfigured

    private let client: CloudAccountClient
    private let commerce: StoreKitCommerceClient
    private var lastReceived: CloudPaymentStatusObservation?
    private var lastOffering: AppleOffering?
    private var offeringApproved = false
    private var commerceTarget: StoreKitReconciliationTarget?
    private var commerceTargetGeneration: UInt64?
    private var commerceTargetEstablishmentEpoch: UInt64?
    private var identityEpoch: UInt64 = 0
    private var policyGeneration: UInt64 = 0
    private var refreshRequestGeneration: UInt64 = 0
    private var appliedRefreshGeneration: UInt64 = 0
    private var lastCommerceEventGeneration: UInt64 = 0
    private var retryEvidenceAvailable = false
    private var refreshInFlight = false
    private var queuedRefreshReason: CloudCheckReason?
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var userOperationInFlight = false
    private var userOperationTask: Task<Void, Never>?
    private var userOperationToken: UUID?
    private var userOperationEpoch: UInt64?
    private var appleRetryInFlight = false

    init(
        client: CloudAccountClient = CloudAccountClient(),
        commerce: StoreKitCommerceClient
    ) {
        self.client = client
        self.commerce = commerce
        Task {
            await commerce.start { [weak self] update in self?.receive(update) }
            await restoreSavedConnection(epoch: identityEpoch)
        }
    }

    var actions: CloudCommerceActions {
        commerceActions()
    }

    private func commerceActions() -> CloudCommerceActions {
        CloudCommerceActions(
            connect: { [weak self] in self?.startConnection() },
            subscribe: checkoutIsAllowed() && currentAuthorization != nil
                ? { [weak self, authorization = currentAuthorization] in
                    self?.startPurchase(authorization)
                }
                : nil,
            manage: managementIsAllowed && currentAuthorization != nil
                ? { [weak self, authorization = currentAuthorization] in
                    self?.startManage(authorization)
                }
                : nil,
            restore: state.identity.isSignedIn
                && commerce.isConfigured
                ? { [weak self] in self?.startRestore() }
                : nil,
            confirmPurchase: purchaseConfirmation.map { confirmation in
                { [weak self] in self?.confirmPurchase(token: confirmation.token) }
            },
            cancelPurchase: purchaseConfirmation.map { confirmation in
                { [weak self] in self?.cancelPurchase(token: confirmation.token) }
            },
            foreground: { [weak self] in self?.enteredForeground() },
            dismissAppleNotice: { [weak self] in self?.dismissAppleNotice() },
            retryApple: appleLoadCanRetry || (commerce.isConfigured && state.identity.isSignedIn)
                ? { [weak self] in self?.startAppleRetry() }
                : nil,
            retryEvidence: evidenceRetryIsAllowed()
                ? { [weak self] in self?.startEvidenceRetry() }
                : nil,
            retryCloud: state.identity.isSignedIn
                ? { [weak self] in self?.startRefresh(reason: .manualRetry) }
                : nil
        )
    }

    private func loadedOfferingIsReady() -> Bool {
        lastOffering != nil
    }

    private var appleLoadCanRetry: Bool {
        switch state.apple.presentationState {
        case .offeringLoadFailed, .offeringLoadUnknown, .productNotReturned:
            return true
        default:
            return false
        }
    }

    private func evidenceRetryIsAllowed() -> Bool {
        state.identity.isSignedIn
            && commerce.isConfigured
            && retryEvidenceAvailable
    }

    private var purchaseConfirmation: StoreKitPurchaseConfirmation? {
        guard case let .confirming(confirmation) = state.apple else { return nil }
        return confirmation
    }

    private var latestAuthoritativePolicy: CloudPaymentStatusResponse? {
        if case let .received(observation, _) = state.reconciliation,
           observation.identityEpoch == identityEpoch,
           observation.generation == policyGeneration {
            return observation.response
        }
        return nil
    }

    private var currentAuthorization: StoreKitActionAuthorization? {
        guard case let .received(observation, _) = state.reconciliation,
              observation.identityEpoch == identityEpoch,
              observation.generation == policyGeneration,
              let commerceTarget,
              let commerceTargetGeneration else { return nil }
        return StoreKitActionAuthorization(
            identityEpoch: identityEpoch,
            targetGeneration: commerceTargetGeneration,
            policyGeneration: observation.generation,
            policyReceivedAt: observation.receivedAt,
            target: commerceTarget
        )
    }

    private func checkoutIsAllowed() -> Bool {
        guard state.identity.isSignedIn,
              loadedOfferingIsReady(),
              offeringApproved,
              let policy = latestAuthoritativePolicy else {
            return false
        }
        return policy.configured && policy.canCheckout && !policy.reviewRequired
    }

    private var managementIsAllowed: Bool {
        state.identity.isSignedIn && latestAuthoritativePolicy?.canManage == true
    }

    private func startPurchase(_ renderedAuthorization: StoreKitActionAuthorization?) {
        guard let renderedAuthorization,
              renderedAuthorization == currentAuthorization,
              let operation = beginUserOperation() else { return }
        userOperationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endUserOperation(operation) }
            guard !Task.isCancelled,
                  operation.epoch == identityEpoch,
                  await refresh(reason: .subscribe),
                  let authorization = currentAuthorization,
                  authorization.target == renderedAuthorization.target,
                  checkoutIsAllowed(),
                  let offering = lastOffering,
                  let accountLabel = commerceTarget?.accountDisplayLabel,
                  !Task.isCancelled,
                  operation.epoch == identityEpoch else { return }
            state.apple = .confirming(
                StoreKitPurchaseConfirmation(
                    token: UUID(),
                    offering: offering,
                    accountLabel: accountLabel,
                    authorization: authorization,
                    additionalPlanNotice: latestAuthoritativePolicy?
                        .additionalPlanPurchaseNotice(for: offering)
                )
            )
        }
    }

    private func confirmPurchase(token: UUID) {
        guard let confirmation = purchaseConfirmation,
              confirmation.token == token,
              let operation = beginUserOperation() else {
            return
        }
        guard replaceConfirmation(
            token: token,
            with: .subscribing(confirmation.offering)
        ) else {
            endUserOperation(operation)
            return
        }
        userOperationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endUserOperation(operation) }
            await commerce.purchase(
                authorization: confirmation.authorization,
                revalidate: { [weak self] confirmed in
                    await self?.revalidateForAppleCall(
                        confirmed,
                        reason: .subscribe,
                        requiresCheckout: true
                    )
                },
                validate: { [weak self] fresh in
                    self?.actionIsCurrent(fresh, requiresCheckout: true) == true
                }
            )
            guard !Task.isCancelled, operation.epoch == identityEpoch else { return }
            switch state.apple {
            case .confirming, .subscribing: restoreStableOffering()
            default: break
            }
        }
    }

    private func cancelPurchase(token: UUID) {
        _ = replaceConfirmation(token: token, with: stableOfferingObservation)
    }

    private func startRestore() {
        guard let operation = beginUserOperation() else { return }
        userOperationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endUserOperation(operation) }
            await commerce.restore(identityEpoch: operation.epoch)
        }
    }

    private func startManage(_ renderedAuthorization: StoreKitActionAuthorization?) {
        guard let renderedAuthorization,
              renderedAuthorization == currentAuthorization,
              let operation = beginUserOperation() else { return }
        userOperationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endUserOperation(operation) }
            await commerce.manageSubscriptions(
                authorization: renderedAuthorization,
                revalidate: { [weak self] confirmed in
                    await self?.revalidateForAppleCall(
                        confirmed,
                        reason: .manualRetry,
                        requiresCheckout: false
                    )
                },
                validate: { [weak self] fresh in
                    self?.actionIsCurrent(fresh, requiresCheckout: false) == true
                }
            )
        }
    }

    private func startEvidenceRetry() {
        guard let operation = beginUserOperation() else { return }
        userOperationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endUserOperation(operation) }
            await commerce.retryUnfinishedEvidence(identityEpoch: operation.epoch)
        }
    }

    private func startAppleRetry() {
        guard !appleRetryInFlight else { return }
        switch state.apple.presentationState {
        case .offeringLoadFailed, .offeringLoadUnknown, .productNotReturned:
            appleRetryInFlight = true
            Task {
                defer { appleRetryInFlight = false }
                await commerce.retryOffering()
            }
        default:
            startRestore()
        }
    }

    private func enteredForeground() {
        guard state.identity.isSignedIn else { return }
        let epoch = identityEpoch
        Task {
            _ = await refresh(reason: .foreground)
            guard epoch == identityEpoch, commerce.isConfigured else { return }
            await commerce.foreground(identityEpoch: epoch)
        }
    }

    private func dismissAppleNotice() {
        if case .pending = state.apple {
            restoreStableOffering()
        }
    }

    private func restoreStableOffering() {
        switch state.apple {
        case .confirming, .verificationFailed, .restoreConflict, .restoreEvidencePending,
             .restoreAcceptedAwaitingUsable, .restoreEvidenceFailed:
            return
        default:
            break
        }
        state.apple = stableOfferingObservation
    }

    private func clearResolvedRestoreNotice() {
        switch state.apple {
        case .restoreEvidencePending, .restoreAcceptedAwaitingUsable:
            state.apple = stableOfferingObservation
        default:
            return
        }
    }

    private func clearResolvedPendingNotice(for reason: CloudCheckReason) {
        guard reason == .appleUpdate else { return }
        if case .pending = state.apple {
            state.apple = stableOfferingObservation
        }
    }

    private var stableOfferingObservation: AppleCommerceObservation {
        lastOffering.map(AppleCommerceObservation.offeringReady) ?? .offeringUnconfigured
    }

    @discardableResult
    private func replaceConfirmation(
        token: UUID,
        with observation: AppleCommerceObservation
    ) -> Bool {
        guard purchaseConfirmation?.token == token else { return false }
        state.apple = observation
        return true
    }

    private func receive(_ update: StoreKitCommerceUpdate) {
        guard update.generation > lastCommerceEventGeneration else { return }
        lastCommerceEventGeneration = update.generation
        if let eventEpoch = update.identityEpoch, eventEpoch != identityEpoch { return }
        switch update.event {
        case .offeringLoading:
            invalidateLoadedOffering(with: .offeringLoading)
        case let .offeringReady(offering):
            lastOffering = offering
            setApple(.offeringReady(offering))
        case let .offeringApprovalChanged(approved):
            offeringApproved = approved
            objectWillChange.send()
        case let .retryEvidenceAvailabilityChanged(available):
            setRetryEvidenceAvailability(available)
        case .offeringUnconfigured:
            invalidateLoadedOffering(with: .offeringUnconfigured)
        case .productNotReturned:
            invalidateLoadedOffering(with: .productNotReturned)
        case let .offeringLoadFailed(failure):
            invalidateLoadedOffering(with: .offeringLoadFailed(failure))
        case .offeringLoadUnknown:
            invalidateLoadedOffering(with: .offeringLoadUnknown)
        case let .subscribing(offering):
            lastOffering = offering
            setApple(.subscribing(offering))
        case .pending: setApple(.pending)
        case .cancelled:
            let stable: AppleCommerceStableObservation
            if case let .subscribing(offering) = state.apple {
                stable = .offeringReady(offering)
            } else {
                stable = .offeringUnavailable
            }
            setApple(.cancelled(returningTo: stable))
        case .verificationFailed: setApple(.verificationFailed)
        case .restoring:
            setApple(.restoring)
        case let .restoreFinished(result):
            switch result {
            case .notChecked: restoreStableOffering()
            case .nothingFound: setApple(.nothingToRestore)
            case .reconciled: restoreStableOffering()
            case .verificationFailed: setApple(.verificationFailed)
            case .conflict: setApple(.restoreConflict)
            case .evidencePending: setApple(.restoreEvidencePending)
            case .acceptedAwaitingUsable:
                setApple(.restoreAcceptedAwaitingUsable)
                state.reconciliation = .acceptedAwaitingUsable(lastReceived: lastReceived)
            case let .evidenceFailed(failure):
                setApple(.restoreEvidenceFailed(failure))
            }
        case .evidenceRetryStarted:
            state.reconciliation = .checking(reason: .manualRetry)
        case let .evidenceRetryFinished(result):
            switch result {
            case let .contextFailed(failure):
                if failure == .authentication {
                    loseIdentity(.authentication)
                } else {
                    recordRefreshFailure(failure)
                }
            case .nothingFound:
                Task { _ = await refresh(reason: .manualRetry) }
            case .reconciled:
                clearResolvedRestoreNotice()
                Task { _ = await refresh(reason: .manualRetry) }
            case .verificationFailed:
                state.reconciliation = .failed(kind: .verification)
            case .conflict:
                state.reconciliation = .failed(kind: .accountConflict)
            case let .evidencePending(failure):
                state.reconciliation = .evidencePending(
                    lastReceived: lastReceived,
                    failure: failure
                )
            case .acceptedAwaitingUsable:
                state.reconciliation = .acceptedAwaitingUsable(lastReceived: lastReceived)
            case let .evidenceFailed(failure):
                recordRefreshFailure(failure)
            }
        case .failed: setApple(.failed)
        case let .reconciling(reason):
            state.reconciliation = .checking(reason: reason)
        case .acceptedAwaitingUsable:
            restoreStableOffering()
            state.reconciliation = .acceptedAwaitingUsable(lastReceived: lastReceived)
        case let .evidencePending(failure):
            restoreStableOffering()
            state.reconciliation = .evidencePending(
                lastReceived: lastReceived,
                failure: failure
            )
        case .conflict:
            restoreStableOffering()
            state.reconciliation = .failed(kind: .accountConflict)
        case let .reconciliationFailed(failure):
            restoreStableOffering()
            if failure == .authentication {
                loseIdentity(.authentication)
                return
            }
            recordRefreshFailure(failure)
        case let .stableEvidenceFailed(transactionID, failure):
            restoreStableOffering()
            recordStableEvidenceFailure(transactionID: transactionID, failure: failure)
            if failure == .authentication {
                loseIdentity(.authentication)
            }
        case let .stableEvidenceResolved(transactionID):
            clearResolvedStableEvidenceFailure(transactionID: transactionID)
        case let .accepted(reason):
            clearResolvedRestoreNotice()
            clearResolvedPendingNotice(for: reason)
            state.reconciliation = .awaitingServer(lastReceived: lastReceived)
            Task {
                _ = await refresh(reason: reason)
            }
        }
    }

    private func setApple(_ observation: AppleCommerceObservation) {
        guard purchaseConfirmation == nil else { return }
        state.apple = observation
    }

    private func invalidateLoadedOffering(with observation: AppleCommerceObservation) {
        lastOffering = nil
        setApple(observation)
    }

    private func setRetryEvidenceAvailability(_ available: Bool) {
        guard retryEvidenceAvailable != available else { return }
        objectWillChange.send()
        retryEvidenceAvailable = available
    }

    private func recordStableEvidenceFailure(
        transactionID: UInt64,
        failure: CloudCheckFailure
    ) {
        let replacedFailure = state.transactionEvidenceFailures.updateValue(
            failure,
            forKey: transactionID
        )
        if replacedFailure == .verification,
           failure != .verification,
           case .verificationFailed = state.apple,
           !state.transactionEvidenceFailures.values.contains(.verification) {
            state.apple = stableOfferingObservation
        }
        recordRefreshFailure(failure)
    }

    private func clearResolvedStableEvidenceFailure(transactionID: UInt64) {
        let resolvedFailure = state.transactionEvidenceFailures.removeValue(
            forKey: transactionID
        )
        guard resolvedFailure == .verification,
              case .verificationFailed = state.apple,
              !state.transactionEvidenceFailures.values.contains(.verification) else {
            return
        }
        state.apple = stableOfferingObservation
    }

    private func restoreSavedConnection(epoch: UInt64) async {
        do {
            let hasSavedConnection = try await client.hasSavedConnection()
            guard epoch == identityEpoch else { return }
            guard hasSavedConnection else {
                state.identity = .signedOut
                return
            }
            identityEpoch &+= 1
            state.identity = .signedIn(accountLabel: nil)
            _ = await refresh(reason: .foreground)
        } catch {
            guard epoch == identityEpoch else { return }
            state.identity = .connectionFailed(.unknown)
        }
    }

    private func startConnection() {
        guard state.identity != .connecting else { return }
        identityEpoch &+= 1
        let epoch = identityEpoch
        clearIdentityScopedState()
        commerce.identityLost(newEpoch: epoch)
        state.identity = .connecting
        Task { await connect(epoch: epoch) }
    }

    private func connect(epoch: UInt64) async {
        do {
            try await client.connect()
            guard epoch == identityEpoch else { return }
            state.identity = .signedIn(accountLabel: nil)
            _ = await refresh(reason: .connect)
        } catch let error as CloudAccountError {
            guard epoch == identityEpoch else { return }
            state.identity = .connectionFailed(error.checkFailure)
        } catch {
            guard epoch == identityEpoch else { return }
            state.identity = .connectionFailed(.unknown)
        }
    }

    private func establishCommerceTarget(epoch: UInt64) async {
        guard commerce.isConfigured,
              state.identity.isSignedIn,
              epoch == identityEpoch,
              commerceTarget == nil,
              commerceTargetEstablishmentEpoch != epoch else { return }
        commerceTargetEstablishmentEpoch = epoch
        defer {
            if commerceTargetEstablishmentEpoch == epoch {
                commerceTargetEstablishmentEpoch = nil
            }
        }
        guard let context = await commerce.authenticatedTargetEstablished(identityEpoch: epoch),
              state.identity.isSignedIn,
              epoch == identityEpoch,
              commerceTarget == nil else { return }
        commerceTarget = context.target
        commerceTargetGeneration = context.generation
        state.identity = .signedIn(accountLabel: context.target.accountDisplayLabel)
    }

    private func startRefresh(reason: CloudCheckReason) {
        guard state.identity.isSignedIn else { return }
        Task { _ = await refresh(reason: reason) }
    }

    @discardableResult
    private func refresh(reason: CloudCheckReason) async -> Bool {
        guard state.identity.isSignedIn else { return false }
        if refreshInFlight {
            queuedRefreshReason = reason
            await withCheckedContinuation { continuation in
                refreshWaiters.append(continuation)
            }
            return currentAuthorization != nil
        }
        refreshInFlight = true
        defer { finishRefreshLifecycle() }
        let refreshEpoch = identityEpoch
        var nextReason: CloudCheckReason? = reason
        var latestSucceeded = false
        var remainingDrainCount = Self.maximumRefreshDrainCount
        while remainingDrainCount > 0, let currentReason = nextReason {
            remainingDrainCount -= 1
            queuedRefreshReason = nil
            latestSucceeded = await performRefresh(reason: currentReason)
            guard refreshEpoch == identityEpoch, state.identity.isSignedIn else {
                break
            }
            await establishCommerceTarget(epoch: refreshEpoch)
            guard refreshEpoch == identityEpoch, state.identity.isSignedIn else {
                break
            }
            nextReason = queuedRefreshReason
        }
        return nextReason == nil && latestSucceeded
    }

    private func finishRefreshLifecycle() {
        refreshInFlight = false
        if let reason = queuedRefreshReason {
            queuedRefreshReason = nil
            Task { _ = await refresh(reason: reason) }
            return
        }
        let waiters = refreshWaiters
        refreshWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func performRefresh(reason: CloudCheckReason) async -> Bool {
        refreshRequestGeneration &+= 1
        let requestGeneration = refreshRequestGeneration
        let requestEpoch = identityEpoch
        state.reconciliation = .checking(reason: reason)
        do {
            let fetched = try await client.paymentStatus()
            guard requestEpoch == identityEpoch,
                  requestGeneration >= appliedRefreshGeneration else { return false }
            appliedRefreshGeneration = requestGeneration
            policyGeneration &+= 1
            let observation = CloudPaymentStatusObservation(
                response: fetched.response,
                receivedAt: fetched.receivedAt,
                generation: policyGeneration,
                identityEpoch: requestEpoch
            )
            lastReceived = observation
            state.reconciliation = .received(observation, reason: reason)
            return true
        } catch let error as CloudAccountError {
            guard requestEpoch == identityEpoch,
                  requestGeneration >= appliedRefreshGeneration else { return false }
            if error.checkFailure == .authentication {
                loseIdentity(.authentication)
                return false
            }
            recordRefreshFailure(error.checkFailure)
            return false
        } catch {
            guard requestEpoch == identityEpoch,
                  requestGeneration >= appliedRefreshGeneration else { return false }
            recordRefreshFailure(.unknown)
            return false
        }
    }

    private func revalidateForAppleCall(
        _ confirmed: StoreKitActionAuthorization,
        reason: CloudCheckReason,
        requiresCheckout: Bool
    ) async -> StoreKitActionAuthorization? {
        guard confirmed.identityEpoch == identityEpoch,
              confirmed.targetGeneration == commerceTargetGeneration,
              confirmed.target == commerceTarget,
              await refresh(reason: reason),
              let fresh = currentAuthorization,
              fresh.identityEpoch == confirmed.identityEpoch,
              fresh.targetGeneration == confirmed.targetGeneration,
              fresh.target == confirmed.target else { return nil }
        let allowed = requiresCheckout ? checkoutIsAllowed() : managementIsAllowed
        return allowed ? fresh : nil
    }

    private func actionIsCurrent(
        _ authorization: StoreKitActionAuthorization,
        requiresCheckout: Bool
    ) -> Bool {
        guard authorization == currentAuthorization else { return false }
        return requiresCheckout ? checkoutIsAllowed() : managementIsAllowed
    }

    private func loseIdentity(_ failure: CloudCheckFailure) {
        identityEpoch &+= 1
        let epoch = identityEpoch
        clearIdentityScopedState()
        state.identity = .connectionFailed(failure)
        commerce.identityLost(newEpoch: epoch)
    }

    private func clearIdentityScopedState() {
        cancelUserOperation()
        if let confirmation = purchaseConfirmation {
            _ = replaceConfirmation(
                token: confirmation.token,
                with: stableOfferingObservation
            )
        }
        switch state.apple {
        case .subscribing, .restoring, .verificationFailed:
            state.apple = lastOffering.map(AppleCommerceObservation.offeringReady)
                ?? .offeringUnconfigured
        default:
            break
        }
        lastReceived = nil
        commerceTarget = nil
        commerceTargetGeneration = nil
        commerceTargetEstablishmentEpoch = nil
        retryEvidenceAvailable = false
        policyGeneration &+= 1
        offeringApproved = false
        queuedRefreshReason = nil
        state.transactionEvidenceFailures.removeAll()
        state.reconciliation = .idle
    }

    private func beginUserOperation() -> (token: UUID, epoch: UInt64)? {
        guard !userOperationInFlight else { return nil }
        let operation = (token: UUID(), epoch: identityEpoch)
        userOperationInFlight = true
        userOperationToken = operation.token
        userOperationEpoch = operation.epoch
        return operation
    }

    private func endUserOperation(_ operation: (token: UUID, epoch: UInt64)) {
        guard userOperationToken == operation.token,
              userOperationEpoch == operation.epoch,
              identityEpoch == operation.epoch else { return }
        userOperationTask = nil
        userOperationToken = nil
        userOperationEpoch = nil
        userOperationInFlight = false
    }

    private func cancelUserOperation() {
        userOperationTask?.cancel()
        userOperationTask = nil
        userOperationToken = nil
        userOperationEpoch = nil
        userOperationInFlight = false
    }

    private func recordRefreshFailure(_ failure: CloudCheckFailure) {
        if let lastReceived {
            state.reconciliation = .stale(lastReceived, failure: failure)
        } else {
            state.reconciliation = .failed(kind: failure)
        }
    }
}

actor CloudAccountClient {
    private static let apiBaseURL = URL(string: "https://api.lastdb.com")!
    private static let maximumReplyBytes = 65_536
    private static let maximumAttempts = 3
    private static let defaultRetryDelayMilliseconds: UInt64 = 1_000
    private static let maximumRetryDelayMilliseconds: UInt64 = 30_000

    private let credentials = CloudCredentialStore()
    private let redirectBlocker: CloudRedirectBlocker
    private let session: URLSession
    private var retryNotBefore: [String: Date] = [:]

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        let redirectBlocker = CloudRedirectBlocker()
        self.redirectBlocker = redirectBlocker
        session = URLSession(
            configuration: configuration,
            delegate: redirectBlocker,
            delegateQueue: nil
        )
    }

    /// Read only the production stable catalog; verification happens before it is displayed.
    static func productionCatalogSource() -> CompatibleAppCatalogSource {
        let client = CloudAccountClient()
        return CompatibleAppCatalogSource(
            request: CompatibleAppCatalogRequest(channel: "stable", apiVersion: 6, environment: "prod"),
            trustedKeys: [
                Data(base64Encoded: "3xySKyIR6nD2GjBXq15Jp6UtkasK2+OAhCUEvBd60sw=")!,
                Data(base64Encoded: "Aq5Vuc7hp+XjgHxDxqaB2CpC72/8mclG90QrG9NUMkA=")!
            ],
            bytes: {
                AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                    let task = Task {
                        do {
                            let data = try await client.readProductionCatalog()
                            try Task.checkCancellation()
                            continuation.yield(data)
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
            }
        )
    }

    private func readProductionCatalog() async throws -> Data {
        let url = URL(string: "https://index.lastdb.com/store/v1/stable/api/6/store.signed.json")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse,
              http.url?.absoluteURL == url, http.statusCode == 200,
              http.expectedContentLength <= Int64(CompatibleAppCatalogVerifier.maximumEnvelopeBytes)
        else {
            throw CompatibleAppCatalogError.malformedEnvelope
        }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(Int(http.expectedContentLength))
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < CompatibleAppCatalogVerifier.maximumEnvelopeBytes else {
                throw CompatibleAppCatalogError.malformedEnvelope
            }
            data.append(byte)
        }
        return data
    }

    func hasSavedConnection() throws -> Bool {
        try credentials.load()?.apiKey != nil
    }

    func connect() async throws {
        var saved = try credentials.load() ?? CloudCredentials.fresh()
        if saved.pendingRegistration == nil {
            saved.pendingRegistration = try registrationOperation(identity: saved)
            try credentials.save(saved)
        }
        guard let operation = saved.pendingRegistration else {
            throw CloudAccountError.credentialStore
        }
        let reply: RegistrationReply
        do {
            reply = try await exchange(
                path: "/v5/auth/cli/register",
                method: "POST",
                bearer: nil,
                body: operation.body,
                headers: ["Idempotency-Key": operation.idempotencyKey],
                declaredRefusalStatuses: [400, 401, 409, 500, 503]
            )
        } catch let error as CloudAccountError {
            if error.endsRegistrationOperation {
                saved.pendingRegistration = nil
                try credentials.save(saved)
            }
            throw error
        }

        guard reply.accountID == (try saved.expectedAccountID),
              Self.validAPIKey(reply.apiKey) else {
            throw CloudAccountError.malformedReply
        }

        saved.apiKey = reply.apiKey
        saved.pendingRegistration = nil
        try credentials.save(saved)
    }

    private func registrationOperation(identity: CloudCredentials) throws -> PendingRegistration {
        let request = try registrationRequest(identity: identity)
        return PendingRegistration(
            body: request.body,
            idempotencyKey: UUID().uuidString.lowercased()
        )
    }

    func paymentStatus() async throws -> CloudPaymentStatusObservation {
        guard let saved = try credentials.load(),
              let apiKey = saved.apiKey else {
            throw CloudAccountError.signedOut
        }
        let response: CloudPaymentStatusResponse = try await exchange(
            path: "/v5/auth/payments/status",
            method: "GET",
            bearer: apiKey,
            body: nil,
            declaredRefusalStatuses: [401, 500, 503]
        )
        guard response.accountID == (try saved.expectedAccountID) else {
            throw CloudAccountError.malformedReply
        }
        return CloudPaymentStatusObservation(
            response: response,
            receivedAt: Date(),
            generation: 0,
            identityEpoch: 0
        )
    }

    private func registrationRequest(identity: CloudCredentials) throws -> RegistrationRequest {
        let timestamp = Int64(Date().timeIntervalSince1970)
        let nonce = try Self.randomBytes(count: 16).hexLowercased
        let message = RegistrationMessage(
            deviceID: identity.deviceID,
            environment: "prod",
            nonce: nonce,
            publicKey: try identity.publicKey.hexLowercased,
            timestamp: timestamp
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let messageBytes = try encoder.encode(message)
        var signedBytes = Data("cloud.register".utf8)
        signedBytes.append(0)
        signedBytes.append(messageBytes)
        let signature = try identity.privateKey.signature(for: signedBytes)
        let request = RegistrationRequest(
            deviceID: message.deviceID,
            environment: message.environment,
            nonce: message.nonce,
            publicKey: message.publicKey,
            signature: signature.base64EncodedString(),
            timestamp: message.timestamp
        )
        return try RegistrationRequest(request, body: encoder.encode(request))
    }

    private func exchange<Reply: Decodable>(
        path: String,
        method: String,
        bearer: String?,
        body: Data?,
        headers: [String: String] = [:],
        declaredRefusalStatuses: Set<Int>
    ) async throws -> Reply {
        guard let relativeURL = URL(string: path, relativeTo: Self.apiBaseURL) else {
            throw CloudAccountError.invalidEndpoint
        }
        let url = relativeURL.absoluteURL
        guard url.scheme == "https",
              url.host == Self.apiBaseURL.host else {
            throw CloudAccountError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        try await waitForRetryWindow(path: path)
        var attempt = 1
        do {
            while true {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse,
                      http.url?.absoluteURL == url else {
                    bytes.task.cancel()
                    throw CloudAccountError.malformedReply
                }
                guard http.expectedContentLength <= Int64(Self.maximumReplyBytes) else {
                    bytes.task.cancel()
                    throw CloudAccountError.malformedReply
                }
                var data = Data()
                if http.expectedContentLength > 0 {
                    data.reserveCapacity(Int(http.expectedContentLength))
                }
                for try await byte in bytes {
                    guard data.count < Self.maximumReplyBytes else {
                        bytes.task.cancel()
                        throw CloudAccountError.malformedReply
                    }
                    data.append(byte)
                }
                guard http.statusCode == 200 else {
                    let refusal = declaredRefusalStatuses.contains(http.statusCode)
                        ? try? JSONDecoder().decode(CloudAPIRefusal.self, from: data)
                        : nil
                    guard Self.shouldRetry(status: http.statusCode, refusal: refusal) else {
                        retryNotBefore[path] = nil
                        throw CloudAccountError.httpStatus(http.statusCode, refusal)
                    }
                    let delay = min(
                        refusal?.retryAfterMilliseconds
                            ?? Self.defaultRetryDelayMilliseconds,
                        Self.maximumRetryDelayMilliseconds
                    )
                    retryNotBefore[path] = Date().addingTimeInterval(
                        TimeInterval(delay) / 1_000
                    )
                    guard attempt < Self.maximumAttempts else {
                        throw CloudAccountError.httpStatus(http.statusCode, refusal)
                    }
                    attempt += 1
                    try await waitForRetryWindow(path: path)
                    continue
                }
                retryNotBefore[path] = nil
                do {
                    return try JSONDecoder().decode(Reply.self, from: data)
                } catch {
                    throw CloudAccountError.malformedReply
                }
            }
        } catch let error as CloudAccountError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                throw CloudAccountError.offline
            case .timedOut:
                throw CloudAccountError.timeout
            default:
                throw CloudAccountError.service
            }
        } catch {
            throw CloudAccountError.service
        }
    }

    private func waitForRetryWindow(path: String) async throws {
        guard let deadline = retryNotBefore[path] else { return }
        let delay = deadline.timeIntervalSinceNow
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        retryNotBefore[path] = nil
    }

    private static func shouldRetry(status: Int, refusal: CloudAPIRefusal?) -> Bool {
        guard let refusal, refusal.hasKnownCode else {
            return status == 429 || status == 503
        }
        return refusal.retryable
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw CloudAccountError.credentialStore
        }
        return Data(bytes)
    }

    private static func validAPIKey(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count)
            && value.unicodeScalars.allSatisfy { (33...126).contains($0.value) }
    }
}

enum CloudAccountError: Error {
    case signedOut
    case offline
    case timeout
    case service
    case malformedReply
    case invalidEndpoint
    case credentialStore
    case httpStatus(Int, CloudAPIRefusal?)

    var checkFailure: CloudCheckFailure {
        switch self {
        case .offline:
            return .offline
        case .timeout:
            return .timeout
        case .malformedReply, .invalidEndpoint:
            return .malformedReply
        case let .httpStatus(401, refusal) where refusal?.code == "auth_failed":
            return .authentication
        case .signedOut:
            return .authentication
        case .service, .credentialStore, .httpStatus:
            return .service
        }
    }

    fileprivate var endsRegistrationOperation: Bool {
        switch self {
        case let .httpStatus(status, refusal):
            guard let refusal else { return false }
            switch status {
            case 400, 401:
                return refusal.code == (status == 400 ? "invalid_request" : "auth_failed")
            case 409:
                return refusal.code == "conflict" && refusal.field == "nonce"
            default:
                return false
            }
        case .signedOut, .offline, .timeout, .service, .malformedReply,
             .invalidEndpoint, .credentialStore:
            return false
        }
    }
}

struct CloudAPIRefusal: Decodable {
    let code: String
    let message: String
    let retryable: Bool
    let retryAfterMilliseconds: UInt64?
    let requestID: String?
    let field: String?
    let check: String?

    fileprivate var hasKnownCode: Bool {
        Self.knownCodes.contains(code)
    }

    private static let knownCodes: Set<String> = [
        "auth_failed",
        "paid_account_required",
        "forbidden",
        "not_found",
        "conflict",
        "already_exists",
        "invalid_request",
        "rate_limited",
        "quota_exceeded",
        "internal",
        "unavailable",
        "app_api_version_mismatch",
        "app_not_found",
        "invalid_app_manifest",
        "listing_not_found",
        "version_not_found",
        "stale_publisher_key",
    ]

    private enum CodingKeys: String, CodingKey {
        case code
        case message
        case retryable
        case retryAfterMilliseconds = "retry_after_ms"
        case requestID = "request_id"
        case field
        case check
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        code = try values.decode(String.self, forKey: .code)
        message = try values.contains(.message)
            ? values.decode(String.self, forKey: .message)
            : ""
        retryable = try values.contains(.retryable)
            ? values.decode(Bool.self, forKey: .retryable)
            : false
        retryAfterMilliseconds = try values.decodeIfPresent(
            UInt64.self,
            forKey: .retryAfterMilliseconds
        )
        requestID = try values.decodeIfPresent(String.self, forKey: .requestID)
        field = try values.decodeIfPresent(String.self, forKey: .field)
        check = try values.decodeIfPresent(String.self, forKey: .check)
    }
}

private final class CloudRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct RegistrationMessage: Encodable {
    let deviceID: String
    let environment: String
    let nonce: String
    let publicKey: String
    let timestamp: Int64

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case environment
        case nonce
        case publicKey = "public_key"
        case timestamp
    }
}

private struct RegistrationRequest: Encodable {
    let deviceID: String
    let environment: String
    let nonce: String
    let publicKey: String
    let signature: String
    let timestamp: Int64
    fileprivate let body: Data

    init(
        deviceID: String,
        environment: String,
        nonce: String,
        publicKey: String,
        signature: String,
        timestamp: Int64
    ) {
        self.deviceID = deviceID
        self.environment = environment
        self.nonce = nonce
        self.publicKey = publicKey
        self.signature = signature
        self.timestamp = timestamp
        body = Data()
    }

    init(_ request: RegistrationRequest, body: Data) {
        deviceID = request.deviceID
        environment = request.environment
        nonce = request.nonce
        publicKey = request.publicKey
        signature = request.signature
        timestamp = request.timestamp
        self.body = body
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case environment
        case nonce
        case publicKey = "public_key"
        case signature
        case timestamp
    }
}

private struct RegistrationReply: Decodable {
    let apiKey: String
    let accountID: String

    enum CodingKeys: String, CodingKey {
        case apiKey = "api_key"
        case accountID = "account_id"
    }
}

private struct PendingRegistration: Codable {
    let body: Data
    let idempotencyKey: String
}

private struct CloudCredentials: Codable {
    let privateKeyData: Data
    let deviceID: String
    var apiKey: String?
    var pendingRegistration: PendingRegistration?

    static func fresh() -> CloudCredentials {
        CloudCredentials(
            privateKeyData: Curve25519.Signing.PrivateKey().rawRepresentation,
            deviceID: UUID().uuidString.lowercased(),
            apiKey: nil,
            pendingRegistration: nil
        )
    }

    var privateKey: Curve25519.Signing.PrivateKey {
        get throws {
            try Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)
        }
    }

    var publicKey: Data {
        get throws {
            try privateKey.publicKey.rawRepresentation
        }
    }

    var expectedAccountID: String {
        get throws {
            Data(SHA256.hash(data: try publicKey).prefix(16)).hexLowercased
        }
    }
}

private struct CloudCredentialStore {
    private let service = "com.edgevector.lastdbcloud.cloud-account"
    private let account = "native-identity-v1"

    func load() throws -> CloudCredentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw CloudAccountError.credentialStore
        }
        do {
            return try JSONDecoder().decode(CloudCredentials.self, from: data)
        } catch {
            throw CloudAccountError.credentialStore
        }
    }

    func save(_ value: CloudCredentials) throws {
        let data = try JSONEncoder().encode(value)
        let status = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecItemNotFound {
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw CloudAccountError.credentialStore
            }
        } else if status != errSecSuccess {
            throw CloudAccountError.credentialStore
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

private extension Data {
    var hexLowercased: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
