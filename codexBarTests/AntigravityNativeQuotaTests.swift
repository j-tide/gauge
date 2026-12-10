import Foundation
import Testing
@testable import codexAppBar

struct AntigravityNativeQuotaTests {
    @Test func startupUsesConfirmedDesktopGeminiQuota() async throws {
        let identity = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let reader = AntigravityQuotaReader()
        let sample = try await reader.readStartupQuota(expected: identity, desktopLabels: [
            "Gemini Models", "Weekly Limit Remaining 62%", "Five Hour Limit Remaining 0%",
        ])
        #expect(sample.email == identity.email)
        #expect(sample.quota.groups?.first?.displayBuckets.map(\.remaining) == [0, 62])
    }

    let now = Date(timeIntervalSince1970: 1_796_170_800)
    @Test func decodesOfficialStatusLineWithAccountAndIndependentBuckets() throws {
        let input = Data(#"{"email":"Work@Example.test","plan_tier":"Pro","quota":{"gemini-weekly":{"remaining_fraction":0.9378,"reset_time":"2026-12-06T07:50:32Z"},"gemini-5h":{"remaining_fraction":0,"reset_in_seconds":3600},"3p-weekly":{"remaining_amount":230},"other-weekly":{"disabled":true,"remaining_fraction":0.1}}}"#.utf8)
        let result = try AntigravityNativeQuota.statusLine(input, sampled: now)
        #expect(result.email == "work@example.test")
        #expect(result.quota.plan == .pro)
        let groups = try #require(result.quota.groups)
        #expect(groups.map(\.id) == ["gemini","3p"])
        #expect(groups[0].buckets[0].remaining == 0)
        #expect(groups[0].buckets[0].resetDate == now.addingTimeInterval(3600))
        #expect(groups[0].buckets[1].remaining == 93.78)
        #expect(groups[1].buckets[0].remaining == nil)
        #expect(throws: AntigravityQuotaReadError.mismatchedAccount) {
            try AntigravityNativeQuota.statusLine(input, sampled: now, expected: "different@example.test")
        }
    }

    @Test func readsTheOfficialUsagePanelAndChecksTheAccount() throws {
        let text = "Models & Quota\nAccount: work@example.test\nGEMINI MODELS\nModels within this group: Gemini Flash, Gemini Pro\nWeekly Limit Remaining\n[====] 81.00%\nResets in 2 days 3 hours\nFive Hour Limit Remaining\n[==] 0.00%\nCLAUDE AND GPT MODELS\nWeekly Limit Remaining 18.00%"
        let report = try AntigravityNativeQuota.display([text], sampled: now)
        #expect(report.quota.plan == nil)
        #expect(try AntigravityNativeQuota.display([text, "当前套餐：Google AI Ultra (5×)"], sampled: now).quota.plan == .ultra5x)
        #expect(try AntigravityNativeQuota.display([text, "Plan: PRO", "Plan: ULTRA 20x"], sampled: now).quota.plan == nil)
        let groups = try #require(report.quota.groups)
        #expect(groups[0].buckets.map(\.remaining) == [81,0])
        #expect(groups[0].buckets[0].resetDate == now.addingTimeInterval(183600))
        #expect(groups[1].buckets[0].remaining == 18)
        #expect(throws: AntigravityQuotaReadError.mismatchedAccount) {
            try AntigravityNativeQuota.display([text], sampled: now, verifiedDesktopAccount: "other@example.test")
        }
        #expect(throws: AntigravityQuotaReadError.unavailable) { try AntigravityNativeQuota.display(["Models 15%"], sampled: now) }
    }

    @Test func readsDesktopPercentagesAfterInlineResetDescriptions() throws {
        let labels = [
            "Gemini Models", "Gemini Models",
            "Weekly Limit Remaining",
            "You have used some of your weekly limit, it will fully refresh in 2 days, 15 hours.",
            "28%",
            "Five Hour Limit Remaining",
            "You have used some of your 5-hour limit, it will fully refresh in 4 hours, 39 minutes.",
            "46%",
            "Claude and GPT models",
            "Weekly Limit Remaining", "100%",
            "Five Hour Limit Remaining", "100%",
        ]
        let report = try AntigravityNativeQuota.display(labels, sampled: now, verifiedDesktopAccount: "work@example.test")
        let groups = try #require(report.quota.groups)
        #expect(groups.map(\.id) == ["gemini", "3p"])
        #expect(groups[0].displayBuckets.map { $0.remaining.map { Int($0.rounded()) } } == [46, 28])
        #expect(groups[0].displayBuckets.map(\.resetDate) == [
            now.addingTimeInterval(4 * 3600 + 39 * 60),
            now.addingTimeInterval(2 * 86400 + 15 * 3600),
        ])
        #expect(groups[1].buckets.map(\.remaining) == [100, 100])
        #expect(groups[1].buckets.allSatisfy { $0.resetDate == nil })
    }

    @Test func parsesTabSeparatedUsageOutputWhenDesktopAccountIsVerified() throws {
        let tsv = """
        Gemini Models\tWeekly Limit Remaining\t34%\t2026-12-08T06:05:17Z
        Gemini Models\tFive Hour Limit Remaining\t55%\t2026-12-05T12:26:01Z
        Claude and GPT models\tWeekly Limit Remaining\t100%\t1970-01-01T00:00:00Z
        Claude and GPT models\tFive Hour Limit Remaining\t100%\t1970-01-01T00:00:00Z
        """
        #expect(throws: AntigravityQuotaReadError.unavailable) {
            try AntigravityNativeQuota.display([tsv], sampled: now)
        }
        let report = try AntigravityNativeQuota.display([tsv], sampled: now, verifiedDesktopAccount: "Work@Example.test")
        #expect(report.email == "work@example.test")
        let groups = try #require(report.quota.groups)
        #expect(groups.map(\.id) == ["gemini", "3p"])
        let geminiRemaining = groups[0].buckets.compactMap(\.remaining)
        #expect(geminiRemaining.count == 2)
        #expect(abs(geminiRemaining[0] - 34) < 0.0001)
        #expect(abs(geminiRemaining[1] - 55) < 0.0001)
        #expect(groups[0].buckets[0].resetDate == (try Date("2026-12-08T06:05:17Z", strategy: .iso8601)))
        #expect(groups[0].buckets[1].resetDate == (try Date("2026-12-05T12:26:01Z", strategy: .iso8601)))
        #expect(groups[1].buckets.map(\.remaining) == [100, 100])
        #expect(groups[1].buckets.allSatisfy { $0.resetDate == nil })
    }
}

