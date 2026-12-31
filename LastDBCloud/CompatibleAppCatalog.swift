import Combine
import CryptoKit
import Foundation

struct CompatibleAppCatalogRequest: Equatable {
    let channel: String
    let apiVersion: UInt
    let environment: String
}

struct CompatibleAppCatalogSnapshot: Equatable {
    let generatedAt: Date
    let expiresAt: Date
    let sequence: UInt64
    let apps: [CompatibleApp]
}

struct CompatibleApp: Equatable, Identifiable {
    let id: String
    let displayName: String?
    let category: String?
    let tags: [String]
    let nativeApps: [SignedNativeAppLink]

    var name: String { displayName ?? id }
}

struct SignedNativeAppLink: Equatable, Identifiable {
    let platform: String
    let url: URL

    var id: String { platform }

    init?(platform: String, rawURL: String) {
        guard Self.validPlatform(platform),
              rawURL.utf8.count <= 512,
              rawURL.hasPrefix("https://"),
              !rawURL.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0)
                      || CharacterSet.controlCharacters.contains($0)
              }),
              let url = URL(string: rawURL),
              Self.validURL(url, rawValue: rawURL, platform: platform)
        else {
            return nil
        }
        self.platform = platform
        self.url = url
    }

    private static func validPlatform(_ value: String) -> Bool {
        (1...24).contains(value.utf8.count)
            && value.utf8.allSatisfy { byte in
                (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 45
            }
    }

    private static func validURL(_ url: URL, rawValue: String, platform: String) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, let host = url.host, validHost(host) else {
            return false
        }
        let authority = rawValue.dropFirst("https://".count).prefix {
            $0 != "/" && $0 != "?" && $0 != "#"
        }
        guard String(authority) == host else { return false }
        switch platform {
        case "ios":
            return host == "apps.apple.com" || host == "testflight.apple.com"
        case "macos":
            return true
        default:
            return false
        }
    }

    private static func validHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.utf8.allSatisfy { byte in
                (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 45
            }
        }
    }
}

enum CompatibleAppCatalogState: Equatable {
    case notConfigured
    case loading
    case offline(lastVerified: CompatibleAppCatalogSnapshot?)
    case failed(lastVerified: CompatibleAppCatalogSnapshot?)
    case signatureInvalid
    case verified(CompatibleAppCatalogSnapshot)
}

enum CompatibleAppSupport: Equatable {
    case managedViaDevices
    case nativeOnly
    case incompatible
    case unknown
}

struct CompatibleAppPolicy: Equatable {
    let incompatibleAppIDs: Set<String>

    static let initial = CompatibleAppPolicy(
        incompatibleAppIDs: []
    )

    func support(for app: CompatibleApp) -> CompatibleAppSupport {
        if incompatibleAppIDs.contains(app.id) {
            return .incompatible
        }
        if app.id == "lastcorp" {
            return .managedViaDevices
        }
        if !app.nativeApps.isEmpty {
            return .nativeOnly
        }
        return .unknown
    }
}

enum CompatibleAppCatalogError: Error, Equatable {
    case malformedEnvelope
    case unknownSigningKey
    case invalidSignature
    case malformedDocument
    case wrongCatalog
    case expired
}

/// The source supplies bounded chunks from an explicitly configured signed catalog.
/// It must also bound its own buffering and stop producing when the stream is cancelled.
struct CompatibleAppCatalogSource {
    let request: CompatibleAppCatalogRequest
    let trustedKeys: [Data]
    let bytes: () -> AsyncThrowingStream<Data, Error>
}

@MainActor
final class CompatibleAppCatalogModel: ObservableObject {
    @Published private(set) var state: CompatibleAppCatalogState = .notConfigured
    private let source: CompatibleAppCatalogSource?
    private var lastVerified: CompatibleAppCatalogSnapshot?
    private var loading = false

    init(source: CompatibleAppCatalogSource? = nil) {
        self.source = source
    }

    var actions: CompatibleAppActions {
        CompatibleAppActions(retry: source == nil ? nil : { [weak self] in
            Task { await self?.load() }
        })
    }

    func load() async {
        guard let source, !loading else { return }
        loading = true
        state = .loading
        defer { loading = false }

        do {
            var envelope = Data()
            for try await chunk in source.bytes() {
                try Task.checkCancellation()
                guard chunk.count <= CompatibleAppCatalogVerifier.maximumEnvelopeBytes - envelope.count else {
                    throw CompatibleAppCatalogError.malformedEnvelope
                }
                envelope.append(chunk)
            }
            try Task.checkCancellation()
            let snapshot = try CompatibleAppCatalogVerifier.verify(
                envelope: envelope, trustedKeys: source.trustedKeys, request: source.request
            )
            lastVerified = snapshot
            state = .verified(snapshot)
        } catch is CancellationError {
            state = .failed(lastVerified: lastVerified)
        } catch let error as CompatibleAppCatalogError {
            switch error {
            case .invalidSignature, .unknownSigningKey:
                state = .signatureInvalid
            default:
                state = .failed(lastVerified: lastVerified)
            }
        } catch let error as URLError where error.code == .notConnectedToInternet {
            state = .offline(lastVerified: lastVerified)
        } catch {
            state = .failed(lastVerified: lastVerified)
        }
    }
}

struct CompatibleAppCatalogVerifier {
    private static let documentKind = "registry.store"
    private static let maximumPayloadBytes = 16 * 1024 * 1024
    private static let maximumEncodedPayloadBytes = ((maximumPayloadBytes + 2) / 3) * 4
    static let maximumEnvelopeBytes = maximumPayloadBytes / 3 * 4 + 65_536

