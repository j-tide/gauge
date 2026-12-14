import Foundation

nonisolated struct AntigravityQuotaObservation: Sendable {
    let email: String
    let sampled: Date
    let quota: AntigravityQuota
}

nonisolated struct AntigravityCloudQuotaResponse: Sendable {
    let observation: AntigravityQuotaObservation
    let accessToken: String
    let accessTokenExpiresAt: Date?
    let projectId: String?
    var usedModelFallback = false
}

nonisolated enum AntigravityCloudQuotaError: LocalizedError, Equatable {
    case invalidRefreshToken
    case unauthorized
    case summaryUnavailable
    case rateLimited
    case forbidden
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidRefreshToken:
            return L.zh ? "Antigravity 登录凭证已过期或被撤销，请重新授权。" : "Antigravity credentials expired or were revoked. Please reauthorize."
        case .summaryUnavailable:
            return L.zh ? "暂时无法获取完整额度，已保留上次读数。" : "Full quota unavailable. Showing the last reading."
        case .rateLimited:
            return L.zh ? "额度查询过于频繁，请稍后重试。" : "Too many quota requests. Try again later."
        case .forbidden:
            return L.zh ? "账号无法访问额度，请在 Google 检查账号状态。" : "Quota access denied. Check your Google account."
        case .unauthorized:
            return L.zh ? "Antigravity 授权无效，请重新授权。" : "Antigravity authorization is invalid. Please reauthorize."
        case .invalidResponse:
            return L.zh ? "Antigravity 额度接口返回格式异常。" : "Unexpected response from Antigravity quota API."
        }
    }
}

nonisolated protocol AntigravityAccountQuotaClient: Sendable {
    func fetchQuota(credentials: AntigravityCredentials, config: AntigravityOAuthConfig, sampled: Date) async throws -> AntigravityCloudQuotaResponse
}

