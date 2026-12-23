import AppKit
import SwiftUI

@main
enum Entry {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let reopenNotification = Notification.Name("me.vancats.cleanbar.openPreferences")

    private let store = AppSettingsStore()
    private let menuBarEngine = MenuBarControlEngine()
    private let liveActivityEngine = LiveActivityEngine()
    private let updateManager = UpdateManager()

    private var eventWatcher: MenuBarEventWatcher?
    private var pendingEventTasks: [DispatchWorkItem] = []
    private var statusItem: NSStatusItem?
    private var preferencesWindow: NSWindow?
    private var guardTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if forwardToExistingInstanceIfNeeded() {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        installMainMenu()
        registerReopenObserver()

        store.onSettingsChanged = { [weak self] settings in
            self?.applySettings(settings)
        }

        applySettings(store.settings)
        startBackgroundGuard()

        updateManager.startHourlySchedule(
            settingsProvider: { [weak self] in
                self?.store.settings ?? .defaultSettings
            },
            onUpdateFound: { [weak self] release in
                self?.promptForUpdate(release: release)
            }
        )

        if !PermissionHelper.hasFullDiskAccess {
            openPreferences()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPreferences()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        guardTimer?.invalidate()
        guardTimer = nil
        pendingEventTasks.forEach { $0.cancel() }
        pendingEventTasks.removeAll()
        eventWatcher?.stop()
        eventWatcher = nil
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        let dnc = DistributedNotificationCenter.default()
        for obs in distributedObservers {
            dnc.removeObserver(obs)
        }
        distributedObservers.removeAll()
    }

    // MARK: - Single Instance Reopen

    private func forwardToExistingInstanceIfNeeded() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID }
        guard !others.isEmpty else { return false }

        DistributedNotificationCenter.default().postNotificationName(
            Self.reopenNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        return true
    }

