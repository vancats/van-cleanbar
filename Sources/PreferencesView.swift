import AppKit
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var store: AppSettingsStore
    let menuBarEngine: MenuBarControlEngine
    let liveActivityEngine: LiveActivityEngine
    let onCheckUpdate: () -> Void

    @State private var selectedTab: PrefTab = .menuBar
    @State private var fullDiskGranted = PermissionHelper.hasFullDiskAccess
    @State private var accessibilityGranted = PermissionHelper.isAccessibilityTrusted
    @State private var menuBarApps: [MenuBarAppItem] = []
    @State private var liveClients: [LiveActivityClient] = []
    @State private var searchText: String = ""
    @State private var isLoadingApps = false
    @State private var isLoadingClients = false
    @State private var errorMessage: String?

    enum PrefTab: String, CaseIterable, Identifiable {
        case menuBar
        case liveActivity
        case general

        var id: String { rawValue }

        var title: String {
            switch self {
            case .menuBar: return "顶部栏"
            case .liveActivity: return "实时活动"
            case .general: return "通用"
            }
        }

        var icon: String {
            switch self {
            case .menuBar: return "menubar.rectangle"
            case .liveActivity: return "capsule.portrait.inset.filled"
            case .general: return "gearshape"
            }
        }
    }

    private var filteredApps: [MenuBarAppItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return menuBarApps }
        return menuBarApps.filter {
            $0.displayName.localizedCaseInsensitiveContains(q)
                || $0.id.localizedCaseInsensitiveContains(q)
        }
    }

    private var hiddenCount: Int {
        menuBarApps.filter(\.isHidden).count
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                switch selectedTab {
                case .menuBar:
                    menuBarTab
                case .liveActivity:
                    liveActivityTab
                case .general:
                    generalTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 700, height: 520)
        .onAppear {
            refreshAll()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(PrefTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    selectedTab = tab
                    if tab == .menuBar {
                        refreshMenuBarApps()
                    } else if tab == .liveActivity {
                        refreshLiveClients()
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 13.5, weight: .medium))
                            .frame(width: 18)
                            .foregroundStyle(active ? .white : .secondary)
                        Text(tab.title)
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? .white : .primary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(active ? Color.accentColor : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Text("v\(UpdateManager.currentVersion)")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .frame(width: 136)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.025))
    }

    // MARK: - 顶部栏图标自由隐藏

    private var menuBarTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !fullDiskGranted {
                permissionCard
            } else if !accessibilityGranted {
                accessibilityHintBar
            }

            HStack {
                Toggle("自动隐藏系统保护覆盖图标", isOn: Binding(
                    get: { store.settings.hideProtectionIcon },
                    set: { newValue in
                        store.settings.hideProtectionIcon = newValue
                        menuBarEngine.setAppVisible(
                            !newValue,
                            bundleID: MenuBarControlEngine.protectionIndicatorBundleID,
                            restartMenuBar: !newValue
                        ) { result in
                            handleEngineResult(result, successText: newValue ? "已隐藏系统保护覆盖图标" : "已恢复系统保护覆盖图标")
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 13, weight: .medium))
                .disabled(!fullDiskGranted)

                Spacer()

                Button("刷新菜单栏") {
                    menuBarEngine.refreshMenuBarNow(rehideProtection: store.settings.hideProtectionIcon) {
                        store.statusMessage = "已刷新顶部菜单栏"
                        refreshMenuBarApps()
                    }
                }
                .controlSize(.small)

                Button("全部显示") {
                    store.settings.hideProtectionIcon = false
                    store.settings.enforcedHiddenBundleIDs = []
                    menuBarEngine.restoreAllVisible { result in
                        handleEngineResult(result, successText: "已恢复所有顶部栏图标显示")
                    }
                }
                .controlSize(.small)
                .disabled(!fullDiskGranted)
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("搜索顶部栏应用名称或 Bundle ID", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.primary.opacity(0.05))
                )

                Button("刷新") {
                    refreshMenuBarApps()
                }
                .controlSize(.small)
            }

            Group {
                if !fullDiskGranted {
                    emptyPlaceholder(
                        icon: "lock.shield",
                        text: "授予「完全磁盘访问权限」后，即可查看并自由隐藏顶部栏中的所有图标"
                    )
                } else if isLoadingApps && menuBarApps.isEmpty {
                    emptyPlaceholder(icon: "arrow.triangle.2.circlepath", text: "正在读取顶部栏应用列表…")
                } else if filteredApps.isEmpty {
                    emptyPlaceholder(icon: "tray", text: searchText.isEmpty ? "暂无可管理的顶部栏图标" : "未找到匹配的应用")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filteredApps) { item in
                                menuBarAppRow(item)
                                if item.id != filteredApps.last?.id {
                                    Divider().padding(.leading, 44)
                                }
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 9)
                            .fill(Color.primary.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else if let msg = store.statusMessage {
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("关闭右侧开关即可从顶部栏隐藏对应图标，随时可重新开启")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if fullDiskGranted {
                    Text("共 \(menuBarApps.count) 项 · 已隐藏 \(hiddenCount) 项")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(20)
    }

    private func menuBarAppRow(_ item: MenuBarAppItem) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: PermissionHelper.icon(for: item.bundlePath, isProtectionIndicator: item.isSystemProtectionIndicator))
                .resizable()
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(item.isAllowed ? .primary : .secondary)
                        .lineLimit(1)
                    if item.isSystemProtectionIndicator {
                        Text("系统")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                    }
                }
                Text(item.id)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer()

            Text(item.isAllowed ? "显示" : "已隐藏")
                .font(.system(size: 11.5))
                .foregroundStyle(item.isAllowed ? .secondary : Color.accentColor)

            Toggle("", isOn: Binding(
                get: { item.isAllowed },
                set: { visible in
                    toggleMenuBarItem(item, visible: visible)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("需要完全磁盘访问权限", systemImage: "exclamationmark.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Button("刷新") {
                    refreshAll()
                }
                .controlSize(.small)
            }
            HStack(spacing: 10) {
                Text("macOS 27.3 将顶部栏图标列表保存在受保护的 Control Center 目录中，授权后即可自由隐藏或恢复任意图标。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("打开系统设置") {
                    PermissionHelper.openFullDiskAccessSettings()
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(Color.orange.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
        )
    }

    private var accessibilityHintBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color.accentColor)
            Text("建议开启「辅助功能」权限，可精准检测保护覆盖图标是否残留并彻底避免误翻跳动")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("前往授权") {
                PermissionHelper.openAccessibilitySettings()
            }
            .controlSize(.small)
            Button("刷新") {
                refreshAll()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.2), lineWidth: 1))
    }

    // MARK: - 实时活动（保护覆盖蓝色胶囊）

    private var liveActivityTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("保护覆盖实时活动")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Button("刷新") {
                    refreshLiveClients()
                }
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: Binding(
                    get: { store.settings.liveActivityMode },
                    set: { newMode in
                        store.settings.liveActivityMode = newMode
                        liveActivityEngine.applyMode(newMode) { clients in
                            liveClients = clients
                            store.statusMessage = "已切换实时活动模式：\(newMode.title)"
                        }
                    }
                )) {
                    ForEach(LiveActivityMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(store.settings.liveActivityMode.descriptionText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            if !LiveActivityEngine.isSupportedOnThisMac {
                emptyPlaceholder(
                    icon: "info.circle",
                    text: "当前系统版本未检测到保护覆盖实时活动接口"
                )
            } else if isLoadingClients && liveClients.isEmpty {
                emptyPlaceholder(icon: "arrow.triangle.2.circlepath", text: "正在读取实时活动应用列表…")
            } else if liveClients.isEmpty {
                emptyPlaceholder(
                    icon: "checkmark.shield",
                    text: "当前暂无触发保护覆盖实时活动的应用，后续出现时将按上方模式自动处理"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(liveClients) { client in
                            HStack(spacing: 10) {
                                Image(nsImage: PermissionHelper.icon(for: client.bundlePath))
                                    .resizable()
                                    .frame(width: 22, height: 22)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(client.displayName)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    Text(client.id)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Text(client.isHidden ? "已隐藏" : "显示中")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(client.isHidden ? Color.accentColor : .secondary)

                                Toggle("", isOn: Binding(
                                    get: { !client.isHidden },
                                    set: { visible in
                                        if store.settings.liveActivityMode != .selectedApps {
                                            store.settings.liveActivityMode = .selectedApps
                                        }
                                        liveActivityEngine.setClientHidden(!visible, clientID: client.id) { updated in
                                            liveClients = updated
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)

                            if client.id != liveClients.last?.id {
                                Divider().padding(.leading, 44)
                            }
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))
            }
        }
        .padding(20)
    }

    // MARK: - 通用与更新

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("启动与菜单栏")
                    .font(.system(size: 13.5, weight: .semibold))

                Toggle("开机自动启动 CleanBar", isOn: $store.launchAtLogin)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 13))

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("在顶部菜单栏显示图标", isOn: $store.settings.showMenuBarIcon)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 13))
                    Text("关闭后可在「应用程序」中再次打开 CleanBar 唤出设置窗口")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("权限状态")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    Button("刷新") {
                        fullDiskGranted = PermissionHelper.hasFullDiskAccess
                        accessibilityGranted = PermissionHelper.isAccessibilityTrusted
                    }
                    .controlSize(.small)
                }

                HStack {
                    Label(
                        fullDiskGranted ? "完全磁盘访问权限：已授权" : "完全磁盘访问权限：未授权",
                        systemImage: fullDiskGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(fullDiskGranted ? .green : .orange)
                    Spacer()
                    if !fullDiskGranted {
                        Button("前往授权") {
                            PermissionHelper.openFullDiskAccessSettings()
                        }
                        .controlSize(.small)
                    }
                }

                HStack {
                    Label(
                        accessibilityGranted ? "辅助功能权限（防反弹校验）：已授权" : "辅助功能权限（可选，防反弹校验）：未授权",
                        systemImage: accessibilityGranted ? "checkmark.circle.fill" : "circle.dashed"
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(accessibilityGranted ? .green : .secondary)
                    Spacer()
                    if !accessibilityGranted {
                        Button("前往授权") {
                            PermissionHelper.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            VStack(alignment: .leading, spacing: 12) {
                Text("软件更新")
                    .font(.system(size: 13.5, weight: .semibold))

                Toggle("每小时自动检查一次更新", isOn: $store.settings.autoCheckUpdates)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 13))

                HStack {
                    Text("当前版本：v\(UpdateManager.currentVersion)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("立即检查更新") {
                        onCheckUpdate()
                    }
                    .controlSize(.small)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            Spacer()
        }
        .padding(20)
    }

    // MARK: - Helpers

    private func emptyPlaceholder(icon: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.07), lineWidth: 1))
    }

    private func refreshAll() {
        fullDiskGranted = PermissionHelper.hasFullDiskAccess
        accessibilityGranted = PermissionHelper.isAccessibilityTrusted
        refreshMenuBarApps()
        refreshLiveClients()
    }

    private func refreshMenuBarApps() {
        fullDiskGranted = PermissionHelper.hasFullDiskAccess
        guard fullDiskGranted else {
            menuBarApps = []
            return
        }
        isLoadingApps = true
        menuBarEngine.loadMenuBarApps { result in
            isLoadingApps = false
            switch result {
            case .success(let items):
                menuBarApps = items
                errorMessage = nil
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
    }

    private func refreshLiveClients() {
        isLoadingClients = true
        liveActivityEngine.loadClients { clients in
            isLoadingClients = false
            liveClients = clients
        }
    }

    private func toggleMenuBarItem(_ item: MenuBarAppItem, visible: Bool) {
        if item.isSystemProtectionIndicator {
            store.settings.hideProtectionIcon = !visible
        } else {
            store.settings.setEnforcedHidden(!visible, bundleID: item.id)
        }

        if let idx = menuBarApps.firstIndex(where: { $0.id == item.id }) {
            menuBarApps[idx].isAllowed = visible
        }

        let shouldRestart = !item.isSystemProtectionIndicator ? false : visible
        menuBarEngine.setAppVisible(visible, bundleID: item.id, restartMenuBar: shouldRestart) { result in
            handleEngineResult(result, successText: visible ? "已显示 \(item.displayName)" : "已隐藏 \(item.displayName)")
        }
    }

    private func handleEngineResult(_ result: Result<Void, Error>, successText: String) {
        switch result {
        case .success:
            errorMessage = nil
            store.statusMessage = successText
            refreshMenuBarApps()
        case .failure(let err):
            errorMessage = err.localizedDescription
            refreshMenuBarApps()
        }
    }
}
