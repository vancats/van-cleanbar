import AppKit
import CryptoKit
import Foundation

struct ReleaseInfo: Sendable {
    let version: String
    let tagName: String
    let notes: String
    let zipURL: URL
    let sha256: String
}

enum UpdateCheckOutcome: Sendable {
    case updateAvailable(ReleaseInfo)
    case upToDate(current: String, latest: String)
    case error(String)
}

final class UpdateManager {
    private static let lastCheckKey = "CleanBar.lastUpdateCheckTimestamp"
    private static let checkInterval: TimeInterval = 60 * 60
    private static let expectedBundleID = "me.vancats.cleanbar"
    private static let appBundleName = "CleanBar.app"

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg)
    }()

    private var schedulerTimer: Timer?
    private var isChecking = false
    private var isInstalling = false

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
    }

    static func manifestURL(for repo: String) -> URL? {
        let trimmed = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("/") else { return nil }
        return URL(string: "https://github.com/\(trimmed)/releases/latest/download/latest.json")
    }

    static func parseManifest(data: Data) -> ReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawVersion = json["version"] as? String,
              let zipStr = json["zipUrl"] as? String,
              let zipURL = URL(string: zipStr) else {
            return nil
        }
        let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        guard !version.isEmpty else { return nil }
        let tag = (json["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "v\(version)"
        let notes = (json["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sha256 = (json["sha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return ReleaseInfo(version: version, tagName: tag, notes: notes, zipURL: zipURL, sha256: sha256)
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ v: String) -> [Int] {
            let clean = v.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
            return clean.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va < vb { return .orderedAscending }
            if va > vb { return .orderedDescending }
        }
        return .orderedSame
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func startHourlySchedule(
        settingsProvider: @escaping () -> AppSettings,
        onUpdateFound: @escaping (ReleaseInfo) -> Void
    ) {
        schedulerTimer?.invalidate()

        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.runScheduledCheckIfDue(settingsProvider: settingsProvider, onUpdateFound: onUpdateFound)
        }

        schedulerTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            self?.runScheduledCheckIfDue(settingsProvider: settingsProvider, onUpdateFound: onUpdateFound)
        }
    }

    private func runScheduledCheckIfDue(
        settingsProvider: () -> AppSettings,
        onUpdateFound: @escaping (ReleaseInfo) -> Void
    ) {
        let cfg = settingsProvider()
        guard cfg.autoCheckUpdates else { return }

        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        let now = Date().timeIntervalSince1970
        guard now - last >= Self.checkInterval else { return }

        checkForUpdates(settings: cfg, recordTimestamp: true) { outcome in
            if case .updateAvailable(let release) = outcome {
                onUpdateFound(release)
            }
        }
    }

    func checkForUpdates(
        settings: AppSettings,
        recordTimestamp: Bool = true,
        completion: @escaping (UpdateCheckOutcome) -> Void
    ) {
        guard !isChecking else { return }

        guard let url = Self.manifestURL(for: settings.updateRepo) else {
            DispatchQueue.main.async { completion(.error("更新源地址无效")) }
            return
        }

        isChecking = true
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("CleanBar/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: req) { [weak self] data, response, error in
            defer { self?.isChecking = false }

            if let error {
                DispatchQueue.main.async { completion(.error("网络请求失败：\(error.localizedDescription)")) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data else {
                DispatchQueue.main.async { completion(.error("空响应 (HTTP \(status))")) }
                return
            }
            if status == 404 {
                DispatchQueue.main.async { completion(.error("未找到最新版本清单 (HTTP 404)")) }
                return
            }
            guard status == 200, let info = Self.parseManifest(data: data) else {
                DispatchQueue.main.async { completion(.error("解析更新清单失败 (HTTP \(status))")) }
                return
            }

            if recordTimestamp {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            }

            let localVer = Self.currentVersion
            if Self.compareVersions(localVer, info.version) == .orderedAscending {
                DispatchQueue.main.async { completion(.updateAvailable(info)) }
            } else {
                DispatchQueue.main.async { completion(.upToDate(current: localVer, latest: info.version)) }
            }
        }.resume()
    }

    func installUpdate(release: ReleaseInfo, onError: @escaping (String) -> Void) {
        guard !isInstalling else { return }
        isInstalling = true

        downloadAndVerifyAsset(release: release) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let err):
                self.isInstalling = false
                DispatchQueue.main.async { onError(err.localizedDescription) }
            case .success(let zipURL):
                let stageDir = zipURL.deletingLastPathComponent()
                let extractDir = stageDir.appendingPathComponent("extracted")
                do {
                    try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
                    try self.runProcess("/usr/bin/ditto", ["-xk", zipURL.path, extractDir.path])

                    let newAppURL = extractDir.appendingPathComponent(Self.appBundleName)
                    guard FileManager.default.fileExists(atPath: newAppURL.path) else {
                        throw NSError(domain: "CleanBarUpdate", code: 3, userInfo: [
                            NSLocalizedDescriptionKey: "压缩包中未找到 \(Self.appBundleName)"
                        ])
                    }

                    try self.runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", newAppURL.path])
                    let newBundle = Bundle(url: newAppURL)
                    guard newBundle?.bundleIdentifier == Self.expectedBundleID else {
                        throw NSError(domain: "CleanBarUpdate", code: 4, userInfo: [
                            NSLocalizedDescriptionKey: "安装包 Bundle ID 不匹配，已中止更新"
                        ])
                    }

                    let targetPath = Bundle.main.bundlePath.hasSuffix(".app")
                        ? Bundle.main.bundlePath
                        : "/Applications/\(Self.appBundleName)"
                    try self.launchReplacementScript(
                        newAppPath: newAppURL.path,
                        targetAppPath: targetPath,
                        stageDir: stageDir.path
                    )

                    DispatchQueue.main.async {
                        NSApp.terminate(nil)
                    }
                } catch {
                    self.isInstalling = false
                    try? FileManager.default.removeItem(at: stageDir)
                    DispatchQueue.main.async { onError(error.localizedDescription) }
                }
            }
        }
    }

    private func downloadAndVerifyAsset(
        release: ReleaseInfo,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let stageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CleanBarUpdate-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        } catch {
            completion(.failure(error))
            return
        }

        let zipDest = stageDir.appendingPathComponent("CleanBar.zip")
        downloadFile(release.zipURL, to: zipDest) { zipRes in
            switch zipRes {
            case .failure(let err):
                try? FileManager.default.removeItem(at: stageDir)
                completion(.failure(err))
            case .success:
                guard !release.sha256.isEmpty else {
                    completion(.success(zipDest))
                    return
                }
                do {
                    let actual = try Self.sha256Hex(of: zipDest).lowercased()
                    guard actual == release.sha256 else {
                        try? FileManager.default.removeItem(at: stageDir)
                        completion(.failure(NSError(domain: "CleanBarUpdate", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "安装包 SHA256 校验失败，已中止更新"
                        ])))
                        return
                    }
                    completion(.success(zipDest))
                } catch {
                    try? FileManager.default.removeItem(at: stageDir)
                    completion(.failure(error))
                }
            }
        }
    }

    private func downloadFile(_ url: URL, to destination: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("CleanBar/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        session.downloadTask(with: req) { tempURL, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let tempURL else {
                completion(.failure(NSError(domain: "CleanBarUpdate", code: status, userInfo: [
                    NSLocalizedDescriptionKey: "下载更新资源失败 (HTTP \(status))"
                ])))
                return
            }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tempURL, to: destination)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    private func runProcess(_ executable: String, _ arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "CleanBarUpdate", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "\(URL(fileURLWithPath: executable).lastPathComponent) 执行失败：\(errText.trimmingCharacters(in: .whitespacesAndNewlines))"
            ])
        }
    }

    private func launchReplacementScript(newAppPath: String, targetAppPath: String, stageDir: String) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanbar-apply-\(UUID().uuidString).sh")
        let pid = ProcessInfo.processInfo.processIdentifier
        let backupPath = "\(stageDir)/CleanBar.old.app"
        let plistPath = LaunchAtLoginStore.plistURL.path
        let label = LaunchAtLoginStore.label

        let script = """
        #!/bin/bash
        set -euo pipefail
        PID=\(pid)
        NEW_APP="\(newAppPath)"
        TARGET_APP="\(targetAppPath)"
        BACKUP_APP="\(backupPath)"
        STAGE_DIR="\(stageDir)"
        PLIST="\(plistPath)"
        UID_NUM="$(id -u)"

        for _ in $(seq 1 50); do
          if ! kill -0 "$PID" 2>/dev/null; then break; fi
          sleep 0.1
        done

        if [ -e "$TARGET_APP" ]; then
          mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if ! mv "$NEW_APP" "$TARGET_APP"; then
          [ -e "$BACKUP_APP" ] && mv "$BACKUP_APP" "$TARGET_APP"
          exit 1
        fi

        xattr -cr "$TARGET_APP" 2>/dev/null || true
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" 2>/dev/null || true

        if [ -f "$PLIST" ]; then
          launchctl bootout "gui/$UID_NUM/\(label)" 2>/dev/null || true
          sleep 1
          launchctl bootstrap "gui/$UID_NUM" "$PLIST" 2>/dev/null || open "$TARGET_APP"
        else
          open "$TARGET_APP"
        fi

        rm -rf "$STAGE_DIR" "$0"
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", "nohup \"\(scriptURL.path)\" >/dev/null 2>&1 &"]
        try proc.run()
    }
}
