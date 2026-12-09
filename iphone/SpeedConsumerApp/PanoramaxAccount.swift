import Foundation
import Security
import UIKit

struct PanoramaxTokenResponse: Decodable {
    let id: String
    let jwtToken: String
    let links: [Link]

    struct Link: Decodable {
        let href: URL
        let rel: String
    }

    enum CodingKeys: String, CodingKey {
        case id
        case jwtToken = "jwt_token"
        case links
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        jwtToken = try container.decode(String.self, forKey: .jwtToken)
        links = try container.decodeIfPresent([Link].self, forKey: .links) ?? []
    }

    var claimURL: URL? {
        links.first(where: { $0.rel == "claim" })?.href
    }
}

enum PanoramaxServiceConfiguration {
    static let instanceName = "panoramax.youspeed.de"
    static let origin = URL(string: "https://\(instanceName)")!
}

struct PanoramaxServerPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let origin: String
}

enum PanoramaxServerCatalog {
    static let presets: [PanoramaxServerPreset] = [
        PanoramaxServerPreset(id: "youspeed", name: "YouSpeed (panoramax.youspeed.de)", origin: PanoramaxServiceConfiguration.origin.absoluteString),
        PanoramaxServerPreset(id: "openstreetmap-france", name: "OpenStreetMap France (panoramax.openstreetmap.fr)", origin: "https://panoramax.openstreetmap.fr"),
    ]
}

@MainActor
final class PanoramaxAccountModel: ObservableObject {
    @Published var instanceOrigin: String {
        didSet {
            UserDefaults.standard.set(instanceOrigin, forKey: Self.originDefaultsKey)
            updateConnectionState()
        }
    }
    @Published private(set) var status = NSLocalizedString("panoramax.account.not_connected", comment: "")
    @Published private(set) var isConnected = false
    @Published private(set) var tokenID: String?
    @Published private(set) var isBusy = false

    private let credentials = PanoramaxCredentialStore()

    init() {
        let storedOrigin = UserDefaults.standard.string(forKey: Self.originDefaultsKey)
        instanceOrigin = PanoramaxServerCatalog.presets.first(where: { $0.origin == storedOrigin })?.origin
            ?? PanoramaxServiceConfiguration.origin.absoluteString
        updateConnectionState()
    }

    func connect() {
        guard !isBusy else { return }
        let origin = normalizedOrigin
        isBusy = true
        status = NSLocalizedString("panoramax.account.preparing_connection", comment: "")
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { isBusy = false }
            do {
                let response = try await Self.generateToken(origin: origin)
                try credentials.save(token: response.jwtToken, tokenID: response.id, origin: origin)
                tokenID = response.id
                isConnected = false
                status = NSLocalizedString("panoramax.account.confirm_in_browser", comment: "")
                if let claimURL = response.claimURL {
                    await UIApplication.shared.open(claimURL)
                }
            } catch {
                status = String(format: NSLocalizedString("panoramax.account.connection_failed", comment: ""),
                                error.localizedDescription)
            }
        }
    }

    func validateConnection() {
        guard !isBusy else { return }
        Task { @MainActor [weak self] in
            _ = await self?.validateConnectionAndWait()
        }
    }

    func validateConnectionAndWait() async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        let origin = normalizedOrigin
        guard let token = credentials.token(for: origin) else {
            updateConnectionState()
            return false
        }
        status = NSLocalizedString("panoramax.account.checking_connection", comment: "")
        do {
            try await Self.validate(token: token, origin: origin)
            isConnected = true
            status = NSLocalizedString("panoramax.account.connected", comment: "")
            return true
        } catch {
            isConnected = false
            status = NSLocalizedString("panoramax.account.unconfirmed_or_expired", comment: "")
            return false
        }
    }

    func disconnect() {
        let origin = normalizedOrigin
        let token = credentials.token(for: origin)
        let existingTokenID = credentials.tokenID(for: origin)
        credentials.delete(origin: origin)
        tokenID = nil
        isConnected = false
        status = NSLocalizedString("panoramax.account.disconnected", comment: "")
        if let token, let existingTokenID {
            Task {
                try? await Self.revoke(token: token, tokenID: existingTokenID, origin: origin)
            }
        }
    }

    var normalizedOrigin: URL {
        guard let url = URL(string: instanceOrigin),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            return PanoramaxServiceConfiguration.origin
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = ""
        let candidate = components?.url ?? PanoramaxServiceConfiguration.origin
        return PanoramaxServerCatalog.presets.first(where: { $0.origin == candidate.absoluteString })
            .flatMap { URL(string: $0.origin) } ?? PanoramaxServiceConfiguration.origin
    }

    var instanceName: String {
        PanoramaxServerCatalog.presets.first(where: { $0.origin == normalizedOrigin.absoluteString })?.name
            ?? normalizedOrigin.host ?? normalizedOrigin.absoluteString
    }

    func tokenForUpload() -> String? {
        credentials.token(for: normalizedOrigin)
    }

    private func updateConnectionState() {
        let origin = normalizedOrigin
        guard credentials.token(for: origin) != nil else {
            tokenID = nil
            isConnected = false
            status = NSLocalizedString("panoramax.account.not_connected", comment: "")
            return
        }
        isConnected = false
        tokenID = credentials.tokenID(for: origin)
        status = NSLocalizedString("panoramax.account.saved_authorization", comment: "")
    }

    private static let originDefaultsKey = "youspeed.panoramax.instance_origin"

    private static func generateToken(origin: URL) async throws -> PanoramaxTokenResponse {
        var request = URLRequest(url: origin.appendingPathComponent("api/auth/tokens/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTP(response)
        return try JSONDecoder().decode(PanoramaxTokenResponse.self, from: data)
    }

    private static func validate(token: String, origin: URL) async throws {
        var request = URLRequest(url: origin.appendingPathComponent("api/users/me"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        try validateHTTP(response)
    }

    private static func revoke(token: String, tokenID: String, origin: URL) async throws {
        var request = URLRequest(url: origin.appendingPathComponent("api/users/me/tokens/\(tokenID)"))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        try validateHTTP(response)
    }

    private static func validateHTTP(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AccountError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }

    enum AccountError: LocalizedError {
        case invalidOrigin
        case httpStatus(Int)

        var errorDescription: String? {
            switch self {
            case .invalidOrigin:
                return "Ungueltige Panoramax-Instanz"
            case .httpStatus(let status):
                return "HTTP \(status)"
            }
        }
    }
}

private final class PanoramaxCredentialStore {
    private let service = "de.youspeed.panoramax"

    func save(token: String, tokenID: String, origin: URL) throws {
        let account = origin.absoluteString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemDelete(query as CFDictionary)
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
            throw PanoramaxAccountModel.AccountError.invalidOrigin
        }
        UserDefaults.standard.set(tokenID, forKey: tokenIDKey(for: origin))
    }

    func token(for origin: URL) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: origin.absoluteString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func tokenID(for origin: URL) -> String? {
        UserDefaults.standard.string(forKey: tokenIDKey(for: origin))
    }

    func delete(origin: URL) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: origin.absoluteString
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: tokenIDKey(for: origin))
    }

    private func tokenIDKey(for origin: URL) -> String {
        "youspeed.panoramax.token_id.\(origin.absoluteString)"
    }
}
