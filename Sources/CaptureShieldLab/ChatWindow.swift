import AppKit
import WebKit
import CaptureCore

/// No native context menu that can open an unprotected browser or download a file.
/// Edit menu and standard keyboard shortcuts remain available.
@MainActor final class ChatWebView: WKWebView {
    override var needsPanelToBecomeKey: Bool { true }
    var pasteImage: (() -> Void)?
    override func rightMouseDown(with event: NSEvent) {}
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
}

@MainActor enum PlainTextPaste {
    static func insert(into window: NSWindow?) {
        let board = NSPasteboard.general
        if ImagePreparation.clipboardHasImage(board) {
            var view = window?.firstResponder as? NSView
            while let current = view {
                if let web = current as? ChatWebView, let paste = web.pasteImage { paste(); return }
                view = current.superview
            }
        }
        guard let text = ChatInteraction.pasteText(board.string(forType: .string), representations: board.types?.map(\.rawValue) ?? []),
              let input = window?.firstResponder as? any NSTextInputClient else { NSSound.beep(); return }
        // Insert native text without exposing image/HTML clipboard representations to the website.
        input.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    static func installMonitor() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
                var view = event.window?.firstResponder as? NSView
                while let current = view {
                    if current is ChatWebView { insert(into: event.window); return true }
                    view = current.superview
                }
                return false
            }
            return handled ? nil : event
        }
    }
}

@MainActor final class ChatWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, WKNavigationDelegate, WKUIDelegate {
    let composition = CompositionTracker()
    let webView: ChatWebView
    let isMain: Bool
    lazy var images = ImageAttachmentCoordinator(owner: self)
    private(set) var preferences: ChatPreferences
    private let defaults: UserDefaults
    private let editingUndoManager = UndoManager()
    let preview: Bool
    private let status = NSTextField(labelWithString: "Loading…")
    private let back = NSButton(title: "‹", target: nil, action: nil)
    private let forward = NSButton(title: "›", target: nil, action: nil)
    private let modeControl = NSSegmentedControl(labels: ["Normal", "Legacy"], trackingMode: .selectOne, target: nil, action: nil)
    private let zoomLabel = NSButton(title: "90%", target: nil, action: nil)
    private let smaller = NSButton(title: "A−", target: nil, action: nil)
    private let larger = NSButton(title: "A+", target: nil, action: nil)
    var makePopup: ((WKWebViewConfiguration) -> WKWebView?)?
    var hideAll: (() -> Void)?
    var closePopup: (() -> Void)?
    var askToClear: (() -> Void)?
    var didFinish: (() -> Void)?
    var changePreferences: ((ChatPreferences) -> Void)?
    var togglePrivateCursor: (() -> Void)?
    private let pinButton = NSButton(title: "Always on Top", target: nil, action: nil)
    private var focusGeneration = 0
    private let cursorButton = NSButton(title: "Private Cursor", target: nil, action: nil)
    private var observations: [NSKeyValueObservation] = []
    private let screenshots: any ScreenshotProviding
    private(set) var screenshotTask: Task<Void, Never>?
    private var screenshotGeneration = 0
    private var compatibilityPanel: CompatibilityPanel?
    private var osUpgradeNotice = false
    private var lastStatus = "Loading…"
    private var shortcutWarning = ""
    let speechPane = SpeechPane()
    lazy var speech: SpeechCoordinator = {
        if preview {
            let checkAppleAssets = Bundle.main.bundleIdentifier?.hasPrefix("dev.naivee2000.captureshield.uitest.") == true &&
                ProcessInfo.processInfo.environment["CAPTURESHIELD_UI_LANGUAGE_ASSETS"] == "1"
            let backend = PreviewSpeechBackend(failure: defaults.bool(forKey: "PreviewSpeechFailure"),
                                               assets: checkAppleAssets ? SpeechBackends.make() : nil)
            return SpeechCoordinator(owner: self, defaults: defaults,
                                     capture: PreviewAudioCapture(), backend: backend)
        }
        return SpeechCoordinator(owner: self, defaults: defaults)
    }()
    var toggleRecording: (() -> Void)?
    var showTranscription: (() -> Void)?
    private let recordButton = NSButton(title: "Record", target: nil, action: nil)
    private let transcriptButton = NSButton()
    private let screenshotButton = NSButton()
    private let moreButton = NSButton()
    private let commands = NSStackView()
    private var webTop: NSLayoutConstraint!
    private var legacyZoomReset: NSButton?
    private var speechHeight: NSLayoutConstraint!
    private let statusBar = NSView()
    private var statusHeight: NSLayoutConstraint!
    private var appearanceBridge: WebAppearanceBridge?
    private var pageCompatibility = PageCompatibility()
    private var recognizedPage = false
    private let resizeGrip = LegacyResizeGrip(frame: .zero)
    private var trailingContent: [NSLayoutConstraint] = []
    var contentTrailingInset: CGFloat { preferences.mode == .legacy ? 22 : 0 }

