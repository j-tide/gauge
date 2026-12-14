import Foundation

/// A Tools account selection alone may outlive a desktop login or refer to the CLI.
nonisolated struct AntigravityDesktopProfile {
    struct Account: Equatable {
        let id: UUID
        let identity: AntigravityLoginIdentity
    }

    private struct DesktopProfile: Decodable {
        let email: String?
        enum CodingKeys: String, CodingKey { case email = "agy.onboarding.lastLoginUsername" }
    }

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
        let profileURL = DesktopDataPaths.current.home.appendingPathComponent("Library/Application Support/Antigravity/app_storage.json")
        guard let data = try? Data(contentsOf: profileURL),
              let profile = try? JSONDecoder().decode(DesktopProfile.self, from: data),
              let index = try? Data(contentsOf: AntigravityToolsSwitch.accountIndexURL()) else { return nil }
        return account(index: index, desktopEmail: profile.email)
    }
}
