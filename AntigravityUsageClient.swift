import Foundation

enum AntigravityUsageError: Error, LocalizedError {
    case cliNotFound
    case cliFailed
    case invalidResponse
    case noWindows
    case timeout

    var errorDescription: String? {
        switch self {
        case .cliNotFound: return "未找到 Antigravity CLI（agy），请先安装并登录"
        case .cliFailed: return "agy 用量查询失败，请确认 CLI 已登录"
        case .invalidResponse: return "Gemini 用量数据解析失败"
        case .noWindows: return "agy 返回的数据中没有 Gemini 额度"
        case .timeout: return "agy 用量查询超时"
        }
    }
}

final class AntigravityUsageClient {
    private final class TimeoutFlag {
        private let lock = NSLock()
        private var value = false

        func mark() {
            lock.lock()
            value = true
            lock.unlock()
        }

        var didTimeout: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private struct CLIOutput: Decodable {
        struct Command: Decodable {
            let data: Payload?
        }

        struct Payload: Decodable {
            let groups: [Group]?
        }

        struct Group: Decodable {
            let buckets: [Bucket]?
        }

        struct Bucket: Decodable {
            let id: String?
            let remainingFraction: Double?
            let resetTime: String?

            enum CodingKeys: String, CodingKey {
                case id
                case remainingFraction = "remaining_fraction"
                case resetTime = "reset_time"
            }
        }

        let status: String?
        let command: Command?
    }

    func fetch() async throws -> UsageSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try Self.fetchFromCLI() })
            }
        }
    }

    static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let output = try? JSONDecoder().decode(CLIOutput.self, from: data),
              output.status == "SUCCESS",
              let groups = output.command?.data?.groups else {
            throw AntigravityUsageError.invalidResponse
        }

        var fiveHour: UsageWindow?
        var weekly: UsageWindow?
        for bucket in groups.flatMap({ $0.buckets ?? [] }) {
            guard bucket.id == "gemini-5h" || bucket.id == "gemini-weekly" else { continue }
            let window = UsageWindow(
                usedPercent: bucket.remainingFraction.map { 100 - max(0, min(1, $0)) * 100 },
                resetAt: bucket.resetTime.flatMap(parseDate)
            )
            if bucket.id == "gemini-5h", fiveHour == nil { fiveHour = window }
            if bucket.id == "gemini-weekly", weekly == nil { weekly = window }
        }
        guard fiveHour != nil || weekly != nil else { throw AntigravityUsageError.noWindows }
        return UsageSnapshot(fiveHour: fiveHour, weekly: weekly, syncedAt: Date())
    }

    private static func fetchFromCLI() throws -> UsageSnapshot {
        guard let executable = cliExecutable() else { throw AntigravityUsageError.cliNotFound }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["usage", "--json"]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AntigravityUsageError.cliFailed
        }

        let timeoutFlag = TimeoutFlag()
        let timeoutWork = DispatchWorkItem {
            guard process.isRunning else { return }
            timeoutFlag.mark()
            process.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: timeoutWork)

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeoutWork.cancel()

        if timeoutFlag.didTimeout { throw AntigravityUsageError.timeout }
        guard process.terminationStatus == 0 else { throw AntigravityUsageError.cliFailed }
        return try parse(data)
    }

    private static func cliExecutable() -> String? {
        let fileManager = FileManager.default
        var candidates = ["\(NSHomeDirectory())/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { "\($0)/agy" })
        }
        return candidates.first { fileManager.isExecutableFile(atPath: $0) }
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }
}