nonisolated extension AntigravityNativeQuota {
    private struct Status: Codable {
        struct Bucket: Codable {
            let remaining_fraction: Double?
            let reset_time: String?
            let reset_in_seconds: Double?
            let disabled: Bool?
        }
        let email: String?
        let quota: [String: Bucket]?
        let plan_tier: String?
        var agent_state: String?

        var signedInIdentity: AntigravityLoginIdentity? {
            // A fresh TUI can stay on its welcome screen ("initializing") after account quotas arrive.
            guard agent_state != "authenticating", agent_state != "initializing" || quota?.isEmpty == false,
                  let email else { return nil }
            return AntigravityLoginIdentity(email)
        }
    }

    static func statusLine(_ data: Data, sampled: Date, expected: String? = nil) throws -> AntigravityQuotaObservation {
        let report = try JSONDecoder().decode(Status.self, from: data)
        guard let email = report.signedInIdentity?.email else { throw AntigravityQuotaReadError.unavailable }
        if let expected, expected.lowercased() != email { throw AntigravityQuotaReadError.mismatchedAccount }
        var names: [String: String] = [:]
        var groups: [String: [AntigravityQuota.Bucket]] = [:]
        let quota = report.quota ?? [:]
        for key in quota.keys.sorted() {
            guard let value = quota[key], value.disabled != true else { continue }
            let parts = key.lowercased().split(separator: "-")
            guard parts.count >= 2, let suffix = parts.last else { continue }
            let window: String
            switch suffix { case "weekly", "7d": window = "weekly"; case "5h", "fivehour": window = "5h"; default: continue }
            let group = parts.dropLast().joined(separator: "-")
            let name: String
            switch group { case "gemini": name = "Gemini"; case "3p": name = "Claude / GPT"; default: name = group }
            let fraction = value.remaining_fraction.flatMap { (0...1).contains($0) ? $0 : nil }
            let relative = value.reset_in_seconds.flatMap { $0.isFinite && $0 >= 0 && $0 < 366 * 86400 ? sampled.addingTimeInterval($0) : nil }
            let reset = AntigravityQuota.parseResetDate(value.reset_time) ?? relative
            names[group] = name
            groups[group, default: []].append(.init(id: "\(group)-\(window)", window: window,
                                                   remainingFraction: fraction, resetTime: reset?.ISO8601Format()))
        }
        let sorted = groups.keys.sorted { ($0 == "gemini" ? "" : $0) < ($1 == "gemini" ? "" : $1) }
        let values = sorted.map { key in
            let buckets = groups[key, default: []].sorted { $0.window == "5h" && $1.window != "5h" }
            return AntigravityQuota.Group(displayName: names[key] ?? key, buckets: buckets)
        }
        return observation(email: email, groups: values, plan: report.plan_tier, date: sampled)
    }
}
