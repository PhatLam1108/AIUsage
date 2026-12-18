import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Model

/// State of one data source as the Accounts window sees it.
enum SourceState: Equatable {
    case connected(Date?)      // last successful fetch
    case needsLogin
    case needsVerify           // signed in, but Google wants the account verified again (Antigravity)
    case notSetUp(String)      // what is missing, in one short sentence
    case off

    var label: LocalizedStringKey {
        switch self {
        case .connected: return "Đã kết nối"
        case .needsLogin: return "Cần đăng nhập"
        case .needsVerify: return "Cần xác minh"
        case .notSetUp: return "Chưa thiết lập"
        case .off: return "Đã tắt"
        }
    }
    var isConnected: Bool { if case .connected = self { return true } else { return false } }

    var color: Color {
        switch self {
        case .connected: return .green
        case .needsLogin, .needsVerify: return .orange
        case .notSetUp: return .secondary
        case .off: return .secondary
        }
    }
}

/// Reads the config, the cache and the installed CLIs to tell which sources work,
/// and runs the per-source sign-in flows.
@Observable
final class AccountsModel {
    // Loaded once when the window opens; saved only on the user's own edits.
    var config = AppConfig.loadForEditing() ?? AppConfig()
    /// False when config.json exists but couldn't be read: nothing is saved over it.
    let canSave = AppConfig.loadForEditing() != nil
    var busy: Set<String> = []
    var note: [String: String] = [:]          // last action result per source
    var progress: [String: String] = [:]      // what is running right now, shown instead of the note
    private(set) var cache: [String: Any] = [:]
    private(set) var codexCLI: String? = nil
    private(set) var agyCLI: String? = nil
    private(set) var codexAuth = false
    private(set) var claudeLogs = false
    private(set) var hasPython = true
    var serviceAccount = false
    private(set) var agentsLoaded = true

    /// Refreshes statuses (cache, CLIs, keychain). The config itself is NOT re-read here:
    /// replacing it under the user's fingers would drop unsaved edits.
    func reload() {
        if let d = FileManager.default.contents(atPath: AppPaths.cache),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { cache = j } else { cache = [:] }
        let home = AppPaths.home
        DispatchQueue.global(qos: .userInitiated).async {
            let codex = Shell.which("codex"), agy = Shell.which("agy")
            let auth = FileManager.default.fileExists(atPath: home + "/.codex/auth.json")
            let logs = FileManager.default.fileExists(atPath: home + "/.claude/projects")
            let py = Shell.hasPython, sa = ServiceAccountStore.isStored
            let agents = AppPaths.isSandboxHome || RuntimeInstaller.agentsLoaded
            DispatchQueue.main.async {
                self.codexCLI = codex; self.agyCLI = agy; self.codexAuth = auth; self.claudeLogs = logs
                self.hasPython = py; self.serviceAccount = sa; self.agentsLoaded = agents
            }
        }
    }

    func save() { if canSave { config.save() } }

    /// When the window opens, sources that have no numbers yet but may already be signed in
    /// on this Mac (an earlier install, an existing Codex or agy login) are fetched right away,
    /// so they turn green without the user pressing anything.
    private var probed = false
    func probeExistingSignIns() {
        guard !probed else { return }
        probed = true
        if config.providers.claude, section("claude")["weekly"] == nil { fetchNow("claude", source: "claude") }
        if config.providers.codex, section("codex")["session"] == nil,
           FileManager.default.fileExists(atPath: AppPaths.home + "/.codex/auth.json") { fetchNow("codex", source: "codex") }
        if config.providers.agy, section("agy")["gemini_weekly"] == nil, Shell.which("agy") != nil { fetchNow("agy", source: "agy") }
    }

    private func section(_ k: String) -> [String: Any] { cache[k] as? [String: Any] ?? [:] }
    private func fetched(_ k: String) -> Date? { parseISODate(section(k)["fetched_at"] as? String) }

