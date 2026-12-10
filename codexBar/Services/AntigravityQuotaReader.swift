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
    static let shared = AntigravityQuotaReader()
    private let desktop: AntigravityDesktopAccess

    init(desktop: AntigravityDesktopAccess = .shared) {
        self.desktop = desktop
    }

    func read(expected: AntigravityLoginIdentity?) async throws -> AntigravityQuotaObservation {
        // agy can start browser OAuth even in print mode. Sample the existing window only.
        let evidence = try await desktop.startupQuotaEvidence()
        guard case .signedIn(let account) = evidence.session, let labels = evidence.quotaLabels else {
            throw AntigravityQuotaReadError.unavailable
        }
        return try AntigravityNativeQuota.display(labels, sampled: Date(), expected: expected?.email,
                                                  verifiedDesktopAccount: account.email)
    }
}
