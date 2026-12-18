import AppKit
import ApplicationServices
import Foundation

enum MenuBarControlError: LocalizedError {
    case fullDiskAccessRequired
    case malformedPreferences
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .fullDiskAccessRequired:
            return "需要「完全磁盘访问权限」以读取和修改顶部栏配置"
        case .malformedPreferences:
            return "无法解析系统 Control Center 菜单栏配置格式"
        case .writeFailed(let detail):
            return "写入顶部栏配置失败：\(detail)"
        }
    }
}

final class MenuBarControlEngine {
    static let protectionIndicatorBundleID = "com.apple.accessibility.AXVisualSupportAgent"
    static let statusItemVisibleKey = "NSStatusItem VisibleCC Item-0"

    private let workQueue = DispatchQueue(label: "me.vancats.cleanbar.menubar", qos: .userInitiated)
    private var lastRestartAt: Date = .distantPast

    // MARK: - Pure TrackedApplications Codec (unit-testable)

    static func bundleID(fromKey key: Any) -> String? {
        guard let dict = key as? [String: Any],
              let bundle = dict["bundle"] as? [String: Any],
              let id = bundle["_0"] as? String,
              !id.isEmpty else {
            return nil
        }
        return id
    }

    static func entryIndex(in entries: [Any], bundleID target: String) -> Int? {
        stride(from: 0, to: entries.count - 1, by: 2).first { idx in
            bundleID(fromKey: entries[idx]) == target
        }
    }

    static func parseTrackedEntries(_ entries: [Any]) -> [(bundleID: String, isAllowed: Bool)] {
        guard entries.count.isMultiple(of: 2) else { return [] }
        var result: [(String, Bool)] = []
        var seen = Set<String>()
        for idx in stride(from: 0, to: entries.count, by: 2) {
            guard let id = bundleID(fromKey: entries[idx]),
                  let value = entries[idx + 1] as? [String: Any],
                  seen.insert(id).inserted else {
                continue
            }
            let allowed = (value["isAllowed"] as? Bool) ?? true
            result.append((id, allowed))
        }
        return result
    }

    static func updatingTrackedEntries(
        _ entries: [Any],
        bundleID target: String,
        allowed: Bool
    ) -> (entries: [Any], changed: Bool) {
        var updated = entries
        if let idx = entryIndex(in: updated, bundleID: target) {
            guard var value = updated[idx + 1] as? [String: Any] else {
                return (updated, false)
            }
            let current = (value["isAllowed"] as? Bool) ?? true
            if current == allowed {
                return (updated, false)
            }
            value["isAllowed"] = allowed
            updated[idx + 1] = value
            return (updated, true)
        } else {
            let key: [String: Any] = ["bundle": ["_0": target]]
            let value: [String: Any] = [
                "isAllowed": allowed,
                "location": key,
                "menuItemLocations": [key],
            ]
            updated.insert(contentsOf: [key, value], at: 0)
            return (updated, true)
        }
    }

    static func restoringAllEntries(_ entries: [Any]) -> (entries: [Any], changed: Bool) {
        guard entries.count.isMultiple(of: 2) else { return (entries, false) }
        var updated = entries
        var changed = false
        for idx in stride(from: 0, to: updated.count, by: 2) {
            if var value = updated[idx + 1] as? [String: Any],
               (value["isAllowed"] as? Bool) == false {
                value["isAllowed"] = true
                updated[idx + 1] = value
                changed = true
            }
        }
        return (updated, changed)
    }

    // MARK: - Control Center Preference I/O

