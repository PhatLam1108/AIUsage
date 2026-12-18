// DashboardStore.swift: everything the window shows, parsed from ~/.ai_usage_cache.json,
// plus the actions (refresh, sign in, limit resets) and the "needs attention" feed.
// Views only read from here; the fetch scripts are the only writers of the cache.

import SwiftUI
import AppKit

// MARK: - Pages

enum Page: String, Hashable, CaseIterable, Identifiable {
    case overview, claude, codex, antigravity, gemini
    var id: String { rawValue }
}

// MARK: - Models

struct BarItem: Identifiable {
    let id: String
    let label: String              // "5 giờ", "Tuần", "Fable · tuần"
    let value: Int                 // % used; -1 = not reported by the service
    let color: Color?
    let gradient: Bool
    let resetDate: Date?
    let window: TimeInterval       // 0 = not a rolling window (no pace, no countdown)
    var valueText: String? = nil   // replaces the big "%" (API credit shows dollars left)
    var note: String? = nil        // replaces the countdown

    init(_ label: String, _ value: Int, color: Color? = nil, gradient: Bool = false, resetDate: Date? = nil,
         window: TimeInterval = QuotaWindow.week, valueText: String? = nil, note: String? = nil) {
        self.id = label; self.label = label; self.value = value
        self.color = color; self.gradient = gradient; self.resetDate = resetDate; self.window = window
        self.valueText = valueText; self.note = note
    }
    var reported: Bool { value >= 0 }
    var paceInput: PaceInput { PaceInput(short: label, value: value, reset: resetDate, window: window) }
}

struct ProviderData: Identifiable {
    let id: String                 // "claude" | "chatgpt" | "antigravity"
    let name: String
    let plan: String
    let logo: String               // BrandIcon key
    let color: Color
    var bars: [BarItem] = []
    var needsLogin = false
    var needsVerify = false        // Antigravity: Google wants the account verified again
    var fetchedAt: Date? = nil
    var hasData = false            // false until the first successful fetch of this source
    var enabled = true             // switched on in the Accounts window
    var account = ""               // Antigravity: which Google account (label or email)
    var extras: [BarItem] = []     // side quotas of the same account (Antigravity: Claude/GPT, Argon)
    var limitReached = false       // the service says a limit is hit right now
    var models: [String] = []      // models the account can use, as the service lists them

    /// The quota closest to its limit (what the sidebar ring shows).
    var worst: BarItem? { bars.filter { $0.reported && $0.window > 0 }.max { $0.value < $1.value } }
    var live: Bool { enabled && hasData && !needsLogin }
}

struct ClaudeAPI {
    var balance = 0.0, grant = 200.0
    var spendMonth: Double? = nil, tierLimit: Double? = nil, tierResets: Date? = nil
    var cacheHit: Int? = nil, tokens7d: Int? = nil
    var needsLogin = false
}

/// Cloud session credits on claude.ai (remote Claude Code sessions): dollars left of
/// a fixed allowance that expires on a date.
struct ClaudeCloud {
    var left = 0.0, limit = 0.0
    var expires: Date? = nil
}

struct Share: Identifiable { let id = UUID(); let name: String; let pct: Int }

struct InsightSide {
    var requests = 0, sessions = 0
    var subagentHeavy = 0, longSession = 0, bigContext = 0
    var subagents: [Share] = [], models: [Share] = [], projects: [Share] = []
}

struct CodexStats {
    var sessions = 0, turns = 0, responses = 0, tokens = 0, peakContext = 0, compactions = 0
    var open = 0
    var byHost: [(host: String, turns: Int)] = []
    var lastActivity: Date? = nil
    var tokInput = 0, tokCached = 0, tokOutput = 0, tokReasoning = 0
    var models: [Share] = [], sources: [Share] = [], projects: [Share] = []
    var done = 0, failed = 0, interrupted = 0, avgTurnSec = 0
    var commands = 0, fileChanges = 0, mcpCalls = 0, webSearches = 0
}

struct RemoteStatus: Identifiable { var id: String { host }; let host: String; let ok: Bool; let at: Date? }

struct Insights {
    var day = InsightSide(), week = InsightSide()
    var hourly: [(hour: String, pct: Double)] = []
    var codexDay = CodexStats(), codexWeek = CodexStats()
    var codexAny = true
    var remote: [RemoteStatus] = []
    var present = false
}

struct CodexPeriod: Identifiable {
    let id = UUID()
    let weekly: Bool
    let start: Date, end: Date
    let pct: Double
    let models: [(String, Double)], surfaces: [(String, Double)]
}

struct CodexCredit: Identifiable {
    let id: String
    let title: String
    let granted: Date?, expires: Date?
    let status: String             // "available" | "redeemed" | …
    var available: Bool { status == "available" }
}

struct CodexResets {
    var available = 0, used30d = 0, granted30d = 0
    var lastUsed: Date? = nil
    var credits: [CodexCredit] = []
    var history: [(kind: String, at: Date)] = []
    /// The available credit that expires first: the one to spend.
    var next: CodexCredit? { credits.filter(\.available).min { ($0.expires ?? .distantFuture) < ($1.expires ?? .distantFuture) } }
}