    private func registerReopenObserver() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleReopenNotification),
            name: Self.reopenNotification,
            object: nil
        )
    }

    @objc private func handleReopenNotification() {
        DispatchQueue.main.async { [weak self] in
            self?.openPreferences()
        }
    }

    // MARK: - Settings & Background Guard

    private func applySettings(_ settings: AppSettings) {
        if settings.showMenuBarIcon {
            installStatusItemIfNeeded()
            rebuildStatusMenu()
        } else {
            removeStatusItem()
        }
        enforceAllRules()
    }

    private func startBackgroundGuard() {
        let watcher = MenuBarEventWatcher { [weak self] kind in
            Task { @MainActor [weak self] in
                self?.handleLogEvent(kind)
            }
        }
        eventWatcher = watcher
        menuBarEngine.eventWatcher = watcher
        watcher.start()

        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.enforceAllRules()
                    try? await Task.sleep(for: .seconds(4))
                    self?.enforceAllRules()
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1.5))
                    self?.enforceAllRules()
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bid = app?.bundleIdentifier ?? ""
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.liveActivityEngine.applyMode(self.store.settings.liveActivityMode)
                    if bid == "com.apple.MenuBarAgent" || bid == MenuBarControlEngine.protectionIndicatorBundleID {
                        try? await Task.sleep(for: .seconds(1.5))
                        self.enforceAllRules()
                    }
                }
            }
        )

        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(
            dnc.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1.5))
                    self?.enforceAllRules()
                }
            }
        )

        guardTimer?.invalidate()
        guardTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.enforceAllRules()
            }
        }
    }

    private func handleLogEvent(_ kind: MenuBarEventWatcher.EventKind) {
        let cfg = store.settings
        guard cfg.hideProtectionIcon || cfg.liveActivityMode != .shown else { return }

        pendingEventTasks.forEach { $0.cancel() }
        if kind == .liveActivityActivated {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.liveActivityEngine.applyMode(self.store.settings.liveActivityMode)
            }
            pendingEventTasks = [item]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
            return
        }

        // Only check & remove when AXVisualSupportAgent itself reported showing/connecting.
        let schedule: [(TimeInterval, () -> Void)] = [
            (0.4, { [weak self] in
                guard let self else { return }
                self.liveActivityEngine.applyMode(self.store.settings.liveActivityMode)
                if self.store.settings.hideProtectionIcon {
                    self.menuBarEngine.hideProtectionIndicatorIfVisible()
                }
            }),
            (2.5, { [weak self] in
                guard let self else { return }
                if self.store.settings.hideProtectionIcon {
                    self.menuBarEngine.hideProtectionIndicatorIfVisible()
                }
            }),
        ]
        pendingEventTasks = schedule.map { delay, action in
            let item = DispatchWorkItem(block: action)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return item
        }
    }

    private func enforceAllRules() {
        let cfg = store.settings
        liveActivityEngine.applyMode(cfg.liveActivityMode)
        menuBarEngine.enforceRules(
            hideProtectionIcon: cfg.hideProtectionIcon,
            enforcedHiddenBundleIDs: cfg.enforcedHiddenBundleIDs
        )
    }

    // MARK: - Menu Bar Icon

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: "CleanBar")
            img?.isTemplate = true
            button.image = img
        }
        statusItem = item
        rebuildStatusMenu()
    }

    private func removeStatusItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func rebuildStatusMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "管理顶部栏图标…", action: #selector(openPreferencesAction), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let toggleProt = NSMenuItem(
            title: "隐藏系统保护覆盖图标",
            action: #selector(toggleProtectionIconAction),
            keyEquivalent: ""
        )
        toggleProt.target = self
        toggleProt.state = store.settings.hideProtectionIcon ? .on : .off
        menu.addItem(toggleProt)

        let refreshItem = NSMenuItem(title: "立即刷新顶部菜单栏", action: #selector(refreshMenuBarAction), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let updateItem = NSMenuItem(title: "检查更新…", action: #selector(checkUpdatesAction), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let quitItem = NSMenuItem(title: "退出 CleanBar", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func openPreferencesAction() {
        openPreferences()
    }

    @objc private func toggleProtectionIconAction() {
        let next = !store.settings.hideProtectionIcon
        store.settings.hideProtectionIcon = next
        menuBarEngine.setAppVisible(
            !next,
            bundleID: MenuBarControlEngine.protectionIndicatorBundleID,
            restartMenuBar: !next
        ) { _ in }
        rebuildStatusMenu()
    }

    @objc private func refreshMenuBarAction() {
        menuBarEngine.refreshMenuBarNow(rehideProtection: store.settings.hideProtectionIcon)
    }

    @objc private func checkUpdatesAction() {
        checkUpdatesManually()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    // MARK: - Main Menu (Standard Cmd+W / Edit shortcuts for .accessory app)

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 CleanBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Preferences Window

    func openPreferences() {
        if let window = preferencesWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = PreferencesView(
            store: store,
            menuBarEngine: menuBarEngine,
            liveActivityEngine: liveActivityEngine,
            onCheckUpdate: { [weak self] in
                self?.checkUpdatesManually()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "CleanBar 设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        preferencesWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Update UI

    private func checkUpdatesManually() {
        updateManager.checkForUpdates(settings: store.settings, recordTimestamp: true) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .updateAvailable(let release):
                self.promptForUpdate(release: release)
            case .upToDate(let current, _):
                let alert = NSAlert()
                alert.messageText = "已是最新版本"
                alert.informativeText = "当前版本 CleanBar v\(current) 已是最新。"
                alert.addButton(withTitle: "好")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            case .error(let msg):
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "检查更新失败"
                alert.informativeText = msg
                alert.addButton(withTitle: "好")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    private func promptForUpdate(release: ReleaseInfo) {
        let alert = NSAlert()
        alert.messageText = "发现新版本 CleanBar v\(release.version)"
        alert.informativeText = release.notes.isEmpty
            ? "是否立即下载并安装更新？"
            : "\(release.notes)\n\n是否立即下载并安装更新？"
        alert.addButton(withTitle: "立即更新")
        alert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            updateManager.installUpdate(release: release) { errMsg in
                let errAlert = NSAlert()
                errAlert.alertStyle = .warning
                errAlert.messageText = "安装更新失败"
                errAlert.informativeText = errMsg
                errAlert.addButton(withTitle: "好")
                NSApp.activate(ignoringOtherApps: true)
                errAlert.runModal()
            }
        }
    }
}
