import Foundation
import Security

enum ExternalProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case coolify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .coolify: return "Coolify"
        }
    }
}

struct ExternalConnectionConfiguration: Codable, Equatable, Identifiable, Sendable {
    static let defaultPollingIntervalSeconds = 10
    static let minimumPollingIntervalSeconds = 10
    static let maximumPollingIntervalSeconds = 300

    var id: String
    var provider: ExternalProviderKind
    var name: String
    var instanceURL: String
    var pollingIntervalSeconds: Int

    init(
        id: String = UUID().uuidString,
        provider: ExternalProviderKind = .coolify,
        name: String = "Coolify",
        instanceURL: String = "",
        pollingIntervalSeconds: Int = Self.defaultPollingIntervalSeconds
    ) {
        self.id = id
        self.provider = provider
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.instanceURL = instanceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pollingIntervalSeconds = min(
            Self.maximumPollingIntervalSeconds,
            max(Self.minimumPollingIntervalSeconds, pollingIntervalSeconds)
        )
    }

    func validatedOrigin() throws -> URL {
        guard let components = URLComponents(string: instanceURL),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              components.port.map({ (1...65_535).contains($0) }) ?? true,
              let origin = URL(string: "https://\(host.lowercased())\(components.port.map { ":\($0)" } ?? "")") else {
            throw ExternalConnectionError.invalidInstanceURL
        }
        return origin
    }
}

struct GlobalCoolifyDeploymentOverlayConfiguration: Codable, Equatable, Sendable {
    static let defaultSuccessDurationSeconds = 5
    static let minimumSuccessDurationSeconds = 1
    static let maximumSuccessDurationSeconds = 60

    var isEnabled: Bool
    var targetKey: Int
    var successDurationSeconds: Int

    static var defaults: GlobalCoolifyDeploymentOverlayConfiguration {
        GlobalCoolifyDeploymentOverlayConfiguration()
    }

    init(
        isEnabled: Bool = true,
        targetKey: Int = 6,
        successDurationSeconds: Int = Self.defaultSuccessDurationSeconds
    ) {
        self.isEnabled = isEnabled
        self.targetKey = min(6, max(1, targetKey))
        self.successDurationSeconds = min(
            Self.maximumSuccessDurationSeconds,
            max(Self.minimumSuccessDurationSeconds, successDurationSeconds)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, targetKey, successDurationSeconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            targetKey: try values.decodeIfPresent(Int.self, forKey: .targetKey) ?? 6,
            successDurationSeconds: try values.decodeIfPresent(Int.self, forKey: .successDurationSeconds)
                ?? Self.defaultSuccessDurationSeconds
        )
    }

    func validate() throws {
        guard (1...6).contains(targetKey),
              (Self.minimumSuccessDurationSeconds...Self.maximumSuccessDurationSeconds).contains(successDurationSeconds) else {
            throw ExternalConnectionError.invalidConfiguration
        }
    }
}

struct ExternalConnectionArchive: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var connections: [ExternalConnectionConfiguration]
    var globalDeploymentOverlay: GlobalCoolifyDeploymentOverlayConfiguration

    init(
        connections: [ExternalConnectionConfiguration] = [],
        globalDeploymentOverlay: GlobalCoolifyDeploymentOverlayConfiguration = .defaults
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.connections = connections
        self.globalDeploymentOverlay = globalDeploymentOverlay
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, connections, globalDeploymentOverlay
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        connections = try values.decode([ExternalConnectionConfiguration].self, forKey: .connections)
        globalDeploymentOverlay = try values.decodeIfPresent(
            GlobalCoolifyDeploymentOverlayConfiguration.self,
            forKey: .globalDeploymentOverlay
        ) ?? .defaults
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(connections, forKey: .connections)
        try values.encode(globalDeploymentOverlay, forKey: .globalDeploymentOverlay)
    }

    func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ExternalConnectionError.invalidConfiguration
        }
        try globalDeploymentOverlay.validate()
        var identifiers = Set<String>()
        for connection in connections {
            guard !connection.id.isEmpty,
                  identifiers.insert(connection.id).inserted,
                  !connection.name.isEmpty,
                  connection.pollingIntervalSeconds >= ExternalConnectionConfiguration.minimumPollingIntervalSeconds,
                  connection.pollingIntervalSeconds <= ExternalConnectionConfiguration.maximumPollingIntervalSeconds else {
                throw ExternalConnectionError.invalidConfiguration
            }
            _ = try connection.validatedOrigin()
        }
    }
}

