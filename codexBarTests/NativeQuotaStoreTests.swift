import AppKit
import Foundation
import SwiftUI
import Testing
@testable import codexAppBar

actor NativeQuotaFixture: AntigravityQuotaSource {
    var response: AntigravityQuotaObservation
    var failure = false
    private var passiveUnavailable = false
    private(set) var desktopReads = 0
    private(set) var startupAccounts: [AntigravityLoginIdentity] = []
    var delayed = false
    var started = false
    var continuation: CheckedContinuation<AntigravityQuotaObservation, Error>?
    init(email: String) throws {
        response = try AntigravityNativeQuota.statusLine(Data(#"{"email":"\#(email)","quota":{"gemini-weekly":{"remaining_fraction":0.8}}}"#.utf8),sampled:.now)
    }
    func read(expected: AntigravityLoginIdentity?) async throws -> AntigravityQuotaObservation {
        started = true
        desktopReads += 1
        if passiveUnavailable { throw AntigravityQuotaReadError.unavailable }
        if failure { throw AntigravityQuotaReadError.timedOut }
        if delayed { return try await withCheckedThrowingContinuation { continuation = $0 } }
        return response
    }
    func readStartupQuota(expected: AntigravityLoginIdentity, desktopLabels: [String]?) async throws -> AntigravityQuotaObservation {
        startupAccounts.append(expected)
        return try await read(expected: expected)
    }
    func delay() { delayed = true }
    func fail() { failure = true }
    func disablePassiveRead() { passiveUnavailable = true }
    func switchTo(_ email: String) throws {
        response = try AntigravityNativeQuota.statusLine(Data(#"{"email":"\#(email)","quota":{"gemini-weekly":{"remaining_fraction":0.64}}}"#.utf8), sampled: .now)
    }
    func finish() { continuation?.resume(returning: response); continuation=nil }
}

@MainActor
struct NativeQuotaStoreTests {
    @Test func startupPublishesOnlyFreshQuotaForTheConfirmedDesktopAccount() async throws {
        let current = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let previous = try #require(AntigravityLoginIdentity("previous@example.test"))
        let library = AntigravityAccountLibrary(file: nil)
        let cachedAt = Date().addingTimeInterval(-3)
        let cache = try AntigravityNativeQuota.statusLine(
            Data(#"{"email":"previous@example.test","quota":{"gemini-weekly":{"remaining_fraction":0.18}}}"#.utf8),
            sampled: cachedAt
        ).quota
        for account in [previous, current] {
            try library.remember(account, at: cachedAt)
            try library.setQuota(cache, for: account)
        }
        let source = try NativeQuotaFixture(email: current.email)
        await source.delay()
        let store = AntigravityStore(library: library, desktop: TestAntigravityDesktop(.unavailable, settingsEvidence: .signedIn(current)),
                                     quotaSource: source, oauthConfig: { nil })

        let startup = Task { await store.refresh(minimumInterval: 120, confirmDesktopIfNeeded: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await source.continuation == nil && ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await source.continuation != nil)
        #expect(await source.startupAccounts == [current])
        #expect(store.refreshing)
        #expect(store.currentAccount == nil)
        await source.finish()
        await startup.value
        #expect(store.currentAccount?.identity == current)
        #expect(store.currentAccount?.quota?.minimumRemaining == 80)
        #expect(library.entries.first { $0.identity == previous }?.quota == cache)
    }

    @Test func startupDoesNotReadQuotaWithoutDesktopConfirmation() async throws {
        let library = AntigravityAccountLibrary(file: nil)
        let cached = try #require(AntigravityLoginIdentity("previous@example.test"))
        try library.remember(cached, at: .now)
        let source = try NativeQuotaFixture(email: cached.email)
        let store = AntigravityStore(library: library, desktop: TestAntigravityDesktop(.unavailable), quotaSource: source)

        await store.refresh(confirmDesktopIfNeeded: true)
        #expect(!store.refreshing && store.currentAccount == nil)
        #expect(await !source.started)
    }

    @Test func openingThePopupRefreshesQuotaEvenIfItClosesBeforeTheReadFinishes() async throws {
        let id = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let source = try NativeQuotaFixture(email: id.email)
        await source.delay()
        let library = AntigravityAccountLibrary(file: nil)
        let store = AntigravityStore(library: library, desktop: TestAntigravityDesktop(.signedIn(id)),
                                     quotaSource: source, oauthConfig: { nil })

        let anchorWindow = NSWindow(contentRect: NSRect(x: 200, y: 500, width: 200, height: 24),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        anchorWindow.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 20, y: 0, width: 160, height: 24))
        anchorWindow.contentView?.addSubview(anchor)
        let panel = MenuBarGlassPanel()
        panel.keepsContentAliveOnClose = true
        panel.contentViewController = NSHostingController(rootView: MenuBarPopoverRoot(
            placement: panel.placement,
            content: AntigravityPanel(store: store)
                .environmentObject(LanguageSettings.shared)
                .environmentObject(QuotaDisplaySettings.shared)
                .frame(height: 220)
        ))
        defer { panel.close(); anchorWindow.close() }

        panel.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        let clock = ContinuousClock()
        let startDeadline = clock.now + .seconds(3)
        while await source.continuation == nil, clock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await source.continuation != nil)
        panel.close()
        let closeDeadline = clock.now + .seconds(3)
        while panel.isVisible, clock.now < closeDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        await source.finish()
        #expect(!panel.isVisible)
        let finishDeadline = clock.now + .seconds(3)
        while store.refreshing, clock.now < finishDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!store.refreshing)
        #expect(library.entries.first?.quota?.minimumRemaining == 80)
        #expect(store.currentAccount?.quota?.minimumRemaining == 80)
        #expect(await source.desktopReads == 1)
    }

    @Test func manualRefreshRecoversAConfirmedDesktopAfterSwitchTimeout() async throws {
        let id = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let desktop = TestAntigravityDesktop(.unavailable)
        let source = try NativeQuotaFixture(email: id.email)
        let library = AntigravityAccountLibrary(file: nil)
        try library.remember(id, at: .now)
        let store = AntigravityStore(library: library, desktop: desktop, quotaSource: source,
                                     switchWithTools: { _ in }, switchConfirmationTimeout: .zero)

        await store.switchAccount(to: id)
        #expect(store.currentAccount == nil && store.problem != nil)
        await desktop.show(.signedIn(id))
        await store.refresh(force: true, discoverIfEmpty: true)

        #expect(store.currentAccount?.identity == id)
        #expect(store.currentAccount?.quota != nil)
        #expect(store.problem == nil)
        #expect(await source.desktopReads == 1)
    }

    @Test func manualRefreshKeepsClosedDesktopClosedWhenQuotaIsUnavailable() async throws {
        let id = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let desktop = TestAntigravityDesktop(.unavailable, whenOpened: .signedIn(id))
        let source = try NativeQuotaFixture(email: id.email)
        await source.disablePassiveRead()
        let store = AntigravityStore(library: .init(file: nil), desktop: desktop, quotaSource: source)
        await store.refresh(force: true, discoverIfEmpty: true)
        #expect(store.accounts.isEmpty && store.quotaProblem != nil)
        #expect(await desktop.observations == [false])
        #expect(await source.desktopReads == 1)
    }

    @Test func successfulManualRefreshAndFailedBackgroundRefreshKeepTheDesktopClosed() async throws {
        let id = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let desktop = TestAntigravityDesktop(.unavailable, whenOpened: .signedIn(id))
        let source = try NativeQuotaFixture(email: id.email)
        let store = AntigravityStore(library: .init(file: nil), desktop: desktop, quotaSource: source)

        await store.refresh(force: true, discoverIfEmpty: true)
        #expect(store.currentAccount == nil)
        #expect(store.accounts.first { $0.identity == id }?.quota?.groups?.first?.buckets.first?.remaining == 80)
        await source.disablePassiveRead()
        await store.refresh(force: true)
        #expect(store.currentAccount == nil && store.accounts.count == 1)
        #expect(await desktop.observations == [false, false])
        #expect(await source.desktopReads == 2)
    }

    @Test func anUnconfirmedDesktopDoesNotRetryThePassiveReadOrGuessAnAccount() async throws {
        let desktop = TestAntigravityDesktop(.unavailable)
        let source = try NativeQuotaFixture(email: "unused@example.test")
        await source.disablePassiveRead()
        let store = AntigravityStore(library: .init(file: nil), desktop: desktop, quotaSource: source)

        await store.refresh(force: true, discoverIfEmpty: true)
        #expect(store.currentAccount == nil && store.accounts.isEmpty)
        #expect(store.quotaProblem == AntigravityQuotaReadError.unavailable.localizedDescription)
        #expect(await desktop.observations == [false])
        #expect(await source.desktopReads == 1)
    }

    @Test func theDesktopConfirmedAccountStaysPinnedWhenWindowAccessIsLost() async throws {
        let first = try #require(AntigravityLoginIdentity("first@example.test"))
        let second = try #require(AntigravityLoginIdentity("second@example.test"))
        let desktop = TestAntigravityDesktop(.signedIn(second))
        let native = try NativeQuotaFixture(email: second.email)
        let library = AntigravityAccountLibrary(file: nil)
        try library.remember(first, at: .now)
        try library.remember(second, at: .now)
        let store = AntigravityStore(library: library, desktop: desktop, quotaSource: native)
        #expect(store.accounts.count == 2 && store.currentAccount == nil)
        await store.refresh(force: true)
        #expect(store.orderedAccounts.map(\.identity) == [second, first] && store.currentAccount?.identity == second)
        #expect(store.currentAccount?.quota?.groups?.first?.buckets.first?.remaining == 80)

        await desktop.setObservationError(.accessibility)
        try await native.switchTo(first.email)
        await store.refresh(force: true)
        #expect(store.orderedAccounts.first?.identity == second && store.currentAccount?.identity == second)
        #expect(store.accounts.first { $0.identity == first }?.quota == nil)

        await desktop.setObservationError(nil)
        await desktop.show(.signedIn(first))
        await store.refresh(force: true)
        #expect(store.orderedAccounts.first?.identity == first && store.currentAccount?.identity == first)
        #expect(store.currentAccount?.quota?.groups?.first?.buckets.first?.remaining == 64)
        await native.fail()
        await store.refresh(force: true)
        #expect(store.currentAccount?.identity == first && store.accounts.allSatisfy { $0.quota != nil })
    }

    @Test func desktopSignOutAndAccountConflictCannotPromoteAnotherAccount() async throws {
        let desktopID = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let native = try NativeQuotaFixture(email: "different@example.test")
        let desktop = TestAntigravityDesktop(.signedOut)
        let store = AntigravityStore(library: .init(file: nil), desktop: desktop, quotaSource: native)
        await store.refresh(force: true, discoverIfEmpty: true)
        #expect(store.currentAccount == nil && store.accounts.isEmpty)
        #expect(await !native.started)
        await desktop.show(.signedIn(desktopID))
        await store.refresh(force: true, discoverIfEmpty: true)
        #expect(store.currentAccount?.identity == desktopID && store.currentAccount?.quota == nil)
        #expect(store.accounts.count == 1 && store.quotaProblem != nil)
    }

    @Test func aFreshInstallCanDiscoverAnObservedAccountBeforeAnyAccountsAreImported() async throws {
        let native = try NativeQuotaFixture(email: "native@example.test")
        let store = AntigravityStore(library: .init(file: nil), desktop: TestAntigravityDesktop(.unavailable), quotaSource: native)
        await store.refresh(force: true, discoverIfEmpty: true)
        #expect(store.accounts.map(\.email) == ["native@example.test"])
        #expect(store.accounts.first?.quota?.hasReadings == true)
        #expect(store.currentAccount == nil)
    }

    @Test func refreshingCurrentRowKeepsFocusAndReadsAgain() async throws {
        let current = try #require(AntigravityLoginIdentity("active@example.test"))
        let desktop = TestAntigravityDesktop(.signedIn(current))
        let source = try NativeQuotaFixture(email: current.email)
        let store = AntigravityStore(library: .init(file: nil), desktop: desktop, quotaSource: source)
        await store.refresh(force: true, discoverIfEmpty: true)
        try await source.switchTo(current.email)
        await store.refreshAccount(current)
        #expect(store.currentAccount?.quota?.minimumRemaining == 64)
        #expect(await desktop.observations == [false, false])
        #expect(await source.desktopReads == 2)
    }

    @Test func aRowRefreshCannotAssignAnotherDesktopAccountsQuota() async throws {
        let active = try #require(AntigravityLoginIdentity("active@example.test"))
        let other = try #require(AntigravityLoginIdentity("other@example.test"))
        let source = try NativeQuotaFixture(email: active.email)
        let library = AntigravityAccountLibrary(file: nil)
        try library.remember(active, at: .now)
        try library.remember(other, at: .now)
        let store = AntigravityStore(library: library, desktop: TestAntigravityDesktop(.signedIn(active)), quotaSource: source)
        await store.refresh(force: true, expectedAccount: other)
        #expect(await !source.started)
        #expect(store.quotaProblem != nil && store.accounts.allSatisfy { $0.quota == nil })
        await store.refresh(force: true, expectedAccount: active)
        #expect(store.currentAccount?.quota != nil && store.quotaProblem == nil)
        #expect(store.accounts.first { $0.identity == other }?.quota == nil)
    }

    @Test func oldQuotaCannotMoveBetweenAccountsAndSurvivesServiceFailure() async throws {
        let a = try #require(AntigravityLoginIdentity("a@example.test"))
        let b = try #require(AntigravityLoginIdentity("b@example.test"))
        let desktop = TestAntigravityDesktop(.signedIn(a))
        let quota = try NativeQuotaFixture(email: a.email)
        let library = AntigravityAccountLibrary(file:nil)
        try library.remember(a,at:.now)
        try library.remember(b,at:.now)
        let store = AntigravityStore(library:library,desktop:desktop,quotaSource:quota)
        await store.refresh(force:true)
        let initial = try #require(store.currentAccount?.quota)
        #expect(initial.groups?.first?.buckets.first?.remaining == 80)
        await quota.fail()
        await store.refresh(force:true)
        #expect(store.quotaProblem != nil && store.currentAccount?.quota == initial)
        await desktop.show(.signedIn(b))
        await store.checkDesktop(interactive:true)
        #expect(store.currentAccount?.identity == b && store.currentAccount?.quota == nil)
        #expect(store.accounts.first(where:{$0.identity == a})?.quota == initial)
    }

    @Test func lateResultAfterSwitchDoesNotOverwriteAnotherAccount() async throws {
        let a = try #require(AntigravityLoginIdentity("a@example.test"))
        let b = try #require(AntigravityLoginIdentity("b@example.test"))
        let desktop = TestAntigravityDesktop(.signedIn(a))
        let quota = try NativeQuotaFixture(email:a.email)
        let library = AntigravityAccountLibrary(file:nil)
        try library.remember(a,at:.now); try library.remember(b,at:.now)
        let store=AntigravityStore(library:library,desktop:desktop,quotaSource:quota)
        await quota.delay()
        let pending=Task { await store.refresh(force:true) }
        while !(await quota.started) { await Task.yield() }
        await store.begin(.activate(b))
        await desktop.show(.signedIn(b)); await store.checkDesktop(interactive:false)
        await quota.finish(); await pending.value
        #expect(store.currentAccount?.identity == b && store.currentAccount?.quota == nil)
        #expect(store.accounts.allSatisfy { $0.quota == nil })
    }

    @Test func passiveRefreshWithinVisibleIntervalUsesCachedQuotaWithoutRequerying() async throws {
        let id = try #require(AntigravityLoginIdentity("cached@example.test"))
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var current = start
        let reading = try AntigravityNativeQuota.statusLine(
            Data(#"{"email":"cached@example.test","quota":{"gemini-5h":{"remaining_fraction":0.72}}}"#.utf8),
            sampled: start
        )
        let desktop = TestAntigravityDesktop(.signedIn(id))
        let source = try NativeQuotaFixture(email: id.email)
        let library = AntigravityAccountLibrary(file: nil)
        try library.remember(id, at: start)
        try library.setQuota(reading.quota, for: id)
        let store = AntigravityStore(library: library, desktop: desktop, quotaSource: source, now: { current })

        await store.refresh(force: false, discoverIfEmpty: false, minimumInterval: 120)
        #expect(await desktop.observations.isEmpty)
        #expect(await !source.started)

        current = start.addingTimeInterval(121)
        await store.refresh(force: false, discoverIfEmpty: false, minimumInterval: 120)
        #expect(await desktop.observations == [false])
        #expect(await source.started)
    }

    @Test func unavailableStartupDoesNotThrottleImmediatePopupConfirmAndRefresh() async throws {
        let id = try #require(AntigravityLoginIdentity("desktop@example.test"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let desktop = TestAntigravityDesktop(.unavailable)
        let source = try NativeQuotaFixture(email: id.email)
        let library = AntigravityAccountLibrary(file: nil)
        try library.remember(id, at: now)
        let store = AntigravityStore(library: library, desktop: desktop, quotaSource: source,
                                     oauthConfig: { nil }, now: { now })

        await store.refresh(confirmDesktopIfNeeded: true)
        #expect(store.currentAccount == nil)
        #expect(await !source.started)

        await desktop.show(.signedIn(id))
        await store.refresh(minimumInterval: 30, confirmDesktopIfNeeded: true)
        #expect(store.currentAccount?.identity == id)
        #expect(store.currentAccount?.quota?.minimumRemaining == 80)
        #expect(await source.startupAccounts == [id])
    }

    @Test func backgroundDiscoverIfEmptyUsesLongIntervalWhenAccountsAlreadyExist() async throws {
        let id = try #require(AntigravityLoginIdentity("existing@example.test"))
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var current = start
        let desktop = TestAntigravityDesktop(.signedIn(id))
        let source = try NativeQuotaFixture(email: id.email)
        let library = AntigravityAccountLibrary(file: nil)
        try library.remember(id, at: start)
        let store = AntigravityStore(library: library, desktop: desktop, quotaSource: source,
                                     oauthConfig: { nil }, now: { current })

        await store.refresh(discoverIfEmpty: true)
        #expect(await desktop.observations.count == 1)

        current = start.addingTimeInterval(31)
        await store.refresh(discoverIfEmpty: true)
        #expect(await desktop.observations.count == 1)

        current = start.addingTimeInterval(301)
        await store.refresh(discoverIfEmpty: true)
        #expect(await desktop.observations.count == 2)
    }
}
