import Foundation
import Testing
@testable import codexAppBar

actor StubCloudQuotaClient: AntigravityAccountQuotaClient {
    enum Behavior {
        case quota(remaining: Double, tier: String)
        case invalidGrant
    }

    private var behaviors: [String: Behavior] = [:]
    private(set) var fetchedEmails: [String] = []

    func set(_ behavior: Behavior, for email: String) {
        behaviors[email] = behavior
    }

    func fetchQuota(credentials: AntigravityCredentials, config: AntigravityOAuthConfig,
                    sampled: Date) async throws -> AntigravityCloudQuotaResponse {
        fetchedEmails.append(credentials.email)
        switch behaviors[credentials.email] ?? .quota(remaining: 0.75, tier: "g1-pro-tier") {
        case .invalidGrant:
            throw AntigravityCloudQuotaError.invalidRefreshToken
        case .quota(let remaining, let tier):
            let quota = AntigravityQuota(
                groups: [
                    .init(displayName: "Gemini", buckets: [.init(id: "gemini-5h", window: "5h", remainingFraction: remaining, resetTime: sampled.addingTimeInterval(3600).ISO8601Format())]),
                ],
                models: nil,
                lastUpdated: Int64(sampled.timeIntervalSince1970),
                subscriptionTier: "PRO",
                isForbidden: false,
                rawTier: tier
            )
            return AntigravityCloudQuotaResponse(
                observation: AntigravityQuotaObservation(email: credentials.email, sampled: sampled, quota: quota),
                accessToken: "fresh-access-\(credentials.email)",
                accessTokenExpiresAt: sampled.addingTimeInterval(3600),
                projectId: "proj-\(credentials.email)"
            )
        }
    }
}

private actor RecordedRequests {
    struct Entry: Sendable {
        let url: URL
        let userAgent: String?
        let authorization: String?
    }

    private(set) var entries: [Entry] = []

    func append(_ request: URLRequest) {
        entries.append(Entry(
            url: request.url!,
            userAgent: request.value(forHTTPHeaderField: "User-Agent"),
            authorization: request.value(forHTTPHeaderField: "Authorization")
        ))
    }
}

private nonisolated func jsonResponse(_ url: URL, status: Int, object: Any) throws -> (Data, URLResponse) {
    let data = try JSONSerialization.data(withJSONObject: object)
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    return (data, response)
}

@MainActor
struct AntigravityCloudQuotaTests {
    private nonisolated static let testOAuthConfig = AntigravityOAuthConfig(
        clientId: "test-client-id", clientSecret: "test-client-secret"
    )

