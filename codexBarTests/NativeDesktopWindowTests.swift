import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import codexAppBar

@MainActor
struct NativeDesktopWindowTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODEXBAR_NATIVE_UAT_BUNDLE"] != nil))
    func realAccessibilityControlsDriveBothAccountChanges() async throws {
        let bundle = try #require(ProcessInfo.processInfo.environment["CODEXBAR_NATIVE_UAT_BUNDLE"])
        let statePath = try #require(ProcessInfo.processInfo.environment["CODEXBAR_NATIVE_UAT_STATE"])
        try Data().write(to: URL(fileURLWithPath: statePath).appendingPathExtension("show"))
        try await Task.sleep(for: .milliseconds(650))
        #expect(AXIsProcessTrusted())
        let desktop = AntigravityDesktopAccess(bundleIdentifier: bundle, receiverRequirement: "identifier \"\(bundle)\"")
        let source = AntigravityQuotaReader(desktop: desktop)
        let first = try #require(AntigravityLoginIdentity("alpha@example.test"))
        let second = try #require(AntigravityLoginIdentity("beta@example.test"))
        let library = AntigravityAccountLibrary(file:nil)
        try library.remember(second,at:.now)
        let store = AntigravityStore(library:library,desktop:desktop,quotaSource:source,pollInterval:.seconds(30))
        await store.begin(.add)
        try #require(store.currentAccount?.identity == first)
        func showFixturePage(_ page: String) async throws {
            let state = URL(fileURLWithPath: statePath)
            try Data().write(to: state.appendingPathExtension(page))
            let deadline = ContinuousClock.now + .seconds(3)
            while try String(contentsOf: state, encoding: .utf8) != page, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(40))
            }
            try #require(try String(contentsOf: state, encoding: .utf8) == page)
        }

        for target in [second,first] {
            await store.begin(.activate(target))
            await store.checkDesktop(interactive: false)
            try #require(store.login == .waiting(.activate(target), .authorizationCode))
            #expect(store.currentAccount == nil)
            #expect(try String(contentsOfFile:statePath,encoding:.utf8) == "code")
            await store.openAuthorizationCode()
            await store.submitAuthorizationCode("synthetic-code")
            for _ in 0..<15 {
                await store.checkDesktop(interactive:false)
                if store.currentAccount?.identity == target { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            try #require(store.currentAccount?.identity == target)
            await store.refresh(force: true)
            #expect(store.currentAccount?.identity == target)
            #expect(store.quotaProblem != nil)
            #expect(try String(contentsOfFile: statePath, encoding: .utf8) == "account")
            try await showFixturePage("models")
            await store.refresh(force: true)
            let groups = try #require(store.currentAccount?.quota?.groups)
            #expect(groups.first?.buckets.map(\.remaining) == [81,62])
            #expect(try String(contentsOfFile: statePath, encoding: .utf8) == "models")
            try await showFixturePage("account")
        }
    }
}
