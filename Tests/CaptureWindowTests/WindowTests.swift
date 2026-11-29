import Testing
import AppKit
import WebKit
import CaptureCore
@testable import CaptureShieldLab

@MainActor struct WindowTests {
    @Test func replacementShellPreservesWebViewDraftImageAndUndo() async throws {
        _ = NSApplication.shared
        let domain = "CaptureShield-shell-test-\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("{{100, 100}, {980, 700}}", forKey: "ChatWindowFrame")
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let controller = ChatWindow(configuration: config, isMain: true,
                                    preferences: ChatPreferences(mode: .normal), defaults: defaults, preview: true)
        defer { controller.closeTestFixture() }
        let old = controller.window!, content = old.contentView!, web = controller.webView
        let store = web.configuration.websiteDataStore
        controller.present(); controller.goHome()
        var loaded = false
        for _ in 0..<100 {
            loaded = (try? await web.evaluateJavaScript("Boolean(document.querySelector('[contenteditable]'))")) as? Bool == true
            if loaded { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(loaded)
        _ = try await web.evaluateJavaScript("const editor=document.querySelector('[contenteditable]');editor.focus();document.execCommand('insertText',false,'Preserved synthetic draft');document.querySelector('#attachments').append(document.createElement('img'))")
        _ = try await web.evaluateJavaScript("document.execCommand('undo')")
        let baselineUndo = try await web.evaluateJavaScript("document.querySelector('[contenteditable]').textContent") as? String
        #expect(baselineUndo == "")
        _ = try await web.evaluateJavaScript("document.execCommand('redo')")
        let frame = old.frame
        old.sharingType = .none
        _ = try await web.evaluateJavaScript("editor.dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true}))")
        await controller.composition.synchronize(in: web)
        #expect(!controller.replaceNormalWindowShell() && controller.window === old)
        _ = try await web.evaluateJavaScript("editor.dispatchEvent(new CompositionEvent('compositionend',{bubbles:true}))")
        await controller.composition.synchronize(in: web)
        #expect(controller.replaceNormalWindowShell())
        #expect(controller.window !== old && controller.window?.contentView === content)
        #expect(controller.webView === web && web.configuration.websiteDataStore === store)
        #expect(controller.window?.frame == frame && controller.window?.minSize == NSSize(width: 640, height: 480))
        #expect(defaults.string(forKey: "ChatWindowFrame") == NSStringFromRect(frame))
        #expect(controller.window?.sharingType == .readOnly)
        #expect(try await web.evaluateJavaScript("document.querySelector('[contenteditable]').textContent") as? String == "Preserved synthetic draft")
        #expect(try await web.evaluateJavaScript("document.querySelector('#attachments').children.length") as? Int == 1)
        #expect(try await web.evaluateJavaScript("sends") as? Int == 0)
        _ = try await web.evaluateJavaScript("document.execCommand('undo')")
        let afterUndo = try await web.evaluateJavaScript("document.querySelector('[contenteditable]').textContent") as? String
        #expect(afterUndo == "")
    }
    @Test func loadedPreviewRestoresNormalSharing() async throws {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let controller = ChatWindow(configuration: config, isMain: false,
                                    preferences: ChatPreferences(mode: .normal), preview: true)
        let priorPolicy = NSApp.activationPolicy()
        defer { controller.closeTestFixture(); PanelSharingProtection.configure(legacy: false); NSApp.setActivationPolicy(priorPolicy) }
        controller.present(); controller.goHome()
        var loaded = false
        for _ in 0..<100 {
            loaded = (try? await controller.webView.evaluateJavaScript("Boolean(document.querySelector('[contenteditable]'))")) as? Bool == true
            if loaded { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(loaded)
        #expect(controller.window?.sharingType == .readOnly)
        controller.window?.orderOut(nil)
        PanelSharingProtection.configure(legacy: true)
        controller.applyPreferences(ChatPreferences(mode: .legacy))
        _ = ApplicationPresentation.apply(.legacy)
        controller.window?.orderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.window?.sharingType == NSWindow.SharingType.none)
        controller.window?.orderOut(nil)
        PanelSharingProtection.configure(legacy: false)
        controller.applyPreferences(ChatPreferences(mode: .normal))
        _ = ApplicationPresentation.apply(.normal)
        controller.window?.orderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.window?.sharingType == .readOnly)
    }
    @Test func confirmationDelegateIsExposedThroughWebKitsPublicSelector() {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let controller = ChatWindow(configuration: config, isMain: false, preview: true)
        defer { controller.closeTestFixture() }
        #expect(controller.responds(to: #selector(WKUIDelegate.webView(_:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:))))
    }
    @Test func savedOuterFrameDoesNotGrowWhenTheNativeTitlebarIsRecreated() {
        _ = NSApplication.shared
        let name = "CaptureShield-frame-test-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let expected = NSRect(x: 100, y: 100, width: 900, height: 600)
        defaults.set(NSStringFromRect(expected), forKey: "ChatWindowFrame")
        for _ in 0..<3 {
            let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
            let controller = ChatWindow(configuration: config, isMain: true, defaults: defaults)
            #expect(controller.window?.frame == expected)
            defaults.set(NSStringFromRect(controller.window!.frame), forKey: "ChatWindowFrame")
            controller.closeTestFixture()
        }
    }
    @Test func chatWindowBehavesLikeARegularWindow() {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let controller = ChatWindow(configuration: config, isMain: false)
        let window = controller.window!
        defer { controller.closeTestFixture() }
        #expect(window is ChatPanel)
        controller.applyPreferences(ChatPreferences(mode: .normal, alwaysOnTop: false))
        #expect(window.level == .normal)
        #expect(window.styleMask.contains([.titled, .closable, .miniaturizable, .resizable]))
        #expect(window.alphaValue == 1)
        #expect(window.minSize == NSSize(width: 640, height: 480))
    }
    @Test func panelPinDoesNotChangeItsCreationStyle() {
        let panel = ChatPanel.make(frame: NSRect(x: 100, y: 100, width: 640, height: 480))
        defer { panel.close() }
        for pin in [true, false, true] {
            panel.applyPin(pin)
            #expect(panel.level == (pin ? .floating : .normal))
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            #expect(!panel.hidesOnDeactivate && panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.collectionBehavior.contains(.canJoinAllSpaces) == pin)
        }
    }
    @Test func legacyResizeKeepsIdentityFrameAndZoomRestoration() {
        _ = NSApplication.shared
        let panel = ChatPanel.make(frame: NSRect(x: 100, y: 100, width: 800, height: 600))
        defer { panel.close() }
        panel.orderFrontRegardless()
        let frame = panel.frame
        for legacy in [true, false, true] {
            panel.applyResizePolicy(legacy: legacy)
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            #expect(panel.styleMask.contains(.resizable) == !legacy)
            #expect(panel.frame == frame)
            #expect(panel.zoomControl?.isEnabled == true)
        }
        panel.zoom(nil)
        #expect(panel.frame != frame)
        panel.zoom(nil)
        #expect(panel.frame == frame)
    }
    @Test func unhandledEscapeDoesNotCloseTheChatPanel() {
        _ = NSApplication.shared
        let panel = ChatPanel.make(frame: NSRect(x: 100, y: 100, width: 640, height: 480))
        defer { panel.close() }
        panel.orderFrontRegardless()
        panel.cancelOperation(nil)
        #expect(panel.isVisible)
    }
    @Test func modeTransitionsIncludePanelsMissingFromDocumentOrdering() {
        _ = NSApplication.shared
        let panel = ChatPanel.make(frame: NSRect(x: 100, y: 100, width: 640, height: 480))
        defer { panel.close() }
        panel.orderFrontRegardless()
        #expect(ChatPanel.visibleOwned([panel], ordered: []).contains(panel))
        #expect(ChatPanel.visibleOwned([panel], ordered: [panel]).count == 1)
        panel.orderOut(nil)
        #expect(ChatPanel.visibleOwned([panel], ordered: []).isEmpty)
    }
    @Test func normalModeAndZoomSurvivePresentationAndSheetConfiguration() {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let controller = ChatWindow(configuration: config, isMain: false)
        defer { controller.closeTestFixture() }
        controller.applyPreferences(ChatPreferences(mode: .normal, zoomPercent: 140))
        controller.present()
        #expect(controller.window?.minSize == NSSize(width: 640, height: 480))
        #expect(controller.window?.sharingType == .readOnly)
        #expect(controller.window?.alphaValue == 1)
        #expect(controller.webView.pageZoom == 1.4)
        let sheet = NSWindow()
        controller.configureAppearance(of: sheet)
        #expect(sheet.sharingType == .readOnly && sheet.alphaValue == 1)
        controller.applyPreferences(ChatPreferences(mode: .legacy, zoomPercent: 70))
        controller.configureAppearance(of: sheet)
        #expect(sheet.sharingType == .none && sheet.alphaValue == 1)
        #expect(controller.webView.pageZoom == 0.7)
        controller.applyPreferences(ChatPreferences(mode: .normal, zoomPercent: 90))
        #expect(controller.window?.sharingType == .readOnly)
        #expect(controller.window?.minSize == NSSize(width: 640, height: 480))
    }
}

@MainActor struct LoginResetTests {
    @Test func stabilityWindowCommandsWhileWebsiteStoreIsClearing() throws {
        _ = NSApplication.shared
        let prefs = FixturePreferences(); defer { prefs.clear() }
        prefs.defaults.set("normal", forKey: "ChatSharingMode")
        let delegate = ChatDelegate(preview: true, defaults: prefs.defaults)
        let store = WKWebsiteDataStore.nonPersistent()
        delegate.installMain(using: store)
        let old = try #require(delegate.main)
        defer { old.closeTestFixture(); delegate.main?.closeTestFixture(); delegate.main?.speech.shutdown() }
        var complete: (@MainActor @Sendable () -> Void)?
        delegate.clearConfirmedLogin { received, done in
            #expect(received === store)
            complete = done
        }
        let done = try #require(complete)
        #expect(delegate.main == nil)
        let item = NSMenuItem(title: "Show / Hide", action: #selector(ChatDelegate.toggleVisibility), keyEquivalent: "")
        let validator: any NSMenuItemValidation = delegate
        #expect(!validator.validateMenuItem(item))
        delegate.toggleVisibility()
        delegate.toggleVisibility()
        done()
        let replacement = try #require(delegate.main)
        #expect(replacement !== old)
        #expect(replacement.webView.configuration.websiteDataStore === store)
        #expect(validator.validateMenuItem(item))
        done()
        #expect(delegate.main === replacement)
        delegate.toggleVisibility()
        delegate.toggleVisibility()
        #expect(replacement.window?.isVisible == true)
    }
}
