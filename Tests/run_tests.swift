import Foundation

@main
enum CleanBarTests {
    static func main() {
        testTrackedApplicationsCodec()
        testEventWatcherLogClassifier()
        testLiveActivityHelpers()
        testAppSettingsPersistence()
        testUpdateManagerParsingAndVersionCompare()
        print("All CleanBar self-tests passed!")
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func testTrackedApplicationsCodec() {
        let initial: [Any] = [
            ["bundle": ["_0": "com.example.foo"]],
            ["isAllowed": true, "location": ["bundle": ["_0": "com.example.foo"]]],
            ["bundle": ["_0": "com.apple.accessibility.AXVisualSupportAgent"]],
            ["isAllowed": false],
        ]

        let parsed = MenuBarControlEngine.parseTrackedEntries(initial)
        expect(parsed.count == 2, "should parse 2 tracked entries")
        expect(parsed[0].bundleID == "com.example.foo" && parsed[0].isAllowed == true, "foo should be allowed")
        expect(parsed[1].bundleID == "com.apple.accessibility.AXVisualSupportAgent" && parsed[1].isAllowed == false, "agent should be hidden")

        let noOp = MenuBarControlEngine.updatingTrackedEntries(initial, bundleID: "com.example.foo", allowed: true)
        expect(!noOp.changed, "unchanged flag should not mark changed")

        let hidFoo = MenuBarControlEngine.updatingTrackedEntries(initial, bundleID: "com.example.foo", allowed: false)
        expect(hidFoo.changed, "hiding foo should report changed")
        let parsedAfterHide = MenuBarControlEngine.parseTrackedEntries(hidFoo.entries)
        expect(parsedAfterHide.first(where: { $0.bundleID == "com.example.foo" })?.isAllowed == false, "foo should now be hidden")

        let inserted = MenuBarControlEngine.updatingTrackedEntries(hidFoo.entries, bundleID: "com.new.app", allowed: false)
        expect(inserted.changed, "inserting new bundle should report changed")
        let parsedAfterInsert = MenuBarControlEngine.parseTrackedEntries(inserted.entries)
        expect(parsedAfterInsert.count == 3, "should have 3 entries after insert")
        expect(parsedAfterInsert.first(where: { $0.bundleID == "com.new.app" })?.isAllowed == false, "new app should be hidden")

        let restored = MenuBarControlEngine.restoringAllEntries(inserted.entries)
        expect(restored.changed, "restoring all should report changed")
        let parsedAfterRestore = MenuBarControlEngine.parseTrackedEntries(restored.entries)
        expect(parsedAfterRestore.allSatisfy(\.isAllowed), "all entries should be allowed after restore")
    }

    static func testEventWatcherLogClassifier() {
        expect(
            MenuBarEventWatcher.classifyLogLine("Filtering the log data using \"Showing the menu extra\"") == .none,
            "ignore stream header"
        )
        expect(
            MenuBarEventWatcher.classifyLogLine("2026-12-19 23:30:01 Df AXVisualSupportAgent[1083:1] Showing the menu extra") == .indicatorAppeared,
            "detect AXVisualSupportAgent showing menu extra"
        )
        expect(
            MenuBarEventWatcher.classifyLogLine("2026-12-19 23:30:01 Df MenuBarAgent[512:1] Registered new scene: com.apple.accessibility.AXVisualSupportAgent") == .indicatorAppeared,
            "detect MenuBarAgent scene registration"
        )
        expect(
            MenuBarEventWatcher.classifyLogLine("2026-12-19 23:30:01 Df MenuBarAgent[512:1] Preferences: changed 'trackedApplications'") == .trackedPreferencesChanged,
            "detect trackedApplications preference change"
        )
        expect(
            MenuBarEventWatcher.classifyLogLine("2026-12-19 23:30:01 Df MenuBarAgent[512:1] liveActivity state: active") == .liveActivityActivated,
            "classify liveActivity activation separately from icon appearance"
        )
    }

    static func testLiveActivityHelpers() {
        expect(LiveActivityEngine.normalizeIdentityKey("bundle:com.foo.bar") == "com.foo.bar", "strip bundle prefix")
        expect(LiveActivityEngine.normalizeIdentityKey("path:/usr/local/bin/tool") == "/usr/local/bin/tool", "strip path prefix")
        expect(LiveActivityEngine.normalizeIdentityKey("com.plain.id") == "com.plain.id", "keep plain id")

        let added = LiveActivityEngine.updatedHiddenClients(["a", "b", "a"], ids: ["b", "c"], hidden: true)
        expect(added == ["a", "b", "c"], "dedupe and append new hidden ids")

        let removed = LiveActivityEngine.updatedHiddenClients(added, ids: ["b"], hidden: false)
        expect(removed == ["a", "c"], "remove specified hidden id")
    }

    static func testAppSettingsPersistence() {
        var s = AppSettings.defaultSettings
        s.hideProtectionIcon = false
        s.liveActivityMode = .selectedApps
        s.setEnforcedHidden(true, bundleID: "com.test.one")
        s.setEnforcedHidden(true, bundleID: "com.test.one")
        s.showMenuBarIcon = false

        let data = try! JSONEncoder().encode(s)
        let decoded = try! JSONDecoder().decode(AppSettings.self, from: data)
        expect(decoded == s, "AppSettings roundtrip should match")
        expect(decoded.enforcedHiddenBundleIDs == ["com.test.one"], "enforcedHiddenBundleIDs should be deduped")
    }

    static func testUpdateManagerParsingAndVersionCompare() {
        expect(UpdateManager.compareVersions("0.1.0", "0.1.1") == .orderedAscending, "0.1.0 < 0.1.1")
        expect(UpdateManager.compareVersions("v0.2.0", "0.2.0") == .orderedSame, "v0.2.0 == 0.2.0")
        expect(UpdateManager.compareVersions("1.0.0", "0.9.9") == .orderedDescending, "1.0.0 > 0.9.9")

        let json = """
        {"version":"0.2.0","tag":"v0.2.0","notes":"新增功能","zipUrl":"https://github.com/vancats/van-cleanbar/releases/download/v0.2.0/CleanBar.zip","sha256":"ABCDEF"}
        """.data(using: .utf8)!
        let info = UpdateManager.parseManifest(data: json)
        expect(info?.version == "0.2.0", "manifest version parsed")
        expect(info?.sha256 == "abcdef", "manifest sha256 lowercased")
        expect(UpdateManager.manifestURL(for: "vancats/van-cleanbar")?.absoluteString == "https://github.com/vancats/van-cleanbar/releases/latest/download/latest.json", "manifest URL matches")
    }
}