struct CodexHistory {
    var resets = CodexResets()
    var periods: [CodexPeriod] = []
    /// Credits each UTC day's Codex work came to ("yyyy-MM-dd" -> credits).
    var creditsDaily: [String: Double] = [:]
    /// What a credit sells for: packs of 1,000 for $40.
    static let usdPerCredit = 0.04

    /// The current week's plan usage in dollars at the credit price, split by model in proportion
    /// to each model's share of the weekly limit. The first day counts only from the week's start.
    func weekSpend(now: Date) -> (usd: Double, pct: Double, models: [(name: String, usd: Double, pct: Double)])? {
        guard !creditsDaily.isEmpty,
              let w = periods.filter({ $0.weekly && $0.start <= now && $0.end > now }).max(by: { $0.start < $1.start }) else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let fmt = DateFormatter(); fmt.calendar = cal; fmt.timeZone = cal.timeZone; fmt.dateFormat = "yyyy-MM-dd"
        let firstDay = cal.startOfDay(for: w.start)
        var credits = 0.0
        for (day, c) in creditsDaily {
            guard let d = fmt.date(from: day), d >= firstDay, d <= now else { continue }
            if d == firstDay { credits += c * max(0, 1 - w.start.timeIntervalSince(firstDay) / 86400) } else { credits += c }
        }
        let usd = credits * Self.usdPerCredit
        guard usd > 0 else { return nil }
        let total = max(w.pct, w.models.reduce(0) { $0 + $1.1 }, 0.0001)
        var models = w.models.filter { $0.1 > 0 }.map { (name: $0.0, usd: usd * $0.1 / total, pct: $0.1) }
        let rest = total - w.models.reduce(0) { $0 + $1.1 }
        if rest >= 0.5 { models.append((name: String(localized: "khác"), usd: usd * rest / total, pct: rest)) }
        return (usd, w.pct, models)
    }
    var daily: [(day: String, models: [String: Double])] = []
    var fetchedAt: Date? = nil
}

struct GeminiModel: Identifiable {
    let id: String; let requests: Int; let input: Int; let output: Int; let cost: Double; let priced: Bool
}

struct GeminiData {
    var balance: Double? = nil
    var topupAmount: Double? = nil, topupDate: String? = nil
    var tier: String? = nil, tierCap: Double? = nil
    var estToday = 0.0, estWeek = 0.0, estMonth = 0.0
    var exactToday: Double? = nil, exactWeek: Double? = nil, exactMonth: Double? = nil
    var exactThrough: String? = nil
    var aistudioMonth: Double? = nil
    var daily: [(day: String, cost: Double)] = []
    var models: [GeminiModel] = []
    var needsLogin = false, balanceStale = false
    var fetchedAt: Date? = nil
    var present = false

    var exact: Bool { exactMonth != nil }
    var today: Double { exact ? (exactToday ?? 0) : estToday }
    var week: Double { exact ? (exactWeek ?? 0) : estWeek }
    var month: Double { exact ? (exactMonth ?? 0) : estMonth }
    var perDay: Double { week / 7 }
    /// Days the balance lasts at the 7-day average.
    var runway: Int? { perDay > 0 ? balance.map { Int($0 / perDay) } : nil }
    var projectedMonth: Double {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let d = cal.component(.day, from: Date()), n = cal.range(of: .day, in: .month, for: Date())?.count ?? 30
        return d > 0 ? month / Double(d) * Double(n) : month
    }
}

// MARK: - Attention feed

struct Attention: Identifiable {
    enum Level: Int, Comparable {
        case critical, warning, info
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    enum Action { case refresh(String, String), refreshMany([String]), loginClaude, loginConsole, loginGoogle, codexReset, claudeReset, accounts, open(Page) }
    let id: String
    let level: Level
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    var action: Action? = nil
    var actionTitle: String? = nil
    var page: Page? = nil
    /// Several buttons instead of `action` (the grouped stale-data card).
    var actions: [(Action, String, String)] = []     // action, title, help
}

// MARK: - Store

@Observable
final class DashboardStore {
    var claude = ProviderData(id: "claude", name: "Claude", plan: "MAX", logo: "claude", color: .claude)
    var chatgpt = ProviderData(id: "chatgpt", name: "ChatGPT", plan: "PLUS", logo: "openai", color: .openai)
    var agy = ProviderData(id: "antigravity", name: "Antigravity", plan: "AI PRO", logo: "gemini", color: .geminiBlue)
    /// Extra Antigravity accounts (Accounts window), in their configured order.
    var agyMore: [ProviderData] = []
    /// Per Antigravity account (main first): weekly-limit points used per local day ("yyyy-MM-dd").
    var agyDaily: [(name: String, days: [String: Double])] = []
    var claudeAPI: ClaudeAPI? = nil
    var claudeCloud: ClaudeCloud? = nil
    var claudeResets = 0
    /// Each banked claude.ai reset by kind ("Fable" refills only the Fable allowance).
    var claudeResetGrants: [(kind: String, expires: Date?)] = []
    var insights = Insights()
    var codexHist = CodexHistory()
    var gemini = GeminiData()
    var config = AppConfig.load()
    var loading: Set<String> = []
    var resetMessage: String? = nil

