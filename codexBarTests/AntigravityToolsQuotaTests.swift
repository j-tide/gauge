import AppKit
import Foundation
import Testing
@testable import codexAppBar

struct AntigravityToolsQuotaTests {
    @Test func quotaRequiresMatchingDesktopProfileAndClassicAccount() throws {
        let classic = UUID(), cli = UUID()
        let data = Data("""
            {"current_classic_account_id":"\(classic)","current_agy_account_id":"\(cli)","accounts":[
              {"id":"\(classic)","email":"desktop@example.test"},{"id":"\(cli)","email":"cli@example.test"}]}
            """.utf8)
        #expect(AntigravityToolsQuota.account(index: data, desktopEmail: "Desktop@example.test")?.id == classic)
        #expect(AntigravityToolsQuota.account(index: data, desktopEmail: "cli@example.test") == nil)
        #expect(AntigravityToolsQuota.account(index: data, desktopEmail: nil) == nil)
    }

    @Test func usesServerTimestampAndSurfacesAuthorizationFailures() throws {
        let id = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let data = Data(#"{"last_updated":1700000000,"quota_groups":[{"display_name":"Gemini","buckets":[{"bucket_id":"gemini-weekly","window":"weekly","remaining_fraction":0.75}]}]}"#.utf8)
        let reading = try AntigravityToolsQuota.observation(data: data, status: 200, identity: id)
        #expect(reading.sampled == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(reading.quota.minimumRemaining == 75)
        #expect(throws: AntigravityQuotaReadError.toolsAuthorization) {
            try AntigravityToolsQuota.observation(data: data, status: 401, identity: id)
        }
        #expect(throws: AntigravityQuotaReadError.accountAuthorization) {
            try AntigravityToolsQuota.observation(data: Data("invalid_grant".utf8), status: 500, identity: id)
        }
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GAUGE_TEST_LIVE_TOOLS_QUOTA"] == "1"))
    func liveToolsRefreshKeepsFrontWindowAndReturnsFreshDesktopQuota() async throws {
        UserDefaults.standard.register(defaults: [PanelPreferences.toolsQuotaKey: true])
        let front = try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let before = Date().addingTimeInterval(-1)
        let expected = try #require(AntigravityToolsQuota.currentAccount()?.identity)
        let desktop = try await AntigravityDesktopAccess.shared.startupQuotaEvidence()
        try #require(desktop.session == .signedIn(expected) && desktop.quotaLabels == nil)
        let store = AntigravityStore(library: .init(file: nil), oauthConfig: { nil })
        await store.refresh(force: true, discoverIfEmpty: true)
        #expect(store.currentAccount?.identity == expected)
        let quota = try #require(store.currentAccount?.quota)
        #expect(quota.hasGeminiReadings)
        #expect(try #require(quota.observedAt) >= before)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
    }
}