nonisolated final class AntigravityCloudQuotaClient: AntigravityAccountQuotaClient, @unchecked Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let shared = AntigravityCloudQuotaClient()
    private static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    private static let loadCodeAssistURLs = [
        URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!,
        URL(string: "https://daily-cloudcode-pa.sandbox.googleapis.com/v1internal:loadCodeAssist")!,
        URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!,
    ]
    private static let fetchModelsURLs = [
        URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels")!,
        URL(string: "https://daily-cloudcode-pa.sandbox.googleapis.com/v1internal:fetchAvailableModels")!,
    ]
    private static let quotaSummaryURLs = [
        URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!,
        URL(string: "https://daily-cloudcode-pa.sandbox.googleapis.com/v1internal:retrieveUserQuotaSummary")!,
    ]
    static let oauthUserAgent = "vscode/1.X.X (Antigravity/4.3.0)"
    static let cloudCodeUserAgent = "antigravity/hub/2.34.0 (aidev_client; os_type=windows; arch=amd64; cl=1026637980)"

    private let transport: Transport

    init(transport: Transport? = nil) {
        self.transport = transport ?? { request in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.waitsForConnectivity = false
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            return try await session.data(for: request)
        }
    }

    func fetchQuota(credentials: AntigravityCredentials, config: AntigravityOAuthConfig,
                    sampled: Date = Date()) async throws -> AntigravityCloudQuotaResponse {
        var accessToken = credentials.accessToken
        var expiresAt = credentials.accessTokenExpiresAt

        if !credentials.isAccessTokenUsable(at: sampled) {
            let refreshed = try await refreshAccessToken(refreshToken: credentials.refreshToken, config: config, now: sampled)
            accessToken = refreshed.accessToken
            expiresAt = refreshed.expiresAt
        }

        do {
            return try await queryQuota(
                email: credentials.email,
                accessToken: accessToken,
                expiresAt: expiresAt,
                knownProjectId: credentials.projectId,
                sampled: sampled
            )
        } catch AntigravityCloudQuotaError.unauthorized where credentials.hasRefreshToken {
            let refreshed = try await refreshAccessToken(refreshToken: credentials.refreshToken, config: config, now: sampled)
            return try await queryQuota(
                email: credentials.email,
                accessToken: refreshed.accessToken,
                expiresAt: refreshed.expiresAt,
                knownProjectId: credentials.projectId,
                sampled: sampled
            )
        }
    }

    private func queryQuota(email: String, accessToken: String, expiresAt: Date?,
                            knownProjectId: String?, sampled: Date) async throws -> AntigravityCloudQuotaResponse {
        let assist = try await loadCodeAssist(accessToken: accessToken)
        let projectId = assist.projectId ?? knownProjectId

        func forbiddenResponse() -> AntigravityCloudQuotaResponse {
            let quota = AntigravityQuota(
                groups: nil,
                models: nil,
                lastUpdated: Int64(sampled.timeIntervalSince1970),
                subscriptionTier: assist.subscriptionTier,
                isForbidden: true,
                rawTier: assist.rawTier
            )
            return AntigravityCloudQuotaResponse(
                observation: AntigravityQuotaObservation(email: email, sampled: sampled, quota: quota),
                accessToken: accessToken,
                accessTokenExpiresAt: expiresAt,
                projectId: projectId
            )
        }

        let modelsData: Data
        switch try await fetchAvailableModels(accessToken: accessToken, projectId: projectId) {
        case .forbidden:
            return forbiddenResponse()
        case .data(let data):
            modelsData = data
        }

        let modelsQuota = try Self.parseAvailableModels(
            modelsData,
            sampled: sampled,
            rawTier: assist.rawTier,
            subscriptionTier: assist.subscriptionTier
        )

        var usedModelFallback = false
        let finalGroups: [AntigravityQuota.Group]?
        switch try await fetchQuotaSummary(accessToken: accessToken, projectId: projectId) {
        case .forbidden:
            return forbiddenResponse()
        case .groups(var summaryGroups):
            if let models = modelsQuota.models, !models.isEmpty {
                let hasThirdPartyModel = models.contains {
                    let lower = $0.name.lowercased()
                    return lower.contains("claude") || lower.contains("gpt")
                }
                if !hasThirdPartyModel {
                    summaryGroups.removeAll { Self.isThirdPartyGroup($0) }
                }
            }
            summaryGroups = Self.sortGroups(summaryGroups)
            usedModelFallback = summaryGroups.isEmpty
            finalGroups = usedModelFallback ? modelsQuota.groups : summaryGroups
        case .unavailable:
            usedModelFallback = true
            finalGroups = modelsQuota.groups
        }

        let quota = AntigravityQuota(
            groups: finalGroups,
            models: modelsQuota.models,
            lastUpdated: Int64(sampled.timeIntervalSince1970),
            subscriptionTier: assist.subscriptionTier,
            isForbidden: false,
            rawTier: assist.rawTier
        )
        guard quota.hasReadings else { throw AntigravityCloudQuotaError.invalidResponse }
        return AntigravityCloudQuotaResponse(
            observation: AntigravityQuotaObservation(email: email, sampled: sampled, quota: quota),
            accessToken: accessToken,
            accessTokenExpiresAt: expiresAt,
            projectId: projectId,
            usedModelFallback: usedModelFallback
        )
    }

    func verifyRefreshToken(_ token: String, config: AntigravityOAuthConfig) async throws -> AntigravityOAuthTokens {
        let access = try await refreshAccessToken(refreshToken: token, config: config)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let email = try await AntigravityOAuthManager.fetchUserEmail(accessToken: access.accessToken, session: session) else {
            throw AntigravityOAuthError.emailUnavailable
        }
        return AntigravityOAuthTokens(email: email, accessToken: access.accessToken, refreshToken: token,
                                      idToken: "", expiresAt: access.expiresAt)
    }

    func refreshAccessToken(refreshToken: String, config: AntigravityOAuthConfig,
                            now: Date = Date()) async throws -> (accessToken: String, expiresAt: Date?) {
        let trimmed = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AntigravityCloudQuotaError.invalidRefreshToken }

        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.oauthUserAgent, forHTTPHeaderField: "User-Agent")
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        let body = [
            "client_id": config.trimmed.clientId,
            "client_secret": config.trimmed.clientSecret,
            "refresh_token": trimmed,
            "grant_type": "refresh_token",
        ]
        request.httpBody = body
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw AntigravityCloudQuotaError.invalidResponse
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if http.statusCode == 429 { throw AntigravityCloudQuotaError.rateLimited }
        if let error = json["error"] as? String {
            switch error {
            case "invalid_grant": throw AntigravityCloudQuotaError.invalidRefreshToken
            case "unauthorized_client", "invalid_client": throw AntigravityOAuthError.missingClientConfiguration
            default: throw AntigravityCloudQuotaError.invalidResponse
            }
        }
        guard (200..<300).contains(http.statusCode),
              let accessToken = json["access_token"] as? String,
              !accessToken.isEmpty else {
            throw AntigravityCloudQuotaError.invalidResponse
        }
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue
        return (accessToken, expiresIn.map { now.addingTimeInterval($0) })
    }

    private struct CodeAssistInfo {
        let projectId: String?
        let rawTier: String?
        let subscriptionTier: String?
    }

    private enum ModelsFetchOutcome {
        case data(Data)
        case forbidden
    }

    private enum QuotaSummaryOutcome {
        case groups([AntigravityQuota.Group])
        case forbidden
        case unavailable
    }

    private func loadCodeAssist(accessToken: String) async throws -> CodeAssistInfo {
        let payload = try JSONSerialization.data(withJSONObject: ["metadata": ["ideType": "ANTIGRAVITY"]])
        for url in Self.loadCodeAssistURLs {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(Self.cloudCodeUserAgent, forHTTPHeaderField: "User-Agent")
            request.httpBody = payload

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await transport(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
            guard let http = response as? HTTPURLResponse else {
                continue
            }
            if http.statusCode == 401 { throw AntigravityCloudQuotaError.unauthorized }
            guard (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            let projectId: String?
            if let text = json["cloudaicompanionProject"] as? String, !text.isEmpty {
                projectId = text
            } else if let obj = json["cloudaicompanionProject"] as? [String: Any],
                      let id = obj["id"] as? String, !id.isEmpty {
                projectId = id
            } else {
                projectId = nil
            }

            let (rawTier, subscriptionTier) = Self.extractTier(from: json)
            return CodeAssistInfo(projectId: projectId, rawTier: rawTier, subscriptionTier: subscriptionTier)
        }
        return CodeAssistInfo(projectId: nil, rawTier: nil, subscriptionTier: nil)
    }

    private static func extractTier(from json: [String: Any]) -> (rawTier: String?, subscriptionTier: String?) {
        func fields(in tier: [String: Any]?) -> (id: String?, name: String?) {
            let id = (tier?["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (tier?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (id?.isEmpty == false ? id : nil, name?.isEmpty == false ? name : nil)
        }

        let paid = fields(in: json["paidTier"] as? [String: Any])
        if paid.id != nil || paid.name != nil {
            return (paid.id ?? paid.name, paid.name)
        }
        let current = fields(in: json["currentTier"] as? [String: Any])
        if current.id != nil || current.name != nil {
            return (current.id ?? current.name, current.name)
        }
        if let allowed = json["allowedTiers"] as? [[String: Any]],
           let free = allowed.first(where: {
               ($0["id"] as? String) == "free-tier" || ($0["isDefault"] as? Bool) == true
           }) {
            let resolved = fields(in: free)
            if resolved.id != nil || resolved.name != nil {
                return (resolved.id ?? resolved.name, resolved.name ?? "FREE")
            }
        }
        return ("free-tier", "FREE")
    }

    private func fetchAvailableModels(accessToken: String, projectId: String?) async throws -> ModelsFetchOutcome {
        var payload: [String: Any] = [:]
        if let projectId, !projectId.isEmpty {
            payload["project"] = projectId
        }
        let body = try JSONSerialization.data(withJSONObject: payload)

        var lastError: Error = AntigravityCloudQuotaError.invalidResponse
        for (index, url) in Self.fetchModelsURLs.enumerated() {
            let hasNext = index + 1 < Self.fetchModelsURLs.count
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(Self.cloudCodeUserAgent, forHTTPHeaderField: "User-Agent")
            request.httpBody = body

            do {
                let (data, response) = try await transport(request)
                guard let http = response as? HTTPURLResponse else {
                    if hasNext { continue }
                    throw AntigravityCloudQuotaError.invalidResponse
                }
                if http.statusCode == 401 { throw AntigravityCloudQuotaError.unauthorized }
                if http.statusCode == 403 { return .forbidden }
                if http.statusCode == 429 && !hasNext { throw AntigravityCloudQuotaError.rateLimited }
                if (200..<300).contains(http.statusCode) { return .data(data) }
                if hasNext && (http.statusCode == 429 || (500..<600).contains(http.statusCode)) {
                    lastError = AntigravityCloudQuotaError.invalidResponse
                    continue
                }
                throw AntigravityCloudQuotaError.invalidResponse
            } catch let error as AntigravityCloudQuotaError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if hasNext { continue }
                throw error
            }
        }
        throw lastError
    }

    private func fetchQuotaSummary(accessToken: String, projectId: String?) async throws -> QuotaSummaryOutcome {
        var payload: [String: Any] = [:]
        if let projectId, !projectId.isEmpty {
            payload["project"] = projectId
        }
        let body = try JSONSerialization.data(withJSONObject: payload)

        for url in Self.quotaSummaryURLs {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(Self.cloudCodeUserAgent, forHTTPHeaderField: "User-Agent")
            request.httpBody = body

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await transport(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
            guard let http = response as? HTTPURLResponse else {
                continue
            }
            if http.statusCode == 401 { throw AntigravityCloudQuotaError.unauthorized }
            if http.statusCode == 403 {
                let message = String(decoding: data, as: UTF8.self).lowercased()
                if Self.isLocationUnsupportedBody(message) {
                    continue
                }
                if Self.isForbiddenSummaryBody(message) {
                    return .forbidden
                }
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                continue
            }
            if let groups = Self.parseQuotaSummary(data), !groups.isEmpty {
                return .groups(groups)
            }
        }
        return .unavailable
    }

    private static func isLocationUnsupportedBody(_ lowercased: String) -> Bool {
        lowercased.contains("location is not supported")
            || lowercased.contains("unsupported_location")
            || lowercased.contains("region is not supported")
    }

    private static func isForbiddenSummaryBody(_ lowercased: String) -> Bool {
        lowercased.contains("validation_required")
            || lowercased.contains("validation_url")
            || lowercased.contains("verify your account")
            || lowercased.contains("further action is required")
            || lowercased.contains("tos_violation")
            || lowercased.contains("terms of service")
            || lowercased.contains("not eligible for antigravity")
            || lowercased.contains("not eligible for gemini code assist")
            || lowercased.contains("account_suspended")
            || lowercased.contains("account_disabled")
    }

    static func parseQuotaSummary(_ data: Data) -> [AntigravityQuota.Group]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawGroups = json["groups"] as? [[String: Any]] else {
            return nil
        }

        let groups: [AntigravityQuota.Group] = rawGroups.compactMap { rawGroup in
            let rawDisplayName = (rawGroup["displayName"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawBuckets = (rawGroup["buckets"] as? [[String: Any]]) ?? []
            let buckets: [AntigravityQuota.Bucket] = rawBuckets.compactMap { rawBucket in
                let rawBucketID = (rawBucket["bucketId"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let rawWindow = (rawBucket["window"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let normalizedWindow = normalizeSummaryWindow(rawWindow)
                let resetTime = (rawBucket["resetTime"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let normalizedReset = (resetTime?.isEmpty == false) ? resetTime : nil
                let rawFraction = (rawBucket["remainingFraction"] as? NSNumber)?.doubleValue

                // Proto3 omits zero-valued fields; a non-empty resetTime or bucketId+window means 0%.
                let fraction: Double?
                if let rawFraction, rawFraction.isFinite {
                    fraction = min(max(rawFraction, 0), 1)
                } else if normalizedReset != nil || (!rawBucketID.isEmpty && !normalizedWindow.isEmpty) {
                    fraction = 0
                } else {
                    fraction = nil
                }
                guard let fraction else { return nil }

                let resolvedBucketID: String
                if !rawBucketID.isEmpty {
                    resolvedBucketID = rawBucketID
                } else {
                    let prefix = inferredSummaryGroupPrefix(displayName: rawDisplayName) ?? "group"
                    let suffix = normalizedWindow.isEmpty ? "quota" : normalizedWindow
                    resolvedBucketID = "\(prefix)-\(suffix)"
                }

                return AntigravityQuota.Bucket(
                    id: resolvedBucketID,
                    window: normalizedWindow,
                    remainingFraction: fraction,
                    resetTime: normalizedReset
                )
            }
            guard !buckets.isEmpty else { return nil }

            let displayName: String
            if !rawDisplayName.isEmpty {
                displayName = rawDisplayName
            } else {
                let probe = AntigravityQuota.Group(displayName: "", buckets: buckets)
                switch probe.id {
                case "gemini": displayName = "Gemini"
                case "3p": displayName = "Claude / GPT"
                default: displayName = probe.id
                }
            }
            return AntigravityQuota.Group(displayName: displayName, buckets: buckets)
        }

        return groups.isEmpty ? nil : groups
    }

    private static func normalizeSummaryWindow(_ raw: String) -> String {
        switch raw.lowercased() {
        case "5h", "fivehour", "five_hour", "5_hours": return "5h"
        case "weekly", "7d", "seven_day", "7_days": return "weekly"
        default: return raw
        }
    }

    private static func inferredSummaryGroupPrefix(displayName: String) -> String? {
        let lower = displayName.lowercased()
        if lower.contains("gemini") { return "gemini" }
        if lower.contains("claude") || lower.contains("gpt") || lower.contains("3p") { return "3p" }
        let cleaned = lower.filter { $0.isLetter || $0.isNumber }
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func isThirdPartyGroup(_ group: AntigravityQuota.Group) -> Bool {
        if group.id == "3p" { return true }
        let lower = group.displayName.lowercased()
        return lower.contains("claude") || lower.contains("gpt") || lower.contains("3p")
    }

    private static func sortGroups(_ groups: [AntigravityQuota.Group]) -> [AntigravityQuota.Group] {
        func priority(_ group: AntigravityQuota.Group) -> Int {
            if group.id == "gemini" { return 0 }
            if isThirdPartyGroup(group) { return 1 }
            return 2
        }
        return groups.enumerated().sorted { lhs, rhs in
            let lp = priority(lhs.element)
            let rp = priority(rhs.element)
            return lp != rp ? lp < rp : lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func parseAvailableModels(_ data: Data, sampled: Date, rawTier: String?,
                                     subscriptionTier: String?) throws -> AntigravityQuota {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelsMap = json["models"] as? [String: Any] else {
            throw AntigravityCloudQuotaError.invalidResponse
        }

        var parsedModels: [AntigravityQuota.Model] = []
        var bucketMap: [String: [String: (fraction: Double, reset: String?)]] = [:]

        for modelID in modelsMap.keys.sorted() {
            guard let info = modelsMap[modelID] as? [String: Any],
                  let quotaInfo = info["quotaInfo"] as? [String: Any] else {
                continue
            }
            let resetTime = quotaInfo["resetTime"] as? String
            let rawFraction = (quotaInfo["remainingFraction"] as? NSNumber)?.doubleValue
            // Proto3 omits zero-valued fields on the wire; a quotaInfo with resetTime but no remainingFraction means 0%.
            let fraction: Double?
            if let rawFraction, (0...1).contains(rawFraction) {
                fraction = rawFraction
            } else if quotaInfo["remainingFraction"] == nil && resetTime != nil {
                fraction = 0
            } else {
                fraction = nil
            }
            guard let fraction else { continue }

            let displayName = (info["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (displayName?.isEmpty == false) ? displayName! : modelID
            parsedModels.append(AntigravityQuota.Model(name: name, percentage: fraction * 100, resetTime: resetTime))

            guard let groupKey = classifyGroup(modelID: modelID, displayName: name) else { continue }
            let window: String
            if let resetTime, let resetDate = try? Date(resetTime, strategy: .iso8601),
               resetDate.timeIntervalSince(sampled) > 24 * 3600 {
                window = "weekly"
            } else {
                window = "5h"
            }

            if let existing = bucketMap[groupKey]?[window] {
                if fraction < existing.fraction || (fraction == existing.fraction && existing.reset == nil) {
                    bucketMap[groupKey, default: [:]][window] = (fraction, resetTime)
                }
            } else {
                bucketMap[groupKey, default: [:]][window] = (fraction, resetTime)
            }
        }

        let groups = ["gemini", "3p"].compactMap { key -> AntigravityQuota.Group? in
            guard let windows = bucketMap[key], !windows.isEmpty else { return nil }
            let buckets = windows.keys.sorted().map { window in
                let value = windows[window]!
                return AntigravityQuota.Bucket(
                    id: "\(key)-\(window)",
                    window: window,
                    remainingFraction: value.fraction,
                    resetTime: value.reset
                )
            }
            return AntigravityQuota.Group(
                displayName: key == "gemini" ? "Gemini" : "Claude / GPT",
                buckets: buckets
            )
        }

        return AntigravityQuota(
            groups: groups.isEmpty ? nil : groups,
            models: parsedModels.isEmpty ? nil : parsedModels,
            lastUpdated: Int64(sampled.timeIntervalSince1970),
            subscriptionTier: subscriptionTier,
            isForbidden: false,
            rawTier: rawTier
        )
    }

    private static func classifyGroup(modelID: String, displayName: String) -> String? {
        let text = (modelID + " " + displayName).lowercased()
        if text.contains("gemini") { return "gemini" }
        if text.contains("claude") || text.contains("gpt") || text.contains("opus")
            || text.contains("sonnet") || text.contains("haiku") || text.contains("o1")
            || text.contains("o3") || text.contains("o4") {
            return "3p"
        }
        return nil
    }
}
