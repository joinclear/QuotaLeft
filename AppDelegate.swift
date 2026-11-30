import AppKit
import Foundation

enum DisplayMode: String {
    case quotaOnly
    case quotaAndReset
}

enum UsageSource: String, CaseIterable {
    case codex
    case gemini

    var title: String { self == .codex ? "Codex" : "Gemini（Antigravity）" }
    var symbol: String { self == .codex ? "⚡" : "✦" }
}

enum EnabledServices: String, CaseIterable {
    case codex
    case gemini
    case both

    var title: String {
        switch self {
        case .codex: return "仅 Codex"
        case .gemini: return "仅 Gemini（Antigravity）"
        case .both: return "同时显示"
        }
    }

    func contains(_ source: UsageSource) -> Bool {
        self == .both || rawValue == source.rawValue
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let displayModeKey = "displayMode"
    static let enabledServicesKey = "enabledServices"
    private(set) var displayMode: DisplayMode
    private(set) var enabledServices: EnabledServices
    private(set) var snapshots: [UsageSource: UsageSnapshot] = [:]
    private(set) var errorMessages: [UsageSource: String] = [:]
    private(set) var isRefreshing: Set<UsageSource> = []
    private(set) var statusItem: NSStatusItem?
    private var timer: Timer?
    private let codexClient = CodexUsageClient()
    private let geminiClient = AntigravityUsageClient()

    override init() {
        let defaults = UserDefaults.standard
        if Bundle.main.bundleIdentifier == "com.joinclear.quotaleft",
           let previous = UserDefaults(suiteName: "com.joinclear.codexleft") {
            Self.restoreSettings(defaults: defaults, previous: previous)
        }
        displayMode = DisplayMode(rawValue: defaults.string(forKey: Self.displayModeKey) ?? "") ?? .quotaOnly
        enabledServices = EnabledServices(rawValue: defaults.string(forKey: Self.enabledServicesKey) ?? "") ?? .codex
        super.init()
    }

    static func restoreSettings(defaults: UserDefaults, previous: UserDefaults) {
        // 改名前的偏好仅在新域尚未设置时迁移，不覆盖用户在新应用中的选择。
        for key in [displayModeKey, enabledServicesKey] where defaults.object(forKey: key) == nil {
            if let value = previous.string(forKey: key) { defaults.set(value, forKey: key) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        let timer = Timer(timeInterval: 60, target: self, selector: #selector(refresh(_:)), userInfo: nil, repeats: true)
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
    }

    func configureStatusItem() {
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        }
        for source in UsageSource.allCases where !enabledServices.contains(source) {
            snapshots[source] = nil
            errorMessages[source] = nil
        }
        statusItem?.menu = makeMenu()
        updateDisplay()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let sources = UsageSource.allCases.filter { enabledServices.contains($0) }
        for (index, source) in sources.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            if enabledServices == .both {
                let heading = NSMenuItem(title: source.title, action: nil, keyEquivalent: "")
                heading.isEnabled = false
                menu.addItem(heading)
            }
            // Codex 信息使用 1～6，Gemini 使用 11～16。
            let base = source == .codex ? 0 : 10
            for tag in 1...6 {
                let item = NSMenuItem()
                item.tag = base + tag
                item.isEnabled = false
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let displayMenu = NSMenu(title: "显示方式")
        displayMenu.autoenablesItems = false
        for (mode, title) in [(DisplayMode.quotaOnly, "仅显示额度"), (.quotaAndReset, "额度 + 重置时间")] {
            let item = NSMenuItem(title: title, action: #selector(changeDisplayMode(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.target = self
            displayMenu.addItem(item)
        }
        let displayItem = NSMenuItem(title: "显示方式", action: nil, keyEquivalent: "")
        displayItem.tag = 8
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)

        let servicesMenu = NSMenu(title: "显示服务")
        servicesMenu.autoenablesItems = false
        for selection in EnabledServices.allCases {
            let item = NSMenuItem(title: selection.title, action: #selector(changeEnabledServices(_:)), keyEquivalent: "")
            item.representedObject = selection.rawValue
            item.target = self
            servicesMenu.addItem(item)
        }
        let servicesItem = NSMenuItem(title: "显示服务", action: nil, keyEquivalent: "")
        servicesItem.tag = 9
        servicesItem.submenu = servicesMenu
        menu.addItem(servicesItem)

        let refreshItem = NSMenuItem(title: "立即同步", action: #selector(refresh(_:)), keyEquivalent: "")
        refreshItem.tag = 7
        refreshItem.target = self
        menu.addItem(refreshItem)
        let quitItem = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)
        return menu
    }

    @objc func refresh(_ sender: Any?) {
        for source in UsageSource.allCases where enabledServices.contains(source) {
            refreshSource(source)
        }
    }

    private func refreshSource(_ source: UsageSource) {
        guard enabledServices.contains(source), !isRefreshing.contains(source) else { return }
        isRefreshing.insert(source)
        updateDisplay()
        Task {
            do {
                let snapshot: UsageSnapshot
                switch source {
                case .codex: snapshot = try await codexClient.fetch()
                case .gemini: snapshot = try await geminiClient.fetch()
                }
                finishRefresh(.success(snapshot), for: source)
            } catch {
                finishRefresh(.failure(error), for: source)
            }
        }
    }

    func finishRefresh(_ result: Result<UsageSnapshot, Error>, for source: UsageSource) {
        isRefreshing.remove(source)
        // 关闭的服务不保留数据；已在途的请求结束后也不重新创建菜单栏项目。
        guard enabledServices.contains(source) else { return }
        switch result {
        case .success(let value):
            snapshots[source] = value
            errorMessages[source] = nil
        case .failure(let error):
            snapshots[source] = nil
            if let error = error as? UsageError {
                errorMessages[source] = error.localizedDescription
            } else if let error = error as? AntigravityUsageError {
                errorMessages[source] = error.localizedDescription
            } else {
                errorMessages[source] = "同步失败，请稍后重试"
            }
        }
        updateDisplay()
    }

    @objc func changeDisplayMode(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String,
              let mode = DisplayMode(rawValue: value) else { return }
        displayMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.displayModeKey)
        updateDisplay()
    }

    @objc func changeEnabledServices(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String,
              let selection = EnabledServices(rawValue: value) else { return }
        for source in applyEnabledServices(selection) {
            refreshSource(source)
        }
    }

    @discardableResult
    func applyEnabledServices(_ selection: EnabledServices) -> [UsageSource] {
        let previous = enabledServices
        enabledServices = selection
        UserDefaults.standard.set(selection.rawValue, forKey: Self.enabledServicesKey)
        configureStatusItem()
        return UsageSource.allCases.filter { selection.contains($0) && !previous.contains($0) }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func updateDisplay() {
        guard let menu = statusItem?.menu else { return }
        statusItem?.button?.title = Self.combinedTitle(snapshots, selection: enabledServices, mode: displayMode)
        var tooltips: [String] = []
        for source in UsageSource.allCases where enabledServices.contains(source) {
            let snapshot = snapshots[source]
            let base = source == .codex ? 0 : 10
            let fiveHour = "5 小时：剩余 \(snapshot?.fiveHour?.remainingText ?? "--%")"
            let weekly = "一周：剩余 \(snapshot?.weekly?.remainingText ?? "--%")"
            let sync = "最近同步：\(Self.dateText(snapshot?.syncedAt, format: "HH:mm"))"
            menu.item(withTag: base + 1)?.title = fiveHour
            menu.item(withTag: base + 2)?.title = "重置：\(Self.dateText(snapshot?.fiveHour?.resetAt, format: "MM/dd HH:mm"))"
            menu.item(withTag: base + 3)?.title = weekly
            menu.item(withTag: base + 4)?.title = "重置：\(Self.dateText(snapshot?.weekly?.resetAt, format: "MM/dd HH:mm"))"
            menu.item(withTag: base + 5)?.title = sync
            menu.item(withTag: base + 6)?.title = errorMessages[source] ?? ""
            menu.item(withTag: base + 6)?.isHidden = errorMessages[source] == nil
            tooltips.append([
                source.title, fiveHour,
                "重置：\(Self.dateText(snapshot?.fiveHour?.resetAt, format: "yyyy/MM/dd HH:mm:ss"))",
                weekly,
                "重置：\(Self.dateText(snapshot?.weekly?.resetAt, format: "yyyy/MM/dd HH:mm:ss"))",
                sync, errorMessages[source]
            ].compactMap { $0 }.joined(separator: "\n"))
        }
        statusItem?.button?.toolTip = tooltips.joined(separator: "\n\n")
        menu.item(withTag: 7)?.isEnabled = !UsageSource.allCases.contains {
            enabledServices.contains($0) && isRefreshing.contains($0)
        }
        for item in menu.item(withTag: 8)?.submenu?.items ?? [] {
            item.state = item.representedObject as? String == displayMode.rawValue ? .on : .off
        }
        for item in menu.item(withTag: 9)?.submenu?.items ?? [] {
            item.state = item.representedObject as? String == enabledServices.rawValue ? .on : .off
        }
    }

    static func combinedTitle(
        _ snapshots: [UsageSource: UsageSnapshot], selection: EnabledServices, mode: DisplayMode, now: Date = Date()
    ) -> String {
        UsageSource.allCases.filter { selection.contains($0) }.map {
            statusTitle(snapshots[$0], mode: mode, now: now, source: $0)
        }.joined(separator: " ")
    }

    static func statusTitle(
        _ snapshot: UsageSnapshot?, mode: DisplayMode, now: Date = Date(), source: UsageSource = .codex
    ) -> String {
        guard let snapshot else { return "\(source.symbol) 5h--% W--%" }
        var fiveHour = "5h\(snapshot.fiveHour?.remainingText ?? "--%")"
        var weekly = "W\(snapshot.weekly?.remainingText ?? "--%")"
        if mode == .quotaAndReset {
            let sameDay = snapshot.fiveHour?.resetAt.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? true
            fiveHour += " \(dateText(snapshot.fiveHour?.resetAt, format: sameDay ? "HH:mm" : "MM/dd HH:mm"))"
            weekly += " \(dateText(snapshot.weekly?.resetAt, format: "MM/dd"))"
        }
        return "\(source.symbol) \(fiveHour) \(weekly)"
    }

    static func dateText(_ date: Date?, format: String) -> String {
        guard let date else { return "--" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