    init(configuration: WKWebViewConfiguration, isMain: Bool, preferences: ChatPreferences = ChatPreferences(),
         defaults: UserDefaults = .standard, preview: Bool = false, screenshots: (any ScreenshotProviding)? = nil) {
        self.screenshots = screenshots ?? ScreenshotService(defaults: defaults)
        self.isMain = isMain; self.preferences = preferences; self.defaults = defaults; self.preview = preview
        let scripts = configuration.userContentController.userScripts
        configuration.userContentController = WKUserContentController()
        scripts.forEach { configuration.userContentController.addUserScript($0) }
        ChatPageAdapter.disableInputSuggestions(persist: !preview)
        ChatPageAdapter.install(in: configuration, preview: preview, mode: preferences.mode)
        composition.install(in: configuration)
        webView = ChatWebView(frame: .zero, configuration: configuration)
        let saved = isMain ? defaults.string(forKey: "ChatWindowFrame").map(NSRectFromString) : nil
        let frame = WindowPlacement.restore(saved, screens: NSScreen.screens.map(\.visibleFrame))
        let window = ChatPanel.make(frame: frame)
        window.title = preview ? "CaptureShield — UI Preview" : (isMain ? "CaptureShield — ChatGPT" : "CaptureShield — Web window")
        window.setAccessibilityIdentifier(isMain ? "chat-window" : "chat-popup")
        window.standardWindowButton(.closeButton)?.setAccessibilityIdentifier("window-close")
        window.standardWindowButton(.miniaturizeButton)?.setAccessibilityIdentifier("window-minimize")
        window.standardWindowButton(.zoomButton)?.setAccessibilityIdentifier("window-zoom")
        window.level = .normal; window.hidesOnDeactivate = false
        window.backgroundColor = .black; window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.toolbarStyle = .unifiedCompact
        super.init(window: window)
        appearanceBridge = WebAppearanceBridge(webView: webView, preview: preview)
        appearanceBridge?.unavailable = { [weak self] in
            guard let self, self.preferences.mode == .legacy else { return }
            self.setStatus("Background transparency is unavailable in this WebKit version. Text remains fully opaque; Legacy sharing is unchanged.")
        }
        appearanceBridge?.changed = { [weak self] report in
            guard let self else { return }
            self.pageCompatibility = report
            if self.recognizedPage && report.reason == .unrecognizedLayout && !self.webView.isLoading {
                self.setStatus("Page layout changed. Check page compatibility; your draft and Legacy setting are preserved.")
            }
            if report.eligible { self.recognizedPage = true }
        }
        window.delegate = self
        buildContent(window)
        // Saved rectangles are outer frames. Apply after installing native window chrome.
        window.setFrame(frame, display: false)
        applyPreferences(preferences)
        // contentMinSize takes precedence over minSize. Derive it from the real
        // toolbar/titlebar metrics instead of assuming a fixed chrome height.
        window.contentMinSize = window.contentRect(forFrameRect: NSRect(x: 0, y: 0, width: 640, height: 480)).size
        webView.navigationDelegate = self; webView.uiDelegate = self
        webView.pasteImage = { [weak self] in self?.pasteImage() }

        webView.allowsBackForwardNavigationGestures = true
        observations = [webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.back.isEnabled = self?.webView.canGoBack == true; self?.updateLegacyCommands() }
        }, webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.forward.isEnabled = self?.webView.canGoForward == true; self?.updateLegacyCommands() }
        }, webView.observe(\.url, options: [.old, .new]) { [weak self] _, change in
            MainActor.assumeIsolated {
                if change.oldValue != change.newValue { self?.cancelScreenshot(); self?.images.invalidate() }
            }
        }]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func buildContent(_ window: NSWindow) {
        let root = NSView(); root.wantsLayer = true
        window.contentView = root
        buildLegacyCommands(in: root)
        status.font = .systemFont(ofSize: 12); status.maximumNumberOfLines = 1; status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setAccessibilityLabel("Page status")
        status.setAccessibilityIdentifier("page-status")
        let details = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Page status details")!, target: self, action: #selector(showStatusDetails))
        let dismiss = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss page notice")!, target: self, action: #selector(dismissStatus))
        for button in [details, dismiss] { button.controlSize = .small }
        speechPane.isHidden = true
        speechHeight = speechPane.heightAnchor.constraint(equalToConstant: 0)
        speechHeight.isActive = true
        speechPane.heightChanged = { [weak self] in self?.updateSpeechHeight() }
        for view in [webView, speechPane, statusBar] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        for view in [status, details, dismiss] { view.translatesAutoresizingMaskIntoConstraints = false; statusBar.addSubview(view) }
        statusHeight = statusBar.heightAnchor.constraint(equalToConstant: 0); statusHeight.isActive = true; statusBar.isHidden = true
        trailingContent = [webView, speechPane, statusBar].map { $0.trailingAnchor.constraint(equalTo: root.trailingAnchor) }
        NSLayoutConstraint.activate(trailingContent)
        resizeGrip.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(resizeGrip)
        webTop = webView.topAnchor.constraint(equalTo: root.topAnchor)
        NSLayoutConstraint.activate([
            resizeGrip.trailingAnchor.constraint(equalTo: root.trailingAnchor), resizeGrip.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            resizeGrip.widthAnchor.constraint(equalToConstant: 22), resizeGrip.heightAnchor.constraint(equalToConstant: 22),
            webTop, webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.bottomAnchor.constraint(equalTo: speechPane.topAnchor),
            speechPane.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            speechPane.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 8), status.trailingAnchor.constraint(equalTo: details.leadingAnchor, constant: -6),
            details.trailingAnchor.constraint(equalTo: dismiss.leadingAnchor, constant: -4), dismiss.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -8),
            status.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor), details.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor), dismiss.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor)
        ])
        back.target = self; back.action = #selector(goBack); back.setAccessibilityLabel("Back")
        forward.target = self; forward.action = #selector(goForward); forward.setAccessibilityLabel("Forward")
        modeControl.target = self; modeControl.action = #selector(selectMode); modeControl.setAccessibilityLabel("Sharing mode")
        smaller.target = self; smaller.action = #selector(zoomOut); smaller.setAccessibilityLabel("Decrease page size")
        larger.target = self; larger.action = #selector(zoomIn); larger.setAccessibilityLabel("Increase page size")
        zoomLabel.target = self; zoomLabel.action = #selector(resetZoom); zoomLabel.setAccessibilityLabel("Reset page size to 90 percent")
        modeControl.setAccessibilityIdentifier("sharing-mode")
        smaller.setAccessibilityIdentifier("zoom-out"); larger.setAccessibilityIdentifier("zoom-in")
        zoomLabel.setAccessibilityIdentifier("zoom-reset")
        recordButton.setAccessibilityIdentifier("toolbar-record")
        recordButton.target = self; recordButton.action = #selector(recordAudio)
        for (button, symbol, label, id, action) in [
            (screenshotButton, "camera", "Screenshot", "toolbar-screenshot", #selector(takeScreenshot)),
            (transcriptButton, "waveform", "Transcription settings and pending text", "toolbar-transcript", #selector(reviewTranscript)),
            (moreButton, "ellipsis.circle", "More commands", "legacy-more", #selector(toggleCommands))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly; button.bezelStyle = .texturedRounded
            button.setAccessibilityLabel(label); button.setAccessibilityIdentifier(id)
            button.target = self; button.action = action
        }
        pinButton.target = self; pinButton.action = #selector(togglePin)
        pinButton.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Always on Top")
        pinButton.imagePosition = .imageOnly; pinButton.setButtonType(.pushOnPushOff)
        pinButton.setAccessibilityIdentifier("always-on-top")
        cursorButton.target = self; cursorButton.action = #selector(toggleCursor)
        cursorButton.image = NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: "Private Cursor")
        cursorButton.imagePosition = .imageOnly; cursorButton.setAccessibilityLabel("Private Cursor")
        cursorButton.setAccessibilityIdentifier("private-cursor-toggle"); cursorButton.setButtonType(.pushOnPushOff)
        installToolbar(preferences.mode, on: window)
    }
    private static let legacyToolbar = NSToolbar.Identifier("CaptureShieldLegacyToolbar")
    private func installToolbar(_ mode: ChatSharingMode, on window: NSWindow) {
        let id = mode == .legacy ? Self.legacyToolbar : NSToolbar.Identifier("CaptureShieldChatToolbar")
        guard window.toolbar?.identifier != id else { return }
        closeCommands()
        window.toolbar = nil
        let toolbar = NSToolbar(identifier: id)
        toolbar.delegate = self; toolbar.displayMode = .iconOnly; toolbar.sizeMode = .small
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        if toolbar.identifier == Self.legacyToolbar { return [.init("legacyActions")] }
        return [.init("navigation"), .init("screenshot"), .init("imagePreview"), .init("record"), .init("transcript"), .flexibleSpace, .init("sharingMode"), .init("pin"), .init("compatibility"), .init("cursor"), .init("zoom"), .init("hide")]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier.rawValue == "imagePreview" {
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Images"; item.toolTip = "Paste Image or review a prepared image"
            item.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "Images")
            let menu = NSMenu()
            for (title, action) in [("Paste Image", #selector(pasteImage)), ("Review prepared image", #selector(reviewImage))] {
                let entry = NSMenuItem(title: title, action: action, keyEquivalent: ""); entry.target = self; menu.addItem(entry)
            }
            if preview {
                let sample = NSMenuItem(title: "Load sample image (offline)", action: #selector(loadPreviewImage), keyEquivalent: "")
                sample.target = self; menu.addItem(sample)
            }
            item.menu = menu; return item
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        switch identifier.rawValue {
        case "legacyActions":
            item.label = "Chat controls"
            item.visibilityPriority = .user
            item.view = group([screenshotButton, recordButton, transcriptButton, modeControl, pinButton, cursorButton, moreButton])
            return item
        case "pin":
            item.label = "Always on Top"; item.toolTip = "Keep visible while using other apps"
            item.visibilityPriority = .high
            item.view = pinButton
        case "navigation":
            item.label = "Navigation"
            let home = NSButton(image: NSImage(systemSymbolName: "house", accessibilityDescription: "ChatGPT home")!, target: self, action: #selector(goHome))
            let reload = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload page")!, target: self, action: #selector(reloadPage))
            item.view = group([back, forward, home, reload])
        case "screenshot":
            item.label = "Screenshot"; item.toolTip = "Screenshot (\(ChatKeyboard.screenshotLabel))"
            item.view = screenshotButton
        case "sharingMode":
            item.label = "Sharing mode"; item.view = modeControl; item.visibilityPriority = .high
            let entry = NSMenuItem(title: "Sharing mode", action: nil, keyEquivalent: "")
            let menu = NSMenu(title: "Sharing mode")
            for (index, title) in ["Normal", "Legacy"].enumerated() {
                let child = NSMenuItem(title: title, action: #selector(selectModeFromMenu(_:)), keyEquivalent: "")
                child.target = self; child.tag = index; menu.addItem(child)
            }
            entry.submenu = menu; item.menuFormRepresentation = entry
        case "record":
            item.label = "Record / Stop"; item.toolTip = "Record selected app audio (\(ChatKeyboard.recordLabel))"
            item.visibilityPriority = .high
            recordButton.target = self; recordButton.action = #selector(recordAudio); item.view = recordButton
        case "compatibility":
            item.label = "Compatibility"; item.toolTip = "Compatibility and local diagnostics"
            item.view = NSButton(image: NSImage(systemSymbolName: "checkmark.shield", accessibilityDescription: "Compatibility")!, target: self, action: #selector(showCompatibility))
        case "transcript":
            item.label = "Transcription"
            item.view = transcriptButton
        case "cursor":
            item.label = "Private Cursor"; item.view = cursorButton
        case "zoom":
            item.label = "Page size"; item.view = group([smaller, zoomLabel, larger])
            let entry = NSMenuItem(title: "Page size", action: nil, keyEquivalent: "")
            let menu = NSMenu(title: "Page size")
            for (title, action, id) in [("Decrease page size", #selector(zoomOut), "zoom-out-menu"),
                ("Reset page size to 90 percent", #selector(resetZoom), "zoom-reset-menu"),
                ("Increase page size", #selector(zoomIn), "zoom-in-menu")] {
                let child = NSMenuItem(title: title, action: action, keyEquivalent: "")
                child.target = self; child.setAccessibilityIdentifier(id); menu.addItem(child)
            }
            entry.submenu = menu; item.menuFormRepresentation = entry
        case "hide":
            item.label = "Hide"
            item.view = NSButton(image: NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "Hide chat windows")!, target: self, action: #selector(hideOrClose))
        default: return nil
        }
        if let button = item.view as? NSButton {
            let entry = NSMenuItem(title: item.label, action: button.action, keyEquivalent: "")
            entry.target = button.target
            entry.setAccessibilityIdentifier("toolbar-menu-" + identifier.rawValue)
            item.menuFormRepresentation = entry
        }
        return item
    }
    private func group(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views); stack.spacing = 4; stack.orientation = .horizontal
        return stack
    }
    private func buildLegacyCommands(in root: NSView) {
        func row(_ entries: [(String, Selector)]) -> NSStackView {
            let buttons = entries.map { title, action in
                let button = NSButton(title: title, target: self, action: action)
                button.controlSize = .small
                if action == #selector(resetZoom) { legacyZoomReset = button }
                return button
            }
            let row = NSStackView(views: buttons); row.spacing = 6
            return row
        }
        commands.orientation = .vertical; commands.alignment = .leading; commands.spacing = 4
        commands.addArrangedSubview(row([("Back", #selector(goBack)), ("Forward", #selector(goForward)),
            ("Home", #selector(goHome)), ("Reload", #selector(reloadPage)), ("A−", #selector(zoomOut)),
            ("90%", #selector(resetZoom)), ("A+", #selector(zoomIn)), ("Hide", #selector(hideOrClose))]))
        var imageActions = [("Paste Image", #selector(pasteImage)), ("Review prepared image", #selector(reviewImage)),
                            ("Compatibility", #selector(showCompatibility))]
        if preview { imageActions.append(("Load sample image (offline)", #selector(loadPreviewImage))) }
        commands.addArrangedSubview(row(imageActions))
        commands.setAccessibilityIdentifier("legacy-commands")
        commands.isHidden = true; commands.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(commands)
        NSLayoutConstraint.activate([commands.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            commands.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            commands.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -8)])
    }
    @objc private func toggleCommands() {
        guard preferences.mode == .legacy else { return }
        if !commands.isHidden { closeCommands(); return }
        speechPane.dismissTransientControls()
        commands.isHidden = false; webTop.constant = commands.fittingSize.height + 8
        updateLegacyCommands()
    }
    @discardableResult func closeCommands() -> Bool {
        guard !commands.isHidden else { return false }
        commands.isHidden = true; webTop.constant = 0; return true
    }
    func cancelCommandFocus() -> Bool {
        guard !commands.isHidden, let focus = window?.firstResponder as? NSView,
              focus === moreButton || focus.isDescendant(of: commands) else { return false }
        closeCommands(); window?.makeFirstResponder(moreButton); return true
    }
    private func updateLegacyCommands() {
        legacyZoomReset?.title = "\(preferences.zoomPercent)%"
        guard !commands.isHidden else { return }
        for row in commands.arrangedSubviews.compactMap({ $0 as? NSStackView }) {
            for button in row.arrangedSubviews.compactMap({ $0 as? NSButton }) {
                switch button.action {
                case #selector(goBack): button.isEnabled = webView.canGoBack
                case #selector(goForward): button.isEnabled = webView.canGoForward
                case #selector(zoomIn): button.isEnabled = preferences.zoomPercent < 140
                case #selector(zoomOut): button.isEnabled = preferences.zoomPercent > 70
                default: break
                }
            }
        }
    }
    var ownedWindows: [NSWindow] {
        guard let window else { return [] }
        return [window] + (window.attachedSheet.map { [$0] } ?? [])
    }
    func applyPreferences(_ value: ChatPreferences) {
        preferences = value
        if let window { installToolbar(value.mode, on: window) }
        updateLegacyCommands()
        speechPane.setSharingMode(value.mode)
        compatibilityPanel?.setSharingMode(value.mode)
        pinButton.state = value.alwaysOnTop ? .on : .off
        webView.pageZoom = Double(value.zoomPercent) / 100
        ChatPageAdapter.install(in: webView.configuration, preview: preview, mode: value.mode)
        Task { [weak self] in
            guard let self else { return }
            await ChatPageAdapter.applyMode(self.preferences.mode, in: self.webView)
        }
        modeControl.selectedSegment = value.mode == .normal ? 0 : 1
        zoomLabel.title = "\(value.zoomPercent)%"
        smaller.isEnabled = value.zoomPercent > 70; larger.isEnabled = value.zoomPercent < 140
        // Apply the capture property last, after presentation changes that can
        // update the native window. Mode switches keep these surfaces hidden.
        for owned in ownedWindows { configureAppearance(of: owned) }
    }
    func configureAppearance(of window: NSWindow) {
        ChatAppearance.apply(to: window, mode: preferences.mode)
        (window as? ChatPanel)?.applyPin(preferences.alwaysOnTop)
        if window === self.window || window.delegate === self {
            (window as? ChatPanel)?.applyResizePolicy(legacy: preferences.mode == .legacy)
            trailingContent.forEach { $0.constant = -contentTrailingInset }
            resizeGrip.isHidden = preferences.mode != .legacy
            images.updateLayout()
        }
        WindowProtection.apply(to: window, mode: preferences.mode)
    }
    /// Recover a native window whose sharing setting no longer accepts readOnly.
    /// Reparent the existing view tree: never create/reload a WebView or its store.
    func replaceNormalWindowShell() -> Bool {
        guard preferences.mode == .normal, let old = window,
              old.attachedSheet == nil, old.childWindows?.isEmpty != false,
              !old.isMiniaturized, composition.composing != true,
              (old.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true,
              let content = old.contentView else { return false }
        let replacement = ChatPanel.make(frame: old.contentRect(forFrameRect: old.frame), style: old.styleMask)
        replacement.delegate = self
        replacement.isReleasedWhenClosed = false
        replacement.title = old.title; replacement.subtitle = old.subtitle
        replacement.appearance = old.appearance; replacement.toolbarStyle = old.toolbarStyle
        replacement.isMovableByWindowBackground = old.isMovableByWindowBackground
        replacement.hidesOnDeactivate = old.hidesOnDeactivate
        replacement.collectionBehavior = old.collectionBehavior
        replacement.setAccessibilityIdentifier(isMain ? "chat-window" : "chat-popup")
        replacement.standardWindowButton(.closeButton)?.setAccessibilityIdentifier("window-close")
        replacement.standardWindowButton(.miniaturizeButton)?.setAccessibilityIdentifier("window-minimize")
        replacement.standardWindowButton(.zoomButton)?.setAccessibilityIdentifier("window-zoom")
        configureAppearance(of: replacement)
        guard replacement.sharingType == .readOnly else { replacement.close(); return false }
        let visible = old.isVisible, key = old.isKeyWindow, frame = old.frame
        let responder = old.firstResponder, toolbar = old.toolbar, minimum = old.contentMinSize
        old.orderOut(nil); old.delegate = nil; old.toolbar = nil; old.contentView = nil
        replacement.toolbar = toolbar; replacement.contentView = content
        replacement.contentMinSize = minimum; replacement.setFrame(frame, display: false)
        configureAppearance(of: replacement)
        guard replacement.sharingType == .readOnly else {
            replacement.toolbar = nil; replacement.contentView = nil; replacement.close()
            old.toolbar = toolbar; old.contentView = content; old.delegate = self
            old.contentMinSize = minimum; old.setFrame(frame, display: false)
            if visible { old.orderFront(nil) }; if key { old.makeKey() }
            if let responder { old.makeFirstResponder(responder) }
            return false
        }
        self.window = replacement; replacement.delegate = self
        if visible { replacement.orderFront(nil) }; if key { replacement.makeKey() }
        if let responder { replacement.makeFirstResponder(responder) }
        old.close()
        saveFrame()
        return replacement.sharingType == .readOnly
    }
    private func request(_ value: ChatPreferences) {
        if let changePreferences { changePreferences(value) } else { applyPreferences(value) }
    }
    @objc private func togglePin() {
        var next = preferences; next.alwaysOnTop.toggle(); request(next)
    }
    @objc private func selectMode() {
        var next = preferences; next.mode = modeControl.selectedSegment == 0 ? .normal : .legacy; request(next)
    }
    @objc private func selectModeFromMenu(_ sender: NSMenuItem) {
        modeControl.selectedSegment = sender.tag; selectMode()
    }
    @objc private func zoomOut() { var next = preferences; next.changeZoom(by: -1); request(next) }
    @objc private func zoomIn() { var next = preferences; next.changeZoom(by: 1); request(next) }
    @objc private func resetZoom() { var next = preferences; next.resetZoom(); request(next) }

    func present() {
        guard let window else { return }
        configureAppearance(of: window)
        window.setFrame(WindowPlacement.restore(window.frame, screens: NSScreen.screens.map(\.visibleFrame)), display: false)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless(); window.makeKey(); window.makeFirstResponder(webView)
        focusComposer()
        if !WindowProtection.reconcileAfterDisplay(window, mode: preferences.mode) {
            setStatus("Normal sharing could not be restored on this system. The window may remain excluded; check Compatibility and retest before sharing.")
        }
    }
    func cancelPendingFocus() { focusGeneration += 1 }
    private func focusComposer() {
        focusGeneration += 1
        let generation = focusGeneration
        Task { [weak self] in
            for _ in 0..<30 {
                guard let self, self.focusGeneration == generation,
                      self.window?.isVisible == true, self.window?.isKeyWindow == true,
                      self.window?.attachedSheet == nil, !self.images.isPreviewPresented else { return }
                let eligible = self.preview ? self.webView.url?.absoluteString == "about:blank" :
                    self.webView.url?.scheme == "https" && self.webView.url?.host == "chatgpt.com"
                if eligible, !self.webView.isLoading {
                    _ = try? await self.webView.evaluateJavaScript(Self.focusScript)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    private static let focusScript = #"""
    (()=>{const es=[...document.querySelectorAll('[data-composer-markdown][contenteditable="true"],#prompt-textarea,textarea#mobile-composer-prompt')].filter(e=>e.getClientRects().length&&!e.disabled&&!e.readOnly&&!e.closest('[hidden],[inert],[aria-hidden="true"]'));
    if(es.length===1){es[0].focus({preventScroll:true});return document.activeElement===es[0];}return false;})()
    """#
    func windowDidResignKey(_ notification: Notification) {
        cancelPendingFocus(); speechPane.dismissTransientControls()
    }
    func setStatus(_ text: String) {
        lastStatus = text
        status.stringValue = shortcutWarning + (osUpgradeNotice ? "macOS/WebKit changed: retest appearance and sharing. " : "") + text
        status.toolTip = status.stringValue
        let routine = (text == "Loading…" || text == ChatKeyboard.summary) && shortcutWarning.isEmpty && !osUpgradeNotice
        statusBar.isHidden = routine; statusHeight.constant = routine ? 0 : 28
    }
    func setShortcutWarning(_ text: String) { shortcutWarning = text.isEmpty ? "" : text + " "; setStatus(lastStatus) }
    func noteOSUpgrade() { osUpgradeNotice = true; setStatus(lastStatus) }
    func showSpeechPane(_ show: Bool) {
        if !show { speechPane.dismissTransientControls() }
        speechPane.isHidden = !show; updateSpeechHeight()
    }
    private func updateSpeechHeight() {
        speechHeight.constant = speechPane.isHidden ? 0 : speechPane.preferredHeight
    }
    @objc private func dismissStatus() { statusBar.isHidden = true; statusHeight.constant = 0 }
    @objc private func showStatusDetails() {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Page status"; alert.informativeText = status.stringValue
        alert.addButton(withTitle: "Done"); configureAppearance(of: alert.window)
        alert.beginSheetModal(for: window)
    }
    func updateRecordButton(recording: Bool, enabled: Bool) { recordButton.title = recording ? "Stop" : "Record"; recordButton.isEnabled = enabled }
    @objc private func recordAudio() { toggleRecording?() }
    @objc private func reviewTranscript() { closeCommands(); showTranscription?() }
    func compatibilitySummary() -> CompatibilitySummary {
        CompatibilitySummary(os: ProcessInfo.processInfo.operatingSystemVersion, build: SystemCompatibility.osBuild,
                             mode: preferences.screenshotMode, permissionGranted: screenshots.permissionGranted,
                             failure: screenshots.lastFailure, speechDiagnostic: (isMain ? speech.diagnostic + "\n" : "") +
                             "WebKit: \(WebBackgroundCompatibility.runtimeVersion)\nPresentation adapter: \(PageLayoutRules.version)\nWeb background: \(WebBackgroundCompatibility.state(in: webView).rawValue) · non-public appearance hook\n\(pageCompatibility.text)")
    }
    func selectScreenshotMode(_ mode: ScreenshotMode) {
        cancelScreenshot()
        var next = preferences; next.screenshotMode = mode; request(next)
        setStatus("Screenshot method: \(mode.title). Click Screenshot when ready; nothing was captured or uploaded.")
    }
    @objc func showCompatibility() {
        guard let window, window.attachedSheet == nil else { return }
        closeCommands()
        let panel = CompatibilityPanel(snapshot: { [weak self] in
            self?.compatibilitySummary() ?? CompatibilitySummary(os: ProcessInfo.processInfo.operatingSystemVersion,
                build: SystemCompatibility.osBuild, mode: .auto, permissionGranted: false)
        }, selectMode: { [weak self] mode in self?.selectScreenshotMode(mode) }, checkPage: { [weak self] in
            guard let self else { return }
            self.pageCompatibility = await ChatPageAdapter.check(in: self.webView)
        }, didClose: { [weak self] in
            self?.compatibilityPanel = nil; self?.osUpgradeNotice = false
            if let self { self.setStatus(self.lastStatus) }
        })
        panel.setSharingMode(preferences.mode)
        compatibilityPanel = panel; configureAppearance(of: panel.window)
        window.beginSheet(panel.window)
    }
    func updateCursorButton(enabled: Bool, available: Bool) {
        cursorButton.state = enabled ? .on : .off
        cursorButton.isEnabled = available && preferences.mode == .legacy
        cursorButton.toolTip = available ? "Experimental local pointer · \(ChatKeyboard.cursorLabel) toggles · Esc restores" : "Not receiver-verified. Test only with --chat-preview."
    }
    @objc private func toggleCursor() { togglePrivateCursor?() }
    func move(_ direction: WindowDirection) {
        guard let window, let screen = window.screen else { return }
        window.setFrame(WindowPlacement.moved(window.frame, direction: direction, visibleFrame: screen.visibleFrame), display: true)
    }
    @objc private func takeScreenshot() { captureScreenshot() }
    @objc func pasteImage() {
        cancelScreenshot()
        do { images.prepare(try ImagePreparation.clipboard(.general)) }
        catch { setStatus((error as? ImageInputError)?.localizedDescription ?? "Could not read this image. Use a single PNG/JPEG.") }
    }
    @objc private func reviewImage() {
        guard screenshotTask == nil else { return }
        if images.image != nil { images.showPreview() }
        else { setStatus("Use Screenshot or Paste Image to prepare an image.") }
    }
    func captureScreenshot(displayID: CGDirectDisplayID? = nil) {
        guard screenshotTask == nil, window?.attachedSheet == nil else { return }
        let target = displayID ?? ScreenshotService.pointerDisplay()
        let generation = screenshotGeneration
        images.setCaptureBusy(true)
        setStatus("Capturing one screen…")
        screenshotTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == self.screenshotGeneration {
                    self.screenshotTask = nil
                    self.images.setCaptureBusy(false)
                }
            }
            do {
                let image = try await self.screenshots.capture(displayID: target, mode: self.preferences.screenshotMode)
                guard !Task.isCancelled, generation == self.screenshotGeneration else { return }
                self.present(); self.images.prepare(image)
            } catch {
                guard !Task.isCancelled, generation == self.screenshotGeneration else { return }
                self.present()
                let message = (error as? ScreenshotError)?.localizedDescription ?? "Screenshot failed. Open Compatibility… to check permission or select Compatible."
                self.setStatus(message); self.images.showCaptureFailure(message)
            }
        }
    }
    func cancelScreenshot() {
        screenshotGeneration += 1
        if let screenshotTask {
            screenshotTask.cancel()
            self.screenshotTask = nil
            images.setCaptureBusy(false)
        }
    }
    @objc func goHome() {
        if preview { webView.loadHTMLString(defaults.bool(forKey: "PreviewPresentationRail") ? ChatPreview.railHTML : ChatPreview.html, baseURL: nil) }
        else { webView.load(URLRequest(url: URL(string: "https://chatgpt.com/")!)) }
    }
    @objc func reloadPage() { webView.reload() }
    @objc private func loadPreviewImage() { if preview { images.prepare(ChatPreview.sampleImage()) } }
    @objc private func goBack() { webView.goBack() }
    @objc private func goForward() { webView.goForward() }
    @objc private func hideOrClose() {
        if isMain { if let hideAll { hideAll() } else { window?.orderOut(nil) } }
        else { closePopup?() }
    }
    @objc private func clearLogin() { askToClear?() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { hideOrClose(); return !isMain }
    func windowWillMiniaturize(_ notification: Notification) { closeCommands(); speechPane.dismissTransientControls() }
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { editingUndoManager }
    func windowDidMove(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        saveFrame()
    }
    func windowDidResize(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        saveFrame(); speechPane.resizeForContentHeight(window?.contentView?.bounds.height ?? 480)
    }
    private func saveFrame() {
        if isMain, let window { defaults.set(NSStringFromRect(window.frame), forKey: "ChatWindowFrame") }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard WebNavigationPolicy.allows(navigationAction.request.url), !navigationAction.shouldPerformDownload else {
            setStatus("This app does not open external apps, local navigation or downloads.")
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.canShowMIMEType { decisionHandler(.allow) }
        else { setStatus("Downloads are not supported."); decisionHandler(.cancel) }
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        recognizedPage = false; pageCompatibility = PageCompatibility()
        _ = WebBackgroundCompatibility.setTransparent(false, in: webView)
        composition.reset(); cancelScreenshot(); images.invalidate(); setStatus("Loading…")
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // Only the host is displayed: URLs may contain login codes or private conversation IDs.
        window?.subtitle = webView.url?.host ?? "Offline preview"
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await ChatPageAdapter.applyMode(preferences.mode, in: webView) }
        let generation = composition.generation
        Task { await composition.synchronize(in: webView, generation: generation) }
        setStatus(ChatKeyboard.summary)
        didFinish?()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loadFailed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loadFailed(error) }
    private func loadFailed(_ error: Error) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        // Do not log localized network errors, which can include sensitive full URLs.
        setStatus("Page could not load (code \(error.code)). Check your connection, then Reload or choose ChatGPT.")
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        composition.reset(); images.invalidate(); cancelScreenshot()
        setStatus("Web content stopped. Choose Reload to recover. Messages are never automatically resent.")
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard window?.isVisible == true, WebNavigationPolicy.allows(navigationAction.request.url) else { return nil }
        return makePopup?(configuration)
    }
    func webViewDidClose(_ webView: WKWebView) { if !isMain { closePopup?() } }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        let requestID = images.chooserID
        Task { @MainActor [weak self] in
            guard let self else { completionHandler(nil); return }
            completionHandler(await self.images.supply(to: frame, requestID: requestID))
        }
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        setStatus("Camera and microphone are not supported."); decisionHandler(.deny)
    }
    private func dialog(_ message: String, cancel: Bool = false) -> NSAlert {
        let alert = NSAlert(); alert.messageText = "Message from \(webView.url?.host ?? "web page")"
        alert.informativeText = String(message.prefix(2000))
        alert.addButton(withTitle: "OK")
        if cancel { alert.addButton(withTitle: "Cancel") }
        configureAppearance(of: alert.window)
        return alert
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        guard let window, window.isVisible, window.attachedSheet == nil else { completionHandler(); return }
        dialog(message).beginSheetModal(for: window) { _ in completionHandler() }
    }
    // The async delegate form avoids SDK-specific completion-block isolation
    // annotations while still using WebKit's public confirmation callback.
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let window, window.isVisible, window.attachedSheet == nil else { return false }
        return await withCheckedContinuation { continuation in
            dialog(message, cancel: true).beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn)
            }
        }
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        guard let window, window.isVisible, window.attachedSheet == nil else { completionHandler(nil); return }
        let alert = dialog(prompt, cancel: true)
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24)); input.stringValue = defaultText ?? ""
        alert.accessoryView = input
        alert.beginSheetModal(for: window) { response in completionHandler(response == .alertFirstButtonReturn ? input.stringValue : nil) }
    }
}
