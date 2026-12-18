import AppKit
import Darwin
import Foundation
import notify

final class LiveActivityEngine {
    private static let universalAccessDomain = "com.apple.universalaccess"
    private static let hiddenClientsKey = "APIUsageLiveActivityHiddenClients"
    private static let hiddenClientsChangedNotification = "com.apple.accessibility.api-usage.live-activity-hidden-clients.changed"

    private typealias GetHiddenFn = @convention(c) (CFString) -> Bool
    private typealias SetHiddenFn = @convention(c) (CFString, Bool) -> Bool

    private let workQueue = DispatchQueue(label: "me.vancats.cleanbar.liveactivity", qos: .utility)

    private static let libHandle: UnsafeMutableRawPointer? = {
        dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY)
    }()

    private static let getHiddenFn: GetHiddenFn? = {
        guard let h = libHandle,
              let sym = dlsym(h, "_AXAPIUsageLiveActivityHiddenForClient") else { return nil }
        return unsafeBitCast(sym, to: GetHiddenFn.self)
    }()

    private static let setHiddenFn: SetHiddenFn? = {
        guard let h = libHandle,
              let sym = dlsym(h, "_AXAPIUsageSetLiveActivityHiddenForClient") else { return nil }
        return unsafeBitCast(sym, to: SetHiddenFn.self)
    }()

    static var isSupportedOnThisMac: Bool {
        getHiddenFn != nil && setHiddenFn != nil
    }

    // MARK: - Pure Helpers (unit-testable)

    static func normalizeIdentityKey(_ key: String) -> String {
        if key.hasPrefix("bundle:") {
            return String(key.dropFirst("bundle:".count))
        }
        if key.hasPrefix("path:") {
            return String(key.dropFirst("path:".count))
        }
        return key
    }

    static func updatedHiddenClients(_ current: [String], ids: [String], hidden: Bool) -> [String] {
        var seen = Set<String>()
        let deduped = current.filter { seen.insert($0).inserted }
        if hidden {
            return deduped + ids.filter { seen.insert($0).inserted }
        }
        let removing = Set(ids)
        return deduped.filter { !removing.contains($0) }
    }

    // MARK: - Persisted Domain Access

    private static func runDefaults(_ arguments: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }

    private static func persistedDomain() -> [String: Any]? {
        guard let data = runDefaults(["export", universalAccessDomain, "-"]) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func readDetectedClientsSync() -> [LiveActivityClient] {
        let saved = persistedDomain()
        let stateData = saved?["DisplayInUseState"] as? Data
        let hiddenIDs = (saved?[hiddenClientsKey] as? [String]) ?? []
        let hiddenSet = Set(hiddenIDs)

        var clientsByID: [String: (name: String, path: String?)] = [:]

        if let stateData,
           let plist = try? PropertyListSerialization.propertyList(from: stateData, options: [], format: nil) as? [String: Any],
           let entries = plist["clients"] as? [[String: Any]] {
            for entry in entries {
                guard let clientDict = entry["client"] as? [String: Any],
                      let identityKey = clientDict["identityKey"] as? String else {
                    continue
                }
                let clientID = normalizeIdentityKey(identityKey)
                let fallbackPath = clientDict["bundlePath"] as? String
                let resolved = PermissionHelper.resolveAppInfo(bundleID: clientID, fallbackPath: fallbackPath)
                let displayName = (clientDict["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? resolved.name
                clientsByID[clientID] = (displayName, fallbackPath ?? resolved.path)
            }
        }

        for id in hiddenIDs where clientsByID[id] == nil {
            let resolved = PermissionHelper.resolveAppInfo(bundleID: id)
            clientsByID[id] = (resolved.name, resolved.path)
        }

        return clientsByID.map { id, info in
            LiveActivityClient(
                id: id,
                displayName: info.name,
                isHidden: hiddenSet.contains(id) || (getHiddenFn?(id as CFString) ?? false),
                bundlePath: info.path
            )
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private static func persistHiddenClients(_ ids: [String], hidden: Bool) {
        guard !ids.isEmpty else { return }
        if let setFn = setHiddenFn {
            for id in ids {
                _ = setFn(id as CFString, hidden)
            }
        }

        // Write via `defaults` + Darwin notify so cfprefsd flushes to disk reliably on macOS 27.3
        guard let saved = persistedDomain() else { return }
        let current = (saved[hiddenClientsKey] as? [String]) ?? []
        let next = updatedHiddenClients(current, ids: ids, hidden: hidden)
        guard next != current else { return }

        if next.isEmpty {
            _ = runDefaults(["write", universalAccessDomain, hiddenClientsKey, "-array"])
        } else {
            _ = runDefaults(["write", universalAccessDomain, hiddenClientsKey, "-array"] + next)
        }
        _ = notify_post(hiddenClientsChangedNotification)
    }

    // MARK: - Public API

    func loadClients(completion: @escaping @MainActor ([LiveActivityClient]) -> Void) {
        workQueue.async {
            let clients = Self.readDetectedClientsSync()
            DispatchQueue.main.async {
                completion(clients)
            }
        }
    }

    func applyMode(_ mode: LiveActivityMode, completion: (@MainActor ([LiveActivityClient]) -> Void)? = nil) {
        workQueue.async {
            let clients = Self.readDetectedClientsSync()
            switch mode {
            case .allApps:
                var allIDs = clients.map(\.id)
                if let selfID = Bundle.main.bundleIdentifier, !allIDs.contains(selfID) {
                    allIDs.append(selfID)
                }
                Self.persistHiddenClients(allIDs, hidden: true)
            case .shown:
                Self.persistHiddenClients(clients.map(\.id), hidden: false)
            case .selectedApps:
                break
            }
            let refreshed = Self.readDetectedClientsSync()
            if let completion {
                DispatchQueue.main.async {
                    completion(refreshed)
                }
            }
        }
    }

    func setClientHidden(
        _ hidden: Bool,
        clientID: String,
        completion: @escaping @MainActor ([LiveActivityClient]) -> Void
    ) {
        workQueue.async {
            Self.persistHiddenClients([clientID], hidden: hidden)
            let refreshed = Self.readDetectedClientsSync()
            DispatchQueue.main.async {
                completion(refreshed)
            }
        }
    }
}
