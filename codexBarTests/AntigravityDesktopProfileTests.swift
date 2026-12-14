import AppKit
import Foundation
import Testing
@testable import codexAppBar

struct AntigravityDesktopProfileTests {
    @Test func identityRequiresMatchingDesktopProfileAndClassicAccount() throws {
        let classic = UUID(), cli = UUID()
        let data = Data("""
            {"current_classic_account_id":"\(classic)","current_agy_account_id":"\(cli)","accounts":[
              {"id":"\(classic)","email":"desktop@example.test"},{"id":"\(cli)","email":"cli@example.test"}]}
            """.utf8)
        #expect(AntigravityDesktopProfile.account(index: data, desktopEmail: "Desktop@example.test")?.id == classic)
        #expect(AntigravityDesktopProfile.account(index: data, desktopEmail: "cli@example.test") == nil)
        #expect(AntigravityDesktopProfile.account(index: data, desktopEmail: nil) == nil)
    }
}
