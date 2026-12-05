import SwiftUI

// One screen, nothing behind a click. Top: what needs attention, each with its fix.
// Below: one continuous column per company (Claude, OpenAI, Google), read top to
// bottom as quotas, then money and resets, then the detail, then the heat map.
// The window takes the full height of its screen; the user picks the width. When
// the screen is too short the whole layout is scaled down instead of scrolling.
enum AppLayout {
    static let width: CGFloat = 1300          // default / first-launch width
    static let minWidth: CGFloat = 1040
    static let gap: CGFloat = 14, inset: CGFloat = 16
    static func col(for width: CGFloat) -> CGFloat { (width - inset * 2 - gap * 2) / 3 }
}

struct ContentView: View {
    @State private var store = DashboardStore()
    // Screenshot tooling: AIUSAGE_RANGE=week opens on the 7-day view.
    @State private var range: InsightRange = ProcessInfo.processInfo.environment["AIUSAGE_RANGE"] == "week" ? .week : .day
    @State private var naturalHeight: CGFloat = 0   // layout height with the heat row at its minimum
    @State private var scale: CGFloat = 1           // < 1 only when the screen is too short for even that
    // While the user drags a window edge the layout is frozen at its last size and
    // only scaled; one real layout happens when the drag ends.
    @State private var frozenLayout: CGSize? = nil
    @State private var lastWindowSize: CGSize = .zero
    // One row height for all three heat charts: the largest the tightest column allows.
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            GeometryReader { geo in
                let live = frozenLayout
                let lw = live?.width ?? geo.size.width / scale
                let lh = live?.height ?? geo.size.height / scale
                let k = live.map { min(geo.size.width / $0.width, geo.size.height / $0.height) } ?? scale
                dashboard(now: context.date, width: lw)
                    .frame(width: lw, height: lh, alignment: .top)
                    // Measure the tightest height this width needs on an invisible copy.
                    .background(alignment: .top) {
                        if live == nil {
                            dashboard(now: context.date, width: lw)
                                .fixedSize(horizontal: false, vertical: true)
                                .hidden()
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { naturalHeight = $0 }
                        }
                    }
                    .scaleEffect(k, anchor: .topLeading)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { lastWindowSize = $0 }
                    .onChange(of: FitKey(avail: geo.size.height, natural: naturalHeight), initial: true) { _, key in
                        guard frozenLayout == nil, key.natural > 200, key.avail > 200 else { return }
                        let fit = min(1, key.avail / key.natural)
                        if abs(fit - k) > 0.004 { scale = max(0.55, fit) }
                    }
            }
        }
        .background(ScreenHugger(onLiveResize: { live in
            frozenLayout = live && lastWindowSize.width > 0
                ? CGSize(width: lastWindowSize.width / scale, height: lastWindowSize.height / scale) : nil
        }))
        .navigationTitle("AI Usage")
        .navigationSubtitle(updatedLine)
        .toolbar {
            // App icon before the title. No glass pill: macOS 26 wraps toolbar items in one.
            ToolbarItem(placement: .navigation) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Picker("Khoảng thời gian", selection: $range) {
                    ForEach(InsightRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .help("Khoảng thời gian cho phần phân tích Claude Code và Codex CLI")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { store.refreshAll() } label: {
                    if store.anyLoading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(store.anyLoading)
                .help("Làm mới tất cả nguồn")
            }
            ToolbarItem(placement: .primaryAction) {
                CastToolbarButton()
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink { Image(systemName: "person.crop.circle") }.help("Tài khoản")
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .containerBackground(for: .window) { Color.appBG.ignoresSafeArea() }
        .onAppear {
            // First launch: open the Accounts window so the user picks and signs in to their services.
            if !store.config.onboarded { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { openSettings() } }
        }
    }

    private var updatedLine: String {
        let times = store.subscriptions.filter(\.live).compactMap(\.fetchedAt) + [store.gemini.fetchedAt].compactMap { $0 }
        guard let t = times.max() else { return String(localized: "Chưa có số liệu") }
        return String(localized: "Cập nhật lúc \(DashboardStore.dayTime.string(from: t))")
    }

    // MARK: Layout

    private func dashboard(now: Date, width: CGFloat) -> some View {
        let col = AppLayout.col(for: width)
        return VStack(spacing: 12) {
            attentionStrip(now: now)
            // Three columns, three tiers (limits, detail, daily chart). A tier is as tall as its
            // tallest cell, so the dividers run straight across; each cell then spreads its own
            // blocks or shows more rows to fill its share.
            TierGrid(gap: AppLayout.gap) {
                tierOne(store.claude, refresh: ["claude"], now: now) { claudeQuotas(now: now) }
                tierOne(store.chatgpt, refresh: ["chatgpt", "codexhist"], now: now) { codexQuotas(now: now) }
                tierOne(store.agy, refresh: ["antigravity"], now: now) { agyQuotas(now: now) }
                claudeCode
                codexCLI(now: now)
                geminiAPI(now: now)
                claudeHourly
                codexDaily
                agyDaily(now: now)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(alignment: .top) {
                HStack(spacing: AppLayout.gap) {
                    columnPanel(.claude)
                    columnPanel(.openai)
                    columnPanel(.geminiBlue)
                }
            }
        }
        .padding(.top, 4)
        .padding(.horizontal, AppLayout.inset)
        .padding(.bottom, 16)
        .frame(width: width)
        .environment(\.heatWidth, col - 32)   // a section's inner width
        // Square cells, the same in all three charts; a short window scales the whole board instead.
        .environment(\.heatRowHeight, HeatGrid.cellWidth(in: col - 32))
    }

    /// First tier of a column: its header, then the quota blocks, which share out any spare height.
    private func tierOne<Content: View>(_ p: ProviderData, refresh ids: [String], now: Date,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            header(p, now: now, refresh: ids)
            SpreadStack(spacing: 10) { content() }.padding(.bottom, 14)
        }
    }

    /// One company's column: a single surface with a faint brand wash at the top.
    private func columnPanel(_ brand: Color) -> some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.cardBG)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [brand.opacity(0.11), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.22)))
            )
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.hairline, lineWidth: 1))
    }

    /// A block inside a column, separated from the one above by a hairline.
    private func section<Content: View, Mark: View>(_ title: LocalizedStringKey?, note: String? = nil,
                                                    @ViewBuilder mark: () -> Mark,
                                                    @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 7) {
                    mark()
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 6)
                    if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(.tertiary).lineLimit(1) }
                }
            }
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1).padding(.horizontal, 16) }
    }

    private func section<Content: View>(_ title: LocalizedStringKey?, note: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        section(title, note: note, mark: { EmptyView() }, content: content)
    }

    // MARK: Attention strip

    @ViewBuilder private func attentionStrip(now: Date) -> some View {
        let items = store.attention(now: now)
        if items.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                Text("Mọi thứ ổn: không hạn mức nào sắp chạm trần, số liệu đều mới.")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.cardBG))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.hairline, lineWidth: 1))
        } else {
            let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: min(items.count, 3))
            LazyVGrid(columns: cols, spacing: 10) {
                ForEach(items.prefix(6)) { attentionCard($0) }
            }
        }
    }

    private func attentionCard(_ a: Attention) -> some View {
        HStack(spacing: 11) {
            Image(systemName: a.icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(a.tint)
                .frame(width: 30, height: 30)
                .background(Circle().fill(a.tint.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(a.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                Text(a.detail).font(.system(size: 13.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 6)
            if let action = a.action, let title = a.actionTitle {
                Button(title) { perform(action) }
                    .buttonStyle(.glass).controlSize(.small)
                    .disabled(busy(action))
            }
            ForEach(a.actions.indices, id: \.self) { i in
                let (action, title, help) = a.actions[i]
                Button { perform(action) } label: {
                    if busy(action) { ProgressView().controlSize(.mini) } else { Text(title) }
                }
                .buttonStyle(.glass).controlSize(.small)
                .disabled(busy(action))
                .help(help)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.cardBG))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(a.level == .info ? Color.hairline : a.tint.opacity(0.45), lineWidth: 1)
        )
        .help(a.title + "\n" + a.detail)
    }

    private func busy(_ a: Attention.Action) -> Bool {
        switch a {
        case .refresh(let id, _): return store.loading.contains(id)
        case .refreshMany(let ids): return ids.contains { store.loading.contains($0) }
        case .loginClaude: return store.loading.contains("claude")
        case .loginConsole: return store.loading.contains("console-login")
        case .loginGoogle: return store.loading.contains("gemini-login")
        case .codexReset: return store.loading.contains("codex-reset")
        case .claudeReset: return store.loading.contains("claude-reset")
        default: return false
        }
    }

    private func perform(_ a: Attention.Action) {
        switch a {
        case .refresh(let id, _): store.refresh(id)
        case .refreshMany(let ids): ids.forEach(store.refresh)
        case .loginClaude: store.loginClaude()
        case .loginConsole: store.loginConsole()
        case .loginGoogle: store.loginGoogle()
        case .codexReset: store.useCodexReset()
        case .claudeReset: store.openClaudeResets()
        case .accounts, .open: openSettings()
        }
    }

    // MARK: Column headers

    private func header(_ p: ProviderData, now: Date, refresh ids: [String]) -> some View {
        // "antigravity" also spins while only its main or extra accounts refresh.
        let loading = store.loading.contains { l in ids.contains { l == $0 || l.hasPrefix($0 + "-") } }
        return HStack(spacing: 8) {
            ProviderMark(logo: p.logo, color: p.color, size: 13)
            Text(p.id == "chatgpt" ? "ChatGPT" : p.name).font(.system(size: 16, weight: .semibold))
            PlanBadge(tier: p.plan, color: p.color, fontSize: 8.5)
            Spacer(minLength: 6)
            if p.live, isStaleFetch(p.fetchedAt, asOf: now) {
                StaleBadge(fetchedAt: p.fetchedAt, fontSize: 10.5)
            } else if p.live, let t = p.fetchedAt {
                Text(Self.clock.string(from: t)).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(.tertiary)
                    .help("Lần lấy số liệu gần nhất")
            }
            Button { ids.forEach(store.refresh) } label: {
                if loading { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold)) }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(loading || !p.enabled)
            .help("Làm mới \(p.name)")
        }
        .padding(.horizontal, 16)
        .padding(.top, 15)
        .padding(.bottom, 12)
    }

    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; f.timeZone = .current; return f }()
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d/M"; f.timeZone = .current; return f }()
    private static let dayYear: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d/M/yyyy"; f.timeZone = .current; return f }()

    // MARK: Quotas

    private static let tileGrid = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    /// The quota blocks of a subscription, or why there is none. Each block is its own child
    /// (not wrapped in one stack) so the tier can spread them.
    @ViewBuilder private func quotas<Extra: View>(_ p: ProviderData, now: Date, extraTiles: [(BarItem, [String], TileAction?)] = [],
                                                  login: (() -> Void)? = nil, @ViewBuilder extra: () -> Extra) -> some View {
        if !p.enabled {
            NotConnected(text: "Nguồn này đang tắt trong cửa sổ Tài khoản.").padding(.horizontal, 16)
        } else if p.needsLogin {
            Text("Phiên đăng nhập đã hết hạn nên số liệu không cập nhật.").font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            if let login {
                Button(action: login) {
                    Label(store.loading.contains(p.id) ? "Đang chờ đăng nhập" : "Đăng nhập lại", systemImage: "person.crop.circle.badge.checkmark")
                }
                .buttonStyle(.glassProminent).tint(p.color).disabled(store.loading.contains(p.id))
                .padding(.horizontal, 16)
            } else {
                NotConnected(text: "Đăng nhập lại trong cửa sổ Tài khoản.").padding(.horizontal, 16)
            }
        } else if !p.hasData {
            NotConnected(text: "Chưa có số liệu. Đăng nhập trong cửa sổ Tài khoản.").padding(.horizontal, 16)
        } else {
            let tiles = p.bars.filter { $0.window > 0 }.map { ($0, [String]?.none, TileAction?.none) }
                + extraTiles.map { ($0.0, Optional($0.1), $0.2) }
            TileRows(count: tiles.count) { i in
                QuotaTile(bar: tiles[i].0, color: p.color, now: now, footer: tiles[i].1, action: tiles[i].2)
            }
            .padding(.horizontal, 16)
            if let s = paceStatus(p.bars.map(\.paceInput), now: now) {
                PaceStatusLine(status: s, fontSize: 11.5).padding(.horizontal, 16)
            }
            extra().padding(.horizontal, 16)
        }
    }

    private func claudeQuotas(now: Date) -> some View {
        var extra: [(BarItem, [String], TileAction?)] = []
        if let cl = store.claudeCloud {
            let used = Int((100 * (cl.limit - cl.left) / cl.limit).rounded())
            extra.append((BarItem(String(localized: "Phiên cloud"), min(100, max(0, used)), window: 0,
                                  valueText: usd(cl.left), note: String(localized: "trên \(usd(cl.limit))")),
                          [String(localized: "Cho phiên Claude Code trên cloud"),
                           cl.expires.map { String(localized: "Hết hạn \(DashboardStore.dayTime.string(from: $0))") } ?? " "], nil))
        }
        if let api = store.claudeAPI {
            let used = Int((100 * (api.grant - api.balance) / api.grant).rounded())
            // Console session expired: a sign-in button instead of a balance that would read as current.
            extra.append((BarItem(String(localized: "API credit"), min(100, max(0, used)), window: 0,
                                  valueText: usd(api.balance), note: api.needsLogin ? " " : String(localized: "trên \(usd(api.grant))")),
                          api.needsLogin
                            ? [String(localized: "Phiên Console đã hết hạn"), String(localized: "Số dư hiện lại sau khi đăng nhập")]
                            : [api.spendMonth.map { String(localized: "Chi tháng này \(usd($0))") } ?? " ",
                               String(localized: "Cấp lại khi gia hạn gói")],
                          api.needsLogin ? TileAction(title: String(localized: "Đăng nhập Console"), busy: store.loading.contains("console-login"),
                                                      run: store.loginConsole) : nil))
        }
        return quotas(store.claude, now: now, extraTiles: extra, login: store.loginClaude) {
            if !store.claudeResetGrants.isEmpty {
                // One line per kind: a Fable reset only refills Fable, not the whole week.
                // The weekly reset first: it restores more than a per-model one.
                let kinds = store.claudeResetGrants.reduce(into: [String]()) { if !$0.contains($1.kind) { $0.append($1.kind) } }
                    .sorted { ($0.lowercased() == "weekly" ? 0 : 1) < ($1.lowercased() == "weekly" ? 0 : 1) }
                VStack(spacing: 8) {
                    ForEach(kinds, id: \.self) { kind in
                        let grants = store.claudeResetGrants.filter { $0.kind == kind }
                        let soonest = grants.compactMap(\.expires).min()
                        let weekly = kind.lowercased() == "weekly"
                        let what = weekly ? String(localized: "Đặt lại hạn mức tuần")
                            : kind.lowercased() == "fable" ? String(localized: "Chỉ hồi hạn mức Fable")
                            : String(localized: "Dùng trên trang usage của claude.ai")
                        let title = weekly ? String(localized: "Còn \(grants.count) lượt reset tuần")
                            : String(localized: "Còn \(grants.count) lượt reset \(kind)")
                        resetLine(count: grants.count, title: title, color: .claude,
                                  detail: what + (soonest.map { " · " + String(localized: "hết hạn \(Self.dayYear.string(from: $0))") } ?? ""),
                                  button: String(localized: "Mở trang reset"), enabled: true, loading: store.loading.contains("claude-reset")) {
                            store.openClaudeResets()
                        }
                    }
                }
            } else if store.claudeResets > 0 {
                resetLine(count: store.claudeResets, color: .claude,
                          detail: String(localized: "Dùng trên trang usage của claude.ai"),
                          button: String(localized: "Mở trang reset"), enabled: true, loading: store.loading.contains("claude-reset")) {
                    store.openClaudeResets()
                }
            }
        }
    }

    /// One ChatGPT account: the usual tiles and the reset block. Several: one compact block per
    /// account (like Antigravity), then the reset block, which belongs to the main account.
    @ViewBuilder private func codexQuotas(now: Date) -> some View {
        if store.chatgptMore.isEmpty || !store.chatgpt.enabled {
            quotas(store.chatgpt, now: now) { codexResets(now: now) }
        } else {
            ForEach([store.chatgpt] + store.chatgptMore, id: \.id) { p in
                let label = p.account.isEmpty ? String(localized: "Tài khoản chính")
                    : String(p.account.split(separator: "@").first ?? Substring(p.account))
                let note: String? = p.needsLogin ? String(localized: "cần đăng nhập")
                    : !p.hasData ? String(localized: "chưa có số") : nil
                AccountTile(title: label, plan: p.plan, note: note, bars: p.bars.filter { $0.window > 0 },
                            names: [String(localized: "5 giờ"), String(localized: "Tuần")], color: store.chatgpt.color, now: now,
                            showsPace: false, flag: p.limitReached ? String(localized: "Chạm giới hạn") : nil,
                            hint: modelsHint(p))
                    .padding(.horizontal, 16)
            }
            // Reset credits belong to each account: one card each, named.
            codexResets(now: now, account: store.chatgpt).padding(.horizontal, 16)
            ForEach(store.chatgptMore, id: \.id) { p in codexResets(now: now, account: p).padding(.horizontal, 16) }
        }
    }

    /// Reset credits of one ChatGPT account (nil: the single main account, no name shown),
    /// with the button to spend one.
    private func codexResets(now: Date, account: ProviderData? = nil) -> some View {
        let main = account == nil || account?.id == "chatgpt"
        let r = main ? store.codexHist.resets : (store.chatgptMoreResets[account?.id ?? ""] ?? CodexResets())
        let credits = r.credits.filter(\.available).sorted { ($0.expires ?? .distantFuture) < ($1.expires ?? .distantFuture) }
        let spinner = "codex-reset" + (main ? "" : "-" + (account?.id ?? ""))
        let name = account.map { p in p.account.isEmpty ? String(localized: "Tài khoản chính")
            : String(p.account.split(separator: "@").first ?? Substring(p.account)) }
        return VStack(alignment: .leading, spacing: 8) {
            if let name { Text(name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary) }
            if r.available > 0 {
                resetLine(count: r.available, color: .openai,
                          // Usable any time, as in ChatGPT's own settings (applicable_available_count stays 0 even near the limit).
                          detail: String(localized: "Đặt lại giới hạn tuần và 5 giờ"),
                          button: String(localized: "Dùng lượt reset"), enabled: true,
                          loading: store.loading.contains(spinner)) { store.useCodexReset(account: main ? nil : account?.id) }
                ForEach(credits) { cr in creditRow(cr, now: now) }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "ticket").foregroundStyle(.secondary)
                    Text("Hết lượt reset").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            if main {
                Text(String(localized: "30 ngày qua: được cấp \(r.granted30d), đã dùng \(r.used30d)")
                     + (r.lastUsed.map { ", " + String(localized: "lần gần nhất \(Self.day.string(from: $0))") } ?? ""))
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            if let m = store.resetMessage { Text(m).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(2) }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.tileBG))
    }

    /// One Antigravity account: the usual tiles. Several: each tile lists every account
    /// the same way (email, percentage, countdown, bar), the signed-in agy account first.
    @ViewBuilder private func agyQuotas(now: Date) -> some View {
        let accounts = [store.agy] + store.agyMore
        if store.agyMore.isEmpty || !store.agy.enabled {
            quotas(store.agy, now: now) { EmptyView() }
        } else {
            // One block per account, its 5-hour and weekly quota side by side. Compact: no pace
            // line, so three accounts are about as tall as the other columns' tiles.
            ForEach(accounts, id: \.id) { p in
                // The part before "@": the name column is narrow.
                let label = p.account.isEmpty ? String(localized: "Tài khoản chính")
                    : String(p.account.split(separator: "@").first ?? Substring(p.account))
                let note: String? = p.needsLogin ? String(localized: "cần đăng nhập")
                    : !p.hasData ? String(localized: "chưa có số") : nil
                AccountTile(title: label, plan: p.plan, note: note, bars: p.bars.filter { $0.window > 0 },
                            names: [String(localized: "5 giờ"), String(localized: "Tuần")], color: store.agy.color, now: now,
                            showsPace: false, extras: p.extras, hint: modelsHint(p))
                    .padding(.horizontal, 16)
            }
            // No combined pace line here: it could not say which account it means. The
            // Needs attention strip reports each account by name.
        }
    }

    /// Tooltip of an account's name: the full address and the models it can use.
    private func modelsHint(_ p: ProviderData) -> String {
        let who = p.account.isEmpty ? p.name : p.account
        return p.models.isEmpty ? who : who + "\n" + String(localized: "Model dùng được: \(p.models.joined(separator: ", "))")
    }

    /// "N lượt reset" with the button to spend one. Hidden by the caller when there are none.
    private func resetLine(count: Int, title: String? = nil, color: Color, detail: String, button: String, enabled: Bool, loading: Bool,
                           action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "ticket.fill").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title ?? String(localized: "Còn \(count) lượt reset")).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button(action: action) {
                HStack(spacing: 4) {
                    if loading { ProgressView().controlSize(.mini) }
                    Text(button)
                }
            }
            .buttonStyle(.glass).controlSize(.small)
            .disabled(!enabled || loading)
        }
    }

    private func creditRow(_ cr: CodexCredit, now: Date) -> some View {
        let soon = cr.expires.map { $0.timeIntervalSince(now) < 3 * 86400 } ?? false
        return HStack(spacing: 6) {
            Text(cr.expires.map { String(localized: "Hết hạn \(DashboardStore.dayTime.string(from: $0))") } ?? cr.title)
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            Spacer()
            if let e = cr.expires, e > now {
                Text(String(localized: "còn \(shortCountdown(to: e, from: now))"))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(soon ? Color.orange : Color.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill((soon ? Color.orange : Color.secondary).opacity(0.14)))
            }
        }
        .help(cr.title)
    }

    // MARK: Claude Code

    private var side: InsightSide { range == .day ? store.insights.day : store.insights.week }

    private var claudeCode: some View {
        section("Claude Code", note: side.requests > 0 ? String(localized: "\(side.requests) request, \(side.sessions) phiên") : nil,
                mark: { Image(systemName: "terminal").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.claude) }) {
            if !store.config.providers.insights {
                NotConnected(text: "Phân tích Claude Code đang tắt.")
            } else if side.requests == 0 {
                EmptyNote(text: range == .day ? "Không có phiên Claude Code nào trong 24 giờ qua." : "Không có phiên Claude Code nào trong 7 ngày qua.")
            } else {
                Text("Điều gì đang ăn quota").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.tertiary)
                driver(side.longSession, "từ phiên chạy liên tục 8 giờ trở lên", String(localized: "Phiên dài và phiên chạy nền cộng dồn rất nhanh."))
                driver(side.bigContext, "ở context trên 150k token", String(localized: "Dùng /compact giữa chừng, /clear khi đổi việc."))
                driver(side.subagentHeavy, "từ phiên dùng nhiều subagent",
                       side.subagents.isEmpty ? String(localized: "Không chạy subagent nào.")
                       : side.subagents.prefix(2).map { "\($0.name) \($0.pct)%" }.joined(separator: ", "))
                Divider().padding(.vertical, 2)
                // As many model and project rows as the tier has room for.
                FlexRows(minRows: 2) {
                    ForEach(side.models.filter { $0.pct > 0 }.prefix(3)) { ShareRow(name: $0.name, pct: $0.pct, color: .claude) }
                    ForEach(side.projects.prefix(5)) { ShareRow(name: $0.name, pct: $0.pct, color: .claude.opacity(0.6)) }
                }
                .clipped()
                Text(sourcesLine).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
                    .help("Ước tính từ các phiên Claude Code; không gồm chat trên claude.ai.")
            }
        }
    }

    private var sourcesLine: String {
        let hosts = store.insights.remote.map { h in
            h.ok ? h.host : h.host + " (" + String(localized: "số cũ") + (h.at.map { " " + Self.clock.string(from: $0) } ?? "") + ")"
        }
        return String(localized: "Nguồn: ") + ([String(localized: "máy này")] + hosts).joined(separator: ", ")
    }

    private func driver(_ pct: Int, _ title: LocalizedStringKey, _ hint: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(pct)%")
                .font(.system(size: 19, weight: .semibold).monospacedDigit())
                .foregroundStyle(pct >= 50 ? Color.claude : Color.secondary)
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(hint).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var claudeHourly: some View {
        let data = store.insights.hourly
        let byHour = Dictionary(data.map { (Int($0.hour) ?? 0, $0.pct) }, uniquingKeysWith: { a, _ in a })
        let current = Int(data.last?.hour ?? "") ?? -1
        let peak = data.max { $0.pct < $1.pct }
        let rows: [(String, [HeatCell?])] = stride(from: 0, to: 24, by: 6).map { start in
            ("\(start)-\(start + 5)h", (start..<start + 6).map { h in
                let v = byHour[h] ?? 0
                return HeatCell(label: "\(h)h", value: v,
                                valueText: v <= 0 ? nil : String(format: v >= 10 ? "%.0f%%" : "%.1f%%", v),
                                help: "\(h)h: " + String(format: "%.1f%%", v), isNow: h == current)
            })
        }
        return section("Claude theo giờ", note: peak.map { $0.pct > 0 ? String(localized: "cao nhất \($0.hour)h, \(Int($0.pct.rounded()))%") : String(localized: "24 giờ qua") }) {
            if store.config.providers.insights { HeatGrid(rows: rows, header: Array(repeating: " ", count: 6), color: .claude) }
        }
    }

    // MARK: Codex CLI

    private func codexCLI(now: Date) -> some View {
        let c = range == .day ? store.insights.codexDay : store.insights.codexWeek
        return section("Codex CLI", note: c.turns > 0 ? String(localized: "\(c.sessions) phiên, \(c.responses) phản hồi") : nil,
                       mark: { Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.openai) }) {
            if !store.config.providers.codex {
                NotConnected(text: "Codex đang tắt.")
            } else {
                if c.turns == 0 {
                    EmptyNote(text: store.insights.codexAny ? (range == .day ? "Chưa có lượt nào trong 24 giờ qua." : "Chưa có lượt nào trong 7 ngày qua.")
                                                            : "Chưa thấy Codex CLI trên máy này.")
                } else {
                    HStack(spacing: 8) {
                        Metric(value: "\(c.turns)", label: String(localized: "lượt"), size: 18)
                        Metric(value: tokens(c.tokens), label: String(localized: "token"), size: 18)
                        Metric(value: "\(c.peakContext)%", label: String(localized: "context max"), size: 18)
                        Metric(value: durationLabel(c.avgTurnSec), label: String(localized: "mỗi lượt"), size: 18)
                    }
                    StackedBar(parts: [("input", c.tokInput, .openai), ("cache", c.tokCached, Color.openai.opacity(0.4)),
                                       ("output", c.tokOutput, .orange), ("reasoning", c.tokReasoning, Color.orange.opacity(0.45))])
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "\(c.done) lượt xong, \(c.failed) lỗi, \(c.interrupted) bị ngắt, \(c.commands) lệnh shell, \(c.fileChanges) file sửa"))
                            .foregroundStyle(c.failed > max(1, c.done / 4) ? Color.orange : Color.secondary)
                        if !c.sources.isEmpty {
                            Text(String(localized: "Nguồn: ") + c.sources.prefix(3).map { "\($0.name) \($0.pct)%" }.joined(separator: ", "))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .font(.system(size: 12.5)).lineLimit(1).minimumScaleFactor(0.85)
                }
                if let w = store.codexHist.weekSpend(now: now) {
                    // Plan usage priced at what credits sell for: what the week would have cost without the plan.
                    Divider().padding(.vertical, 2)
                    HStack {
                        Text("Credit ước tính đã dùng").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.tertiary)
                        Spacer()
                        Text(String(localized: "tuần này \(usd(w.usd)), \(Int(w.pct.rounded()))% hạn mức, $0.04/credit"))
                            .font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    FlexRows(minRows: 2) {
                        ForEach(w.models.prefix(5), id: \.name) { m in
                            ShareRow(name: m.name.replacingOccurrences(of: "gpt-", with: ""),
                                     pct: Int((100 * m.usd / w.usd).rounded()), color: .openai,
                                     detail: String(localized: "\(usd(m.usd)), \(String(format: "%.1f", m.pct))% hạn mức tuần"))
                        }
                    }
                    .clipped()
                }
            }
        }
    }

    private var codexDaily: some View {
        modelDaily(title: "Codex theo ngày và model", note: String(localized: "% trên tổng 7 ngày"),
                   days: store.codexHist.daily, color: .openai)
    }

    /// The last 7 days as columns, the four busiest models as rows, each cell its share of
    /// the 7-day total. Codex and Gemini share it so the two charts read the same way.
    private func modelDaily(title: LocalizedStringKey, note: String, days: [(day: String, models: [String: Double])],
                            color: Color) -> some View {
        var totals: [String: Double] = [:]
        for d in days { for (m, v) in d.models { totals[m, default: 0] += v } }
        let all = max(0.0001, totals.values.reduce(0, +))
        let top = totals.sorted { $0.value > $1.value }.prefix(4).map(\.key)
        let today = days.last?.day
        let rows: [(String, [HeatCell?])] = top.map { m in
            (shortModel(m), days.map { d in
                let share = 100 * (d.models[m] ?? 0) / all
                return HeatCell(label: "", value: d.models[m] ?? 0, valueText: share < 0.5 ? nil : "\(Int(share.rounded()))%",
                                help: "\(m), \(dayLabel(d.day)): \(Int(share.rounded()))%", isNow: d.day == today)
            })
        }
        return section(title, note: note) {
            if rows.isEmpty { EmptyNote(text: "Chưa có dữ liệu. Bấm làm mới.") }
            else { HeatGrid(rows: rows, header: days.map { dayLabel($0.day) }, color: color) }
        }
    }

    // MARK: Gemini API

    private func geminiAPI(now: Date) -> some View {
        let g = store.gemini
        let lag = g.exact && (g.exactThrough.map { $0 < localDay(now) } ?? true)
        return section("Gemini API", note: g.present ? (g.exact ? (lag ? String(localized: "chính xác tới \(dayLabel(g.exactThrough))") : String(localized: "số chính xác")) : String(localized: "ước tính")) : nil,
                       mark: { GeminiMark(size: 17) }) {
            if !store.config.providers.gemini {
                NotConnected(text: "Đang tắt. Bật và nhập khoá service account trong cửa sổ Tài khoản (có hướng dẫn từng bước).")
            } else if !g.present {
                NotConnected(text: "Chưa có số liệu. Kiểm tra khoá service account trong cửa sổ Tài khoản.")
            } else {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(g.balance.map(money) ?? "–").font(.system(size: 25, weight: .semibold).monospacedDigit())
                            if let t = g.tier { PlanBadge(tier: t, color: .geminiBlue, fontSize: 8) }
                        }
                        Text(g.balanceStale ? "Số dư credit, số cũ" : "Số dư credit").font(.system(size: 12))
                            .foregroundStyle(g.balanceStale ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(g.runway.map { $0 > 999 ? "999+" : "\($0)" } ?? "–").font(.system(size: 19, weight: .semibold).monospacedDigit())
                            .foregroundStyle((g.runway ?? 999) < 7 ? Color.red : (g.runway ?? 999) < 21 ? Color.orange : Color.primary)
                        Text("ngày còn đủ").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .help("Số dư chia cho mức chi trung bình 7 ngày")
                }
                if g.needsLogin {
                    Button { store.loginGoogle() } label: { Label("Đăng nhập Google AI Studio", systemImage: "person.crop.circle.badge.checkmark") }
                        .buttonStyle(.glass).controlSize(.small).disabled(store.loading.contains("gemini-login"))
                }
                HStack(spacing: 8) {
                    Metric(value: money(g.today), label: lag || !g.exact ? String(localized: "hôm nay, ước tính") : String(localized: "hôm nay"), size: 15)
                    Metric(value: money(g.week), label: String(localized: "7 ngày"), size: 15)
                    Metric(value: money(g.month), label: String(localized: "tháng này"), size: 15)
                }
                .help("Chi phí ước tính từ token nhân bảng giá Google, có thể cao hơn AI Studio khoảng 10% vì token cache. Số chính xác lấy từ Billing export khi có.")
                let peak = g.daily.max { $0.cost < $1.cost }
                HStack(spacing: 8) {
                    Metric(value: g.topupAmount.map(money) ?? "–",
                           label: g.topupDate.map { String(localized: "nạp gần nhất, \(topupDay($0))") } ?? String(localized: "nạp gần nhất"), size: 15)
                    Metric(value: peak.map { money($0.cost) } ?? "–",
                           label: peak.map { String(localized: "ngày cao nhất, \(dayLabel($0.day))") } ?? String(localized: "ngày cao nhất"), size: 15)
                    Metric(value: money(g.daily.reduce(0) { $0 + $1.cost } / Double(max(1, g.daily.count))),
                           label: String(localized: "trung bình 30 ngày"), size: 15)
                }
                Text(String(localized: "Cuối tháng khoảng \(money(g.projectedMonth)), trung bình \(money(g.perDay))/ngày")
                     + (g.aistudioMonth.map { ". " + String(localized: "AI Studio báo \(money($0))") } ?? ""))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                // Models by share of this month's requests: every model counts, priced or not
                // (most TTS models have no list price, so a cost share read 0% for all of them).
                let reqTotal = max(1, g.models.reduce(0) { $0 + $1.requests })
                let used = g.models.filter { $0.requests > 0 }.sorted { $0.requests > $1.requests }
                if !used.isEmpty {
                    Divider().padding(.vertical, 2)
                    HStack {
                        Text("Model tháng này").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.tertiary)
                        Spacer()
                        Text(String(localized: "\(reqTotal) request")).font(.system(size: 12)).foregroundStyle(.tertiary)
                    }
                }
                FlexRows(minRows: 2) {
                    ForEach(used.prefix(6)) { m in
                        ShareRow(name: shortModel(m.id), pct: Int((100 * Double(m.requests) / Double(reqTotal)).rounded()), color: .geminiBlue)
                            .help(String(localized: "\(m.requests) req, \(tokens(m.input)) vào, \(tokens(m.output)) ra, \(m.priced ? money(m.cost) : String(localized: "chưa có giá"))"))
                    }
                }
                .clipped()
            }
        }
    }

    /// AI Studio writes the top-up date as "Nov 12"; shown as "12/11" like every other date here.
    private func topupDay(_ s: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMM d"
        guard let d = f.date(from: s) else { return s }
        let cal = Calendar(identifier: .gregorian)
        return "\(cal.component(.day, from: d))/\(cal.component(.month, from: d))"
    }

    /// Each Antigravity account's share of its weekly limit used per day, the last 7 days, plus
    /// a total row (the share of the accounts' combined limit). Antigravity reports only the
    /// current percentage, so the fetch script records it and adds up the increases per day.
    private func agyDaily(now: Date) -> some View {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
        let days = (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: now).map(f.string) }
        let today = days.last
        let accts = store.agyDaily
        func cell(_ v: Double, _ name: String, _ d: String) -> HeatCell {
            HeatCell(label: "", value: v, valueText: v < 0.05 ? nil : String(format: v >= 10 ? "%.0f%%" : "%.1f%%", v),
                     help: "\(name), \(dayLabel(d)): " + String(format: "%.1f%%", v), isNow: d == today)
        }
        var rows: [(String, [HeatCell?])] = accts.map { a in (a.name, days.map { cell(a.days[$0] ?? 0, a.name, $0) }) }
        if accts.count > 1 {
            let total = String(localized: "Tổng")
            rows.append((total, days.map { d in cell(accts.reduce(0) { $0 + ($1.days[d] ?? 0) } / Double(accts.count), total, d) }))
        }
        return section("Antigravity theo ngày và account", note: String(localized: "% hạn mức tuần dùng mỗi ngày")) {
            if rows.isEmpty { EmptyNote(text: "Đang ghi số liệu, lịch đầy dần theo từng ngày.") }
            else { HeatGrid(rows: rows, header: days.map { dayLabel($0) }, color: .geminiBlue) }
        }
    }
}