    var claudeState: SourceState {
        guard config.providers.claude else { return .off }
        let c = section("claude")
        if c["needs_login"] as? Bool == true { return .needsLogin }
        if c["weekly"] != nil { return .connected(fetched("claude")) }
        return .notSetUp(String(localized: "Đăng nhập claude.ai một lần trong cửa sổ của AIUsage."))
    }
    var consoleState: SourceState {
        guard config.providers.console, config.providers.claude else { return .off }
        let a = section("claude")["api"] as? [String: Any] ?? [:]
        if a["needs_login"] as? Bool == true { return .needsLogin }
        if a["balance"] != nil { return .connected(fetched("claude")) }
        return .notSetUp(String(localized: "Đăng nhập Anthropic Console để thấy số dư tín dụng API."))
    }
    var codexState: SourceState {
        guard config.providers.codex else { return .off }
        if codexCLI == nil && !codexAuth { return .notSetUp(String(localized: "Chưa thấy Codex CLI trên máy này.")) }
        if !codexAuth { return .needsLogin }
        if section("codex")["session"] != nil { return .connected(fetched("codex")) }
        return .notSetUp(String(localized: "Đã đăng nhập, đang chờ lần lấy số đầu tiên."))
    }
    var agyState: SourceState {
        guard config.providers.agy else { return .off }
        if agyCLI == nil { return .notSetUp(String(localized: "Chưa thấy lệnh agy của Antigravity.")) }
        let g = section("agy")
        if g["needs_verify"] as? Bool == true { return .needsVerify }
        if g["gemini_weekly"] != nil || g["plan"] != nil { return .connected(fetched("agy")) }
        return .needsLogin
    }
    var geminiState: SourceState {
        guard config.providers.gemini else { return .off }
        let g = section("gemini")
        if g["needs_login_google"] as? Bool == true { return .needsLogin }
        if g["balance"] != nil || g["spend_est"] != nil { return .connected(fetched("gemini")) }
        if config.gemini.project.isEmpty && !serviceAccount {
            return .notSetUp(String(localized: "Đăng nhập Google AI Studio, thêm khoá service account nếu muốn có chi phí theo model."))
        }
        return .notSetUp(String(localized: "Đang chờ lần lấy số đầu tiên."))
    }
    var insightsState: SourceState {
        guard config.providers.insights else { return .off }
        if section("insights")["day"] != nil { return .connected(fetched("insights")) }
        if !claudeLogs { return .notSetUp(String(localized: "Chưa có nhật ký Claude Code trong ~/.claude.")) }
        return .notSetUp(String(localized: "Đang chờ lần phân tích đầu tiên."))
    }
    /// Last fetch result for a host: true = read just now, false = only an old copy, nil = never.
    func remoteOK(_ h: RemoteHost) -> Bool? {
        let list = section("insights")["remote"] as? [[String: Any]] ?? []
        let hit = list.first { ($0["target"] as? String) == h.host || ($0["host"] as? String) == h.label
                               || ($0["host"] as? String) == h.host }
        return hit?["ok"] as? Bool
    }

    // MARK: Actions

    /// Opens the WebKit helper in sign-in mode; when its window closes, refreshes `fetch`.
    func helperLogin(_ mode: String, source: String, fetch: String) {
        busy.insert(source)
        progress[source] = String(localized: "Đang mở cửa sổ đăng nhập…")
        DispatchQueue.global().async {
            Shell.run(AppPaths.helper, [mode], timeout: 1800)
            self.fetchNow(fetch, source: source)
        }
    }

    /// Runs one fetch in the background and reloads the status when it lands.
    func fetchNow(_ provider: String, source: String) {
        DispatchQueue.main.async {
            self.busy.insert(source)
            self.progress[source] = String(localized: "Đang lấy số liệu…")
        }
        DispatchQueue.global().async {
            Shell.run("/bin/bash", [AppPaths.fetchOne, provider], timeout: 240)
            DispatchQueue.main.async {
                self.busy.remove(source)
                self.progress[source] = nil
                self.reload()
            }
        }
    }

