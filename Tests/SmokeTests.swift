import AppKit
import Foundation

@main
enum SmokeTests {
    @MainActor
    static func main() throws {
        print("开始验证")
        fflush(stdout)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // 独立测试可执行文件有独立的 defaults 域；不改应用设置。
        precondition(Bundle.main.bundleIdentifier != "com.joinclear.quotaleft")
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: AppDelegate.displayModeKey)
        let previousServices = defaults.object(forKey: AppDelegate.enabledServicesKey)
        defer {
            if let previous { defaults.set(previous, forKey: AppDelegate.displayModeKey) }
            else { defaults.removeObject(forKey: AppDelegate.displayModeKey) }
            if let previousServices { defaults.set(previousServices, forKey: AppDelegate.enabledServicesKey) }
            else { defaults.removeObject(forKey: AppDelegate.enabledServicesKey) }
        }
        defaults.removeObject(forKey: AppDelegate.displayModeKey)
        defaults.removeObject(forKey: AppDelegate.enabledServicesKey)

        let oldDomain = "QuotaLeftTests.legacy.\(UUID().uuidString)"
        let newDomain = "QuotaLeftTests.current.\(UUID().uuidString)"
        let oldDefaults = UserDefaults(suiteName: oldDomain)!
        let newDefaults = UserDefaults(suiteName: newDomain)!
        defer {
            oldDefaults.removePersistentDomain(forName: oldDomain)
            newDefaults.removePersistentDomain(forName: newDomain)
        }
        oldDefaults.set(DisplayMode.quotaAndReset.rawValue, forKey: AppDelegate.displayModeKey)
        oldDefaults.set(EnabledServices.both.rawValue, forKey: AppDelegate.enabledServicesKey)
        AppDelegate.restoreSettings(defaults: newDefaults, previous: oldDefaults)
        precondition(newDefaults.string(forKey: AppDelegate.displayModeKey) == DisplayMode.quotaAndReset.rawValue)
        precondition(newDefaults.string(forKey: AppDelegate.enabledServicesKey) == EnabledServices.both.rawValue)
        newDefaults.set(DisplayMode.quotaOnly.rawValue, forKey: AppDelegate.displayModeKey)
        newDefaults.set(EnabledServices.gemini.rawValue, forKey: AppDelegate.enabledServicesKey)
        AppDelegate.restoreSettings(defaults: newDefaults, previous: oldDefaults)
        precondition(newDefaults.string(forKey: AppDelegate.displayModeKey) == DisplayMode.quotaOnly.rawValue)
        precondition(newDefaults.string(forKey: AppDelegate.enabledServicesKey) == EnabledServices.gemini.rawValue)
        print("通过：改名后显示设置迁移，且不覆盖新设置")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
        }
        let now = date(15, 12, 35)
        let fiveHourReset = date(15, 13, 16)
        let weeklyReset = date(20, 9, 0)

        func window(_ seconds: Double, _ used: Double, _ reset: Date) -> [String: Any] {
            ["limit_window_seconds": seconds, "used_percent": used, "reset_at": reset.timeIntervalSince1970]
        }
        func data(_ primary: Any = NSNull(), _ secondary: Any = NSNull()) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["rate_limit": [
                "primary_window": primary, "secondary_window": secondary
            ]])
        }
        func expectError(_ body: () throws -> Void, matching: (UsageError) -> Bool) {
            do {
                try body()
                preconditionFailure("应返回错误")
            } catch {
                precondition((error as? UsageError).map(matching) == true, "错误类型不符")
            }
        }

        // 故意把一周放在 primary，5 小时放在 secondary。
        let fixture = try data(window(604_800, 20, weeklyReset), window(18_000, 23, fiveHourReset))
        let parsed = try CodexUsageClient.parse(fixture)
        precondition(parsed.fiveHour?.remainingPercent == 77)
        precondition(parsed.weekly?.remainingPercent == 80)
        precondition(parsed.fiveHour?.resetAt == fiveHourReset)
        precondition(parsed.weekly?.resetAt == weeklyReset)
        for seconds in [14_400.0, 21_600.0] {
            let value = try CodexUsageClient.parse(data(window(seconds, 23, fiveHourReset)))
            precondition(value.fiveHour != nil)
        }
        for seconds in [518_400.0, 691_200.0] {
            let value = try CodexUsageClient.parse(data(window(seconds, 20, weeklyReset)))
            precondition(value.weekly != nil)
        }
        for seconds in [14_399.0, 21_601.0, 518_399.0, 691_201.0] {
            let value = try CodexUsageClient.parse(data(window(seconds, 23, fiveHourReset), window(604_800, 20, weeklyReset)))
            precondition(value.fiveHour == nil)
        }
        let weeklyOnly = try CodexUsageClient.parse(data(window(604_800, 20, weeklyReset)))
        precondition(weeklyOnly.fiveHour == nil)
        precondition(AppDelegate.statusTitle(weeklyOnly, mode: .quotaOnly, now: now) == "⚡ 5h--% W80%")
        let fiveOnly = try CodexUsageClient.parse(data(window(18_000, 0, fiveHourReset)))
        precondition(fiveOnly.weekly == nil)
        precondition(AppDelegate.statusTitle(fiveOnly, mode: .quotaOnly, now: now) == "⚡ 5h100% W--%")
        let missingFields = try CodexUsageClient.parse(data(["limit_window_seconds": 18_000]))
        precondition(missingFields.fiveHour?.remainingPercent == nil)
        precondition(missingFields.fiveHour?.resetAt == nil)
        precondition(AppDelegate.statusTitle(missingFields, mode: .quotaAndReset, now: now) == "⚡ 5h--% -- W--% --")
        precondition(UsageWindow(usedPercent: -5, resetAt: nil).remainingPercent == 100)
        precondition(UsageWindow(usedPercent: 105, resetAt: nil).remainingPercent == 0)
        precondition(UsageWindow(usedPercent: 23.6, resetAt: nil).remainingPercent == 76)
        expectError({ _ = try CodexUsageClient.parse(Data("invalid".utf8)) }, matching: {
            if case .invalidResponse = $0 { return true }; return false
        })
        expectError({ _ = try CodexUsageClient.parse(data()) }, matching: {
            if case .noWindows = $0 { return true }; return false
        })
        expectError({
            _ = try CodexUsageClient.parse(Data(#"{"rate_limit":{"primary_window":{"used_percent":"bad"}}}"#.utf8))
        }, matching: { if case .invalidResponse = $0 { return true }; return false })
        print("通过：窗口分类、边界、缺失值、整数取整、异常数据")

        let snapshot = UsageSnapshot(fiveHour: parsed.fiveHour, weekly: parsed.weekly, syncedAt: now)
        precondition(AppDelegate.statusTitle(snapshot, mode: .quotaOnly, now: now) == "⚡ 5h77% W80%")
        precondition(AppDelegate.statusTitle(snapshot, mode: .quotaAndReset, now: now) == "⚡ 5h77% 13:16 W80% 10/20")
        let tomorrow = UsageSnapshot(
            fiveHour: UsageWindow(usedPercent: 23, resetAt: date(16, 1, 16)), weekly: parsed.weekly, syncedAt: now
        )
        precondition(AppDelegate.statusTitle(tomorrow, mode: .quotaAndReset, now: now) == "⚡ 5h77% 10/16 01:16 W80% 10/20")
        // 过了重置时间也仍用服务端额度，不自行补满。
        precondition(AppDelegate.statusTitle(snapshot, mode: .quotaOnly, now: date(21, 0, 0)) == "⚡ 5h77% W80%")
        print("通过：两种显示格式、跨日、本地重置时间、不推算额度")

        let geminiFixture = Data(#"""
        {"response":{"groups":[
          {"buckets":[
            {"bucketId":"3p-weekly","remainingFraction":0.1},
            {"bucketId":"3p-5h","remainingFraction":0.2}
          ]},
          {"buckets":[
            {"bucketId":"gemini-weekly","remainingFraction":0.8,"resetTime":"2026-10-20T01:00:00Z"},
            {"bucketId":"gemini-5h","remainingFraction":0.77,"resetTime":"2026-10-15T05:16:00.123Z"}
          ]}
        ]}}
        """#.utf8)
        let gemini = try AntigravityUsageClient.parse(geminiFixture)
        precondition(gemini.fiveHour?.remainingPercent == 77 && gemini.weekly?.remainingPercent == 80)
        precondition(gemini.fiveHour?.resetAt?.timeIntervalSince1970 == 1_792_041_360.123)
        precondition(AppDelegate.statusTitle(gemini, mode: .quotaOnly, source: .gemini) == "✦ 5h77% W80%")
        let missingGemini = try AntigravityUsageClient.parse(Data(#"{"response":{"groups":[{"buckets":[{"bucketId":"gemini-weekly","remainingFraction":0.8}]}]}}"#.utf8))
        precondition(AppDelegate.statusTitle(missingGemini, mode: .quotaOnly, source: .gemini) == "✦ 5h--% W80%")
        precondition(missingGemini.weekly?.resetAt == nil)
        let missingFraction = try AntigravityUsageClient.parse(Data(#"{"response":{"groups":[{"buckets":[{"bucketId":"gemini-5h"}]}]}}"#.utf8))
        precondition(missingFraction.fiveHour?.remainingPercent == nil)
        for (fraction, expected) in [(-0.5, 0), (1.5, 100), (0.765, 77), (0, 0), (1, 100)] {
            let data = Data("{\"response\":{\"groups\":[{\"buckets\":[{\"bucketId\":\"gemini-5h\",\"remainingFraction\":\(fraction)}]}]}}".utf8)
            let value = try AntigravityUsageClient.parse(data)
            precondition(value.fiveHour?.remainingPercent == expected)
        }
        do {
            _ = try AntigravityUsageClient.parse(Data(#"{"response":{"groups":[{"buckets":[{"bucketId":"3p-5h","remainingFraction":1}]}]}}"#.utf8))
            preconditionFailure("不能拿其他模型额度替代 Gemini")
        } catch AntigravityUsageError.noWindows { }
        do {
            _ = try AntigravityUsageClient.parse(Data("invalid".utf8))
            preconditionFailure("应拒绝无效响应")
        } catch AntigravityUsageError.invalidResponse { }
        precondition(AntigravityUsageClient.services(in: "123 /Applications/Antigravity.app/Contents/Resources/bin/language_server\n").first?.pid == "123")
        precondition(AntigravityUsageClient.services(in: "123 /Applications/Antigravity.app/Contents/Resources/bin/language_server\n 456 /Applications/Antigravity.app/Contents/Resources/bin/language_server\n").count == 2)
        precondition(AntigravityUsageClient.services(in: "456 /Applications/Other.app/Contents/Resources/bin/language_server\n").isEmpty)
        precondition(AntigravityUsageClient.isMainService(in: "/Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone --https_server_port 0"))
        for command in [
            "language_server --as-user",
            "language_server --as-user --model mock-model",
            "language_server --standalone --as-user",
            "language_server --standalone-worker",
            "language_server --model standalone"
        ] {
            precondition(!AntigravityUsageClient.isMainService(in: command))
        }
        precondition(AntigravityUsageClient.csrfToken(in: "server OTHER=value ANTIGRAVITY_SERVER_CSRF_TOKEN=mock-token NEXT=value") == "mock-token")
        precondition(AntigravityUsageClient.csrfToken(in: "server OTHER=value") == nil)
        precondition(AntigravityUsageClient.ports(in: "p123\nn127.0.0.1:1234\nn*:1234\nn[::1]:5678\nn192.168.1.1:9999\nn*:70000\n") == [1234, 5678])
        precondition(AntigravityUsageClient.httpPort(in: "language_server --standalone --http_server_port 0") == 0)
        precondition(AntigravityUsageClient.httpPort(in: "language_server --standalone --http_server_port=1234") == 1234)
        precondition(AntigravityUsageClient.httpPort(in: "language_server --standalone --https_server_port 0") == nil)
        for argument in ["", "bad", "-1", "65536"] {
            precondition(AntigravityUsageClient.httpPort(in: "language_server --http_server_port=\(argument)") == nil)
        }
        precondition(AntigravityUsageClient.httpPort(in: "language_server --http_server_port") == nil)
        precondition(AntigravityUsageClient.ports(in: "p123\nn127.0.0.1:1234\nn*:3456\nn[::1]:5678\nn192.168.1.1:9999\n", loopbackOnly: true) == [1234])
        let mismatch = Data("Client sent an HTTP request to an HTTPS server.\n".utf8)
        precondition(AntigravityUsageClient.isHTTPSPortResponse(status: 400, data: mismatch))
        precondition(!AntigravityUsageClient.isHTTPSPortResponse(status: 401, data: mismatch))
        precondition(!AntigravityUsageClient.isHTTPSPortResponse(status: 400, data: Data(#"{"code":"invalid_argument"}"#.utf8)))
        precondition(!AntigravityUsageClient.isHTTPSPortResponse(status: 403, data: Data("forbidden".utf8)))
        print("通过：Gemini 窗口解析、本地主服务识别及辅助进程排除")
        print("通过：新版本机 HTTP 配置、端口归属范围、协议不匹配识别及旧版 HTTPS 默认路径")

        let delegate = AppDelegate()
        precondition(delegate.displayMode == .quotaOnly && delegate.enabledServices == .codex)
        delegate.configureStatusItem()
        let statusItem = delegate.statusItem!
        let button = statusItem.button!
        delegate.finishRefresh(.success(snapshot), for: .codex)
        let menu = statusItem.menu!
        precondition(button.title == "⚡ 5h77% W80%")
        precondition(button.toolTip!.contains("2026/10/15 13:16:00"))
        precondition(button.toolTip!.contains("2026/10/20 09:00:00"))
        precondition(menu.item(withTag: 2)!.title == "重置：10/15 13:16")
        precondition(menu.item(withTag: 5)!.title == "最近同步：12:35")
        let displayMenu = menu.item(withTag: 8)!.submenu!
        precondition(displayMenu.items[0].state == .on)
        displayMenu.performActionForItem(at: 1)
        precondition(button.title == AppDelegate.statusTitle(snapshot, mode: .quotaAndReset))
        precondition(displayMenu.items[1].state == .on && displayMenu.items[0].state == .off)
        precondition(delegate.isRefreshing.isEmpty && delegate.snapshots[.codex]?.syncedAt == now)
        precondition(AppDelegate().displayMode == .quotaAndReset)
        displayMenu.performActionForItem(at: 0)
        precondition(button.title == "⚡ 5h77% W80%")
        precondition(AppDelegate().displayMode == .quotaOnly)

        precondition(delegate.applyEnabledServices(.both) == [.gemini])
        // 同时显示也复用同一个原生项目，避免两个项目之间的系统留白。
        precondition(delegate.statusItem === statusItem)
        precondition(AppDelegate().enabledServices == .both)
        delegate.finishRefresh(.success(gemini), for: .gemini)
        precondition(button.title == "⚡ 5h77% W80% ✦ 5h77% W80%")
        let combinedMenu = statusItem.menu!
        precondition(combinedMenu.item(withTag: 9)!.submenu!.items[2].state == .on)
        precondition(combinedMenu.items.contains { $0.title == "Codex" })
        precondition(combinedMenu.items.contains { $0.title == "Gemini（Antigravity）" })
        precondition(combinedMenu.item(withTag: 1)!.title == "5 小时：剩余 77%")
        precondition(combinedMenu.item(withTag: 11)!.title == "5 小时：剩余 77%")
        precondition(button.toolTip!.contains("Codex") && button.toolTip!.contains("Gemini（Antigravity）"))
        combinedMenu.item(withTag: 8)!.submenu!.performActionForItem(at: 1)
        precondition(delegate.displayMode == .quotaAndReset)
        precondition(button.title == AppDelegate.combinedTitle(delegate.snapshots, selection: .both, mode: .quotaAndReset))
        precondition(AppDelegate.combinedTitle([.codex:snapshot,.gemini:snapshot], selection: .both, mode: .quotaAndReset, now: now) == "⚡ 5h77% 13:16 W80% 10/20 ✦ 5h77% 13:16 W80% 10/20")
        precondition(delegate.isRefreshing.isEmpty)
        combinedMenu.item(withTag: 8)!.submenu!.performActionForItem(at: 0)

        delegate.finishRefresh(.failure(AntigravityUsageError.notRunning), for: .gemini)
        precondition(button.title == "⚡ 5h77% W80% ✦ 5h--% W--%")
        precondition(combinedMenu.item(withTag: 16)!.title == "请先启动并登录 Antigravity")
        precondition(combinedMenu.item(withTag: 6)!.isHidden)
        delegate.finishRefresh(.success(gemini), for: .gemini)
        delegate.finishRefresh(.failure(UsageError.timeout), for: .codex)
        precondition(button.title == "⚡ 5h--% W--% ✦ 5h77% W80%")
        precondition(combinedMenu.item(withTag: 16)!.isHidden)
        precondition(delegate.applyEnabledServices(.gemini).isEmpty)
        precondition(delegate.statusItem === statusItem)
        precondition(button.title == "✦ 5h77% W80%")
        precondition(statusItem.menu!.item(withTag: 1) == nil)
        precondition(delegate.snapshots[.codex] == nil)
        precondition(AppDelegate().enabledServices == .gemini)
        delegate.finishRefresh(.success(snapshot), for: .codex)
        precondition(delegate.snapshots[.codex] == nil && button.title == "✦ 5h77% W80%")
        precondition(delegate.applyEnabledServices(.codex) == [.codex])
        precondition(delegate.statusItem === statusItem)
        precondition(button.title == "⚡ 5h--% W--%")
        precondition(statusItem.menu!.item(withTag: 11) == nil)
        precondition(delegate.snapshots[.gemini] == nil)
        precondition(AppDelegate().enabledServices == .codex)
        let sourceMenu = statusItem.menu!.item(withTag: 9)!.submenu!
        sourceMenu.performActionForItem(at: 0)
        precondition(delegate.isRefreshing.isEmpty)
        print("通过：单项合并显示、一个空格间隔、分组菜单、两种格式、三种选择及失败隔离")

        let httpFailure = HTTPURLResponse(
            url: URL(string: "https://example.invalid/usage")!, statusCode: 503, httpVersion: nil, headerFields: nil
        )!
        let httpSuccess = HTTPURLResponse(
            url: URL(string: "https://example.invalid/usage")!, statusCode: 200, httpVersion: nil, headerFields: nil
        )!
        let successfulResponse = try CodexUsageClient.parseResponse(fixture, response: httpSuccess)
        precondition(successfulResponse.fiveHour?.remainingPercent == 77)
        let codexMenu = delegate.statusItem!.menu!
        for response in [httpFailure, httpSuccess] {
            delegate.finishRefresh(.success(snapshot), for: .codex)
            do {
                _ = try CodexUsageClient.parseResponse(Data("invalid".utf8), response: response)
                preconditionFailure("应返回错误")
            } catch {
                delegate.finishRefresh(.failure(error), for: .codex)
            }
            precondition(delegate.snapshots[.codex] == nil)
            precondition(delegate.statusItem!.button!.title == "⚡ 5h--% W--%")
            precondition(codexMenu.item(withTag: 1)!.title == "5 小时：剩余 --%")
            precondition(codexMenu.item(withTag: 5)!.title == "最近同步：--")
            precondition(!codexMenu.item(withTag: 6)!.isHidden)
            delegate.finishRefresh(.success(snapshot), for: .codex)
            precondition(codexMenu.item(withTag: 6)!.isHidden)
        }
        NSStatusBar.system.removeStatusItem(statusItem)
        print("通过：Codex HTTP/解析失败清空及恢复")
        print("全部验证通过（模拟数据，无真实凭据及网络请求）")
    }
}