    @ObservationIgnored private var cacheMtime: Date? = nil
    @ObservationIgnored private var timer: Timer? = nil

    /// ChatGPT accounts besides the one in ~/.codex (config codex_accounts).
    var chatgptMore: [ProviderData] = []
    /// Banked reset credits of each extra ChatGPT account, by its provider id ("chatgpt-<id>").
    var chatgptMoreResets: [String: CodexResets] = [:]
    var subscriptions: [ProviderData] { [claude, chatgpt] + chatgptMore + [agy] + agyMore }
    var anyLoading: Bool { !loading.isEmpty }

    // UI id -> fetch_one.sh argument
    static let fetchArg: [String: String] = [
        "claude": "claude", "chatgpt": "codex", "antigravity": "agy", "gemini": "gemini", "insights": "insights", "codexhist": "codexhist"
    ]
    /// Part of a source, refreshed on its own (not part of refreshAll, which already covers them).
    static let partialArg: [String: String] = ["antigravity-main": "agymain", "antigravity-extra": "agyextra"]

    /// Refresh groups of the stale-data card.
    static let mainAccounts = ["claude", "chatgpt", "codexhist", "antigravity-main"]
    static let extraAccounts = ["antigravity-extra"]
    static let apiMoney = ["gemini", "claude"]

    init() {
        load()
        cacheMtime = Self.cacheModTime()
        // Background refreshes (5-min LaunchAgent, widget button) land in the cache file;
        // poll its mtime so an open window follows without a manual reload.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let m = Self.cacheModTime()
            if m != self.cacheMtime { self.cacheMtime = m; self.load() }
            let c = AppConfig.load()
            if c != self.config { self.config = c; self.load() }
        }
    }

    // MARK: Actions

    func refreshAll() {
        loading = Set(Self.fetchArg.keys)
        for (ui, arg) in Self.fetchArg { fetch(ui, arg) }
    }

    func refresh(_ ui: String) {
        // An extra account's card refreshes its whole service (the script reads every account).
        let extra = ui.hasPrefix("chatgpt-") ? "codex" : ui.hasPrefix("antigravity-") ? "agyextra" : nil
        guard let arg = Self.fetchArg[ui] ?? Self.partialArg[ui] ?? extra else { return }
        loading.insert(ui)
        fetch(ui, arg)
    }

    private func fetch(_ ui: String, _ arg: String) {
        DispatchQueue.global().async {
            _ = Shell.run("/bin/bash", [AppPaths.fetchOne, arg], timeout: 240)
            DispatchQueue.main.async {
                self.load()
                self.loading.remove(ui)
            }
        }
    }

    /// Opens the helper window (sign-in, or claude.ai's usage page), then refetches once the user closes it.
    func runHelper(_ arg: String, thenFetch provider: String, spinner: String) {
        loading.insert(spinner)
        DispatchQueue.global().async {
            _ = Shell.run(AppPaths.helper, [arg], timeout: 1800)
            _ = Shell.run("/bin/bash", [AppPaths.fetchOne, provider], timeout: 240)
            DispatchQueue.main.async {
                self.load()
                self.loading.remove(spinner)
            }
        }
    }

    func loginClaude() { runHelper("login", thenFetch: "claude", spinner: "claude") }
    func loginConsole() { runHelper("login-console", thenFetch: "claude", spinner: "console-login") }
    func loginGoogle() { runHelper("login-aistudio", thenFetch: "gemini", spinner: "gemini-login") }
    func openClaudeResets() { runHelper("open", thenFetch: "claude", spinner: "claude-reset") }

