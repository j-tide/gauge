import AppKit
import Foundation

/// A Tools account selection alone may outlive a desktop login or refer to the CLI.
nonisolated struct AntigravityToolsQuota {
    struct Account: Equatable {
        let id: UUID
        let identity: AntigravityLoginIdentity
    }

    private struct Config: Decodable {
        struct Proxy: Decodable {
            let port: UInt16
            let admin_password: String?
            let api_key: String?
        }
        let proxy: Proxy
    }

    private struct DesktopProfile: Decodable {
        let email: String?
        enum CodingKeys: String, CodingKey { case email = "agy.onboarding.lastLoginUsername" }
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: PanelPreferences.toolsQuotaKey) }

    static func account(index: Data, desktopEmail: String?) -> Account? {
        guard let desktopEmail, let identity = AntigravityLoginIdentity(desktopEmail),
              let index = try? JSONDecoder().decode(AntigravityToolsSwitch.AccountIndex.self, from: index),
              let current = index.current_classic_account_id,
              let id = UUID(uuidString: current),
              let row = index.accounts.first(where: { $0.id == current }),
              row.disabled != true, AntigravityLoginIdentity(row.email) == identity else { return nil }
        return Account(id: id, identity: identity)
    }

    static func currentAccount() -> Account? {
        guard enabled else { return nil }
        let profileURL = DesktopDataPaths.current.home.appendingPathComponent("Library/Application Support/Antigravity/app_storage.json")
        guard let data = try? Data(contentsOf: profileURL),
              let profile = try? JSONDecoder().decode(DesktopProfile.self, from: data),
              let index = try? Data(contentsOf: AntigravityToolsSwitch.accountIndexURL()) else { return nil }
        return account(index: index, desktopEmail: profile.email)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = ["HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false]
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func read(expected: AntigravityLoginIdentity) async throws -> AntigravityQuotaObservation {
        guard let current = currentAccount(), current.identity == expected else { throw AntigravityQuotaReadError.mismatchedAccount }
        let file = AntigravityToolsSwitch.accountIndexURL().deletingLastPathComponent().appendingPathComponent("gui_config.json")
        guard let bytes = try? Data(contentsOf: file),
              let config = try? JSONDecoder().decode(Config.self, from: bytes).proxy,
              config.port > 0 else { throw AntigravityQuotaReadError.toolsUnavailable }
        let key = [config.admin_password, config.api_key].compactMap { $0 }.first { !$0.isEmpty }
        guard let key, key.rangeOfCharacter(from: .controlCharacters) == nil else { throw AntigravityQuotaReadError.toolsAuthorization }
        // Never send an admin credential to a different local service occupying the configured port.
        try await AntigravityToolsSwitch.verifyQuotaListener(port: config.port)
        let url = URL(string: "http://127.0.0.1:\(config.port)/api/accounts/\(current.id.uuidString.lowercased())/quota")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard currentAccount() == current else { throw AntigravityQuotaReadError.mismatchedAccount }
        return try observation(data: data, status: (response as? HTTPURLResponse)?.statusCode, identity: expected)
    }

    static func observation(data: Data, status: Int?, identity: AntigravityLoginIdentity) throws -> AntigravityQuotaObservation {
        if status == 401 || status == 403 { throw AntigravityQuotaReadError.toolsAuthorization }
        guard status == 200 else {
            let message = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
            if message.contains("invalid_grant") || message.contains("reauth") { throw AntigravityQuotaReadError.accountAuthorization }
            throw AntigravityQuotaReadError.toolsUnavailable
        }
        let quota = try JSONDecoder().decode(AntigravityQuota.self, from: data)
        guard quota.hasReadings, let sampled = quota.observedAt else { throw AntigravityQuotaReadError.toolsUnavailable }
        return .init(email: identity.email, sampled: sampled, quota: quota)
    }
}
