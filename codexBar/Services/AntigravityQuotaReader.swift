import Foundation

nonisolated protocol AntigravityQuotaSource: Sendable {
    func read(expected: AntigravityLoginIdentity?, openDesktop: Bool) async throws -> AntigravityQuotaObservation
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

    func read(expected: AntigravityLoginIdentity?, openDesktop: Bool) async throws -> AntigravityQuotaObservation {
        if openDesktop, let expected {
            let labels = try await desktop.sampleModelQuota(expected: expected)
            return try AntigravityNativeQuota.display(labels, sampled: Date(), expected: expected.email,
                                                       verifiedDesktopAccount: expected.email)
        }
        // agy can start browser OAuth even in print mode. Sample the existing window only.
        let screen = try await desktop.visibleModels(open: false)
        guard screen.modelQuotaVisible, case .signedIn(let account) = screen.observedSession else {
            throw AntigravityQuotaReadError.unavailable
        }
        return try AntigravityNativeQuota.display(screen.items.flatMap(\.labels), sampled: Date(),
                                                  expected: expected?.email, verifiedDesktopAccount: account.email)
    }
}
