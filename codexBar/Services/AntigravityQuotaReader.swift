import Foundation

nonisolated protocol AntigravityQuotaSource: Sendable {
    func read(expected: AntigravityLoginIdentity?) async throws -> AntigravityQuotaObservation
    func readStartupQuota(expected: AntigravityLoginIdentity, desktopLabels: [String]?) async throws -> AntigravityQuotaObservation
}

nonisolated extension AntigravityQuotaSource {
    func readStartupQuota(expected: AntigravityLoginIdentity, desktopLabels: [String]?) async throws -> AntigravityQuotaObservation {
        guard let desktopLabels else { throw AntigravityQuotaReadError.unavailable }
        return try AntigravityNativeQuota.display(desktopLabels, sampled: Date(), expected: expected.email,
                                                  verifiedDesktopAccount: expected.email)
    }
}

actor AntigravityQuotaReader: AntigravityQuotaSource {
    static let shared = AntigravityQuotaReader(toolsEnabled: { AntigravityToolsQuota.enabled })
    private let desktop: AntigravityDesktopAccess

    private let toolsEnabled: @Sendable () -> Bool

    init(desktop: AntigravityDesktopAccess = .shared, toolsEnabled: @escaping @Sendable () -> Bool = { false }) {
        self.desktop = desktop
        self.toolsEnabled = toolsEnabled
    }

    func read(expected: AntigravityLoginIdentity?) async throws -> AntigravityQuotaObservation {
        let evidence = try await desktop.startupQuotaEvidence()
        guard case .signedIn(let account) = evidence.session else { throw AntigravityQuotaReadError.unavailable }
        guard expected == nil || expected == account else { throw AntigravityQuotaReadError.mismatchedAccount }
        return try await readStartupQuota(expected: account, desktopLabels: evidence.quotaLabels)
    }

    func readStartupQuota(expected: AntigravityLoginIdentity, desktopLabels: [String]?) async throws -> AntigravityQuotaObservation {
        if let desktopLabels {
            do {
                return try AntigravityNativeQuota.display(desktopLabels, sampled: Date(), expected: expected.email,
                                                          verifiedDesktopAccount: expected.email)
            } catch AntigravityQuotaReadError.unavailable where toolsEnabled() {}
        }
        guard toolsEnabled() else { throw AntigravityQuotaReadError.unavailable }
        let result = try await AntigravityToolsQuota.read(expected: expected)
        guard try await desktop.observeForQuota() == .signedIn(expected) else { throw AntigravityQuotaReadError.mismatchedAccount }
        return result
    }
}
