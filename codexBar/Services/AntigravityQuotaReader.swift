import Darwin
import Foundation

nonisolated protocol AntigravityQuotaSource: Sendable {
    func read(expected: AntigravityLoginIdentity?, openDesktop: Bool) async throws -> AntigravityQuotaObservation
    func readStartupQuota(expected: AntigravityLoginIdentity, desktopLabels: [String]?) async throws -> AntigravityQuotaObservation
}

nonisolated extension AntigravityQuotaSource {
    func readStartupQuota(expected: AntigravityLoginIdentity, desktopLabels: [String]?) async throws -> AntigravityQuotaObservation {
        if let desktopLabels,
           let observation = try? AntigravityNativeQuota.display(desktopLabels, sampled: Date(), expected: expected.email,
                                                                 verifiedDesktopAccount: expected.email),
           observation.quota.hasGeminiReadings {
            return observation
        }
        return try await read(expected: expected, openDesktop: false)
    }
}

actor AntigravityQuotaReader: AntigravityQuotaSource {
    static let shared = AntigravityQuotaReader()
    private let desktop: AntigravityDesktopAccess
    private let execute: @Sendable () async throws -> Data

    init(desktop: AntigravityDesktopAccess = .shared, execute: @escaping @Sendable () async throws -> Data = OfficialUsageCommand.run) {
        self.desktop = desktop
        self.execute = execute
    }

    func read(expected: AntigravityLoginIdentity?, openDesktop: Bool) async throws -> AntigravityQuotaObservation {
        if openDesktop, let expected {
            let labels = try await desktop.sampleModelQuota(expected: expected)
            return try AntigravityNativeQuota.display(labels, sampled: Date(), expected: expected.email,
                                                       verifiedDesktopAccount: expected.email)
        }
        let bytes = try await execute()
        try Task.checkCancellation()
        let date = Date()
        if bytes.first == 123 { return try AntigravityNativeQuota.statusLine(bytes, sampled: date, expected: expected?.email) }
        return try AntigravityNativeQuota.display([String(decoding: bytes, as: UTF8.self)],
                                                   sampled: date, expected: expected?.email)
    }
}