    func chooseServiceAccount() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = String(localized: "Chọn file JSON khoá service account của Google Cloud")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let err = ServiceAccountStore.importKey(from: url) {
            note["gemini"] = err
        } else {
            if config.gemini.project.isEmpty, let p = ServiceAccountStore.projectID(in: url) { config.gemini.project = p }
            config.providers.gemini = true
            save()
            note["gemini"] = String(localized: "Đã lưu khoá vào Keychain.")
            serviceAccount = true
            fetchNow("gemini", source: "gemini")
        }
    }

    // MARK: Extra Antigravity accounts

    static let maxAgyAccounts = 4      // plus the main one: 5 in all

    func agyEmail(_ key: String) -> String { section(key)["email"] as? String ?? "" }

    /// The main agy sign-in's email when an extra account is signed in to the same Google account.
    var agyMainDuplicate: String? {
        let main = agyEmail("agy").lowercased()
        guard !main.isEmpty, config.agyAccounts.contains(where: { agyEmail($0.cacheKey).lowercased() == main }) else { return nil }
        return agyEmail("agy")
    }

    func agyAccountState(_ a: AgyAccount) -> SourceState {
        let g = section(a.cacheKey)
        if g["needs_verify"] as? Bool == true { return .needsVerify }
        if g["needs_login"] as? Bool == true { return .needsLogin }
        if g["gemini_weekly"] != nil { return .connected(fetched(a.cacheKey)) }
        return .notSetUp(String(localized: "Chưa đăng nhập."))
    }

    /// Adds an account and opens its sign-in right away.
    func addAgyAccount() {
        guard config.agyAccounts.count < Self.maxAgyAccounts else { return }
        let a = AgyAccount()
        config.agyAccounts.append(a)
        save()
        loginAgy(a)
    }

    /// Opens Terminal on agy running with this account's own HOME and keychain. The
    /// Google sign-in happens in the browser; the main agy sign-in is not touched.
    func loginAgy(_ a: AgyAccount) {
        save()
        let q: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let start = String(localized: "AIUsage: đăng nhập tài khoản Antigravity phụ. Chọn Google OAuth và đăng nhập đúng tài khoản Google muốn thêm. Đăng nhập xong gõ /quit để thoát agy.")
        let done = String(localized: "Xong. Quay lại AIUsage và bấm làm mới ở khung Antigravity.")
        Shell.openInTerminal("""
        echo \(q(start))
        /bin/bash \(q(AppPaths.agyAccount)) login \(a.id)
        touch \(q(AppPaths.triggerFile))
        echo \(q(done))
        """)
        note["agy-" + a.id] = String(localized: "Đã mở Terminal. Đăng nhập xong thì bấm làm mới.")
    }

    /// Signs the main account in with its own HOME and keychain (id "main"), like the extra
    /// accounts, so agy sessions the user runs no longer change it.
    func loginAgyMain() {
        let q: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let start = String(localized: "AIUsage: đăng nhập tài khoản Antigravity chính, riêng cho AIUsage. Chọn Google OAuth và đăng nhập đúng tài khoản chính. Đăng nhập xong gõ /quit để thoát agy.")
        let done = String(localized: "Xong. AIUsage sẽ tự cập nhật trong vài giây.")
        Shell.openInTerminal("""
        echo \(q(start))
        /bin/bash \(q(AppPaths.agyAccount)) login main
        touch \(q(AppPaths.triggerFile))
        echo \(q(done))
        """)
        note["agy"] = String(localized: "Đã mở Terminal để đăng nhập tài khoản chính.")
    }

    /// Asks first, then deletes the account's keychain, folder and numbers.
    func removeAgy(_ a: AgyAccount) {
        let alert = NSAlert()
        let label = a.name.isEmpty ? agyEmail(a.cacheKey) : a.name
        alert.messageText = String(localized: "Xoá tài khoản Antigravity \(label)?")
        alert.informativeText = String(localized: "AIUsage xoá phiên đăng nhập và số liệu của tài khoản này trên máy. Tài khoản Google không bị ảnh hưởng.")
        alert.addButton(withTitle: String(localized: "Xoá"))
        alert.addButton(withTitle: String(localized: "Huỷ"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        config.agyAccounts.removeAll { $0.id == a.id }
        save()
        DispatchQueue.global().async {
            Shell.run("/bin/bash", [AppPaths.agyAccount, "remove", a.id], timeout: 30)
            DispatchQueue.main.async { self.reload() }
        }
    }

    // MARK: Extra ChatGPT accounts

    static let maxCodexAccounts = 2    // plus the main one: 3 in all

    func codexEmail(_ key: String) -> String { section(key)["email"] as? String ?? "" }

    func codexAccountState(_ a: CodexAccount) -> SourceState {
        let s = section(a.cacheKey)
        if s["needs_login"] as? Bool == true { return .needsLogin }
        if s["session"] != nil || s["weekly"] != nil { return .connected(fetched(a.cacheKey)) }
        if !FileManager.default.fileExists(atPath: a.home + "/auth.json") { return .notSetUp(String(localized: "Chưa đăng nhập.")) }
        return .notSetUp(String(localized: "Đã đăng nhập, đang chờ lần lấy số đầu tiên."))
    }

    /// Adds an account and opens its sign-in right away.
    func addCodexAccount() {
        guard config.codexAccounts.count < Self.maxCodexAccounts else { return }
        let a = CodexAccount()
        config.codexAccounts.append(a)
        save()
        loginCodex(a)
    }

    /// Opens Terminal on `codex login` with this account's own CODEX_HOME. The ChatGPT sign-in
    /// happens in the browser; the main ~/.codex sign-in is not touched.
    func loginCodex(_ a: CodexAccount) {
        save()
        try? FileManager.default.createDirectory(atPath: a.home, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let q: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let start = String(localized: "AIUsage: đăng nhập tài khoản ChatGPT phụ. Trình duyệt sẽ mở, đăng nhập đúng tài khoản ChatGPT muốn thêm.")
        let done = String(localized: "Xong. Quay lại AIUsage và bấm làm mới ở khung ChatGPT.")
        Shell.openInTerminal("""
        echo \(q(start))
        CODEX_HOME=\(q(a.home)) codex login
        touch \(q(AppPaths.triggerFile))
        echo \(q(done))
        """)
        note["codex-" + a.id] = String(localized: "Đã mở Terminal. Đăng nhập xong thì bấm làm mới.")
    }

    /// Asks first, then deletes the account's sign-in folder and numbers.
    func removeCodex(_ a: CodexAccount) {
        let alert = NSAlert()
        let label = a.name.isEmpty ? codexEmail(a.cacheKey) : a.name
        alert.messageText = String(localized: "Xoá tài khoản ChatGPT \(label)?")
        alert.informativeText = String(localized: "AIUsage xoá phiên đăng nhập và số liệu của tài khoản này trên máy. Tài khoản ChatGPT không bị ảnh hưởng.")
        alert.addButton(withTitle: String(localized: "Xoá"))
        alert.addButton(withTitle: String(localized: "Huỷ"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        config.codexAccounts.removeAll { $0.id == a.id }
        save()
        try? FileManager.default.removeItem(atPath: a.home)
        reload()
    }

    func addHost() { config.remoteHosts.append(RemoteHost()) }

    func removeHost(_ h: RemoteHost) {
        config.remoteHosts.removeAll { $0.id == h.id }
        save()
    }

    /// Checks key-based SSH to one host and that it has python3. Nothing is installed there:
    /// fetch_one.sh sends the analyser over the SSH session on every run.
    func setUpHost(_ h: RemoteHost) {
        guard !h.host.isEmpty else { return }
        let key = "host-" + h.id.uuidString
        busy.insert(key)
        save()
        DispatchQueue.global().async {
            let msg: String
            let (ok, _) = Shell.run("/usr/bin/ssh", h.options() + [h.target, "command -v python3 >/dev/null"], timeout: 25)
            if ok == 255 || ok == -1 {
                msg = String(localized: "Không SSH được bằng khoá. Bấm Cài khoá SSH để cài khoá lên máy này.")
            } else if ok != 0 {
                msg = String(localized: "SSH được nhưng máy này chưa có python3.")
            } else {
                msg = String(localized: "Kết nối được. Đang lấy số liệu từ máy này.")
            }
            DispatchQueue.main.async {
                self.note[key] = msg
                self.busy.remove(key)
                self.fetchNow("insights", source: key)
            }
        }
    }

    /// Opens Terminal to create a key (if the host has none) and install it with ssh-copy-id.
    /// The server password is typed there by the user, once; AIUsage never sees it.
    func installKey(for h: RemoteHost) {
        guard let i = config.remoteHosts.firstIndex(where: { $0.id == h.id }), !h.host.isEmpty else { return }
        if config.remoteHosts[i].key.isEmpty { config.remoteHosts[i].key = "~/.ssh/id_ed25519_aiusage" }
        save()
        let hh = config.remoteHosts[i]
        let keyPath = (hh.key as NSString).expandingTildeInPath
        let q: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let port = hh.port != 22 ? " -p \(hh.port)" : ""
        let start = String(localized: "AIUsage: cài khoá SSH lên \(hh.target). Nhập mật khẩu của máy chủ khi được hỏi.")
        let done = String(localized: "Xong. Quay lại AIUsage và bấm Kiểm tra.")
        Shell.openInTerminal("""
        echo \(q(start))
        [ -f \(q(keyPath)) ] || ssh-keygen -t ed25519 -N "" -C aiusage -f \(q(keyPath))
        ssh-copy-id -i \(q(keyPath + ".pub"))\(port) \(q(hh.target)) && echo \(q(done))
        """)
    }

    func reinstallRuntime() {
        busy.insert("runtime")
        DispatchQueue.global().async {
            let err = RuntimeInstaller.installIfNeeded(force: true)
            DispatchQueue.main.async {
                self.note["runtime"] = err ?? String(localized: "Đã cài lại phần chạy nền.")
                self.busy.remove("runtime"); self.reload()
            }
        }
    }
}

// MARK: - View

/// One panel per AI service: what it reads, whether it works, and how to sign in.
struct AccountsView: View {
    @State private var model = AccountsModel()
    private let ticker = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if !model.canSave {
                    Text("Không đọc được config.json nên AIUsage sẽ không ghi đè nó. Bản gốc được giữ ở config.json.unreadable; sửa hoặc xoá file rồi mở lại cửa sổ này.")
                        .font(.system(size: 11.5)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !model.hasPython || !model.agentsLoaded { systemPanel }
                claudePanel
                consolePanel
                codexPanel
                agyPanel
                geminiPanel
                insightsPanel
                footer
            }
            .padding(20)
        }
        .frame(minWidth: 620, idealWidth: 660, minHeight: 560, idealHeight: 780)
        .navigationTitle("Tài khoản")
        .background(LinearGradient(colors: [Color.appBGTop, Color.appBG], startPoint: .top, endPoint: .bottom))
        .onAppear {
            model.reload()
            model.probeExistingSignIns()
        }
        .onReceive(ticker) { _ in if model.busy.isEmpty { model.reload() } }
        .onDisappear {
            model.config.onboarded = true
            model.save()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tài khoản").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Bật những dịch vụ bạn dùng và đăng nhập từng cái. Mật khẩu và mã xác nhận luôn do bạn tự nhập trong cửa sổ của dịch vụ; AIUsage chỉ đọc số liệu sử dụng và lưu trên máy này.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Panels

    private var systemPanel: some View {
        panel(icon: AnyView(symbolIcon("gearshape.2.fill", .gray)), title: "Phần chạy nền",
              subtitle: "Script làm mới mỗi 5 phút và khi bấm làm mới.",
              state: .notSetUp(""), toggle: nil) {
            if !model.hasPython {
                Text("Cần Python 3 từ Command Line Tools của Apple.").font(.system(size: 11.5))
                Button("Cài Command Line Tools") { Shell.run("/usr/bin/xcode-select", ["--install"], timeout: 10) }
            }
            if !model.agentsLoaded {
                Text("Lịch làm mới nền chưa chạy.").font(.system(size: 11.5))
                actionButton("Cài lại phần chạy nền", busy: "runtime") { model.reinstallRuntime() }
            }
            noteText("runtime")
        }
    }

    private var claudePanel: some View {
        panel(icon: AnyView(BrandIcon(provider: "claude", color: .claude, size: 13)), title: "Claude",
              subtitle: "Hạn mức 5 giờ và tuần, đọc từ claude.ai/settings/usage.",
              state: model.claudeState, toggle: $model.config.providers.claude) {
            HStack(spacing: 8) {
                if !model.claudeState.isConnected {
                    actionButton(signInTitle(model.claudeState, "Đăng nhập claude.ai"), busy: "claude") {
                        model.helperLogin("login", source: "claude", fetch: "claude")
                    }
                }
                refreshButton("claude", source: "claude")
            }
            if !model.claudeState.isConnected {
                hint("Chọn Continue with email; đăng nhập Google bị chặn trong cửa sổ nhúng. Dán mã xác nhận bằng Cmd+V.")
            }
            noteText("claude")
        }
    }

    private var consolePanel: some View {
        panel(icon: AnyView(BrandIcon(provider: "claude", color: .claude, size: 13)), title: "Anthropic Console",
              subtitle: "Số dư tín dụng API (gói Max và Ultra tặng 200 USD mỗi tháng), đọc từ platform.claude.com.",
              state: model.consoleState, toggle: $model.config.providers.console) {
            HStack(spacing: 8) {
                if !model.consoleState.isConnected {
                    actionButton(signInTitle(model.consoleState, "Đăng nhập Console"), busy: "console") {
                        model.helperLogin("login-console", source: "console", fetch: "claude")
                    }
                }
                refreshButton("claude", source: "console")
            }
            noteText("console")
        }
    }

    private var codexPanel: some View {
        panel(icon: AnyView(BrandIcon(provider: "openai", color: .openai, size: 13)), title: "ChatGPT / Codex",
              subtitle: "Hạn mức 5 giờ và tuần, lượt reset, lịch sử 7 ngày, qua tài khoản ChatGPT của Codex.",
              state: model.codexState, toggle: $model.config.providers.codex) {
            HStack(spacing: 8) {
                if model.codexCLI == nil && !model.codexState.isConnected {
                    Link("Cài Codex CLI", destination: URL(string: "https://developers.openai.com/codex/cli")!)
                        .buttonStyle(.glass)
                } else if !model.codexState.isConnected {
                    Button("Đăng nhập trong Terminal") { Shell.openInTerminal("codex login") }
                        .buttonStyle(.glass)
                }
                refreshButton("codex", source: "codex")
            }
            if !model.codexState.isConnected {
                hint("Lệnh codex login mở trình duyệt để đăng nhập ChatGPT. Xong thì bấm làm mới.")
            }
            noteText("codex")
            if model.codexCLI != nil { codexAccounts }
        }
    }

    /// The main ~/.codex sign-in, then the extra ChatGPT accounts, each with its own sign-in.
    private var codexAccounts: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tài khoản").font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if model.config.codexAccounts.count < AccountsModel.maxCodexAccounts {
                    Button { model.addCodexAccount() } label: { Label("Thêm tài khoản", systemImage: "plus") }
                        .buttonStyle(.glass).controlSize(.small)
                }
            }
            HStack(spacing: 6) {
                Circle().fill(model.codexState.color).frame(width: 7, height: 7)
                Text(model.codexEmail("codex").isEmpty ? String(localized: "Tài khoản đang đăng nhập trong Codex") : model.codexEmail("codex"))
                    .font(.system(size: 11.5))
                Text("chính").font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            ForEach($model.config.codexAccounts) { $a in codexAccountRow($a) }
            hint("Mỗi tài khoản phụ có phiên đăng nhập riêng trong thư mục của AIUsage, không ảnh hưởng tới Codex bạn đang dùng. Tối đa 3 tài khoản.")
        }
    }

    private func codexAccountRow(_ a: Binding<CodexAccount>) -> some View {
        let acc = a.wrappedValue
        let state = model.codexAccountState(acc)
        let email = model.codexEmail(acc.cacheKey)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(state.color).frame(width: 7, height: 7)
                TextField("", text: a.name, prompt: Text("Tên hiển thị (tuỳ chọn)"))
                    .textFieldStyle(.roundedBorder).frame(width: 170)
                    .onSubmit { model.save() }
                Text(email.isEmpty ? String(localized: "Chưa đăng nhập") : email)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Button(state.isConnected ? "Đăng nhập lại…" : "Đăng nhập…") { model.loginCodex(acc) }
                    .buttonStyle(.glass).controlSize(.small)
                Button { model.removeCodex(acc) } label: { Image(systemName: "trash") }
                    .buttonStyle(.glass).controlSize(.small).help("Xoá tài khoản này")
            }
            noteText("codex-" + acc.id)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private var agyPanel: some View {
        panel(icon: AnyView(BrandIcon(provider: "gemini", color: .geminiBlue, size: 13)), title: "Antigravity",
              subtitle: "Hạn mức Gemini trong Antigravity, đọc bằng lệnh agy.",
              state: model.agyState, toggle: $model.config.providers.agy) {
            HStack(spacing: 8) {
                if model.agyCLI == nil && !model.agyState.isConnected {
                    Link("Tải Antigravity", destination: URL(string: "https://antigravity.google")!)
                        .buttonStyle(.glass)
                } else if !model.agyState.isConnected {
                    Button("Mở agy để đăng nhập") { Shell.openInTerminal("agy") }
                        .buttonStyle(.glass)
                }
                refreshButton("agy", source: "agy")
            }
            if !model.agyState.isConnected {
                hint("Lần đầu chạy, agy hướng dẫn đăng nhập Google. Đăng nhập xong thoát agy rồi bấm làm mới.")
            }
            noteText("agy")
            if model.agyCLI != nil { agyAccounts }
        }
    }

    /// The main agy sign-in, then the extra accounts, each with its own sign-in.
    private var agyAccounts: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tài khoản").font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if model.config.agyAccounts.count < AccountsModel.maxAgyAccounts {
                    Button { model.addAgyAccount() } label: { Label("Thêm tài khoản", systemImage: "plus") }
                        .buttonStyle(.glass).controlSize(.small)
                }
            }
            HStack(spacing: 6) {
                Circle().fill(model.agyState.color).frame(width: 7, height: 7)
                Text(model.agyEmail("agy").isEmpty ? String(localized: "Tài khoản đang đăng nhập trong agy") : model.agyEmail("agy"))
                    .font(.system(size: 11.5))
                Text("chính").font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Button(AppPaths.agyMainIsolated ? "Đăng nhập lại…" : "Đăng nhập riêng…") { model.loginAgyMain() }
                    .buttonStyle(.glass).controlSize(.small)
                    .help("Đăng nhập tài khoản chính với Keychain riêng của AIUsage, không dùng chung với agy bạn mở")
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            if !AppPaths.agyMainIsolated {
                hint("Tài khoản chính đang dùng chung đăng nhập với agy bạn mở trong Terminal, nên có thể bị đổi theo. Bấm Đăng nhập riêng để tách ra.")
            }
            if let dup = model.agyMainDuplicate {
                Label("Tài khoản chính đang là \(dup), trùng với một tài khoản phụ. Bấm Đăng nhập lại để chọn đúng tài khoản chính.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach($model.config.agyAccounts) { $a in agyAccountRow($a) }
            hint("Mỗi tài khoản phụ có phiên đăng nhập và Keychain riêng trong thư mục của AIUsage, không ảnh hưởng tới agy bạn đang dùng. Tối đa 4 tài khoản phụ.")
        }
    }

    private func agyAccountRow(_ a: Binding<AgyAccount>) -> some View {
        let acc = a.wrappedValue
        let state = model.agyAccountState(acc)
        let email = model.agyEmail(acc.cacheKey)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(state.color).frame(width: 7, height: 7)
                TextField("", text: a.name, prompt: Text("Tên hiển thị (tuỳ chọn)"))
                    .textFieldStyle(.roundedBorder).frame(width: 170)
                    .onSubmit { model.save() }
                Text(email.isEmpty ? String(localized: "Chưa đăng nhập") : email)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Button(state.isConnected ? "Đăng nhập lại…" : "Đăng nhập…") { model.loginAgy(acc) }
                    .buttonStyle(.glass).controlSize(.small)
                Button { model.removeAgy(acc) } label: { Image(systemName: "trash") }
                    .buttonStyle(.glass).controlSize(.small).help("Xoá tài khoản này")
            }
            noteText("agy-" + acc.id)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private var geminiPanel: some View {
        panel(icon: AnyView(GeminiMark(size: 23)), title: "Gemini API",
              subtitle: "Số dư credit trên Google AI Studio; chi phí theo ngày và model khi có khoá service account.",
              state: model.geminiState, toggle: $model.config.providers.gemini) {
            HStack(spacing: 8) {
                if !model.geminiState.isConnected {
                    actionButton(signInTitle(model.geminiState, "Đăng nhập Google AI Studio"), busy: "gemini") {
                        model.helperLogin("login-aistudio", source: "gemini", fetch: "gemini")
                    }
                }
                Button(model.serviceAccount ? "Thay khoá service account…" : "Thêm khoá service account…") {
                    model.chooseServiceAccount()
                }
                .buttonStyle(.glass)
                refreshButton("gemini", source: "gemini")
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                field("Project ID", text: $model.config.gemini.project, prompt: "my-project-123")
                field("Billing account", text: $model.config.gemini.billingAccount, prompt: "0123AB-456CDE-789F01")
                field("Bảng BigQuery", text: $model.config.gemini.bqTable, prompt: "project.dataset.gcp_billing_export_v1_…")
                field("Tiền tệ", text: $model.config.gemini.currency, prompt: "VND, USD, EUR…")
            }
            .onSubmit { model.save() }
            DisclosureGroup("Hướng dẫn tạo khoá service account (5 phút)") { geminiGuide }
                .font(.system(size: 11.5))
            HStack {
                Button("Lưu") { model.save(); model.fetchNow("gemini", source: "gemini") }.buttonStyle(.glassProminent)
                hint("Bảng BigQuery là tuỳ chọn, cho chi phí chính xác (đã gồm chiết khấu cache).")
            }
            noteText("gemini")
        }
    }

    /// What a new user has to do in Google Cloud, in order, with the pages linked.
    private var geminiGuide: some View {
        VStack(alignment: .leading, spacing: 7) {
            guideStep(1, "Mở Google AI Studio, trang API keys, xem project chứa khoá API bạn đang dùng. Ghi lại Project ID (dạng gen-lang-client-0123456789).",
                      link: ("Mở AI Studio · API keys", "https://aistudio.google.com/apikey"))
            guideStep(2, "Trong Google Cloud Console, chọn đúng project đó, bật ba API: Cloud Monitoring API, Cloud Billing API, BigQuery API.",
                      link: ("Mở thư viện API", "https://console.cloud.google.com/apis/library"))
            guideStep(3, "Vào IAM & Admin > Service Accounts > Create service account. Đặt tên, ví dụ aiusage-reader.",
                      link: ("Mở Service Accounts", "https://console.cloud.google.com/iam-admin/serviceaccounts"))
            guideStep(4, "Cấp quyền chỉ đọc cho service account: Monitoring Viewer. Nếu dùng BigQuery thì thêm BigQuery Data Viewer và BigQuery Job User.", link: nil)
            guideStep(5, "Mở service account vừa tạo > tab Keys > Add key > Create new key > JSON. File JSON được tải về máy.", link: nil)
            guideStep(6, "Bấm \"Thêm khoá service account…\" ở trên và chọn file đó. AIUsage cất khoá vào Keychain và tự điền Project ID; sau đó xoá file JSON trong Downloads.", link: nil)
            guideStep(7, "Billing account (tuỳ chọn, để mở đúng tài khoản trả tiền trên AI Studio): Billing > Account management, mã dạng 0123AB-456CDE-789F01.",
                      link: ("Mở Billing", "https://console.cloud.google.com/billing"))
            guideStep(8, "Bảng BigQuery (tuỳ chọn, cho chi phí chính xác): Billing > Billing export > BigQuery export > Standard usage cost, chọn một dataset. Sau vài giờ sẽ có bảng gcp_billing_export_v1_…; điền dạng project.dataset.bảng.",
                      link: ("Mở Billing export", "https://console.cloud.google.com/billing/export"))
            Text("Khoá chỉ có quyền đọc số liệu, không tạo hay xoá được gì. Có thể thu hồi bất cứ lúc nào ở tab Keys.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 6)
    }

    private func guideStep(_ n: Int, _ text: LocalizedStringKey, link: (LocalizedStringKey, String)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.system(size: 11, weight: .bold, design: .rounded)).frame(width: 16)
                .foregroundStyle(.white).background(Circle().fill(Color.geminiBlue).frame(width: 16, height: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                if let link, let url = URL(string: link.1) {
                    Link(link.0, destination: url).font(.system(size: 11))
                }
            }
        }
    }

    private var insightsPanel: some View {
        panel(icon: AnyView(symbolIcon("chart.bar.xaxis", .claude)), title: "Phân tích Claude Code và Codex",
              subtitle: "Đọc nhật ký phiên trên máy này, trong Cowork và trên máy chủ từ xa qua SSH. Không cần đăng nhập.",
              state: model.insightsState, toggle: $model.config.providers.insights) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Máy chủ từ xa (SSH)").font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Button { model.addHost() } label: { Label("Thêm máy chủ", systemImage: "plus") }
                        .buttonStyle(.glass).controlSize(.small)
                }
                ForEach($model.config.remoteHosts) { $h in hostRow($h) }
                hint("Mỗi máy chủ đăng nhập bằng khoá SSH riêng, không lưu mật khẩu. Chưa có khoá thì bấm Cài khoá SSH: Terminal mở ra để bạn nhập mật khẩu máy chủ một lần. Có thể điền tên trong ~/.ssh/config vào ô Địa chỉ.")
            }
        }
    }

    private func hostRow(_ h: Binding<RemoteHost>) -> some View {
        let key = "host-" + h.wrappedValue.id.uuidString
        let ok = model.remoteOK(h.wrappedValue)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(ok == true ? Color.green : ok == false ? Color.orange : Color.secondary).frame(width: 7, height: 7)
                TextField("", text: h.name, prompt: Text("Tên (tuỳ chọn)")).frame(width: 120)
                TextField("", text: h.host, prompt: Text("Địa chỉ hoặc alias"))
                TextField("", text: h.user, prompt: Text("user")).frame(width: 90)
                TextField("", value: h.port, format: .number.grouping(.never), prompt: Text("22")).frame(width: 52)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { model.save() }
            HStack(spacing: 6) {
                Text(h.wrappedValue.key.isEmpty ? String(localized: "Khoá: mặc định của ssh") : h.wrappedValue.key)
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Button("Chọn khoá…") { chooseKey(h) }.buttonStyle(.link).font(.system(size: 10.5))
                Spacer()
                Button("Cài khoá SSH…") { model.installKey(for: h.wrappedValue) }.buttonStyle(.glass).controlSize(.small)
                actionButton("Kiểm tra", busy: key) { model.setUpHost(h.wrappedValue) }.controlSize(.small)
                Button { model.removeHost(h.wrappedValue) } label: { Image(systemName: "trash") }
                    .buttonStyle(.glass).controlSize(.small).help("Xoá máy chủ này")
            }
            Text(ok == true ? "Đang đọc được." : ok == false ? "Chỉ còn số cũ: lần gần nhất không kết nối được." : "Chưa có dữ liệu.")
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
            noteText(key)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func chooseKey(_ h: Binding<RemoteHost>) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh")
        panel.showsHiddenFiles = true
        panel.message = String(localized: "Chọn file khoá riêng (private key) dùng cho máy chủ này")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        h.wrappedValue.key = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        model.save()
    }

    private var footer: some View {
        HStack {
            Text("Cấu hình lưu ở ~/Library/Application Support/AIUsage/config.json")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            Spacer()
            Button("Mở thư mục") { NSWorkspace.shared.open(URL(fileURLWithPath: AppPaths.support)) }
                .buttonStyle(.link).font(.system(size: 10.5))
        }
    }

    // MARK: Building blocks

    private func panel<Content: View>(icon: AnyView, title: LocalizedStringKey, subtitle: LocalizedStringKey,
                                      state: SourceState, toggle: Binding<Bool>?,
                                      @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
                        statusPill(state)
                    }
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let toggle {
                    Toggle("", isOn: Binding(get: { toggle.wrappedValue },
                                             set: { toggle.wrappedValue = $0; model.save() }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
            if case .notSetUp(let why) = state, !why.isEmpty {
                Text(why).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if toggle?.wrappedValue ?? true {
                content()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(cornerRadius: 14, brand: .clear)
    }

    /// "Sign in" until it works, then "Switch account" (sign out inside the window to change it).
    private func signInTitle(_ state: SourceState, _ first: LocalizedStringKey) -> LocalizedStringKey {
        state == .needsLogin || state == .needsVerify ? "Đăng nhập lại" : first
    }

    private func statusPill(_ s: SourceState) -> some View {
        HStack(spacing: 4) {
            Circle().fill(s.color).frame(width: 6, height: 6)
            Text(s.label).font(.system(size: 10.5, weight: .medium))
            if case .connected(let at?) = s {
                Text("· " + at.formatted(date: .omitted, time: .shortened)).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Capsule().fill(s.color.opacity(0.12)))
    }

    private func actionButton(_ title: LocalizedStringKey, busy key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if model.busy.contains(key) { ProgressView().controlSize(.mini) }
                Text(title)
            }
        }
        .buttonStyle(.glassProminent)
        .disabled(model.busy.contains(key))
    }

    private func refreshButton(_ provider: String, source: String) -> some View {
        Button { model.fetchNow(provider, source: source) } label: {
            if model.busy.contains(source) { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise") }
        }
        .buttonStyle(.glass)
        .help("Lấy số ngay")
        .disabled(model.busy.contains(source))
    }

    private func field(_ label: LocalizedStringKey, text: Binding<String>, prompt: String) -> some View {
        GridRow {
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            TextField("", text: text, prompt: Text(prompt)).textFieldStyle(.roundedBorder)
        }
    }

    private func hint(_ t: LocalizedStringKey) -> some View {
        Text(t).font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func noteText(_ key: String) -> some View {
        if let p = model.progress[key] {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(p).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        } else if let n = model.note[key], !n.isEmpty {
            Text(n).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func symbolIcon(_ name: String, _ color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color.gradient)
            Image(systemName: name).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 23, height: 23)
    }
}

/// The Gemini API mark used on its card and in the Accounts window.
struct GeminiMark: View {
    var size: CGFloat = 21
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(LinearGradient(colors: [.geminiSky, .geminiBlue], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "sparkles").font(.system(size: size * 0.52, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}
