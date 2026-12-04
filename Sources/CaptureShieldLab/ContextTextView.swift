import AppKit

/// Both editors keep AppKit's text editing and selection. Legacy presents
/// commands as siblings of the scroll view in the same content hierarchy.
@MainActor final class ContextTextView: NSTextView {
    var usesInlineActions = false {
        didSet { if !usesInlineActions { dismissActions() } }
    }
    var actionsChanged: (() -> Void)?
    private lazy var cutButton = action("Cut", #selector(cutSelection))
    private lazy var copyButton = action("Copy", #selector(copySelection))
    private lazy var pasteButton = action("Paste", #selector(pasteText))
    private lazy var selectButton = action("Select All", #selector(selectText))
    private lazy var doneButton = action("Done", #selector(done))
    private(set) lazy var actions: NSStackView = {
        let row = NSStackView(views: [cutButton, copyButton, pasteButton, selectButton, doneButton])
        row.spacing = 6; row.isHidden = true
        row.setAccessibilityIdentifier("inline-text-actions")
        return row
    }()
    private func action(_ title: String, _ selector: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: selector)
        button.controlSize = .small
        button.setAccessibilityIdentifier("inline-text-" + title.lowercased().replacingOccurrences(of: " ", with: "-"))
        return button
    }
    override func rightMouseDown(with event: NSEvent) {
        if usesInlineActions { showActions() } else { super.rightMouseDown(with: event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        if usesInlineActions { showActions(); return nil }
        return super.menu(for: event)
    }
    override func accessibilityPerformShowMenu() -> Bool {
        guard usesInlineActions else { return super.accessibilityPerformShowMenu() }
        showActions(); return !actions.isHidden
    }
    override func cancelOperation(_ sender: Any?) {
        if !actions.isHidden && !hasMarkedText() { dismissActions() } else { super.cancelOperation(sender) }
    }
    private func showActions() {
        guard isSelectable, !hasMarkedText() else { return }
        window?.makeFirstResponder(self)
        cutButton.isHidden = !isEditable; pasteButton.isHidden = !isEditable
        copyButton.isEnabled = selectedRange().length > 0; cutButton.isEnabled = copyButton.isEnabled
        selectButton.isEnabled = !string.isEmpty
        if actions.isHidden {
            actions.isHidden = false
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: NSTextView.didChangeSelectionNotification, object: self)
            actionsChanged?()
        }
    }
    @objc private func selectionChanged() {
        copyButton.isEnabled = selectedRange().length > 0; cutButton.isEnabled = copyButton.isEnabled
    }
    func dismissActions() {
        guard !actions.isHidden else { return }
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: self)
        actions.isHidden = true; actionsChanged?()
    }
    @objc private func cutSelection() { if isEditable { cut(nil) }; done() }
    @objc private func copySelection() { copy(nil); done() }
    @objc private func pasteText() { if isEditable { paste(nil) }; done() }
    @objc private func selectText() { window?.makeFirstResponder(self); selectAll(nil); selectionChanged() }
    @objc private func done() { dismissActions(); window?.makeFirstResponder(self) }
}