nonisolated enum OfficialUsageCommand {
    private static let programCacheLock = NSLock()
    private static var cachedProgram: URL?
    private static let activeLock = NSLock()
    private static var activeProcesses: [pid_t: Process] = [:]
    private static var isTerminating = false

    static func terminateActiveProcesses(markTerminating: Bool = false) {
        let processes = activeLock.withLock {
            if markTerminating { isTerminating = true }
            return Array(activeProcesses.values)
        }
        for process in processes where process.isRunning {
            process.terminate()
        }
        let deadline = ContinuousClock.now + .milliseconds(500)
        while processes.contains(where: \.isRunning), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
        for process in processes where process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        let killDeadline = ContinuousClock.now + .milliseconds(200)
        while processes.contains(where: \.isRunning), ContinuousClock.now < killDeadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    static func isOrphanSampleCommandArgs(_ raw: Data) -> Bool {
        raw.range(of: Data(AntigravityQuotaCapture.argument.utf8)) != nil
            && raw.range(of: Data("codexbar-usage-".utf8)) != nil
    }

    static func reapOrphanedSampleProcesses() {
        let initialCount = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard initialCount > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(initialCount) + 64)
        let byteCount = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count))
        }
        guard byteCount > 0 else { return }
        let count = Int(byteCount) / MemoryLayout<pid_t>.stride
        let selfPID = getpid()
        let uid = getuid()
        var matched: [pid_t] = []

        for pid in pids.prefix(count) where pid > 0 && pid != selfPID {
            var info = proc_bsdinfo()
            let infoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize,
                  info.pbi_uid == uid, info.pbi_ppid == 1 else { continue }
            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { continue }
            var buffer = Data(count: size)
            let readOK = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return false }
                return sysctl(&mib, UInt32(mib.count), base, &size, nil, 0) == 0
            }
            guard readOK, size > 0 else { continue }
            if isOrphanSampleCommandArgs(buffer.prefix(size)) {
                matched.append(pid)
            }
        }

        guard !matched.isEmpty else { return }
        for pid in matched {
            kill(pid, SIGTERM)
        }
        let deadline = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < deadline,
              matched.contains(where: { kill($0, 0) == 0 || errno == EPERM }) {
            Thread.sleep(forTimeInterval: 0.025)
        }
        for pid in matched where kill(pid, 0) == 0 {
            kill(pid, SIGKILL)
        }
    }

    private static func resolveProgram() throws -> URL {
        let files = FileManager.default
        if let cached = programCacheLock.withLock({ cachedProgram }), files.isExecutableFile(atPath: cached.path) {
            return cached
        }
        let home = files.homeDirectoryForCurrentUser
        let candidates = [home.appendingPathComponent(".local/bin/agy"), home.appendingPathComponent(".antigravity/bin/agy"),
                          home.appendingPathComponent(".local/share/agy/bin/agy"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/agy"), URL(fileURLWithPath: "/usr/local/bin/agy")]
        guard let program = candidates.first(where: { files.isExecutableFile(atPath: $0.path) }) else {
            throw AntigravityQuotaReadError.missingCLI
        }
        programCacheLock.withLock { cachedProgram = program }
        return program
    }

    static func run() async throws -> Data {
        try Task.checkCancellation()
        let statusLineExecutable = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.executableURL : nil
        return try await run(program: resolveProgram(), statusLineExecutable: statusLineExecutable)
    }

    static func run(program: URL, statusLineExecutable: URL?) async throws -> Data {
        let invocation = Invocation(program: program)
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do { continuation.resume(returning: try invocation.run(statusLineExecutable: statusLineExecutable)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { invocation.cancel() }
        try Task.checkCancellation()
        return data
    }

    private final class Invocation: @unchecked Sendable {
        let program: URL
        private let lock = NSLock()
        private var cancelled = false

        init(program: URL) { self.program = program }

        func cancel() {
            lock.withLock { cancelled = true }
        }

        func run(statusLineExecutable: URL?) throws -> Data {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("codexbar-usage-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            if let executable = statusLineExecutable {
                let line = ["type": "command", "command": AntigravityQuotaCapture.command(for: executable, directory: directory)]
                let settings = try JSONEncoder().encode(["statusLine": line])
                do {
                    return try sample(arguments: ["--settings", String(decoding: settings, as: UTF8.self)],
                                      directory: directory, statusLine: true)
                } catch let error as AntigravityQuotaReadError where error == .unavailable || error == .timedOut {
                    // Older clients can provide a labeled account and quotas through /usage.
                }
            }
            return try sample(arguments: ["--print-timeout", "12s", "--print", "/usage"],
                              directory: directory, statusLine: false)
        }

        /// agy publishes the authenticated email to its interactive status line, even before a conversation starts.
        private func sample(arguments: [String], directory: URL, statusLine: Bool) throws -> Data {
            var master: Int32 = -1, slave: Int32 = -1
            var size = winsize(ws_row: 35, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
            guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw AntigravityQuotaReadError.unavailable }
            let terminal = FileHandle(fileDescriptor: master, closeOnDealloc: true)
            let childTerminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
            let flags = fcntl(master, F_GETFL)
            guard flags >= 0, fcntl(master, F_SETFL, flags | O_NONBLOCK) == 0,
                  fcntl(master, F_SETFD, FD_CLOEXEC) == 0, fcntl(slave, F_SETFD, FD_CLOEXEC) == 0 else {
                throw AntigravityQuotaReadError.unavailable
            }
            let process = Process()
            process.executableURL = program
            process.arguments = arguments
            process.currentDirectoryURL = directory
            var environment = ProcessInfo.processInfo.environment
            environment["TERM"] = "xterm-256color"
            environment["NO_COLOR"] = "1"
            environment["BROWSER"] = "/usr/bin/false"
            process.environment = environment
            process.standardInput = statusLine ? childTerminal : FileHandle.nullDevice
            process.standardOutput = childTerminal
            process.standardError = childTerminal
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            let launchedPID: pid_t = try OfficialUsageCommand.activeLock.withLock {
                if OfficialUsageCommand.isTerminating { throw CancellationError() }
                try lock.withLock {
                    if cancelled { throw CancellationError() }
                    try process.run()
                }
                let pid = process.processIdentifier
                OfficialUsageCommand.activeProcesses[pid] = process
                return pid
            }
            defer {
                // Close the PTY before waiting, then reap the child before returning its sample.
                try? terminal.close()
                if process.isRunning {
                    process.terminate()
                    if finished.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
                process.waitUntilExit()
                OfficialUsageCommand.activeLock.withLock {
                    _ = OfficialUsageCommand.activeProcesses.removeValue(forKey: launchedPID)
                }
            }
            try childTerminal.close()
            let deadline = ContinuousClock.now.advanced(by: .seconds(statusLine ? 9 : 15))
            let result = directory.appendingPathComponent(AntigravityQuotaCapture.filename)
            var firstIdentityAt: ContinuousClock.Instant?
            var lastResultSize: UInt64?
            var lastResultModified: Date?
            var lastDecoded: (data: Data, snapshot: AntigravityQuotaObservation)?
            var output = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            repeat {
                if lock.withLock({ cancelled }) { throw CancellationError() }
                let count = Darwin.read(master, &buffer, buffer.count)
                if count > 0 {
                    output.append(contentsOf: buffer.prefix(count))
                    if statusLine {
                        if output.count > 16_384 { output = Data(output.suffix(16_384)) }
                    } else if output.count > 262_144 { throw AntigravityQuotaReadError.unavailable }
                }
                if statusLine {
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: result.path),
                       let size = (attrs[.size] as? NSNumber)?.uint64Value,
                       let modified = attrs[.modificationDate] as? Date,
                       size != lastResultSize || modified != lastResultModified {
                        lastResultSize = size
                        lastResultModified = modified
                        if let data = try? Data(contentsOf: result),
                           let snapshot = try? AntigravityNativeQuota.statusLine(data, sampled: Date()) {
                            lastDecoded = (data, snapshot)
                        }
                    }
                    if let lastDecoded {
                        let first = firstIdentityAt ?? .now
                        firstIdentityAt = first
                        if (lastDecoded.snapshot.quota.hasReadings && lastDecoded.snapshot.quota.plan != nil)
                            || first.duration(to: .now) >= .milliseconds(350) {
                            return lastDecoded.data
                        }
                    }
                }
                let message = String(decoding: output.suffix(8192), as: UTF8.self).lowercased()
                if statusLine, message.contains("[next]"), message.contains("enter confirm") {
                    throw AntigravityQuotaReadError.unavailable
                }
                if message.contains("authentication required") || message.contains("paste the authorization code") || message.contains("please sign in") {
                    throw AntigravityQuotaReadError.needsLogin
                }
                if !process.isRunning && count <= 0 {
                    guard !statusLine, process.terminationStatus == 0, !output.isEmpty else { throw AntigravityQuotaReadError.unavailable }
                    return output
                }
                if count <= 0 { Thread.sleep(forTimeInterval: 0.02) }
            } while ContinuousClock.now < deadline
            throw AntigravityQuotaReadError.timedOut
        }
    }
}
