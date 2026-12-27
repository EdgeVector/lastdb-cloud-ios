import CryptoKit
import Combine
import Foundation
import Security

@MainActor
final class CloudAccountModel: ObservableObject {
    @Published private(set) var state = CloudCommerceState.notConfigured

    private let client: CloudAccountClient
    private var lastReceived: CloudPaymentStatusObservation?
    private var identityOperationGeneration = 0
    private var refreshInFlight = false

    init(client: CloudAccountClient = CloudAccountClient()) {
        self.client = client
        Task { await restoreSavedConnection(generation: identityOperationGeneration) }
    }

    var actions: CloudCommerceActions {
        CloudCommerceActions(
            connect: { [weak self] in self?.startConnection() },
            retryCloud: state.identity == .signedIn
                ? { [weak self] in self?.startRefresh(reason: .manualRetry) }
                : nil
        )
    }

    private func restoreSavedConnection(generation: Int) async {
        do {
            let hasSavedConnection = try await client.hasSavedConnection()
            guard generation == identityOperationGeneration else { return }
            guard hasSavedConnection else {
                state.identity = .signedOut
                return
            }
            state.identity = .signedIn
            await refresh(reason: .foreground)
        } catch {
            guard generation == identityOperationGeneration else { return }
            state.identity = .connectionFailed(.unknown)
        }
    }

    private func startConnection() {
        guard state.identity != .connecting else { return }
        identityOperationGeneration &+= 1
        let generation = identityOperationGeneration
        state.identity = .connecting
        Task { await connect(generation: generation) }
    }

    private func connect(generation: Int) async {
        do {
            try await client.connect()
            guard generation == identityOperationGeneration else { return }
            state.identity = .signedIn
            await refresh(reason: .connect)
        } catch let error as CloudAccountError {
            guard generation == identityOperationGeneration else { return }
            state.identity = .connectionFailed(error.checkFailure)
        } catch {
            guard generation == identityOperationGeneration else { return }
            state.identity = .connectionFailed(.unknown)
        }
    }

    private func startRefresh(reason: CloudCheckReason) {
        guard state.identity == .signedIn else { return }
        Task { await refresh(reason: reason) }
    }

    private func refresh(reason: CloudCheckReason) async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer { refreshInFlight = false }

        state.reconciliation = .checking(reason: reason)
        do {
            let observation = try await client.paymentStatus()
            lastReceived = observation
            state.reconciliation = .received(observation, reason: reason)
        } catch let error as CloudAccountError {
            if error.checkFailure == .authentication {
                state.identity = .connectionFailed(.authentication)
            }
            recordRefreshFailure(error.checkFailure)
        } catch {
            recordRefreshFailure(.unknown)
        }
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
        return CloudPaymentStatusObservation(response: response, receivedAt: Date())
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
        case .signedOut, .service, .credentialStore, .httpStatus:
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