    @Test func parsesCloudCodeModelsAndHandlesProto3OmittedZeroFraction() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fiveHourReset = now.addingTimeInterval(3600).ISO8601Format()
        let weeklyReset = now.addingTimeInterval(5 * 86400).ISO8601Format()
        let payload: [String: Any] = [
            "models": [
                "gemini-4-neon": [
                    "displayName": "Gemini 4 Neon",
                    "quotaInfo": ["remainingFraction": 0.62, "resetTime": fiveHourReset],
                ],
                "gemini-4-argon": [
                    "displayName": "Gemini 4 Argon",
                    // Proto3 omits remainingFraction when 0.
                    "quotaInfo": ["resetTime": weeklyReset],
                ],
                "claude-sonnet-4": [
                    "displayName": "Claude Sonnet 4",
                    "quotaInfo": ["remainingFraction": 0.85, "resetTime": fiveHourReset],
                ],
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let quota = try AntigravityCloudQuotaClient.parseAvailableModels(
            data, sampled: now, rawTier: "g1-ultra-tier", subscriptionTier: "ULTRA"
        )
        #expect(quota.plan == .ultra20x)
        #expect(quota.groups?.count == 2)
        let gemini = try #require(quota.groups?.first(where: { $0.id == "gemini" }))
        #expect(gemini.buckets.first(where: { $0.window == "5h" })?.remaining == 62)
        #expect(gemini.buckets.first(where: { $0.window == "weekly" })?.remaining == 0)
        let thirdParty = try #require(quota.groups?.first(where: { $0.id == "3p" }))
        #expect(thirdParty.buckets.first?.remaining == 85)
    }

    @Test func storeRefreshesBackupAccountWithoutMismatchedAccountAndMarksInvalidGrantExpired() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let alpha = try #require(AntigravityLoginIdentity("alpha@example.test"))
        let beta = try #require(AntigravityLoginIdentity("beta@example.test"))
        let library = AntigravityAccountLibrary(file: nil)
        try library.remember(alpha, at: now)
        let _ = try library.commitOAuthAccount(
            AntigravityOAuthTokens(email: beta.email, accessToken: "acc-b", refreshToken: "ref-b", idToken: "", expiresAt: nil),
            at: now
        )

        let cloud = StubCloudQuotaClient()
        await cloud.set(.quota(remaining: 0.42, tier: "g1-ultra-lite-tier"), for: beta.email)
        let store = AntigravityStore(
            library: library,
            desktop: TestAntigravityDesktop(.signedIn(alpha)),
            cloudClient: cloud,
            oauthConfig: { AntigravityOAuthConfig(clientId: "cid", clientSecret: "csec") },
            now: { now }
        )

        await store.checkDesktop(interactive: false)
        #expect(store.currentAccount?.identity == alpha)
        await store.refreshAccount(beta)
        #expect(store.quotaProblem == nil)
        #expect(store.currentAccount?.identity == alpha)
        #expect(store.accounts.first(where: { $0.identity == beta })?.quota?.minimumRemaining == 42)
        #expect(store.accounts.first(where: { $0.identity == beta })?.displayPlan == .ultra5x)
        #expect(library.credentials(for: beta)?.projectId == "proj-beta@example.test")

        await cloud.set(.invalidGrant, for: beta.email)
        await store.refreshAccount(beta)
        #expect(store.isTokenExpired(for: beta))
        #expect(store.quotaProblem != nil)
    }

    @Test func globalRefreshConcurrentlyUpdatesAllCredentialedAccounts() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let library = AntigravityAccountLibrary(file: nil)
        let one = try library.commitOAuthAccount(
            AntigravityOAuthTokens(email: "one@example.test", accessToken: "a1", refreshToken: "r1", idToken: "", expiresAt: nil),
            at: now
        )
        let two = try library.commitOAuthAccount(
            AntigravityOAuthTokens(email: "two@example.test", accessToken: "a2", refreshToken: "r2", idToken: "", expiresAt: nil),
            at: now
        )
        let cloud = StubCloudQuotaClient()
        await cloud.set(.quota(remaining: 0.9, tier: "g1-pro-tier"), for: one.email)
        await cloud.set(.quota(remaining: 0.25, tier: "g1-plus-tier"), for: two.email)
        let store = AntigravityStore(
            library: library,
            desktop: TestAntigravityDesktop(.signedOut),
            cloudClient: cloud,
            oauthConfig: { AntigravityOAuthConfig(clientId: "cid", clientSecret: "csec") },
            now: { now }
        )

