import SwiftUI
import ServiceManagement

/// Keeps the app alive in the menu bar: it shows in the Dock only while a window is open, and
/// starts hidden (menu bar icon only) when macOS launches it at login.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The dashboard and Accounts windows; not the menu bar panel or the status item's own window.
    static var appWindows: [NSWindow] {
        NSApp.windows.filter { $0.styleMask.contains(.titled) && !($0 is NSPanel) && $0.isVisible }
    }

    /// Cmd+Q: close every window and stay in the menu bar.
    static func closeWindows() {
        appWindows.forEach { $0.close() }
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        AgySignInWatcher.shared.start()
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow, w.styleMask.contains(.titled), !(w is NSPanel) else { return }
            DispatchQueue.main.async {
                if AppDelegate.appWindows.isEmpty { NSApp.setActivationPolicy(.accessory) }
            }
        }
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow, w.styleMask.contains(.titled), !(w is NSPanel) else { return }
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        }
        // Open at login, registered once so turning it off in System Settings sticks.
        if !UserDefaults.standard.bool(forKey: "loginItemRegistered") {
            if (try? SMAppService.mainApp.register()) != nil {
                UserDefaults.standard.set(true, forKey: "loginItemRegistered")
            }
        }
        // Launched by macOS at login: no window, just the menu bar icon.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.eventID == kAEOpenApplication,
           event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            DispatchQueue.main.async { AppDelegate.closeWindows() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        return true
    }
}

@main
struct AIUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Headless Cast mode: the refresh job runs this after each fetch so the Nest Hub follows the
        // dashboard while the app is closed. Joins the session already on screen, sends, exits.
        if CommandLine.arguments.contains("--cast-push") {
            CastOneShot.run()
            exit(0)
        }
        // Screenshot tooling: `--cast-snapshot <file>` writes the snapshot the Cast display would get
        // (with AIUSAGE_HOME, from sample data) for cast-receiver/index.html?demo&snapshot=<url>.
        if let i = CommandLine.arguments.firstIndex(of: "--cast-snapshot"), i + 1 < CommandLine.arguments.count {
            let snap = CastSnapshot.message(DashboardStore(), now: Date())
            let data = try? JSONSerialization.data(withJSONObject: snap, options: [.prettyPrinted, .sortedKeys])
            FileManager.default.createFile(atPath: CommandLine.arguments[i + 1], contents: data, attributes: [.posixPermissions: 0o600])
            exit(data == nil ? 1 : 0)
        }
        // Copy the bundled scripts and helper into Application Support and register the
        // background jobs; a no-op unless this build or its location is new.
        DispatchQueue.global(qos: .utility).async { RuntimeInstaller.installIfNeeded() }
        // Show the dashboard on the Cast display again if it was on when the app quit.
        DispatchQueue.main.async { CastController.shared.resume() }
    }

    var body: some Scene {
        WindowGroup(id: "dashboard") {
            ContentView()
                .onAppear {
                    // Screenshot tooling: AIUSAGE_APPEARANCE=light|dark pins the appearance.
                    if let a = ProcessInfo.processInfo.environment["AIUSAGE_APPEARANCE"] {
                        NSApp.appearance = NSAppearance(named: a == "light" ? .aqua : .darkAqua)
                    }
                }
        }
        // Standard titled window + transparent toolbar. Height is pinned to the
        // screen by ScreenHugger; width is the user's (remembered).
        .windowResizability(.automatic)
        .windowBackgroundDragBehavior(.enabled)
        // No frame restoration: ScreenHugger sizes the window on every launch.
        .restorationBehavior(.disabled)
        .defaultSize(width: AppLayout.width, height: 600)
        .commands {
            // Cmd+Q keeps the menu bar icon; quitting for real is a separate command.
            CommandGroup(replacing: .appTermination) {
                Button("Đóng cửa sổ, giữ trên thanh menu") { AppDelegate.closeWindows() }
                    .keyboardShortcut("q")
                Button("Thoát hẳn AI Usage") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: [.command, .option])
            }
        }

        // Usage of every account under the menu bar icon (in place of the old desktop widget).
        MenuBarExtra {
            MenuPanel()
        } label: {
            Image("MenuBarIcon")   // template image: macOS tints it for light/dark menu bars
        }
        .menuBarExtraStyle(.window)

        // Accounts: one panel per AI service (Cmd+, and the person icon in the toolbar).
        Settings {
            AccountsView()
        }
    }
}