enum ExternalConnectionError: Error, LocalizedError, Equatable {
    case invalidInstanceURL
    case invalidConfiguration
    case credentialUnavailable
    case credentialStoreFailure
    case invalidResponse
    case responseTooLarge
    case httpStatus(Int)
    case rateLimited(retryAfter: TimeInterval?)
    case transportUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidInstanceURL:
            return "Use the HTTPS origin of the Coolify instance, such as https://coolify.example.com."
        case .invalidConfiguration:
            return "The saved connection configuration is invalid."
        case .credentialUnavailable:
            return "The API token is unavailable in Keychain. Re-enter it in Connections."
        case .credentialStoreFailure:
            return "ShortDock could not access the saved API token in Keychain."
        case .invalidResponse:
            return "The provider returned an invalid response."
        case .responseTooLarge:
            return "The provider response exceeded the safe size limit."
        case .httpStatus(let status):
            switch status {
            case 401: return "Authentication failed. Check the API token."
            case 403: return "The token lacks read access to the selected Coolify resources."
            case 404: return "The Coolify resource was not found."
            case 429: return "Coolify rate limited the request. Polling will back off automatically."
            default: return "Coolify returned HTTP \(status)."
            }
        case .rateLimited:
            return "Coolify rate limited the request. Polling will wait before retrying."
        case .transportUnavailable:
            return "Coolify could not be reached. The last confirmed state is retained."
        }
    }
}

final class ExternalConnectionStore {
    let rootURL: URL
    private let fileManager: FileManager
    private var archiveURL: URL { rootURL.appendingPathComponent("Connections.json") }

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.rootURL = support.appendingPathComponent("ShortDock", isDirectory: true)
        }
    }

    func load() throws -> ExternalConnectionArchive {
        try ConfigurationFileLock.withExclusiveLock(rootURL: rootURL, fileManager: fileManager) {
            guard fileManager.fileExists(atPath: archiveURL.path) else { return ExternalConnectionArchive() }
            guard try archiveURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  try archiveURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw ExternalConnectionError.invalidConfiguration
            }
            let archive = try JSONDecoder().decode(ExternalConnectionArchive.self, from: Data(contentsOf: archiveURL))
            try archive.validate()
            return archive
        }
    }

    func save(_ archive: ExternalConnectionArchive) throws {
        try archive.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try ConfigurationFileLock.withExclusiveLock(rootURL: rootURL, fileManager: fileManager) {
            try AtomicConfigurationFile.replace(try encoder.encode(archive), at: archiveURL)
        }
    }
}

protocol ExternalCredentialStoring: Sendable {
    func credential(for connectionID: String) throws -> String?
    func setCredential(_ credential: String, for connectionID: String) throws
    func removeCredential(for connectionID: String) throws
}

struct KeychainCredentialStore: ExternalCredentialStoring {
    private static let service = "local.shortdock.external-connection"

    func credential(for connectionID: String) throws -> String? {
        var query = baseQuery(connectionID: connectionID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            throw ExternalConnectionError.credentialStoreFailure
        }
        return value
    }

    func setCredential(_ credential: String, for connectionID: String) throws {
        guard !credential.isEmpty, let data = credential.data(using: .utf8) else {
            throw ExternalConnectionError.credentialUnavailable
        }
        var query = baseQuery(connectionID: connectionID)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            query.merge(attributes) { _, new in new }
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
                throw ExternalConnectionError.credentialStoreFailure
            }
        } else if status != errSecSuccess {
            throw ExternalConnectionError.credentialStoreFailure
        }
    }

    func removeCredential(for connectionID: String) throws {
        let status = SecItemDelete(baseQuery(connectionID: connectionID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ExternalConnectionError.credentialStoreFailure
        }
    }

    private func baseQuery(connectionID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: connectionID,
        ]
    }
}