    /// Verifies the registry envelope before decoding any catalog fields. The caller supplies
    /// keys and requested context from the same accepted environment configuration as LastDB.
    /// This type deliberately owns no endpoint, production key, cache, or download behavior.
    static func verify(
        envelope: Data,
        trustedKeys: [Data],
        request: CompatibleAppCatalogRequest,
        now: Date = .now
    ) throws -> CompatibleAppCatalogSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard envelope.count <= maximumEnvelopeBytes,
              let signed = try? decoder.decode(SignedEnvelope.self, from: envelope),
              signed.signature.alg == "ed25519",
              signed.payload.utf8.count <= maximumEncodedPayloadBytes,
              signed.signature.sig.utf8.count <= 88,
              let payload = Data(base64Encoded: signed.payload),
              payload.count <= maximumPayloadBytes,
              let signature = Data(base64Encoded: signed.signature.sig),
              signature.count == 64
        else {
            throw CompatibleAppCatalogError.malformedEnvelope
        }

        let digest = Data(SHA256.hash(data: payload))
        guard digest.hex == signed.signature.payloadSha256 else {
            throw CompatibleAppCatalogError.invalidSignature
        }
        guard let keyData = trustedKeys.first(where: { Data(SHA256.hash(data: $0)).hex == signed.signature.keyId }),
              keyData.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        else {
            throw CompatibleAppCatalogError.unknownSigningKey
        }

        var signedMessage = Data(documentKind.utf8)
        signedMessage.append(0)
        signedMessage.append(digest)
        guard key.isValidSignature(signature, for: signedMessage) else {
            throw CompatibleAppCatalogError.invalidSignature
        }

        guard let document = try? decoder.decode(StoreDocument.self, from: payload),
              let generatedAt = document.generatedAt.rfc3339Date,
              let expiresAt = document.expiresAt.rfc3339Date
        else {
            throw CompatibleAppCatalogError.malformedDocument
        }
        guard document.kind == documentKind,
              document.channel == request.channel,
              document.apiVersion == request.apiVersion,
              document.environment == request.environment
        else {
            throw CompatibleAppCatalogError.wrongCatalog
        }
        guard now <= expiresAt else {
            throw CompatibleAppCatalogError.expired
        }

        let categoryIDs = document.categories.map(\.id)
        guard (1...64).contains(categoryIDs.count),
              Set(categoryIDs).count == categoryIDs.count,
              categoryIDs.allSatisfy(validToken),
              document.categories.allSatisfy({ validCategoryName($0.name) }),
              document.apps.count == Set(document.apps.map(\.appId)).count
        else {
            throw CompatibleAppCatalogError.malformedDocument
        }

        let knownCategories = Set(categoryIDs)
        let apps = try document.apps.map { row in
            guard validAppID(row.appId),
                  row.category.map(knownCategories.contains) ?? true,
                  row.tags.count <= 5,
                  row.tags.allSatisfy(validToken),
                  row.tags == row.tags.sorted(),
                  Set(row.tags).count == row.tags.count,
                  row.nativeApps.count <= 8,
                  row.nativeApps.map(\.platform) == row.nativeApps.map(\.platform).sorted(),
                  Set(row.nativeApps.map(\.platform)).count == row.nativeApps.count
            else {
                throw CompatibleAppCatalogError.malformedDocument
            }
            let nativeApps = try row.nativeApps.map { link in
                guard let nativeApp = SignedNativeAppLink(
                    platform: link.platform,
                    rawURL: link.url
                )
                else {
                    throw CompatibleAppCatalogError.malformedDocument
                }
                return nativeApp
            }
            return CompatibleApp(
                id: row.appId,
                displayName: row.displayName,
                category: row.category,
                tags: row.tags,
                nativeApps: nativeApps
            )
        }

        return CompatibleAppCatalogSnapshot(
            generatedAt: generatedAt,
            expiresAt: expiresAt,
            sequence: document.seq,
            apps: apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        )
    }

    private static func validToken(_ value: String) -> Bool {
        (1...24).contains(value.utf8.count)
            && value.utf8.allSatisfy { byte in
                (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 45
            }
    }

    private static func validAppID(_ value: String) -> Bool {
        (1...40).contains(value.utf8.count)
            && value.lowercased() != "owner"
            && value.utf8.allSatisfy { byte in
                (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 45
            }
    }

    private static func validCategoryName(_ value: String) -> Bool {
        (1...40).contains(value.unicodeScalars.count)
            && !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
    }

}

private struct SignedEnvelope: Decodable {
    let payload: String
    let signature: Signature

    struct Signature: Decodable {
        let alg: String
        let keyId: String
        let payloadSha256: String
        let sig: String
    }
}

private struct StoreDocument: Decodable {
    let kind: String
    let channel: String
    let apiVersion: UInt
    let generatedAt: String
    let expiresAt: String
    let environment: String
    let seq: UInt64
    let categories: [Category]
    let apps: [App]

    struct Category: Decodable {
        let id: String
        let name: String
    }
    struct App: Decodable {
        let appId: String
        let displayName: String?
        let category: String?
        let tags: [String]
        let nativeApps: [NativeApp]

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            appId = try values.decode(String.self, forKey: .appId)
            displayName = try values.decodeIfPresent(String.self, forKey: .displayName)
            category = try values.decodeIfPresent(String.self, forKey: .category)
            tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
            nativeApps = try values.decodeIfPresent([NativeApp].self, forKey: .nativeApps) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case appId, displayName, category, tags, nativeApps
        }
    }
    struct NativeApp: Decodable {
        let platform: String
        let url: String
    }
}

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private extension String {
    var rfc3339Date: Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: self) ?? ISO8601DateFormatter().date(from: self)
    }
}
