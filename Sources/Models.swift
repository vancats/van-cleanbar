import AppKit
import ApplicationServices
import Foundation
import UniformTypeIdentifiers

enum LiveActivityMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case allApps
    case selectedApps
    case shown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allApps: return "全部隐藏"
        case .selectedApps: return "指定应用"
        case .shown: return "全部显示"
        }
    }

    var descriptionText: String {
        switch self {
        case .allApps: return "自动隐藏所有应用的保护覆盖蓝色胶囊"
        case .selectedApps: return "仅隐藏下方列表中关闭开关的应用"
        case .shown: return "保持系统默认显示，不隐藏实时活动"
        }
    }
}

struct MenuBarAppItem: Identifiable, Hashable, Sendable {
    let id: String // bundleID
    let displayName: String
    var isAllowed: Bool
    let bundlePath: String?
    let isSystemProtectionIndicator: Bool

    var isHidden: Bool { !isAllowed }
}

struct LiveActivityClient: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    var isHidden: Bool
    let bundlePath: String?
}

enum PermissionHelper {
    static var controlCenterPrefsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences")
    }

    static var controlCenterPlistURL: URL {
        controlCenterPrefsDir.appendingPathComponent("group.com.apple.controlcenter.plist")
    }

    static var controlCenterDomainPath: String {
        controlCenterPrefsDir.appendingPathComponent("group.com.apple.controlcenter").path
    }

    static var hasFullDiskAccess: Bool {
        if FileManager.default.isReadableFile(atPath: controlCenterPlistURL.path) {
            return true
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: controlCenterPrefsDir.path)) != nil
    }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openAccessibilitySettings() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func resolveAppInfo(bundleID: String, fallbackPath: String? = nil) -> (name: String, path: String?) {
        if bundleID == MenuBarControlEngine.protectionIndicatorBundleID {
            return ("系统保护覆盖图标", nil)
        }

        if let path = fallbackPath, FileManager.default.fileExists(atPath: path) {
            let bundle = Bundle(path: path)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return (name, path)
        }

        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let bundle = Bundle(url: appURL)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? appURL.deletingPathExtension().lastPathComponent
            return (name, appURL.path)
        }

        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            let path = running.bundleURL?.path
            let name = running.localizedName ?? friendlyName(from: bundleID)
            return (name, path)
        }

        return (friendlyName(from: bundleID), nil)
    }

    static func friendlyName(from identifier: String) -> String {
        if identifier.hasPrefix("/") {
            return URL(fileURLWithPath: identifier).deletingPathExtension().lastPathComponent
        }
        let parts = identifier.split(separator: ".")
        if let last = parts.last, !last.isEmpty {
            return String(last)
        }
        return identifier
    }

    static func icon(for bundlePath: String?, isProtectionIndicator: Bool = false) -> NSImage {
        if isProtectionIndicator {
            let img = NSImage(systemSymbolName: "eye.slash.circle.fill", accessibilityDescription: nil)
                ?? NSWorkspace.shared.icon(for: .application)
            img.size = NSSize(width: 24, height: 24)
            return img
        }
        if let bundlePath, FileManager.default.fileExists(atPath: bundlePath) {
            let img = NSWorkspace.shared.icon(forFile: bundlePath)
            img.size = NSSize(width: 24, height: 24)
            return img
        }
        let img = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            ?? NSWorkspace.shared.icon(for: .application)
        img.size = NSSize(width: 24, height: 24)
        return img
    }
}
