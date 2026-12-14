import Foundation
import Testing
@testable import codexAppBar

private actor DelayedQuotaClient: AntigravityAccountQuotaClient {
    private var pending: CheckedContinuation<Void, Never>?
    private(set) var calls = 0
    func resume() { pending?.resume(); pending = nil }

    func fetchQuota(credentials: AntigravityCredentials, config: AntigravityOAuthConfig,
                    sampled: Date) async throws -> AntigravityCloudQuotaResponse {
        calls += 1
        await withCheckedContinuation { pending = $0 }
        return try await StubCloudQuotaClient().fetchQuota(credentials: credentials, config: config, sampled: sampled)
    }
}

@MainActor
struct CloudRefreshTests {
    private let config = AntigravityOAuthConfig(clientId: "id", clientSecret: "secret")

    private func add(_ library: AntigravityAccountLibrary, email: String = "first@example.test",
                     token: String = "refresh") throws -> AntigravityLoginIdentity {
        try library.commitOAuthAccount(.init(email: email, accessToken: "access", refreshToken: token,
                                             idToken: "", expiresAt: nil), at: .now)
    }

    @Test func missingDesktopAndPermissionDoNotPreventRefresh() async throws {
        let library = AntigravityAccountLibrary(file: nil)
        let account = try add(library)
        let desktop = TestAntigravityDesktop(.unavailable)
        await desktop.setObservationError(.accessibility)
        let cloud = StubCloudQuotaClient()
        let store = AntigravityStore(library: library, desktop: desktop, cloudClient: cloud, oauthConfig: { [config] in config })
        await store.refresh(minimumInterval: 30)
        await store.refresh(minimumInterval: 30)
        #expect(await cloud.fetchedEmails == [account.email])
        #expect(store.currentAccount == nil)
        #expect(store.accounts.first?.quota?.minimumRemaining == 75)
        await store.refreshAccount(account)
        #expect(await cloud.fetchedEmails.count == 2)
        #expect(await desktop.observations == [false])
        #expect(await desktop.requests.isEmpty)
    }

    @Test func timerTickDoesNotDoubleThrottleTheSelectedInterval() async throws {
        let library = AntigravityAccountLibrary(file: nil)
        _ = try add(library)
        var date = Date()
        let cloud = StubCloudQuotaClient()
        let store = AntigravityStore(library: library, desktop: TestAntigravityDesktop(.unavailable),
                                     cloudClient: cloud, oauthConfig: { [config] in config }, now: { date })
        await store.refresh()
        date.addTimeInterval(29.8)
        await store.refresh()
        await store.refresh(minimumInterval: 30)
        #expect(await cloud.fetchedEmails.count == 2)
    }

    @Test func batchErrorsSurviveOtherSuccessAndRecoverIndependently() async throws {
        let library = AntigravityAccountLibrary(file: nil)
        let one = try add(library)
        let two = try add(library, email: "second@example.test")
        let cloud = StubCloudQuotaClient()
        let desktop = TestAntigravityDesktop(.signedIn(one))
        let store = AntigravityStore(library: library, desktop: desktop, cloudClient: cloud, oauthConfig: { [config] in config })
        await store.refresh(force: true)
        let old = store.currentAccount?.quota
        await cloud.set(.invalidGrant, for: one.email)
        await store.refresh(force: true)
        await store.refreshAccount(two)
        #expect(store.quotaProblem != nil)
        #expect(store.currentAccount?.quota == old)
        #expect(store.isTokenExpired(for: one))
        #expect(!store.isTokenExpired(for: two))
        await desktop.show(.signedOut)
        await cloud.set(.quota(remaining: 0.5, tier: "pro"), for: one.email)
        await store.refresh(force: true)
        #expect(store.currentAccount == nil)
        #expect(store.quotaProblem == nil)
        #expect(!store.isTokenExpired(for: one))
        #expect(store.accounts.first?.quota?.minimumRemaining == 50)
    }

    @Test func duplicateAndLateResultsNeverReplaceNewCredentials() async throws {
        let library = AntigravityAccountLibrary(file: nil)
        let account = try add(library)
        let cloud = DelayedQuotaClient()
        let store = AntigravityStore(library: library, desktop: TestAntigravityDesktop(.unavailable),
                                     cloudClient: cloud, oauthConfig: { [config] in config })
        let pending = Task { await store.refreshAccount(account) }
        while await cloud.calls == 0 { await Task.yield() }
        await store.refreshAccount(account)
        _ = try add(library, token: "replacement")
        await cloud.resume()
        await pending.value
        #expect(await cloud.calls == 1)
        #expect(store.accounts.first?.quota == nil)
        #expect(library.credentials(for: account)?.refreshToken == "replacement")
        #expect(store.refreshingAccounts.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GAUGE_TEST_LIVE_CLOUD_QUOTA"] == "1"))
    func liveCloudRefreshPersistsWithoutDesktop() async throws {
        let original = AntigravityAccountLibrary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("accounts.json")
        let isolated = AntigravityAccountLibrary(file: file)
        for entry in original.entries {
            guard let credentials = original.credentials(for: entry.identity), credentials.hasRefreshToken else { continue }
            _ = try isolated.commitOAuthAccount(.init(email: entry.email, accessToken: "",
                refreshToken: credentials.refreshToken, idToken: "", expiresAt: nil), at: .now)
        }
        try #require(!isolated.entries.isEmpty)
        let desktop = TestAntigravityDesktop(.unavailable)
        let store = AntigravityStore(library: isolated, desktop: desktop)
        await store.refresh(force: true)
        #expect(store.currentAccount == nil)
        #expect(await desktop.requests.isEmpty)
        let refreshSucceeded = store.quotaProblem == nil
        #expect(refreshSucceeded, "One or more cloud quota requests failed.")
        let reloaded = AntigravityAccountLibrary(file: file)
        #expect(reloaded.entries.count == isolated.entries.count)
        for entry in reloaded.entries {
            let usable = reloaded.credentials(for: entry.identity)?.isAccessTokenUsable() == true
            let windows = entry.quota?.groups?.flatMap(\.buckets).filter { $0.remaining != nil }.map(\.window) ?? []
            #expect(usable)
            #expect(windows.contains("5h") && windows.contains("weekly"))
        }
    }
}
