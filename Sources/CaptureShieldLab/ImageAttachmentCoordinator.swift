import AppKit
import WebKit
import CaptureCore

@MainActor final class ImageAttachmentCoordinator: NSObject, WKScriptMessageHandler {
    enum Phase: Equatable { case idle, preparing, ready, handedToPage, visible, needsReview, failed }
    @MainActor private final class Transfer {
        let id = UUID()
        let preview: ImagePreview
        let encoding: Task<Data, Error>
        let originalDocument: Task<String?, Never>
        var revision = 0
        var document: String?
        var data: Data?
        var handed = false
        var claimed = false
        var deadline: Task<Void, Never>?
        init(preview: ImagePreview, pixels: CGImage, owner: ChatWindow) {
            originalDocument = Task { await AttachmentPageBridge.context(in: owner.webView, preview: owner.preview) }
            self.preview = preview; self.encoding = preview.encoding(for: pixels)
        }
    }
    private weak var owner: ChatWindow?
    private var editor: ImagePreview?
    private var parkedEditor: ImagePreview?
    private var active: Transfer?
    private var waiting: Transfer?
    private var recovery: Transfer?
    private var store: AttachmentTemporaryStore?
    private var returnGate = ImageReturnGate()
    private(set) var phase: Phase = .idle
    var image: CGImage? { (editor ?? recovery?.preview ?? waiting?.preview ?? active?.preview)?.canvas.image }
    var isPreviewPresented: Bool { editor != nil }
    var chooserID: UUID? { active?.id }
    init(owner: ChatWindow) {
        self.owner = owner
        super.init()
        owner.webView.configuration.userContentController.add(self, contentWorld: ChatPageAdapter.world, name: "captureShieldImageEvent")
    }
    func handleReturn(_ event: NSEvent, marked: Bool, modal: Bool) -> Bool {
        guard let key = ImageReturnGate.key(for: event) else { return false }
        let action = returnGate.action(type: event.type, key: key, modifiers: event.modifierFlags,
            repeatKey: event.isARepeat, preview: isPreviewPresented,
            pending: !isPreviewPresented && (active != nil || waiting != nil || recovery != nil),
            canConfirm: editor?.canConfirm == true, marked: marked, modal: modal)
        WindowDiagnostics.activeTest?.noteImageKey(event, phase: String(describing: phase),
            action: String(describing: action), marked: marked, modal: modal, preview: isPreviewPresented)
        if action == .confirm { editor?.addImage() }
        return action != .pass
    }
    func prepare(_ image: CGImage) {
        if let recovery, editor === recovery.preview, !recovery.handed { self.recovery = nil }
        let view = ImagePreview(image: image)
        view.startWarming()
        view.cancel = { [weak self, weak view] in
            guard let self, let view, self.editor === view else { return }
            self.owner?.cancelScreenshot()
            self.dismissEditor()
            if let recovery = self.recovery, recovery.preview === view && !recovery.handed { self.acknowledge() }
            else { self.restoreParkedEditor() }
        }
        view.acknowledge = { [weak self] in self?.acknowledge() }
        view.retake = { [weak owner] in owner?.captureScreenshot() }
        view.add = { [weak self, weak view] pixels in
            guard let self, let view, self.editor === view else { return }
            self.confirm(cropped: pixels)
        }
        if active == nil && recovery == nil { phase = .idle }
        present(view)
    }
    private func present(_ view: ImagePreview) {
        guard let owner, let root = owner.window?.contentView else { return }
        dismissEditor()
        editor = view; view.busy(false)
        view.autoresizingMask = [.width, .height]; root.addSubview(view); updateLayout()
        owner.closeCommands(); owner.speechPane.dismissTransientControls()
        owner.window?.makeFirstResponder(view)
    }
    private func dismissEditor() {
        guard let editor else { return }
        if owner?.window?.firstResponder === editor { owner?.window?.makeFirstResponder(owner?.webView) }
        editor.removeFromSuperview(); self.editor = nil
    }
    func setCaptureBusy(_ busy: Bool) { editor?.busy(busy) }
    func showCaptureFailure(_ message: String) { editor?.captureFailed(message) }
    func updateLayout() {
        guard let root = owner?.window?.contentView, let editor else { return }
        var rect = root.bounds; rect.size.width = max(0, rect.width - (owner?.contentTrailingInset ?? 0))
        editor.frame = rect
    }
    func showPreview() {
        if let recovery {
            if let editor, editor !== recovery.preview { parkedEditor = editor }
            present(recovery.preview)
            if recovery.handed { recovery.preview.reviewUncertain() }
            return
        }
        if let editor { present(editor); return }
        if let active, !active.handed, waiting == nil {
            retire(active); self.active = nil; phase = .idle; present(active.preview)
        } else if active != nil {
            owner?.setStatus("Image already handed to the page or queued. Check the chat attachment.")
        }
    }
    func confirm(cropped pixels: CGImage) {
        guard let view = editor else { return }
        if let recovery, recovery.preview !== view {
            view.busy(false)
            view.showMessage("Check the previous attachment first. Use Images → Review prepared image.")
            return
        }
        guard waiting == nil || recovery?.preview === view else {
            view.busy(false); view.showMessage("One crop is queued. Keep this preview until the earlier images are ready.")
            return
        }
        if let recovery { retire(recovery); self.recovery = nil }
        guard let owner else { return }
        let transfer = Transfer(preview: view, pixels: pixels, owner: owner)
        dismissEditor()
        owner.window?.makeFirstResponder(owner.webView)
        if active != nil {
            waiting = transfer
            owner.setStatus("Crop queued after the previous image. Nothing was sent.")
        } else { begin(transfer) }
        restoreParkedEditor()
    }
    private func restoreParkedEditor() {
        if let parkedEditor { self.parkedEditor = nil; present(parkedEditor) }
    }
    private func begin(_ item: Transfer) {
        active = item; phase = .preparing
        Task { [weak self] in
            guard let self, let owner, active === item else { return }
            do {
                let data = try await item.encoding.value
                guard active === item else { return }
                guard let document = await item.originalDocument.value else {
                    throw ImageInputError.message("Open a ChatGPT chat with an available image attachment control, then try again. No image was uploaded.")
                }
                guard active === item else { return }
                item.document = document; item.data = data; phase = .ready
                let installed = await AttachmentPageBridge.request(in: owner.webView, preview: owner.preview, id: item.id, document: document)
                guard active === item else { return }
                guard installed else {
                    fail(item, "Could not safely open this attachment control. Check the page and review the crop before retrying."); return
                }
                if phase == .ready {
                    owner.setStatus("Waiting for the file chooser. If needed, choose ChatGPT’s + → Add photos & files.")
                }
                item.deadline = Task { [weak self, weak item] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    guard let self, let item, active === item else { return }
                    fail(item, item.handed ? "Image handed to the page. Check the chat; use Images → Review prepared image only if needed." :
                            "No file chooser callback. Review the crop or use the webpage attachment control.")
                }
            } catch {
                if active === item { fail(item, error.localizedDescription) }
            }
        }
    }
    private func retire(_ item: Transfer) {
        item.deadline?.cancel(); item.deadline = nil; item.data = nil
        if let webView = owner?.webView {
            Task { await AttachmentPageBridge.cancel(in: webView, id: item.id) }
        }
    }
    private func fail(_ item: Transfer, _ message: String, reportedError: Bool = false) {
        guard active === item else { return }
        // Keep an issued file's observer alive for a late thumbnail or a
        // confirmed removal. Its immutable ID cannot operate on another crop.
        if item.handed { item.deadline?.cancel(); item.deadline = nil }
        else { retire(item) }
        active = nil; recovery = item; phase = item.handed && !reportedError ? .needsReview : .failed
        owner?.setStatus(message)
        // Never bring an accepted image back on top of the chat or a newer crop.
        if !item.handed && editor == nil && waiting == nil && owner?.window?.isVisible == true {
            present(item.preview); item.preview.showMessage(message)
        }
    }
    private func acknowledge() {
        if editor === recovery?.preview { dismissEditor() }
        let uncertainDraft = recovery?.handed == true
        if let recovery { retire(recovery) }
        recovery = nil; restoreParkedEditor()
        if uncertainDraft && waiting != nil { reviewQueuedCrop() }
        else { next() }
    }
    private func reviewQueuedCrop() {
        recovery = waiting; waiting = nil; phase = .needsReview
        owner?.setStatus("Check the current draft. Use Images → Review prepared image to confirm the queued crop again.")
    }
    private func next() {
        if let item = waiting {
            waiting = nil; begin(item)
        } else { phase = .idle }
    }
    func supply(to frame: WKFrameInfo, requestID: UUID?) async -> [URL]? {
        guard let owner, frame.isMainFrame, AttachmentPolicy.allows(frame.request.url, preview: owner.preview),
              owner.preview || (frame.securityOrigin.protocol == "https" && frame.securityOrigin.host == "chatgpt.com") else { return nil }
        let item = active
        let filename = requestID.map { "image-\($0).png" }
        let granted = await AttachmentPageBridge.claim(in: owner.webView, id: requestID, document: item?.document, filename: filename)
        guard granted, let item, active === item, item.id == requestID, phase == .ready, !item.claimed,
              owner.window?.isVisible == true, let data = item.data else { return nil }
        item.claimed = true
        do {
            if store == nil { store = try AttachmentTemporaryStore() }
            let url = try store!.writePNG(data, id: item.id)
            item.data = nil; item.handed = true; phase = .handedToPage
            return [url]
        } catch { fail(item, "Could not write this image. Nothing was added."); return nil }
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let owner, message.webView === owner.webView, message.frameInfo.isMainFrame,
              AttachmentPolicy.allows(owner.webView.url, preview: owner.preview),
              let body = message.body as? [String:String], let item = active ?? recovery, body["id"] == item.id.uuidString,
              body["doc"] == item.document, let raw = body["value"], let event = AttachmentPageBridge.Observation(rawValue: raw) else { return }
        item.revision += 1
        let revision = item.revision
        switch event {
        case .advance:
            if phase == .ready { Task { await AttachmentPageBridge.advance(in: owner.webView, id: item.id) } }
        case .pending: break
        case .stale, .failed:
            fail(item, event == .failed ? "The page reports an upload error. Check the chat and review the crop." :
                     "The composer changed before confirmation. Check the attachment before retrying.", reportedError: event == .failed)
        case .sent, .removed:
            guard item.handed else { return }
            if editor === item.preview { dismissEditor(); restoreParkedEditor() }
            retire(item); active = nil; recovery = nil
            if event == .sent && waiting != nil { reviewQueuedCrop() }
            else { next() }
        case .uploading:
            if item.handed { owner.setStatus("Image attached. Waiting for the webpage to enable sending…") }
        case .visible:
            guard item.handed else { return }
            Task {
                guard active === item || recovery === item else { return }
                if editor === item.preview { dismissEditor(); restoreParkedEditor() }
                if waiting == nil && editor == nil && owner.window?.isKeyWindow == true,
                   owner.window?.firstResponder === owner.webView || (owner.window?.firstResponder as? NSView)?.isDescendant(of: owner.webView) == true {
                    await AttachmentPageBridge.focus(in: owner.webView, id: item.id)
                }
                guard (active === item || recovery === item), item.revision == revision else { return }
                retire(item); active = nil; recovery = nil
                if waiting != nil { next() }
                else { phase = .visible; owner.setStatus("Image ready. Press Return in the chat to send.") }
            }
        }
    }
    func invalidate() {
        if let active { retire(active) }
        if let recovery { retire(recovery) }
        active = nil; waiting = nil; recovery = nil; parkedEditor = nil; phase = .idle
        dismissEditor()
    }
    func close() {
        invalidate(); store?.close(); store = nil
        owner?.webView.configuration.userContentController.removeScriptMessageHandler(forName: "captureShieldImageEvent", contentWorld: ChatPageAdapter.world)
    }
}
