import Foundation
import os

/// Streams unified logs from MenuBarAgent and AXVisualSupportAgent so CleanBar reacts
/// immediately whenever macOS re-registers the Protection Override fallback icon or Live Activity.
final class MenuBarEventWatcher {
    enum EventKind: Equatable {
        case indicatorAppeared
        case liveActivityActivated
        case trackedPreferencesChanged
        case none
    }

    private let onIndicatorEvent: @Sendable (EventKind) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let pendingPrefsWaiter = OSAllocatedUnfairLock<DispatchSemaphore?>(initialState: nil)

    private struct State {
        var shouldRun = false
        var process: Process?
    }

    private static let predicate = #"(process == "MenuBarAgent" AND ((category == "SystemItemMenuBarPreferences" AND eventMessage CONTAINS "trackedApplications") OR (category == "ProcessWorkspace" AND eventMessage CONTAINS "Registered new scene" AND eventMessage CONTAINS "AXVisualSupportAgent") OR (category == "liveActivities" AND eventMessage CONTAINS "active") OR (category == "scenes" AND eventMessage CONTAINS "clientDidConnectWith" AND eventMessage CONTAINS "AXVisualSupportAgent"))) OR (process == "AXVisualSupportAgent" AND eventMessage CONTAINS "Showing the menu extra")"#

    init(onIndicatorEvent: @escaping @Sendable (EventKind) -> Void) {
        self.onIndicatorEvent = onIndicatorEvent
    }

    static func classifyLogLine(_ line: String) -> EventKind {
        if line.isEmpty || line.hasPrefix("Filtering the log data") {
            return .none
        }
        if line.contains("MenuBarAgent[") && line.contains("trackedApplications") {
            return .trackedPreferencesChanged
        }
        if line.contains("Showing the menu extra") {
            return .indicatorAppeared
        }
        if line.contains("MenuBarAgent[") {
            if (line.contains("Registered new scene") || line.contains("clientDidConnectWith"))
                && line.contains("AXVisualSupportAgent") {
                return .indicatorAppeared
            }
            if line.contains(": active") {
                return .liveActivityActivated
            }
        }
        return .none
    }

    func armTrackedPrefsWaiter() -> DispatchSemaphore {
        let sem = DispatchSemaphore(value: 0)
        pendingPrefsWaiter.withLock { $0 = sem }
        return sem
    }

    func start() {
        let alreadyRunning = state.withLock { s -> Bool in
            s.shouldRun = true
            return s.process != nil
        }
        guard !alreadyRunning else { return }
        spawnProcess()
    }

    func stop() {
        let proc = state.withLock { s -> Process? in
            s.shouldRun = false
            let p = s.process
            s.process = nil
            return p
        }
        if let proc {
            (proc.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if proc.isRunning {
                proc.terminate()
            }
        }
    }

    private func spawnProcess() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream",
            "--style", "compact",
            "--level", "default",
            "--predicate", Self.predicate,
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        let buffer = OSAllocatedUnfairLock(initialState: Data())
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let lines = buffer.withLock { buf -> [String] in
                buf.append(data)
                var out: [String] = []
                while let nl = buf.firstIndex(of: 0x0A) {
                    out.append(String(decoding: buf[..<nl], as: UTF8.self))
                    buf.removeSubrange(...nl)
                }
                return out
            }
            guard let self else { return }
            for line in lines {
                let kind = Self.classifyLogLine(line)
                switch kind {
                case .trackedPreferencesChanged:
                    self.pendingPrefsWaiter.withLock { waiter in
                        waiter?.signal()
                        waiter = nil
                    }
                case .indicatorAppeared, .liveActivityActivated:
                    self.onIndicatorEvent(kind)
                case .none:
                    break
                }
            }
        }

        proc.terminationHandler = { [weak self] ended in
            pipe.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            let shouldRestart = self.state.withLock { s -> Bool in
                guard s.process === ended else { return false }
                s.process = nil
                return s.shouldRun
            }
            guard shouldRestart else { return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self else { return }
                let stillShouldRun = self.state.withLock { $0.shouldRun && $0.process == nil }
                if stillShouldRun {
                    self.spawnProcess()
                }
            }
        }

        do {
            try proc.run()
            state.withLock { $0.process = proc }
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
    }

    deinit {
        stop()
    }
}