    /// Asks first (a credit is spent for good), then redeems the credit that expires soonest.
    /// Asks first (a credit is spent for good), then redeems the credit that expires soonest.
    /// `account`: an extra ChatGPT account's provider id; nil = the main ~/.codex account.
    func useCodexReset(account: String? = nil) {
        let extra = account.flatMap { id in config.codexAccounts.first { "chatgpt-" + $0.id == id } }
        let r = extra == nil ? codexHist.resets : (chatgptMoreResets[account ?? ""] ?? CodexResets())
        guard let id = r.next?.id else { return }
        let who = extra.map { a in chatgptMore.first { $0.id == "chatgpt-" + a.id }?.account ?? "" } ?? chatgpt.account
        let alert = NSAlert()
        alert.messageText = String(localized: "Dùng 1 lượt reset Codex?")
        alert.informativeText = (who.isEmpty ? "" : who + ". ")
            + String(localized: "Giới hạn tuần và 5 giờ của Codex sẽ được đặt lại ngay. Sau lần này còn \(max(0, r.available - 1)) lượt.")
        alert.addButton(withTitle: String(localized: "Dùng lượt reset"))
        alert.addButton(withTitle: String(localized: "Huỷ"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let spinner = "codex-reset" + (account.map { "-" + $0 } ?? "")
        loading.insert(spinner)
        Task {
            var msg: String
            do {
                let code: String
                if let extra { code = try await LimitReset.consumeCodex(creditID: id, authPath: extra.home + "/auth.json") }
                else { code = try await LimitReset.consumeCodex(creditID: id) }
                msg = code == "already_redeemed" ? String(localized: "Lượt này đã được dùng trước đó.") : String(localized: "Đã reset giới hạn Codex.")
            } catch {
                msg = String(localized: "Reset Codex thất bại: \(error.localizedDescription)")
            }
            await MainActor.run {
                self.resetMessage = msg
                self.loading.remove(spinner)
                self.refresh("chatgpt")
                self.refresh("codexhist")
            }
        }
    }

    private static func cacheModTime() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: AppPaths.cache))?[.modificationDate] as? Date
    }

    // MARK: Attention feed

    /// What deserves a look right now, most urgent first. Built only from data the
    /// fetch scripts already have; every entry says what to do about it.
    func attention(now: Date) -> [Attention] {
        var out: [Attention] = []
        var stale: [ProviderData] = []
        let short = Self.dayTime

        for p in subscriptions where p.enabled {
            if !p.hasData {
                out.append(Attention(id: "nodata-\(p.id)", level: .info, icon: "person.crop.circle.badge.questionmark", tint: .secondary,
                                     title: String(localized: "\(p.name) chưa kết nối"),
                                     detail: String(localized: "Chưa có số liệu. Đăng nhập trong cửa sổ Tài khoản."),
                                     action: .accounts, actionTitle: String(localized: "Mở Tài khoản")))
                continue
            }
            if p.needsVerify {
                out.append(Attention(id: "verify-\(p.id)", level: .critical, icon: "person.crop.circle.badge.exclamationmark", tint: .red,
                                     title: String(localized: "\(p.name) cần xác minh tài khoản"),
                                     detail: String(localized: "Google yêu cầu xác minh lại tài khoản nên số liệu không cập nhật. Bấm Đăng nhập lại ở tài khoản này."),
                                     action: .accounts, actionTitle: String(localized: "Mở Tài khoản")))
                continue
            }
            if p.needsLogin {
                out.append(Attention(id: "login-\(p.id)", level: .critical, icon: "person.crop.circle.badge.exclamationmark", tint: .red,
                                     title: String(localized: "\(p.name) cần đăng nhập lại"),
                                     detail: String(localized: "Phiên đăng nhập đã hết hạn nên số liệu không cập nhật."),
                                     action: p.id == "claude" ? .loginClaude : .accounts, actionTitle: String(localized: "Đăng nhập")))
                continue
            }
            if isStaleFetch(p.fetchedAt, asOf: now) { stale.append(p) }
            for b in p.bars where b.reported && b.window > 0 && (b.resetDate.map { $0 > now } ?? true) {
                let reset = b.resetDate.map { shortCountdown(to: $0, from: now) }
                if b.value >= 95 {
                    out.append(Attention(id: "crit-\(p.id)-\(b.id)", level: .critical, icon: "gauge.with.dots.needle.100percent", tint: .red,
                                         title: String(localized: "\(p.name) \(b.label): còn \(max(0, 100 - b.value))%"),
                                         detail: reset.map { String(localized: "Reset sau \($0).") } ?? "",
                                         page: page(for: p.id)))
                } else if let when = projectedRunOut(b.paceInput, now: now) {
                    out.append(Attention(id: "pace-\(p.id)-\(b.id)", level: .warning, icon: "chart.line.uptrend.xyaxis", tint: .orange,
                                         title: String(localized: "\(p.name) \(b.label): dự kiến hết \(runOutPhrase(when, now: now))"),
                                         detail: String(localized: "Đang dùng \(b.value)%, nhanh hơn nhịp đều.") + (reset.map { " " + String(localized: "Reset sau \($0).") } ?? ""),
                                         page: page(for: p.id)))
                }
            }
        }

        // Old numbers, all in one card: one button per refresh group that has something old.
        let geminiStale = config.providers.gemini && gemini.present && isStaleFetch(gemini.fetchedAt, asOf: now)
        if !stale.isEmpty || geminiStale {
            let mainStale = stale.filter { !$0.id.hasPrefix("antigravity-") }
            let extraStale = stale.filter { $0.id.hasPrefix("antigravity-") }
            var names = stale.map { $0.id.hasPrefix("antigravity-") ? $0.account : $0.name }
            if geminiStale { names.append("Gemini API") }
            let oldest = (stale.compactMap(\.fetchedAt) + (geminiStale ? [gemini.fetchedAt].compactMap { $0 } : [])).min()
            var buttons: [(Attention.Action, String, String)] = []
            if !mainStale.isEmpty {
                buttons.append((.refreshMany(Self.mainAccounts), String(localized: "Acc chính"),
                                String(localized: "Làm mới Claude, ChatGPT và tài khoản Antigravity chính")))
            }
            if !extraStale.isEmpty {
                buttons.append((.refreshMany(Self.extraAccounts), String(localized: "Acc phụ"),
                                String(localized: "Làm mới các tài khoản Antigravity phụ")))
            }
            if geminiStale || mainStale.contains(where: { $0.id == "claude" }) {
                buttons.append((.refreshMany(Self.apiMoney), String(localized: "Tiền API"),
                                String(localized: "Làm mới số dư Gemini API và credit Anthropic")))
            }
            out.append(Attention(id: "stale", level: .warning, icon: "clock.badge.exclamationmark", tint: .orange,
                                 title: String(localized: "Số liệu cũ ở \(names.count) nguồn"),
                                 detail: names.joined(separator: ", ")
                                     + (oldest.map { ". " + String(localized: "Cũ nhất từ \(short.string(from: $0)).") } ?? ""),
                                 actions: buttons))
        }

        // Money.
        if config.providers.gemini, gemini.present {
            if gemini.needsLogin {
                out.append(Attention(id: "gem-login", level: .warning, icon: "person.crop.circle.badge.exclamationmark", tint: .orange,
                                     title: String(localized: "Google AI Studio cần đăng nhập lại"),
                                     detail: String(localized: "Không đọc được số dư credit."),
                                     action: .loginGoogle, actionTitle: String(localized: "Đăng nhập"), page: .gemini))
            }
            if let days = gemini.runway, days < 21 {
                out.append(Attention(id: "gem-runway", level: days < 7 ? .critical : .warning, icon: "creditcard.trianglebadge.exclamationmark",
                                     tint: days < 7 ? .red : .orange,
                                     title: String(localized: "Số dư Gemini còn đủ khoảng \(days) ngày"),
                                     detail: String(localized: "Theo mức chi trung bình 7 ngày: \(money(gemini.perDay))/ngày."), page: .gemini))
            }
            if gemini.perDay > 0, gemini.today > gemini.perDay * 2.5, gemini.today > 0 {
                out.append(Attention(id: "gem-spike", level: .warning, icon: "bolt.circle", tint: .orange,
                                     title: String(localized: "Chi Gemini hôm nay cao bất thường"),
                                     detail: String(localized: "\(money(gemini.today)), gấp \(String(format: "%.1f", gemini.today / gemini.perDay)) lần mức trung bình."), page: .gemini))
            }
        }
        if let api = claudeAPI, config.providers.console, !api.needsLogin, api.grant > 0, api.balance / api.grant < 0.15 {
            out.append(Attention(id: "api-low", level: .warning, icon: "creditcard", tint: .orange,
                                 title: String(localized: "API credit Anthropic còn $\(String(format: "%.2f", api.balance))"),
                                 detail: String(localized: "Credit được cấp lại khi gia hạn gói."), page: .claude))
        }

        // Machines whose Claude Code numbers are missing this run.
        for h in insights.remote where !h.ok {
            out.append(Attention(id: "host-\(h.host)", level: .info, icon: "server.rack", tint: .secondary,
                                 title: String(localized: "Không kết nối được máy \(h.host)"),
                                 detail: String(localized: "Số liệu Claude Code của máy này đang là số cũ.") + (h.at.map { " " + String(localized: "Lần cuối: \(short.string(from: $0)).") } ?? ""),
                                 action: .accounts, actionTitle: String(localized: "Kiểm tra")))
        }
        return out.sorted { $0.level < $1.level }
    }

    func page(for providerID: String) -> Page {
        switch providerID {
        case "claude": return .claude
        case "chatgpt": return .codex
        default: return .antigravity
        }
    }

    static let dayTime: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm d/M"; f.timeZone = .current; return f
    }()

    // MARK: Cache parsing

    func load() {
        let json = (try? Data(contentsOf: URL(fileURLWithPath: AppPaths.cache)))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let p = config.providers

        func num(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }

        // Claude
        let c = json["claude"] as? [String: Any] ?? [:]
        let weeklyReset = parseISODate(c["weekly_reset"] as? String)
        // No "session" means the plan has no 5-hour limit (verified Ultra accounts).
        var cb: [BarItem] = []
        if let session = c["session"] as? Int {
            cb.append(BarItem(String(localized: "5 giờ"), session, resetDate: parseISODate(c["session_reset"] as? String), window: QuotaWindow.fiveHours))
        }
        cb.append(BarItem(String(localized: "Tuần"), c["weekly"] as? Int ?? 0, resetDate: weeklyReset))
        // Per-model weekly limits (claude.ai "weekly_scoped", e.g. Fable).
        for s in c["scoped"] as? [[String: Any]] ?? [] {
            guard let label = s["label"] as? String else { continue }
            cb.append(BarItem(String(localized: "\(label) · tuần"), s["pct"] as? Int ?? 0,
                              resetDate: parseISODate(s["reset"] as? String) ?? weeklyReset))
        }
        claude = ProviderData(id: "claude", name: "Claude", plan: c["plan"] as? String ?? "MAX", logo: "claude", color: .claude,
                              bars: cb, needsLogin: c["needs_login"] as? Bool ?? false,
                              fetchedAt: parseISODate(c["fetched_at"] as? String),
                              hasData: c["weekly"] != nil || c["needs_login"] as? Bool == true, enabled: p.claude)
        claudeResets = (c["resets"] as? [String: Any])?["available"] as? Int ?? 0
        claudeResetGrants = ((c["resets"] as? [String: Any])?["grants"] as? [[String: Any]] ?? []).map {
            (kind: $0["kind"] as? String ?? "", expires: parseISODate($0["expires"] as? String))
        }
        if let a = c["api"] as? [String: Any], let bal = num(a["balance"]), p.console {
            claudeAPI = ClaudeAPI(balance: bal, grant: max(num(a["grant"]) ?? 200, 1), spendMonth: num(a["spend_month"]),
                                  tierLimit: num(a["tier_limit"]), tierResets: parseISODate(a["tier_resets"] as? String),
                                  cacheHit: a["cache_hit"] as? Int, tokens7d: a["tokens_7d"] as? Int,
                                  needsLogin: a["needs_login"] as? Bool ?? false)
        } else {
            claudeAPI = nil
        }
        if let cl = c["cloud"] as? [String: Any], let left = num(cl["left"]), let limit = num(cl["limit"]), limit > 0 {
            claudeCloud = ClaudeCloud(left: left, limit: limit, expires: parseISODate(cl["expires"] as? String))
        } else {
            claudeCloud = nil
        }

        // ChatGPT / Codex
        func codex(_ cx: [String: Any], id: String, name: String, account: String) -> ProviderData {
            // Some accounts have only the weekly limit: OpenAI sends no 5-hour window for them.
            let session = cx["session"] as? Int ?? 0
            let noFiveHour = session < 0 && (cx["weekly"] as? Int ?? -1) >= 0
            return ProviderData(id: id, name: name, plan: cx["plan"] as? String ?? "PLUS", logo: "openai", color: .openai, bars: [
                BarItem(String(localized: "5 giờ"), session, resetDate: parseISODate(cx["session_reset"] as? String), window: QuotaWindow.fiveHours,
                        valueText: noFiveHour ? String(localized: "không giới hạn") : nil),
                BarItem(String(localized: "Tuần"), cx["weekly"] as? Int ?? 0, resetDate: parseISODate(cx["weekly_reset"] as? String)),
            ], needsLogin: cx["needs_login"] as? Bool ?? false, fetchedAt: parseISODate(cx["fetched_at"] as? String),
               hasData: cx["session"] != nil, enabled: p.codex, account: account,
               limitReached: cx["limit_reached"] as? Bool ?? false, models: cx["models"] as? [String] ?? [])
        }
        let cx = json["codex"] as? [String: Any] ?? [:]
        chatgpt = codex(cx, id: "chatgpt", name: "ChatGPT", account: cx["email"] as? String ?? "")
        chatgptMoreResets = [:]
        for a in config.codexAccounts {
            guard let r = (json[a.cacheKey] as? [String: Any])?["resets"] as? [String: Any] else { continue }
            var cr = CodexResets()
            cr.available = r["available"] as? Int ?? 0
            cr.credits = (r["credits"] as? [[String: Any]] ?? []).compactMap { x in
                guard let id = x["id"] as? String else { return nil }
                return CodexCredit(id: id, title: x["title"] as? String ?? "Reset",
                                   granted: parseISODate(x["granted"] as? String), expires: parseISODate(x["expires"] as? String),
                                   status: x["status"] as? String ?? "available")
            }
            chatgptMoreResets["chatgpt-" + a.id] = cr
        }
        chatgptMore = config.codexAccounts.enumerated().map { i, a in
            let s = json[a.cacheKey] as? [String: Any] ?? [:]
            let label = !a.name.isEmpty ? a.name : (s["email"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? String(localized: "Tài khoản \(i + 2)")
            return codex(s, id: "chatgpt-" + a.id, name: "ChatGPT · " + label, account: label)
        }

        // Antigravity: the account agy is signed in to, then the extra ones.
        func antigravity(_ g: [String: Any], id: String, name: String, account: String) -> ProviderData {
            let ver = (g["gemini_ver"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ""
            let gem = ver.isEmpty ? "Gemini" : "Gemini \(ver)"
            let groups = g["group_models"] as? [String: [String]] ?? [:]
            // Side buckets. "Quota available" (-1) means untouched: shown as 0%. Accounts whose
            // panel has no Claude/GPT group get no Claude/GPT cell at all.
            var extras: [BarItem] = []
            if groups.isEmpty || groups["claude_gpt"] != nil {
                extras.append(BarItem("Claude/GPT", max(0, g["claude_gpt_weekly"] as? Int ?? 0), color: .geminiSky,
                                      resetDate: parseISODate(g["claude_gpt_weekly_reset"] as? String)))
            }
            if let pv = g["premium_weekly"] as? Int {
                let full = g["premium_name"] as? String ?? "Argon"
                extras.append(BarItem(String(full.split(separator: " ").last ?? "Argon"), max(0, pv), color: .geminiSky,
                                      resetDate: parseISODate(g["premium_weekly_reset"] as? String)))
            }
            return ProviderData(id: id, name: name, plan: g["plan"] as? String ?? "AI PRO", logo: "gemini", color: .geminiBlue, bars: [
                // Starter-quota accounts have no 5-hour limit at all, only the weekly one.
                BarItem(String(localized: "\(gem) · 5 giờ"), g["gemini_5h"] as? Int ?? 0, gradient: true,
                        resetDate: parseISODate(g["gemini_5h_reset"] as? String), window: QuotaWindow.fiveHours,
                        valueText: g["gemini_5h_none"] as? Bool == true ? String(localized: "không giới hạn") : nil),
                BarItem(String(localized: "\(gem) · tuần"), g["gemini_weekly"] as? Int ?? 0, gradient: true,
                        resetDate: parseISODate(g["gemini_weekly_reset"] as? String)),
                // Claude/GPT and the premium bucket ride along in `extras`.
            ], needsLogin: g["needs_login"] as? Bool ?? false, needsVerify: g["needs_verify"] as? Bool ?? false,
               fetchedAt: parseISODate(g["fetched_at"] as? String),
               hasData: g["gemini_weekly"] != nil || g["gemini_5h"] != nil || g["needs_login"] as? Bool == true,
               enabled: p.agy, account: account, extras: extras, models: groups["gemini"] ?? [])
        }
        let g = json["agy"] as? [String: Any] ?? [:]
        agy = antigravity(g, id: "antigravity", name: "Antigravity", account: g["email"] as? String ?? "")
        agyMore = config.agyAccounts.enumerated().map { i, a in
            let s = json[a.cacheKey] as? [String: Any] ?? [:]
            let label = !a.name.isEmpty ? a.name : (s["email"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? String(localized: "Tài khoản \(i + 2)")
            return antigravity(s, id: "antigravity-" + a.id, name: "Antigravity · " + label, account: label)
        }

        // Antigravity usage per day, recorded by the fetch script (see merge_fragment).
        let hist = json["agyhist"] as? [String: Any] ?? [:]
        // Keyed by email (the main slot can be signed in to any account); one row per account.
        var seen = Set<String>()
        agyDaily = (["agy"] + config.agyAccounts.map(\.cacheKey)).compactMap { key in
            let mail = ((json[key] as? [String: Any])?["email"] as? String ?? "").lowercased()
            guard !mail.isEmpty, seen.insert(mail).inserted, let h = hist[mail] as? [String: Any] else { return nil }
            let email = h["email"] as? String ?? mail
            return (String(email.split(separator: "@").first ?? Substring(email)),
                    (h["days"] as? [String: Any] ?? [:]).compactMapValues { num($0) })
        }

        // Codex server history + reset credits
        var ch = CodexHistory()
        if let h = json["codexhist"] as? [String: Any] {
            func pairs(_ v: Any?) -> [(String, Double)] {
                (v as? [[Any]] ?? []).compactMap { r in
                    guard r.count == 2, let k = r[0] as? String else { return nil }
                    return (k, num(r[1]) ?? 0)
                }
            }
            ch.periods = (h["periods"] as? [[String: Any]] ?? []).compactMap { q in
                guard let st = parseISODate(q["start"] as? String), let en = parseISODate(q["end"] as? String) else { return nil }
                return CodexPeriod(weekly: (q["w"] as? Int ?? 300) > 300, start: st, end: en, pct: num(q["pct"]) ?? 0,
                                   models: pairs(q["models"]), surfaces: pairs(q["surfaces"]))
            }
            ch.creditsDaily = (h["credits_daily"] as? [String: Any] ?? [:]).compactMapValues { num($0) }
            ch.daily = (h["daily"] as? [[String: Any]] ?? []).compactMap { d in
                (d["d"] as? String).map { ($0, (d["models"] as? [String: Any] ?? [:]).mapValues { num($0) ?? 0 }) }
            }
            if let r = h["resets"] as? [String: Any] {
                var cr = CodexResets()
                cr.available = r["available"] as? Int ?? 0
                cr.used30d = r["used_30d"] as? Int ?? 0; cr.granted30d = r["granted_30d"] as? Int ?? 0
                cr.lastUsed = parseISODate(r["last_used"] as? String)
                cr.credits = (r["credits"] as? [[String: Any]] ?? []).compactMap { x in
                    guard let id = x["id"] as? String else { return nil }
                    return CodexCredit(id: id, title: x["title"] as? String ?? "Reset",
                                       granted: parseISODate(x["granted"] as? String), expires: parseISODate(x["expires"] as? String),
                                       status: x["status"] as? String ?? "available")
                }
                cr.history = (r["history"] as? [[String: Any]] ?? []).compactMap { x in
                    guard let k = x["kind"] as? String, let at = parseISODate(x["at"] as? String) else { return nil }
                    return (k, at)
                }.sorted { $0.at > $1.at }
                ch.resets = cr
            }
            ch.fetchedAt = parseISODate(h["fetched_at"] as? String)
        }
        codexHist = ch

        // Claude Code + Codex CLI insights
        var ins = Insights()
        if let i = json["insights"] as? [String: Any] {
            ins.present = true
            func shares(_ d: [String: Any], _ k: String) -> [Share] {
                (d[k] as? [[String: Any]] ?? []).compactMap { r in (r["name"] as? String).map { Share(name: $0, pct: r["pct"] as? Int ?? 0) } }
            }
            func side(_ d: [String: Any]?) -> InsightSide {
                guard let d else { return InsightSide() }
                return InsightSide(requests: d["requests"] as? Int ?? 0, sessions: d["sessions"] as? Int ?? 0,
                                   subagentHeavy: d["subagent_heavy_pct"] as? Int ?? 0, longSession: d["long_session_pct"] as? Int ?? 0,
                                   bigContext: d["big_context_pct"] as? Int ?? 0,
                                   subagents: shares(d, "subagents"), models: shares(d, "models"), projects: shares(d, "projects"))
            }
            func codex(_ d: [String: Any]?) -> CodexStats {
                guard let d else { return CodexStats() }
                var s = CodexStats()
                s.sessions = d["sessions"] as? Int ?? 0; s.turns = d["turns"] as? Int ?? 0
                s.responses = d["responses"] as? Int ?? s.turns; s.tokens = d["tokens"] as? Int ?? 0
                s.peakContext = d["peak_context_pct"] as? Int ?? 0; s.compactions = d["compactions"] as? Int ?? 0
                s.open = d["open"] as? Int ?? 0; s.avgTurnSec = d["avg_turn_s"] as? Int ?? 0
                s.byHost = (d["by_host"] as? [[String: Any]] ?? []).compactMap { h in (h["host"] as? String).map { ($0, h["turns"] as? Int ?? 0) } }
                s.lastActivity = parseISODate(d["last_activity"] as? String)
                let tok = d["tok"] as? [String: Any] ?? [:]
                s.tokInput = tok["input"] as? Int ?? 0; s.tokCached = tok["cached"] as? Int ?? 0
                s.tokOutput = tok["output"] as? Int ?? 0; s.tokReasoning = tok["reasoning"] as? Int ?? 0
                s.models = shares(d, "models"); s.sources = shares(d, "sources"); s.projects = shares(d, "projects")
                let st = d["status"] as? [String: Any] ?? [:]
                s.done = st["completed"] as? Int ?? 0; s.failed = st["failed"] as? Int ?? 0; s.interrupted = st["interrupted"] as? Int ?? 0
                let it = d["items"] as? [String: Any] ?? [:]
                s.commands = it["commandExecution"] as? Int ?? 0; s.fileChanges = it["fileChange"] as? Int ?? 0
                s.mcpCalls = it["mcpToolCall"] as? Int ?? 0; s.webSearches = it["webSearch"] as? Int ?? 0
                return s
            }
            ins.day = side(i["day"] as? [String: Any]); ins.week = side(i["week"] as? [String: Any])
            ins.hourly = (i["hourly"] as? [[String: Any]] ?? []).compactMap { h in
                (h["h"] as? String).map { (hour: $0, pct: num(h["pct"]) ?? 0) }
            }
            let cdx = i["codex"] as? [String: Any]
            ins.codexDay = codex(cdx?["day"] as? [String: Any]); ins.codexWeek = codex(cdx?["week"] as? [String: Any])
            ins.codexAny = cdx?["any"] as? Bool ?? true
            ins.remote = (i["remote"] as? [[String: Any]] ?? []).compactMap { r in
                (r["host"] as? String).map { RemoteStatus(host: $0, ok: r["ok"] as? Bool ?? false, at: parseISODate(r["at"] as? String)) }
            }
        }
        insights = ins

        // Gemini API
        var gd = GeminiData()
        if let gm = json["gemini"] as? [String: Any] {
            gd.present = true
            moneyCurrency = (gm["currency"] as? String)?.uppercased() ?? "VND"
            gd.balance = num(gm["balance"])
            if let t = gm["last_topup"] as? [String: Any] { gd.topupAmount = num(t["amount"]); gd.topupDate = t["date"] as? String }
            gd.tier = gm["tier"] as? String; gd.tierCap = num(gm["tier_cap"])
            if let e = gm["spend_est"] as? [String: Any] { gd.estToday = num(e["today"]) ?? 0; gd.estWeek = num(e["week"]) ?? 0; gd.estMonth = num(e["month"]) ?? 0 }
            if let e = gm["spend_exact"] as? [String: Any] { gd.exactToday = num(e["today"]); gd.exactWeek = num(e["week"]); gd.exactMonth = num(e["month"]) }
            gd.exactThrough = gm["exact_through"] as? String
            gd.aistudioMonth = num(gm["spend_aistudio_month"])
            gd.daily = (gm["daily"] as? [[String: Any]] ?? []).compactMap { r in (r["d"] as? String).map { ($0, num(r["cost"]) ?? 0) } }
            gd.models = (gm["models"] as? [[String: Any]] ?? []).compactMap { r in
                guard let m = r["model"] as? String else { return nil }
                return GeminiModel(id: m, requests: r["requests"] as? Int ?? 0, input: r["in"] as? Int ?? 0, output: r["out"] as? Int ?? 0,
                                   cost: num(r["cost"]) ?? 0, priced: r["priced"] as? Bool ?? false)
            }
            gd.needsLogin = gm["needs_login_google"] as? Bool ?? false
            gd.balanceStale = gm["balance_stale"] as? Bool ?? false
            gd.fetchedAt = parseISODate(gm["fetched_at"] as? String)
        }
        gemini = gd
    }
}
