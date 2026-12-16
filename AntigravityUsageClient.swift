import Foundation
import Security

enum AntigravityUsageError: Error, LocalizedError {
    case notRunning
    case connectionUnavailable
    case unsupportedVersion
    case httpStatus(Int)
    case invalidResponse
    case noWindows
    case timeout

    var errorDescription: String? {
        switch self {
        case .notRunning: return "请先启动并登录 Antigravity"
        case .connectionUnavailable: return "无法连接 Antigravity 本地服务"
        case .unsupportedVersion: return "当前 Antigravity 版本的本地接口不受支持"
        case .httpStatus(401), .httpStatus(403): return "Antigravity 本地认证失败，请重启该应用"
        case .httpStatus(let code): return "Antigravity 请求失败（HTTP \(code)）"
        case .invalidResponse: return "Antigravity 用量数据解析失败"
        case .noWindows: return "未找到 Gemini 额度，请确认 Antigravity 已登录"
        case .timeout: return "Antigravity 请求超时"
        }
    }
}

final class AntigravityUsageClient {
    private struct Response: Decodable {
        struct Summary: Decodable {
            struct Group: Decodable {
                struct Bucket: Decodable {
                    let bucketId: String?
                    let remainingFraction: Double?
                    let resetTime: String?
                }
                let buckets: [Bucket]?
            }
            let groups: [Group]?
        }
        let response: Summary
    }

    // 旧版 HTTPS 固定 App 自带证书；两种本机传输均禁止重定向。
    private final class LocalSessionDelegate: NSObject, URLSessionTaskDelegate {
        let certificate: SecCertificate?

        init(certificate: SecCertificate?) {
            self.certificate = certificate
        }

        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  challenge.protectionSpace.host == "127.0.0.1",
                  let certificate,
                  Self.isValidLocalCertificate(certificate),
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            // App 的固定自签名证书不满足系统的 Web 服务 EKU 策略。
            // 独立检查 SAN 与有效期，再以 X.509 策略验证并严格匹配证书。
            SecTrustSetPolicies(trust, SecPolicyCreateBasicX509())
            SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
            guard SecTrustEvaluateWithError(trust, nil),
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first,
                  SecCertificateCopyData(leaf) as Data == SecCertificateCopyData(certificate) as Data else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }

        private static func isValidLocalCertificate(_ certificate: SecCertificate) -> Bool {
            let fields = [kSecOIDSubjectAltName, kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter] as CFArray
            guard let values = SecCertificateCopyValues(certificate, fields, nil) as? [String: Any],
                  let san = values[kSecOIDSubjectAltName as String] as? [String: Any],
                  let names = san[kSecPropertyKeyValue as String] as? [[String: Any]],
                  let start = values[kSecOIDX509V1ValidityNotBefore as String] as? [String: Any],
                  let end = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
                  let notBefore = start[kSecPropertyKeyValue as String] as? TimeInterval,
                  let notAfter = end[kSecPropertyKeyValue as String] as? TimeInterval else { return false }
            let now = CFAbsoluteTimeGetCurrent()
            return notBefore <= now && now <= notAfter && names.contains {
                $0[kSecPropertyKeyLabel as String] as? String == "IP Address" &&
                $0[kSecPropertyKeyValue as String] as? String == "127.0.0.1"
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    func fetch() async throws -> UsageSnapshot {
        let output = try Self.run("/bin/ps", ["-axo", "pid=,comm="])
        let services = Self.services(in: output)
        guard !services.isEmpty else { throw AntigravityUsageError.notRunning }
        // 辅助进程复用同一个可执行文件，仅主服务提供本地额度接口。
        let mainServices = services.compactMap { service -> (pid: String, appURL: URL, command: String)? in
            guard let command = try? Self.run("/bin/ps", ["-ww", "-p", service.pid, "-o", "command="]),
                  Self.isMainService(in: command) else { return nil }
            return (service.pid, service.appURL, command)
        }
        guard mainServices.count == 1, let service = mainServices.first else {
            throw AntigravityUsageError.connectionUnavailable
        }

        // 每次同步重新发现进程、端口和本地会话；不读取或保存 Google OAuth 凭据。
        let environment = try Self.run("/bin/ps", ["eww", "-p", service.pid, "-o", "command="])
        guard let token = Self.csrfToken(in: environment) else {
            throw AntigravityUsageError.connectionUnavailable
        }
        let sockets = try Self.run("/usr/sbin/lsof", ["-nP", "-a", "-p", service.pid, "-iTCP", "-sTCP:LISTEN", "-Fn"])
        // 2.41 起 App 显式启用本机 HTTP；旧版保持原来的 HTTPS 证书固定。
        let httpPort = Self.httpPort(in: service.command)
        let ports = Self.ports(in: sockets, loopbackOnly: httpPort != nil).filter {
            httpPort == nil || httpPort == 0 || httpPort == $0
        }
        guard !ports.isEmpty else { throw AntigravityUsageError.connectionUnavailable }
        let certificate = httpPort == nil ? try Self.localCertificate(appURL: service.appURL) : nil
        let scheme = httpPort == nil ? "https" : "http"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: LocalSessionDelegate(certificate: certificate), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var timedOut = false
        // 端口必须属于主服务；HTTP 额外要求只绑定在目标 127.0.0.1 地址。
        for port in ports {
            try Task.checkCancellation()
            let url = URL(string: "\(scheme)://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")!
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            request.setValue(token, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError {
                timedOut = timedOut || error.code == .timedOut
                continue
            } catch {
                continue
            }
            guard let response = response as? HTTPURLResponse else { continue }
            if response.statusCode == 404 { continue }
            if httpPort != nil, Self.isHTTPSPortResponse(status: response.statusCode, data: data) { continue }
            guard (200...299).contains(response.statusCode) else {
                throw AntigravityUsageError.httpStatus(response.statusCode)
            }
            return try Self.parse(data)
        }
        throw timedOut ? AntigravityUsageError.timeout : .connectionUnavailable
    }

    static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw AntigravityUsageError.invalidResponse
        }
        var fiveHour: UsageWindow?
        var weekly: UsageWindow?
        for group in response.response.groups ?? [] {
            for bucket in group.buckets ?? [] {
                // 按服务端的明确标识分类，忽略 Claude/GPT 等其他模型组。
                guard bucket.bucketId == "gemini-5h" || bucket.bucketId == "gemini-weekly" else { continue }
                let window = UsageWindow(
                    usedPercent: bucket.remainingFraction.map { 100 - max(0, min(1, $0)) * 100 },
                    resetAt: bucket.resetTime.flatMap { value in
                        let formatter = ISO8601DateFormatter()
                        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
                    }
                )
                if bucket.bucketId == "gemini-5h", fiveHour == nil { fiveHour = window }
                if bucket.bucketId == "gemini-weekly", weekly == nil { weekly = window }
            }
        }
        guard fiveHour != nil || weekly != nil else { throw AntigravityUsageError.noWindows }
        return UsageSnapshot(fiveHour: fiveHour, weekly: weekly, syncedAt: Date())
    }

    static func services(in output: String) -> [(pid: String, appURL: URL)] {
        let pattern = #"^[\t ]*([0-9]+)[\t ]+(/[^\r\n]*/Antigravity\.app)/Contents/Resources/bin/language_server[\t ]*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return [] }
        let text = output as NSString
        return expression.matches(in: output, range: NSRange(location: 0, length: text.length)).map {
            (text.substring(with: $0.range(at: 1)), URL(fileURLWithPath: text.substring(with: $0.range(at: 2))))
        }
    }

    static func isMainService(in command: String) -> Bool {
        let arguments = command.split(whereSeparator: \.isWhitespace)
        return arguments.contains("--standalone") && !arguments.contains("--as-user")
    }

    static func httpPort(in command: String) -> Int? {
        let arguments = command.split(whereSeparator: \.isWhitespace)
        for (index, argument) in arguments.enumerated() {
            let value: Substring
            if argument == "--http_server_port", index + 1 < arguments.count {
                value = arguments[index + 1]
            } else if argument.hasPrefix("--http_server_port=") {
                value = argument.dropFirst("--http_server_port=".count)
            } else { continue }
            guard let port = Int(value), (0...65535).contains(port) else { return nil }
            return port
        }
        return nil
    }

    static func isHTTPSPortResponse(status: Int, data: Data) -> Bool {
        status == 400 && String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            == "Client sent an HTTP request to an HTTPS server."
    }

    static func csrfToken(in output: String) -> String? {
        let pattern = #"(?:^|\s)ANTIGRAVITY_SERVER_CSRF_TOKEN=([^\s]+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let range = Range(match.range(at: 1), in: output) else { return nil }
        return String(output[range])
    }

    static func ports(in output: String, loopbackOnly: Bool = false) -> [Int] {
        let prefixes = loopbackOnly ? ["n127.0.0.1:"] : ["n127.0.0.1:", "n*:", "n[::1]:"]
        return Set(output.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
            guard let prefix = prefixes.first(where: { line.hasPrefix($0) }),
                  let port = Int(line.dropFirst(prefix.count)), (1...65535).contains(port) else { return nil }
            return port
        }).sorted()
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw AntigravityUsageError.connectionUnavailable }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else {
            throw AntigravityUsageError.connectionUnavailable
        }
        return output
    }

    private static func localCertificate(appURL: URL) throws -> SecCertificate {
        // ASAR 的头部给出文件偏移。只读取固定路径的公开证书，不提取整个应用。
        do {
            let archive = appURL.appendingPathComponent("Contents/Resources/app.asar")
            let handle = try FileHandle(forReadingFrom: archive)
            defer { try? handle.close() }
            guard let prefix = try handle.read(upToCount: 16), prefix.count == 16 else {
                throw AntigravityUsageError.unsupportedVersion
            }
            func uint32(_ offset: Int) -> Int {
                (0..<4).reduce(0) { $0 | Int(prefix[offset + $1]) << (8 * $1) }
            }
            let headerSize = uint32(4)
            let jsonSize = uint32(12)
            guard jsonSize > 0, jsonSize < 16 * 1024 * 1024,
                  let data = try handle.read(upToCount: jsonSize), data.count == jsonSize,
                  var entry = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AntigravityUsageError.unsupportedVersion
            }
            for component in ["dist", "actuator", "pinnedLsCert.js"] {
                guard let files = entry["files"] as? [String: [String: Any]], let child = files[component] else {
                    throw AntigravityUsageError.unsupportedVersion
                }
                entry = child
            }
            guard let offsetText = entry["offset"] as? String, let offset = UInt64(offsetText),
                  let size = entry["size"] as? Int, (1...1_048_576).contains(size) else {
                throw AntigravityUsageError.unsupportedVersion
            }
            try handle.seek(toOffset: UInt64(8 + headerSize) + offset)
            guard let data = try handle.read(upToCount: size), data.count == size,
                  let source = String(data: data, encoding: .utf8),
                  let start = source.range(of: "-----BEGIN CERTIFICATE-----"),
                  let end = source.range(of: "-----END CERTIFICATE-----", range: start.upperBound..<source.endIndex) else {
                throw AntigravityUsageError.unsupportedVersion
            }
            let base64 = source[start.upperBound..<end.lowerBound].components(separatedBy: .whitespacesAndNewlines).joined()
            guard let der = Data(base64Encoded: base64), let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
                throw AntigravityUsageError.unsupportedVersion
            }
            return certificate
        } catch {
            throw AntigravityUsageError.unsupportedVersion
        }
    }
}
