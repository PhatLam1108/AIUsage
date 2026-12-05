// MenuPanel.swift: the usage panel under the menu bar icon (replaces the desktop widget).
// One block per service, in its colour. Every block is the same small table: the service and
// its column names on one line, then one line per account with a thin bar under each number.
// The panel is the menu bar window's own blurred glass; blocks are a faint tint on it.
// More accounts only add 26pt lines. Details (pace, models, side quotas) are in the tooltips.

import SwiftUI
import AppKit

/// One number of the table: the value, a small note on the right, and the bar under them.
private struct PanelCell: Identifiable {
    let id: Int
    var text: String
    var tint: Color = .primary
    var trailing = ""
    var used: Int? = nil           // % for the bar; nil = no bar
    var pace: Double? = nil
    var barColor: Color = .secondary
    var gradient = false
    var hot = false                // ahead of an even pace
    var help = ""
    var action: (() -> Void)? = nil
}

struct MenuPanel: View {
    @State private var store = DashboardStore()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private static let nameWidth: CGFloat = 146
    private static let gap: CGFloat = 12

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 7) {
                header
                if store.claude.enabled { claude(now: now) }
                if store.chatgpt.enabled { chatgpt(now: now) }
                if store.agy.enabled { antigravity(now: now) }
                if store.config.providers.gemini, store.gemini.present { gemini }
                actions
            }
            .padding(12)
            .frame(width: 520)
            // A tint over the blurred glass so the text stays readable on a busy desktop.
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
            .background(CenterUnderStatusItem())
        }
    }

    private func name(_ p: ProviderData) -> String {
        p.account.isEmpty ? String(localized: "Tài khoản chính") : String(p.account.split(separator: "@").first ?? Substring(p.account))
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("AI Usage").font(.system(size: 13, weight: .bold))
            Text(updatedLine).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Button { store.refreshAll() } label: {
                Group {
                    if store.loading.isEmpty { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold)) }
                    else { ProgressView().controlSize(.mini) }
                }
                .frame(width: 20, height: 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!store.loading.isEmpty)
            .help("Làm mới tất cả")
        }
        .padding(.horizontal, 4)
    }

    private var updatedLine: String {
        let times = store.subscriptions.filter(\.live).compactMap(\.fetchedAt)
        guard let t = times.max() else { return String(localized: "Chưa có số liệu") }
        return String(localized: "Cập nhật lúc \(DashboardStore.dayTime.string(from: t))")
    }

    // MARK: Services

    private func claude(now: Date) -> some View {
        let p = store.claude
        var columns = p.bars.filter { $0.window > 0 }.map { short($0.label) }
        var cells = quotaCells(p, color: .claude, now: now)
        if let api = store.claudeAPI {
            columns.append("API credit")
            if api.needsLogin {
                cells.append(PanelCell(id: 90, text: String(localized: "Đăng nhập"), tint: .orange,
                                       help: String(localized: "Phiên Console đã hết hạn. Bấm để đăng nhập lại."),
                                       action: { store.loginConsole() }))
            } else {
                let used = Int(((api.grant - api.balance) / api.grant * 100).rounded())
                cells.append(PanelCell(id: 90, text: usd(api.balance), trailing: "/ " + usd(api.grant).replacingOccurrences(of: ".00", with: ""),
                                       used: max(0, min(100, used)), barColor: .claude,
                                       help: api.spendMonth.map { String(localized: "Tháng này đã tiêu \(usd($0)).") } ?? ""))
            }
        }
        let tag = store.claudeResets > 0 ? String(localized: "\(store.claudeResets) reset") : nil
        return block(p, title: "Claude", color: .claude, columns: columns) {
            row(String(localized: "Hạn mức"), p, color: .claude, cells: cells, tag: tag)
        }
    }

    private func chatgpt(now: Date) -> some View {
        block(store.chatgpt, title: "ChatGPT", color: .openai,
              columns: [String(localized: "5 giờ"), String(localized: "Tuần"), String(localized: "Lượt reset")]) {
            ForEach([store.chatgpt] + store.chatgptMore, id: \.id) { p in
                let r = p.id == "chatgpt" ? store.codexHist.resets : store.chatgptMoreResets[p.id]
                let soon = r?.credits.compactMap(\.expires).filter { $0 > now }.min()
                let reset = PanelCell(id: 90, text: r.map { "\($0.available)" } ?? "–",
                                      tint: (r?.available ?? 0) > 0 ? .primary : .secondary,
                                      trailing: soon.map { String(localized: "hạn \(shortCountdown(to: $0, from: now))") } ?? "",
                                      help: String(localized: "Lượt reset hạn mức đang có của tài khoản này."))
                row(name(p), p, color: .openai, cells: quotaCells(p, color: .openai, now: now) + [reset],
                    tag: p.limitReached ? String(localized: "chạm trần") : nil, tagColor: .red)
            }
        }
    }

    private func antigravity(now: Date) -> some View {
        block(store.agy, title: "Antigravity", color: .geminiBlue,
              columns: [String(localized: "5 giờ"), String(localized: "Tuần"), "Claude/GPT"]) {
            ForEach([store.agy] + store.agyMore, id: \.id) { p in
                let side = p.extras.first.map { b in
                    PanelCell(id: 90, text: "\(b.value)%", tint: usagePercentColor(b.value), trailing: countdown(b, now: now),
                              used: b.value, barColor: .geminiSky,
                              help: p.extras.map { String(localized: "\($0.label): đã dùng \($0.value)% hạn mức tuần") }.joined(separator: "\n"))
                }
                row(name(p), p, color: .geminiBlue, cells: quotaCells(p, color: .geminiBlue, now: now) + [side ?? PanelCell(id: 90, text: "")])
            }
        }
    }

    /// "Gemini 3.8 · 5 giờ" -> "5 giờ", "Fable · tuần" -> "Fable".
    private func short(_ label: String) -> String {
        let parts = label.components(separatedBy: " · ")
        guard parts.count == 2 else { return label }
        let window = parts[1].lowercased()
        if window == String(localized: "tuần"), !parts[0].hasPrefix("Gemini") { return parts[0] }
        return parts[1].prefix(1).uppercased() + parts[1].dropFirst()
    }

    private func quotaCells(_ p: ProviderData, color: Color, now: Date) -> [PanelCell] {
        p.bars.filter { $0.window > 0 }.enumerated().map { i, b in
            let read = quotaRead(b, now: now)
            let none = !b.reported && b.valueText != nil     // no such limit on this account
            return PanelCell(id: i, text: b.reported ? "\(b.value)%" : (b.valueText ?? "–"),
                             tint: b.reported ? usagePercentColor(b.value) : .secondary,
                             trailing: countdown(b, now: now), used: b.reported ? b.value : (none ? nil : 0),
                             pace: b.reported ? paceFraction(reset: b.resetDate, window: b.window, now: now) : nil,
                             barColor: b.color ?? color, gradient: b.gradient, hot: (read.delta ?? 0) > 5, help: paceLine(read))
        }
    }

    // MARK: Table

    /// A service: a coloured edge, then its name and plan with the column names on the same line.
    private func block<Content: View>(_ p: ProviderData, title: String, color: Color, columns: [String],
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: Self.gap) {
                HStack(spacing: 6) {
                    ProviderMark(logo: p.logo, color: p.color, size: 9)
                    Text(title).font(.system(size: 12.5, weight: .bold)).lineLimit(1)
                    PlanBadge(tier: p.plan, color: color, fontSize: 7.5)
                }
                .frame(width: Self.nameWidth, alignment: .leading)
                ForEach(columns, id: \.self) { c in
                    Text(c).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            content()
        }
        .padding(.vertical, 9).padding(.trailing, 12).padding(.leading, 14)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 11, style: .continuous)
                .fill(color).frame(width: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }

    /// One account on one line: its name (and a tag), then its cells under the column names.
    private func row(_ title: String, _ p: ProviderData, color: Color, cells: [PanelCell], tag: String? = nil,
                     tagColor: Color? = nil) -> some View {
        HStack(alignment: .top, spacing: Self.gap) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                if let tag {
                    Text(tag).font(.system(size: 9, weight: .semibold)).foregroundStyle(tagColor ?? color).fixedSize()
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill((tagColor ?? color).opacity(0.14)))
                }
            }
            .frame(width: Self.nameWidth, alignment: .leading)
            .help(([p.account.isEmpty ? p.name : p.account]
                   + (p.models.isEmpty ? [] : [String(localized: "Model dùng được: \(p.models.joined(separator: ", "))")])).joined(separator: "\n"))
            if p.needsLogin || !p.hasData {
                Text(p.needsLogin ? "Cần đăng nhập lại" : "Chưa có số liệu")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(cells) { cell($0) }
            }
        }
    }

    private func cell(_ c: PanelCell) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(c.text).font(.system(size: 12.5, weight: .bold).monospacedDigit()).foregroundStyle(c.tint).lineLimit(1)
                    .fixedSize().layoutPriority(1)
                if c.hot { Image(systemName: "hare.fill").font(.system(size: 8)).foregroundStyle(.orange) }
                Spacer(minLength: 0)
                Text(c.trailing).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            if let used = c.used {
                UsageBar(value: max(0, used), color: c.barColor, gradient: c.gradient, height: 3, pace: c.pace)
            } else {
                Color.clear.frame(height: 3)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { c.action?() }
        .help(c.help)
    }

    private func paceLine(_ r: QuotaRead) -> String {
        guard let d = r.delta else { return "" }
        let pace = d > 5 ? String(localized: "Nhanh hơn nhịp \(d) điểm") : d < -5 ? String(localized: "Chậm hơn nhịp \(-d) điểm") : String(localized: "Đúng nhịp đều")
        return pace + (r.safeRate.map { " · " + String(localized: "còn \($0)") } ?? "")
    }

    private func countdown(_ b: BarItem, now: Date) -> String {
        guard b.reported, let r = b.resetDate else { return "" }
        return r <= now ? String(localized: "đang reset") : shortCountdown(to: r, from: now)
    }

    /// Gemini API has no quota, only money: one line on the same columns.
    private var gemini: some View {
        let g = store.gemini
        func figure(_ label: String, _ value: String) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 12.5, weight: .bold).monospacedDigit()).lineLimit(1).fixedSize().layoutPriority(1)
                Spacer(minLength: 2)
                Text(label).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        return HStack(spacing: Self.gap) {
            HStack(spacing: 6) {
                GeminiMark(size: 13)
                Text("Gemini API").font(.system(size: 12.5, weight: .bold))
            }
            .frame(width: Self.nameWidth, alignment: .leading)
            figure(String(localized: "dư"), g.balance.map(money) ?? "–")
            figure(String(localized: "hôm nay"), money(g.today))
            figure(String(localized: "7 ngày"), money(g.week))
        }
        .padding(.vertical, 9).padding(.trailing, 12).padding(.leading, 14)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 11, style: .continuous)
                .fill(Color.geminiBlue).frame(width: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 14) {
            menuButton("Mở bảng đầy đủ", icon: "rectangle.grid.3x1") {
                let panel = NSApp.keyWindow
                NSApp.setActivationPolicy(.regular)
                DispatchQueue.main.async {
                    panel?.close()
                    if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("dashboard") == true && $0.isVisible }) {
                        w.makeKeyAndOrderFront(nil)
                    } else {
                        openWindow(id: "dashboard")
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            menuButton("Tài khoản", icon: "person.crop.circle") {
                let panel = NSApp.keyWindow
                NSApp.setActivationPolicy(.regular)
                DispatchQueue.main.async {
                    panel?.close()
                    openSettings()
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            Spacer()
            menuButton("Thoát", icon: "power") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 4).padding(.top, 2)
    }

    private func menuButton(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11))
                Text(title).font(.system(size: 12))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// MenuBarExtra puts its window with the left edge at the menu bar icon. This moves the window so
/// its middle sits under the icon (kept on screen), every time the panel opens or changes size.
struct CenterUnderStatusItem: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Tracker() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? Tracker)?.center() }

    final class Tracker: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.center()
                })
            }
            DispatchQueue.main.async { [weak self] in self?.center() }
        }

        func center() {
            guard let window, let icon = Self.statusItemFrame(near: window) else { return }
            let screen = window.screen ?? NSScreen.main
            var x = icon.midX - window.frame.width / 2
            if let vis = screen?.visibleFrame {
                x = min(max(x, vis.minX + 6), vis.maxX - window.frame.width - 6)
            }
            guard abs(window.frame.minX - x) > 0.5 else { return }
            window.setFrameOrigin(NSPoint(x: x, y: window.frame.minY))
        }

        /// Our own status item lives in a small NSStatusBarWindow; pick the one just above the panel.
        private static func statusItemFrame(near panel: NSWindow) -> NSRect? {
            NSApp.windows
                .filter { $0 !== panel && $0.className.contains("StatusBarWindow") && $0.isVisible }
                .map(\.frame)
                .min { abs($0.minX - panel.frame.minX) < abs($1.minX - panel.frame.minX) }
        }
    }
}