    private func readTrackedArray() throws -> [Any] {
        guard PermissionHelper.hasFullDiskAccess else {
            throw MenuBarControlError.fullDiskAccessRequired
        }
        let domain = PermissionHelper.controlCenterDomainPath as CFString
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw MenuBarControlError.fullDiskAccessRequired
        }
        guard let raw = CFPreferencesCopyValue(
            "trackedApplications" as CFString,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            guard let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
                  CFArrayGetCount(keys) > 0 else {
                throw MenuBarControlError.fullDiskAccessRequired
            }
            return []
        }
        guard let data = raw as? Data,
              let entries = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [Any],
              entries.count.isMultiple(of: 2) else {
            throw MenuBarControlError.malformedPreferences
        }
        return entries
    }

    private func writeTrackedArray(_ entries: [Any]) throws {
        let domain = PermissionHelper.controlCenterDomainPath as CFString
        guard let data = try? PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0) else {
            throw MenuBarControlError.writeFailed("序列化失败")
        }
        CFPreferencesSetValue(
            "trackedApplications" as CFString,
            data as CFPropertyList,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw MenuBarControlError.writeFailed("同步 Control Center 配置失败")
        }
    }

    private func writeProtectionVisibility(_ visible: Bool) {
        let domain = Self.protectionIndicatorBundleID as CFString
        let key = Self.statusItemVisibleKey as CFString
        let val: CFPropertyList? = visible ? nil : (false as CFBoolean)
        for host in [kCFPreferencesCurrentHost, kCFPreferencesAnyHost] {
            CFPreferencesSetValue(key, val, domain, kCFPreferencesCurrentUser, host)
            CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, host)
        }
    }

    // MARK: - Public Operations

    func loadMenuBarApps(completion: @escaping @MainActor (Result<[MenuBarAppItem], Error>) -> Void) {
        workQueue.async {
            do {
                let entries = try self.readTrackedArray()
                let parsed = Self.parseTrackedEntries(entries)
                let ownBundleID = Bundle.main.bundleIdentifier ?? "me.vancats.cleanbar"

                var items: [MenuBarAppItem] = []
                var seen = Set<String>()

                for (bid, allowed) in parsed where bid != ownBundleID {
                    seen.insert(bid)
                    let info = PermissionHelper.resolveAppInfo(bundleID: bid)
                    items.append(
                        MenuBarAppItem(
                            id: bid,
                            displayName: info.name,
                            isAllowed: allowed,
                            bundlePath: info.path,
                            isSystemProtectionIndicator: bid == Self.protectionIndicatorBundleID
                        )
                    )
                }

                // Always expose the macOS 27.3 protection indicator so user can toggle it before it even triggers
                if !seen.contains(Self.protectionIndicatorBundleID) {
                    items.append(
                        MenuBarAppItem(
                            id: Self.protectionIndicatorBundleID,
                            displayName: "系统保护覆盖图标",
                            isAllowed: true,
                            bundlePath: nil,
                            isSystemProtectionIndicator: true
                        )
                    )
                }

                items.sort { lhs, rhs in
                    if lhs.isSystemProtectionIndicator != rhs.isSystemProtectionIndicator {
                        return lhs.isSystemProtectionIndicator
                    }
                    if lhs.isHidden != rhs.isHidden {
                        return lhs.isHidden
                    }
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                }

                DispatchQueue.main.async {
                    completion(.success(items))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func setAppVisible(
        _ visible: Bool,
        bundleID: String,
        restartMenuBar: Bool = true,
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) {
        workQueue.async {
            do {
                let entries = try self.readTrackedArray()
                if bundleID == Self.protectionIndicatorBundleID {
                    self.writeProtectionVisibility(visible)
                }
                let result = Self.updatingTrackedEntries(entries, bundleID: bundleID, allowed: visible)
                if result.changed {
                    try self.writeTrackedArray(result.entries)
                } else if !visible && bundleID == Self.protectionIndicatorBundleID {
                    // Live allowed -> disallowed flip helps MenuBarAgent drop an already-shown indicator
                    let flippedOn = Self.updatingTrackedEntries(entries, bundleID: bundleID, allowed: true)
                    try self.writeTrackedArray(flippedOn.entries)
                    Thread.sleep(forTimeInterval: 0.35)
                    let flippedOff = Self.updatingTrackedEntries(flippedOn.entries, bundleID: bundleID, allowed: false)
                    try self.writeTrackedArray(flippedOff.entries)
                }
                if restartMenuBar {
                    self.restartMenuBarAgent(throttled: false)
                }
                DispatchQueue.main.async {
                    completion(.success(()))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func enforceRules(
        hideProtectionIcon: Bool,
        enforcedHiddenBundleIDs: [String],
        allowRestart: Bool,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        workQueue.async {
            guard PermissionHelper.hasFullDiskAccess,
                  var entries = try? self.readTrackedArray() else {
                if let completion {
                    DispatchQueue.main.async { completion(false) }
                }
                return
            }

            var targets = Set(enforcedHiddenBundleIDs)
            if hideProtectionIcon {
                targets.insert(Self.protectionIndicatorBundleID)
                self.writeProtectionVisibility(false)
            }

            var anyChanged = false
            for bid in targets {
                let res = Self.updatingTrackedEntries(entries, bundleID: bid, allowed: false)
                entries = res.entries
                if res.changed { anyChanged = true }
            }

            if anyChanged {
                try? self.writeTrackedArray(entries)
                if allowRestart {
                    self.restartMenuBarAgent(throttled: true)
                }
            }

            if let completion {
                DispatchQueue.main.async { completion(anyChanged) }
            }
        }
    }

    func restoreAllVisible(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        workQueue.async {
            do {
                let entries = try self.readTrackedArray()
                self.writeProtectionVisibility(true)
                let res = Self.restoringAllEntries(entries)
                if res.changed {
                    try self.writeTrackedArray(res.entries)
                }
                self.restartMenuBarAgent(throttled: false)
                DispatchQueue.main.async {
                    completion(.success(()))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func refreshMenuBarNow(completion: (@MainActor () -> Void)? = nil) {
        workQueue.async {
            self.restartMenuBarAgent(throttled: false)
            if let completion {
                DispatchQueue.main.async { completion() }
            }
        }
    }

    private func restartMenuBarAgent(throttled: Bool) {
        let now = Date()
        if throttled && now.timeIntervalSince(lastRestartAt) < 12 {
            return
        }
        lastRestartAt = now
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["MenuBarAgent"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }
}
