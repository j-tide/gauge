import Foundation
import Testing
@testable import codexAppBar

struct AntigravityNativeQuotaTests {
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

}

nonisolated enum AntigravityQuotaReadError: Error, Equatable { case unavailable, mismatchedAccount }
nonisolated enum AntigravityNativeQuota {
    static func observation(email: String, groups: [AntigravityQuota.Group], plan: String?, date: Date) -> AntigravityQuotaObservation {
        return AntigravityQuotaObservation(email: email, sampled: date,
            quota: .init(groups: groups, models: nil, lastUpdated: Int64(date.timeIntervalSince1970), subscriptionTier: plan, isForbidden: nil))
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
