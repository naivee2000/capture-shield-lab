import Testing
import AppKit
@testable import CaptureShieldLab

struct AudioSourceCatalogTests {
    private func app(_ id: String, _ name: String, _ pid: Int32, _ active: Bool = false) -> AudioSource {
        AudioSource(bundleID: id, name: name, pid: pid, outputActive: active)
    }
    @Test func priorityAndCapApplyOnlyToCapturableInstances() {
        let selected = app("other", "Recording", 1)
        let a = app("a", "Zulu", 2, true), b = app("b", "Bravo", 3, true)
        let later = app("later", "A favorite", 4), first = app("first", "Z favorite", 5)
        let teams = app("com.microsoft.teams2", "Teams", 6), zoom = app("us.zoom.xos", "Zoom", 7)
        let input = [zoom, a, selected, teams, b, later, a, first, app("none", "Unknown", 8)]
        let catalog = AudioSourceCatalog(input)
        #expect(catalog.apps.count == 8)
        #expect(catalog.shortlist(selected: selected, favorites: ["offline", "first", "later", "other"]) == [selected, first, later, b, a, teams])
        #expect(catalog.shortlist(selected: nil, favorites: []) == [b, a, teams, zoom])
        #expect(catalog.apps.count == 8)
    }
    @Test func silenceUnknownAppsAndAliasesRemainSearchable() {
        let browser = app("com.google.Chrome", "Google Chrome", 4)
        let lark = app("com.electron.lark", "Lark", 3)
        let custom = app("other", "电话 Service", 1)
        let fake = app("unknown", "Google Chrome", 2)
        let catalog = AudioSourceCatalog([fake, custom, lark, browser])
        #expect(catalog.shortlist(selected: nil, favorites: []) == [browser, lark])
        #expect(catalog.search("google meet") == [browser])
        #expect(catalog.search(" 飞书 ") == [lark])
        #expect(catalog.search("电话") == [custom])
        #expect(catalog.title(browser).contains("PID 4"))
        #expect(catalog.shortlist(selected: custom, favorites: ["other"]) == [custom, browser, lark])
        #expect(AudioSourceCatalog([custom]).shortlist(selected: nil, favorites: []).isEmpty)
    }
    @Test func helperNeedsMatchingLiveAncestorAndExecutableOwnership() {
        let browser = app("browser", "Browser", 7)
        let bundle = URL(fileURLWithPath: "/Apps/Browser.app")
        let helper = bundle.appendingPathComponent("Contents/Frameworks/Audio Helper")
        func owner(_ pid: Int32, _ parent: Int32, _ path: URL?) -> Int32? {
            AudioOutputActivity.ownerPID(for: pid, sources: [browser], executable: { _ in path },
                                         parent: { _ in parent }, root: { _ in bundle })
        }
        #expect(owner(7, 1, nil) == 7)
        #expect(owner(8, 7, helper) == 7)
        #expect(owner(8, 1, helper) == nil)
        #expect(owner(8, 7, URL(fileURLWithPath: "/Apps/Browser.app.backup/Contents/Helper")) == nil)
        #expect(owner(8, 7, nil) == nil)
    }
}

@MainActor struct AudioSourcePickerTests {
    @Test func lateReadCannotReopenDismissedPickerOrReplaceTarget() async throws {
        _ = NSApplication.shared
        let pane = SpeechPane()
        let original = AudioSource(bundleID: "original", name: "Original", pid: 1)
        pane.setSources([original], savedBundle: original.bundleID)
        pane.setSharingMode(.legacy); pane.showSourceSettings()
        var pending: CheckedContinuation<[AudioSource], Never>?
        pane.readSources = { await withCheckedContinuation { pending = $0 } }
        pane.requestPicker()
        for _ in 0..<50 where pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        let reply = try #require(pending)
        pane.closeChoices()
        reply.resume(returning: [])
        await Task.yield()
        #expect(pane.choices.isHidden && pane.selectedAudioSource == original)
    }
    @Test func normalMenuActionsAndStarAreIndependentOfRecordingTarget() throws {
        _ = NSApplication.shared
        let pane = SpeechPane()
        let selected = AudioSource(bundleID: "selected", name: "Current", pid: 1)
        let other = AudioSource(bundleID: "unlisted", name: "Custom 电话", pid: 2)
        pane.setSources([other, selected], savedBundle: selected.bundleID)
        pane.showSourceSettings()
        var picks = 0, saved: [String] = []
        pane.sourceAction = { picks += 1 }
        pane.persistFavorites = { saved = $0 }
        let menu = try #require(pane.source.menu)
        let all = menu.indexOfItem(withTitle: "All apps…")
        try #require(all >= 0)
        menu.performActionForItem(at: all)
        try #require(!pane.choices.isHidden && pane.choices.toggleFavorite != nil)
        let row = try #require(pane.catalog.apps.firstIndex(of: other))
        pane.choices.toggleFavorite?(row)
        #expect(saved == [other.bundleID] && pane.selectedAudioSource == selected && picks == 0)
        pane.choices.toggleFavorite?(row)
        #expect(saved.isEmpty && pane.selectedAudioSource == selected && picks == 0)
        pane.choices.choose?(row)
        #expect(picks == 1 && pane.selectedAudioSource == other)
    }
}
