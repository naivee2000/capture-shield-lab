import AppKit

/// Refresh before tracking the native menu; its rows stay fixed while open.
@MainActor final class AudioSourcePopUp: NSPopUpButton {
    var openPicker: (() -> Void)?
    override func mouseDown(with event: NSEvent) { if isEnabled { openPicker?() } }
    override func performClick(_ sender: Any?) { if isEnabled { openPicker?() } }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        openPicker?(); return true
    }
    override func keyDown(with event: NSEvent) {
        if [36, 49, 76, 125, 126].contains(event.keyCode) { performClick(nil) }
        else { super.keyDown(with: event) }
    }
}

/// Plain in-window search editor. Let the input method consume keys while
/// composing; never interpret candidate confirmation as source selection.
@MainActor final class AudioSourceSearch: NSTextView {
    var moveHighlight: ((Int) -> Void)?
    var confirm: (() -> Void)?
    var cancelSearch: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { super.keyDown(with: event); return }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            super.keyDown(with: event); return
        }
        switch event.keyCode {
        case 36, 76: if !event.isARepeat { confirm?() }
        case 125: moveHighlight?(1)
        case 126: moveHighlight?(-1)
        case 53: cancelSearch?()
        default: super.keyDown(with: event)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func rightMouseDown(with event: NSEvent) {}
}