struct ExternalHTTPResponse: Sendable {
    let data: Data
    let statusCode: Int
    let finalURL: URL?
    let retryAfter: String?

    init(data: Data, statusCode: Int, finalURL: URL?, retryAfter: String? = nil) {
        self.data = data
        self.statusCode = statusCode
        self.finalURL = finalURL
        self.retryAfter = retryAfter
    }
}

protocol ExternalRequestTransport: Sendable {
    func execute(_ request: URLRequest) async throws -> ExternalHTTPResponse
}

private final class NoRedirectURLSessionDelegate: NSObject, URLSessionTaskDelegate {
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

final class URLSessionExternalRequestTransport: ExternalRequestTransport, @unchecked Sendable {
    private let session: URLSession
    private let delegate: NoRedirectURLSessionDelegate

    init(requestTimeout: TimeInterval = 8, resourceTimeout: TimeInterval = 15) {
        delegate = NoRedirectURLSessionDelegate()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = min(15, max(1, requestTimeout))
        configuration.timeoutIntervalForResource = min(30, max(2, resourceTimeout))
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func execute(_ request: URLRequest) async throws -> ExternalHTTPResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw ExternalConnectionError.invalidResponse }
            return ExternalHTTPResponse(
                data: data,
                statusCode: response.statusCode,
                finalURL: response.url,
                retryAfter: response.value(forHTTPHeaderField: "Retry-After")
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw ExternalConnectionError.transportUnavailable
        } catch {
            throw ExternalConnectionError.transportUnavailable
        }
    }
}

struct AuthenticatedExternalRequestClient: Sendable {
    static let maximumResponseBytes = 5 * 1_024 * 1_024

    let connection: ExternalConnectionConfiguration
    let transport: any ExternalRequestTransport

    init(
        connection: ExternalConnectionConfiguration,
        transport: any ExternalRequestTransport = URLSessionExternalRequestTransport()
    ) {
        self.connection = connection
        self.transport = transport
    }

    func get(path: [String], query: [URLQueryItem] = [], token: String) async throws -> Data {
        try Task.checkCancellation()
        guard !token.isEmpty else { throw ExternalConnectionError.credentialUnavailable }
        let origin = try connection.validatedOrigin()
        var components = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        var allowedPathCharacters = CharacterSet.urlPathAllowed
        allowedPathCharacters.remove(charactersIn: "/")
        let encodedPath = try path.map { component -> String in
            guard let encoded = component.addingPercentEncoding(withAllowedCharacters: allowedPathCharacters) else {
                throw ExternalConnectionError.invalidResponse
            }
            return encoded
        }
        components.path = "/api/v1/" + encodedPath.joined(separator: "/")
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url, Self.sameOrigin(url, origin) else {
            throw ExternalConnectionError.invalidInstanceURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try await transport.execute(request)
        try Task.checkCancellation()
        guard let finalURL = response.finalURL, Self.sameOrigin(finalURL, origin) else {
            throw ExternalConnectionError.invalidResponse
        }
        guard response.statusCode != 429 else {
            throw ExternalConnectionError.rateLimited(retryAfter: Self.retryDelay(response.retryAfter))
        }
        guard (200..<300).contains(response.statusCode) else {
            throw ExternalConnectionError.httpStatus(response.statusCode)
        }
        guard response.data.count <= Self.maximumResponseBytes else {
            throw ExternalConnectionError.responseTooLarge
        }
        return response.data
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && lhs.port == rhs.port
    }

    private static func retryDelay(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(value), seconds.isFinite {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        guard let retryDate = formatter.date(from: value) else { return nil }
        return max(0, retryDate.timeIntervalSince(now))
    }
}

enum ExternalPollingBackoff {
    static func delay(interval: TimeInterval, consecutiveFailures: Int) -> TimeInterval {
        let base = max(TimeInterval(ExternalConnectionConfiguration.minimumPollingIntervalSeconds), interval)
        guard consecutiveFailures > 0 else { return base }
        let exponent = min(10, max(0, consecutiveFailures - 1))
        return min(300, base * pow(2, Double(exponent)))
    }
}