        await store.refresh(force: true)
        #expect(store.accounts.first(where: { $0.identity == one })?.quota?.minimumRemaining == 90)
        #expect(store.accounts.first(where: { $0.identity == two })?.quota?.minimumRemaining == 25)
        #expect(store.backupAccounts.map(\.identity) == [one, two])
    }

    @Test func oauthConfigStoreRequiresConfigurationAndPrefersEnvironment() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let missingFile = folder.appendingPathComponent("missing-oauth.json")

        #expect(AntigravityOAuthConfigStore.load(file: missingFile, environment: [:]) == nil)

        let customFile = folder.appendingPathComponent("custom-oauth.json")
        try AntigravityOAuthConfigStore.save(
            AntigravityOAuthConfig(clientId: "file-id", clientSecret: "file-secret"),
            to: customFile
        )
        #expect(AntigravityOAuthConfigStore.load(file: customFile, environment: [:]) == AntigravityOAuthConfig(clientId: "file-id", clientSecret: "file-secret"))

        let envLoaded = AntigravityOAuthConfigStore.load(
            file: customFile,
            environment: [
                "ANTIGRAVITY_OAUTH_CLIENT_ID": "env-id",
                "ANTIGRAVITY_OAUTH_CLIENT_SECRET": "env-secret",
            ]
        )
        #expect(envLoaded == AntigravityOAuthConfig(clientId: "env-id", clientSecret: "env-secret"))
    }

    @Test func parseQuotaSummaryNormalizesWindowsAndRestoresProto3ZeroFractions() throws {
        let payload: [String: Any] = [
            "groups": [
                [
                    "displayName": "Gemini",
                    "buckets": [
                        ["bucketId": "gemini-5h", "window": "FIVE_HOUR", "remainingFraction": 0.45, "resetTime": "2026-12-06T12:00:00Z"],
                        // Proto3 omits zero-valued remainingFraction when resetTime is present.
                        ["bucketId": "gemini-weekly", "window": "WEEKLY", "resetTime": "2026-12-12T00:00:00Z"],
                    ],
                ],
                [
                    "displayName": "Ignored Empty",
                    "buckets": [
                        ["displayName": "missing everything"],
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let groups = try #require(AntigravityCloudQuotaClient.parseQuotaSummary(data))
        #expect(groups.count == 1)
        let gemini = try #require(groups.first)
        #expect(gemini.id == "gemini")
        #expect(gemini.displayBuckets.map(\.windowLabel) == ["5h", "7d"])
        #expect(gemini.displayBuckets.map(\.remaining) == [45, 0])
    }

    @Test func cloudClientUsesDailyThenSandboxWithHeadersRetries401AndIsolates3P() async throws {
        let now = Date(timeIntervalSince1970: 1_796_524_800)
        let recorder = RecordedRequests()

        let client = AntigravityCloudQuotaClient { request in
            await recorder.append(request)
            let url = request.url!
            let host = url.host ?? ""
            let path = url.path
            let auth = request.value(forHTTPHeaderField: "Authorization")

            if host == "oauth2.googleapis.com" {
                return try jsonResponse(url, status: 200, object: [
                    "access_token": "fresh-token",
                    "expires_in": 3600,
                ])
            }
            if auth == "Bearer stale-token" {
                return try jsonResponse(url, status: 401, object: ["error": "unauthorized"])
            }
            if path.contains("loadCodeAssist") {
                if host == "daily-cloudcode-pa.googleapis.com" {
                    return try jsonResponse(url, status: 500, object: ["error": "transient"])
                }
                return try jsonResponse(url, status: 200, object: [
                    "cloudaicompanionProject": "proj-123",
                    "paidTier": ["id": "g1-pro-tier", "name": "PRO"],
                ])
            }
            if path.contains("fetchAvailableModels") {
                if host == "daily-cloudcode-pa.googleapis.com" {
                    return try jsonResponse(url, status: 429, object: ["error": "rate_limited"])
                }
                return try jsonResponse(url, status: 200, object: [
                    "models": [
                        "gemini-4-neon": [
                            "displayName": "Gemini 4 Neon",
                            "quotaInfo": ["remainingFraction": 0.91, "resetTime": now.addingTimeInterval(3600).ISO8601Format()],
                        ],
                    ],
                ])
            }
            if path.contains("retrieveUserQuotaSummary") {
                return try jsonResponse(url, status: 200, object: [
                    "groups": [
                        [
                            "displayName": "Gemini",
                            "buckets": [
                                ["bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.88, "resetTime": now.addingTimeInterval(3600).ISO8601Format()],
                                ["bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.64, "resetTime": now.addingTimeInterval(400_000).ISO8601Format()],
                            ],
                        ],
                        [
                            "displayName": "Claude / GPT",
                            "buckets": [
                                ["bucketId": "3p-5h", "window": "5h", "remainingFraction": 1.0],
                            ],
                        ],
                    ],
                ])
            }
            Issue.record("Unexpected URL: \(url)")
            return try jsonResponse(url, status: 404, object: [:])
        }

        let creds = AntigravityCredentials(
            email: "user@example.test",
            accessToken: "stale-token",
            refreshToken: "1//ref-token",
            idToken: "",
            accessTokenExpiresAt: now.addingTimeInterval(3600),
            projectId: nil,
            tokenExpired: false
        )
        let response = try await client.fetchQuota(credentials: creds, config: Self.testOAuthConfig, sampled: now)
        #expect(response.accessToken == "fresh-token")
        #expect(response.projectId == "proj-123")
        #expect(response.observation.quota.plan == .pro)
        // 3P group should be stripped because fetchAvailableModels returned no Claude/GPT models.
        #expect(response.observation.quota.groups?.map(\.id) == ["gemini"])
        let gemini = try #require(response.observation.quota.groups?.first)
        #expect(gemini.displayBuckets.compactMap(\.remaining) == [88, 64])

        let entries = await recorder.entries
        let tokenCalls = entries.filter { $0.url.host == "oauth2.googleapis.com" }
        #expect(tokenCalls.count == 1)
        #expect(tokenCalls.first?.userAgent == AntigravityOAuthManager.oauthUserAgent)

        let cloudCalls = entries.filter { $0.url.host != "oauth2.googleapis.com" }
        #expect(cloudCalls.allSatisfy { $0.userAgent?.hasPrefix("antigravity/hub/") == true })
        let modelAndSummaryHosts = cloudCalls
            .filter { $0.url.path.contains("fetchAvailableModels") || $0.url.path.contains("retrieveUserQuotaSummary") }
            .compactMap(\.url.host)
        #expect(!modelAndSummaryHosts.contains("cloudcode-pa.googleapis.com"))
        #expect(modelAndSummaryHosts.contains("daily-cloudcode-pa.googleapis.com"))
        #expect(modelAndSummaryHosts.contains("daily-cloudcode-pa.sandbox.googleapis.com"))
    }

    @Test func cloudClientFallsBackToModelGroupsWhenSummaryUnavailableAndDetects403Forbidden() async throws {
        let now = Date(timeIntervalSince1970: 1_796_524_800)

        let fallbackClient = AntigravityCloudQuotaClient { request in
            let url = request.url!
            if url.path.contains("loadCodeAssist") {
                return try jsonResponse(url, status: 200, object: [:])
            }
            if url.path.contains("fetchAvailableModels") {
                return try jsonResponse(url, status: 200, object: [
                    "models": [
                        "gemini-4-neon": [
                            "displayName": "Gemini 4 Neon",
                            "quotaInfo": ["remainingFraction": 0.55, "resetTime": now.addingTimeInterval(3600).ISO8601Format()],
                        ],
                    ],
                ])
            }
            return try jsonResponse(url, status: 503, object: ["error": "unavailable"])
        }
        let creds = AntigravityCredentials(
            email: "user@example.test",
            accessToken: "ok-token",
            refreshToken: "1//ref-token",
            idToken: "",
            accessTokenExpiresAt: now.addingTimeInterval(3600),
            projectId: nil,
            tokenExpired: false
        )
        let fallbackResponse = try await fallbackClient.fetchQuota(credentials: creds, config: Self.testOAuthConfig, sampled: now)
        #expect(fallbackResponse.observation.quota.plan == .free)
        let fallbackRemaining = try #require(fallbackResponse.observation.quota.groups?.first?.buckets.first?.remaining)
        #expect(abs(fallbackRemaining - 55) < 0.001)

        #expect(fallbackResponse.usedModelFallback)
        let library = AntigravityAccountLibrary(file: nil)
        let identity = try library.commitOAuthAccount(.init(email: creds.email, accessToken: creds.accessToken,
             refreshToken: creds.refreshToken, idToken: "", expiresAt: nil), at: now)
        let cached = AntigravityQuota(groups: [.init(displayName: "Gemini", buckets: [
            .init(id: "gemini-5h", window: "5h", remainingFraction: 0.95, resetTime: nil),
            .init(id: "gemini-weekly", window: "weekly", remainingFraction: 0.79, resetTime: nil)
        ])], models: nil, lastUpdated: Int64(now.timeIntervalSince1970) - 60, subscriptionTier: nil, isForbidden: false)
        try library.setQuota(cached, for: identity)
        let store = AntigravityStore(library: library, desktop: TestAntigravityDesktop(.unavailable),
                                     cloudClient: fallbackClient, oauthConfig: { Self.testOAuthConfig }, now: { now })
        await store.refreshAccount(identity)
        #expect(store.accounts.first?.quota == cached)
        #expect(store.quotaError(for: identity) == AntigravityCloudQuotaError.summaryUnavailable.localizedDescription)

        let forbiddenClient = AntigravityCloudQuotaClient { request in
            let url = request.url!
            if url.path.contains("loadCodeAssist") {
                return try jsonResponse(url, status: 200, object: [:])
            }
            if url.path.contains("fetchAvailableModels") {
                return try jsonResponse(url, status: 200, object: ["models": [:]])
            }
            return try jsonResponse(url, status: 403, object: ["error": ["status": "PERMISSION_DENIED", "message": "VALIDATION_REQUIRED"]])
        }
        let forbiddenResponse = try await forbiddenClient.fetchQuota(credentials: creds, config: Self.testOAuthConfig, sampled: now)
        #expect(forbiddenResponse.observation.quota.isForbidden == true)
    }

    @Test func startupRefreshAlsoUpdatesCredentialedBackupAccounts() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let active = try #require(AntigravityLoginIdentity("active@example.test"))
        let backup = try #require(AntigravityLoginIdentity("backup@example.test"))
        let library = AntigravityAccountLibrary(file: nil)
        _ = try library.commitOAuthAccount(.init(email: active.email, accessToken: "acc", refreshToken: "ref", idToken: "", expiresAt: nil), at: now)
        let _ = try library.commitOAuthAccount(
            AntigravityOAuthTokens(email: backup.email, accessToken: "acc-b", refreshToken: "ref-b", idToken: "", expiresAt: nil),
            at: now
        )
        let cloud = StubCloudQuotaClient()
        await cloud.set(.quota(remaining: 0.82, tier: "g1-pro-tier"), for: active.email)
        await cloud.set(.quota(remaining: 0.67, tier: "g1-pro-tier"), for: backup.email)
        let store = AntigravityStore(
            library: library,
            desktop: TestAntigravityDesktop(.signedIn(active)),
            cloudClient: cloud,
            oauthConfig: { Self.testOAuthConfig },
            now: { now }
        )

        await store.refresh(minimumInterval: 120)
        #expect(store.currentAccount?.identity == active)
        #expect(store.currentAccount?.quota?.minimumRemaining == 82)
        #expect(store.accounts.first(where: { $0.identity == backup })?.quota?.minimumRemaining == 67)
        #expect(await cloud.fetchedEmails.sorted() == [active.email, backup.email])
    }

    @Test func clientConfigurationFailureDoesNotInvalidateUserCredentials() async throws {
        let client = AntigravityCloudQuotaClient { request in
            try jsonResponse(request.url!, status: 400, object: ["error": "unauthorized_client"])
        }
        await #expect(throws: AntigravityOAuthError.missingClientConfiguration) {
            _ = try await client.refreshAccessToken(refreshToken: "fixture", config: Self.testOAuthConfig)
        }
    }

    @Test func throttlingAndEmptyResponsesNeverBecomeZeroReadings() async throws {
        let credentials = AntigravityCredentials(email: "user@example.test", accessToken: "token", refreshToken: "fixture",
                                                 idToken: "", accessTokenExpiresAt: nil, projectId: nil, tokenExpired: false)
        for status in [429, 200] {
            let client = AntigravityCloudQuotaClient { request in
                try jsonResponse(request.url!, status: status, object: ["models": [:]])
            }
            let expected: AntigravityCloudQuotaError = status == 429 ? .rateLimited : .invalidResponse
            await #expect(throws: expected) {
                _ = try await client.fetchQuota(credentials: credentials, config: Self.testOAuthConfig)
            }
        }
    }
}