enum InsightRange: String, CaseIterable, Identifiable {
    case day, week
    var id: String { rawValue }
    var title: LocalizedStringKey { self == .day ? "24 giờ" : "7 ngày" }
}

private struct FitKey: Equatable { let avail: CGFloat; let natural: CGFloat }


#Preview {
    ContentView()
}

// MARK: - Window sizing

// MARK: - Window sizing

// Pins the window's height to the content's real height. SwiftUI's contentSize
// resizability over-allocated with the hidden title bar and clamped our
// corrections back, so we size the NSWindow ourselves.
/// Pins the window to the full visible height of whatever screen it is on
/// (menu bar to Dock; whole screen when the Dock is hidden or elsewhere) and
/// lets the user choose the width. Re-pins when the window moves to another
/// screen or the Dock/menu bar changes the visible area.
private struct ScreenHugger: NSViewRepresentable {
    var onLiveResize: (Bool) -> Void = { _ in }

    final class Coordinator {
        weak var window: NSWindow?
        var onLiveResize: (Bool) -> Void = { _ in }
        var observers: [NSObjectProtocol] = []

        func attach(_ win: NSWindow) {
            guard window !== win else { return }
            window = win
            win.styleMask.insert(.resizable)
            let nc = NotificationCenter.default
            // Full height on launch and whenever the window lands on another
            // screen / the Dock changes; after that the user may drag both edges.
            observers = [NSWindow.didChangeScreenNotification, NSWindow.didEndLiveResizeNotification].map { name in
                nc.addObserver(forName: name, object: win, queue: .main) { [weak self] n in
                    if n.name == NSWindow.didEndLiveResizeNotification, let w = self?.window {
                        UserDefaults.standard.set(Double(w.frame.width), forKey: "dashboardWidth")
                        self?.pin(fullHeight: false)
                    } else {
                        self?.pin(fullHeight: true)
                    }
                }
            }
            observers.append(nc.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: win, queue: .main) { [weak self] _ in
                self?.onLiveResize(true)
            })
            observers.append(nc.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: win, queue: .main) { [weak self] _ in
                self?.onLiveResize(false)
            })
            observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.pin(fullHeight: true) })
            let saved = UserDefaults.standard.double(forKey: "dashboardWidth")
            pin(width: saved > 0 ? CGFloat(saved) : AppLayout.width, fullHeight: true)
            // macOS places a new window after this first pass — pin again once it has.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.pin(fullHeight: true) }
        }

        func pin(width: CGFloat? = nil, fullHeight: Bool) {
            DispatchQueue.main.async { [weak self] in   // never setFrame inside a display cycle
                guard let win = self?.window, let vis = (win.screen ?? NSScreen.main)?.visibleFrame else { return }
                let chrome = win.frame.height - win.contentLayoutRect.height
                win.contentMinSize = NSSize(width: min(AppLayout.minWidth, vis.width), height: min(560, vis.height - chrome))
                win.contentMaxSize = NSSize(width: vis.width, height: vis.height - chrome)
                var f = win.frame
                f.size.width = min(max(width ?? f.width, min(AppLayout.minWidth, vis.width)), vis.width)
                if fullHeight {
                    f.size.height = vis.height
                    f.origin.y = vis.minY
                } else {
                    f.size.height = min(f.height, vis.height)
                    if f.minY < vis.minY { f.origin.y = vis.minY }
                    if f.maxY > vis.maxY { f.origin.y = vis.maxY - f.height }
                }
                if f.maxX > vis.maxX { f.origin.x = vis.maxX - f.width }
                if f.minX < vis.minX { f.origin.x = vis.minX }
                if f != win.frame { win.setFrame(f, display: true, animate: false) }
            }
        }

        deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onLiveResize = onLiveResize
        DispatchQueue.main.async { if let win = nsView.window { context.coordinator.attach(win) } }
    }
}
