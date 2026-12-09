import AppKit

/// Opt-in, metadata-only output for candidate ownership investigations. No titles/text.
@MainActor final class WindowDiagnostics {
    private(set) static weak var activeTest: WindowDiagnostics?
    private var timer: Timer?
    private var previous = ""
    private var metadataURL: URL?
    private var ownedWindows: () -> [NSWindow] = { [] }
    private var transitions: [[String: Any]] = []
    private var imageKeys: [[String: Any]] = []
    private var menuTrackingStarts = 0
    @objc private func menuStarted(_ notification: Notification) { menuTrackingStarts += 1 }
    func noteImageKey(_ event: NSEvent, phase: String, action: String, marked: Bool, modal: Bool, preview: Bool) {
        guard metadataURL != nil else { return }
        imageKeys.append(["type":event.type.rawValue,"hardwareKey":event.keyCode,"flags":event.modifierFlags.rawValue,
            "phase":phase,"action":action,"marked":marked,"modal":modal,"preview":preview])
        if imageKeys.count > 12 { imageKeys.removeFirst(imageKeys.count - 12) }
    }
    func noteTransition(_ stage: String, mode: String, windows: [NSWindow]) {
        guard metadataURL != nil else { return }
        transitions.append(["stage": stage, "mode": mode, "policy": NSApp.activationPolicy().rawValue,
            "windows": windows.map { ["id": $0.windowNumber, "class": NSStringFromClass(type(of: $0)), "identifier": $0.identifier?.rawValue ?? "none", "sharing": $0.sharingType.rawValue,
                "visible": $0.isVisible, "tabbedIDs": $0.tabbedWindows?.map(\.windowNumber) ?? []] as [String: Any] }])
        if transitions.count > 20 { transitions.removeFirst(transitions.count - 20) }
    }
    func startIfRequested(preview: Bool = false, ownedWindows: @escaping () -> [NSWindow] = { [] }) {
        if preview, Bundle.main.bundleIdentifier?.hasPrefix("dev.naivee2000.captureshield.uitest.") == true,
           let path = ProcessInfo.processInfo.environment["CAPTURESHIELD_UI_METADATA"], path.hasPrefix("/") {
            metadataURL = URL(fileURLWithPath: path)
            Self.activeTest = self
            NotificationCenter.default.addObserver(self, selector: #selector(menuStarted(_:)),
                                                   name: NSMenu.didBeginTrackingNotification, object: nil)
        }
        guard metadataURL != nil || ProcessInfo.processInfo.environment["CAPTURESHIELD_WINDOW_DIAGNOSTICS"] == "1" else { return }
        self.ownedWindows = ownedWindows
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.record() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func record() {
        var all = NSApp.windows
        for window in ownedWindows() where !all.contains(window) { all.append(window) }
        let windows: [[String: Any]] = all.map { window in
            let chat = window.delegate as? ChatWindow
            var row: [String: Any] = ["windowID": window.windowNumber, "class": NSStringFromClass(type(of: window)),
             "onActiveSpace": window.isOnActiveSpace, "key": window.isKeyWindow, "nonactivating": window.styleMask.contains(.nonactivatingPanel),
             "spaces": window.collectionBehavior.rawValue, "visible": window.isVisible, "sharing": window.sharingType.rawValue,
             "level": window.level.rawValue, "frame": NSStringFromRect(window.frame),
             "identifier": chat.map { $0.isMain ? "chat-window" : "chat-popup" } ?? "system-panel",
             "sheet": window.sheetParent != nil,
             "alpha": window.alphaValue, "backgroundAlpha": window.backgroundColor.alphaComponent,
             "x": window.frame.minX, "y": window.frame.minY,
             "width": window.frame.width, "height": window.frame.height,
             "minimumWidth": window.minSize.width, "minimumHeight": window.minSize.height,
             "miniaturized": window.isMiniaturized]
            row["nativeResizable"] = window.styleMask.contains(.resizable)
            row["legacyGrip"] = (window as? ChatPanel)?.legacyResize ?? false
            if let view = window.contentView.flatMap(Self.webView) {
                row["webZoom"] = view.pageZoom
                row["webAlpha"] = view.alphaValue
                if let owner = view.navigationDelegate as? ChatWindow {
                    row["mode"] = owner.preferences.mode.rawValue
                    row["compositionKnown"] = owner.composition.composing != nil
                    row["composing"] = owner.composition.composing ?? false
                    row["attachmentPhase"] = String(describing: owner.images.phase)
                    if metadataURL != nil {
                        if let image = owner.images.image {
                            row["imageWidth"] = image.width; row["imageHeight"] = image.height
                        }
                        row["speechPhase"] = String(describing: owner.speech.phase)
                        row["speechSourceSelected"] = owner.speechPane.selectedAudioSource != nil
                        row["speechSettingsExpanded"] = owner.speechPane.settingsExpanded
                        row["speechDetailsExpanded"] = owner.speechPane.detailsExpanded
                        if !owner.speechPane.choices.isHidden, let table = owner.speechPane.choices.documentView as? NSTableView {
                            row["speechChoiceCount"] = table.numberOfRows
                            row["speechHighlightedRow"] = table.selectedRow
                            row["speechFirstVisibleRow"] = table.rows(in: table.visibleRect).location
                        }
                        row["speechRecordTitle"] = owner.speechPane.record.title
                        row["speechRecordEnabled"] = owner.speech.canRecord
                    }
                }
            }
            return row
        }.sorted { ($0["windowID"] as? Int ?? 0) < ($1["windowID"] as? Int ?? 0) }
        var testRecord: [String: Any] = ["policy": NSApp.activationPolicy().rawValue, "windows": windows,
                                      "processID": ProcessInfo.processInfo.processIdentifier]
        if metadataURL != nil {
            testRecord["active"] = NSApp.isActive
            testRecord["menuTrackingStarts"] = menuTrackingStarts
            testRecord["frontmostPID"] = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
            testRecord["sampleUptime"] = ProcessInfo.processInfo.systemUptime
            testRecord["transitions"] = transitions
            testRecord["imageKeys"] = imageKeys
            let defaults = UserDefaults(suiteName: Bundle.main.bundleIdentifier! + ".preview")!
            testRecord["previewFrame"] = defaults.string(forKey: "ChatWindowFrame") ?? "missing"
            testRecord["previewSourceSet"] = defaults.string(forKey: "SpeechSourceBundleID") == "synthetic.offline.audio"
            testRecord["testToken"] = defaults.string(forKey: "UITestSeedToken") ?? "missing"
            testRecord["screens"] = NSScreen.screens.map { NSStringFromRect($0.visibleFrame) }
        }
        let record: Any = metadataURL == nil ? windows : testRecord
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8), line != previous else { return }
        previous = line
        if let metadataURL { try? data.write(to: metadataURL, options: .atomic); return }
        try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
    }
    private static func webView(_ view: NSView) -> ChatWebView? {
        if let web = view as? ChatWebView { return web }
        return view.subviews.lazy.compactMap(webView).first
    }
    func stop() {
        NotificationCenter.default.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
        timer?.invalidate(); timer = nil; ownedWindows = { [] }
        if Self.activeTest === self { Self.activeTest = nil }
    }
}
