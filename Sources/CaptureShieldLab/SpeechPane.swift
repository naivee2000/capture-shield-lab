import AppKit
import CaptureCore

@MainActor final class SpeechPane: NSView, NSTextViewDelegate {
    static let compactHeight: CGFloat = 36
    let source = NSPopUpButton()
    let language = NSPopUpButton()
    let status = NSTextField(wrappingLabelWithString: "Choose an audio source. Browser audio may include other tabs. Microphone is off.")
    let result = ContextTextView()
    let record = NSButton(title: "Record", target: nil, action: nil)
    let prepare = NSButton(title: "Prepare language", target: nil, action: nil)
    let refresh = NSButton(title: "", target: nil, action: nil)
    let add = NSButton(title: "Add to Chat", target: nil, action: nil)
    let discard = NSButton(title: "Cancel", target: nil, action: nil)
    let review = NSButton(title: "Review transcript", target: nil, action: nil)
    let reviewSelection = NSPopUpButton()
    let sourceButton = NSButton(title: "Choose source", target: nil, action: nil)
    let reviewButton = NSButton(title: "Pending text", target: nil, action: nil)
    let languageSegments = NSSegmentedControl(labels: TranscriptionLanguage.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    let choices = InlineChoiceList()
    private enum Choice { case source, review }
    private var openChoice: Choice?
    private var legacy = false
    private var loadedSources = false
    private let summary = NSTextField(labelWithString: "Ready")
    private let clock = NSTextField(labelWithString: "00:00 / 02:00")
    private let settings = NSButton(image: NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Audio settings")!, target: nil, action: nil)
    private let details = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Transcription details")!, target: nil, action: nil)
    private let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close transcription panel")!, target: nil, action: nil)
    private let scroll = NSScrollView()
    private let stack = NSStackView()
    private var settingsRow: NSStackView!
    private var resultButtons: NSStackView!
    private var editorHeight: NSLayoutConstraint!
    private var phase: SpeechSessionState.Phase = .idle
    private var busy = false
    private var error = false
    private var sourceName = ""
    private(set) var settingsExpanded = false
    private(set) var transcriptExpanded = false
    private(set) var detailsExpanded = false
    private(set) var preferredHeight: CGFloat = compactHeight
    var reviewSelectionAction: ((String?) -> Void)?
    var recordAction: (() -> Void)?
    var prepareAction: (() -> Void)?
    var refreshAction: (() -> Void)?
    var addAction: (() -> Void)?
    var discardAction: (() -> Void)?
    var sourceAction: (() -> Void)?
    var languageAction: (() -> Void)?
    let languageState = NSTextField(labelWithString: "Not checked")
    var closeAction: (() -> Void)?
    var editAction: ((String) -> Void)?
    var heightChanged: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        language.addItems(withTitles: TranscriptionLanguage.allCases.map(\.title))
        source.setAccessibilityLabel("Audio source application"); language.setAccessibilityLabel("Transcription language")
        source.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        source.target = self; source.action = #selector(sourceSelected)
        language.target = self; language.action = #selector(languageSelected)
        languageState.font = .systemFont(ofSize: 11)
        languageState.lineBreakMode = .byTruncatingTail
        languageState.setAccessibilityIdentifier("speech-language-readiness")
        languageState.setAccessibilityLabel("On-device language readiness")
        prepare.setAccessibilityIdentifier("speech-prepare")
        sourceButton.setAccessibilityLabel("Audio source application"); sourceButton.setAccessibilityIdentifier("speech-inline-source")
        reviewButton.setAccessibilityLabel("Transcript delivery status"); reviewButton.setAccessibilityIdentifier("speech-inline-review")
        languageSegments.setAccessibilityLabel("Transcription language"); languageSegments.setAccessibilityIdentifier("speech-inline-language")
        sourceButton.target = self; sourceButton.action = #selector(showSources)
        reviewButton.target = self; reviewButton.action = #selector(showReviews)
        languageSegments.target = self; languageSegments.action = #selector(selectSegment)
        choices.choose = { [weak self] in self?.commitChoice($0) }
        choices.cancelChoice = { [weak self] in self?.closeChoices(restoreFocus: true) }
        sourceButton.lineBreakMode = .byTruncatingMiddle
        sourceButton.allowsExpansionToolTips = false
        sourceButton.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        sourceButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        [sourceButton, reviewButton, languageSegments].forEach { $0.controlSize = .small }
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh sources")
        refresh.setAccessibilityLabel("Refresh sources"); refresh.toolTip = "Refresh audio applications"
        let bindings: [(NSButton, Selector)] = [(record, #selector(recordClicked)), (prepare, #selector(prepareClicked)),
            (refresh, #selector(refreshClicked)), (add, #selector(addClicked)), (discard, #selector(discardClicked)),
            (review, #selector(toggleTranscript)), (settings, #selector(toggleSettings)), (details, #selector(toggleDetails)), (close, #selector(closePanel))]
        for (button, action) in bindings { button.target = self; button.action = action }
        record.setAccessibilityIdentifier("speech-record"); discard.setAccessibilityIdentifier("speech-cancel")
        review.setAccessibilityIdentifier("speech-review"); add.setAccessibilityIdentifier("speech-add")
        summary.setAccessibilityIdentifier("speech-summary"); status.setAccessibilityIdentifier("speech-status")
        result.setAccessibilityIdentifier("speech-text"); settings.setAccessibilityIdentifier("speech-settings")
        for control in [source, language, refresh, prepare, close, record, add, discard, review, settings, details] as [NSControl] {
            control.controlSize = .small; control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [summary, clock] { label.font = .systemFont(ofSize: 12) }
        summary.lineBreakMode = .byTruncatingMiddle
        summary.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        clock.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        clock.setContentCompressionResistancePriority(.required, for: .horizontal)
        clock.setAccessibilityLabel("Recording elapsed time")
        let row = NSStackView(views: [record, summary, clock, review, discard, settings, details, close]); row.spacing = 6
        row.heightAnchor.constraint(equalToConstant: 28).isActive = true
        settingsRow = NSStackView(views: [source, sourceButton, language, languageSegments, refresh, prepare, languageState]); settingsRow.spacing = 8
        status.font = .systemFont(ofSize: 12); status.maximumNumberOfLines = 3
        status.setAccessibilityLabel("Transcription details")
        result.isEditable = false; result.isSelectable = true; result.font = .systemFont(ofSize: 13)
        result.isRichText = false; result.importsGraphics = false; result.allowsUndo = true
        result.setAccessibilityLabel("Local transcript"); result.delegate = self
        result.drawsBackground = false
        result.isAutomaticSpellingCorrectionEnabled = false; result.isAutomaticTextReplacementEnabled = false
        scroll.documentView = result; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.borderType = .lineBorder
        result.isVerticallyResizable = true; result.autoresizingMask = [.width]; result.textContainer?.widthTracksTextView = true
        reviewSelection.setAccessibilityIdentifier("speech-review-selection")
        reviewSelection.setAccessibilityLabel("Transcript delivery status")
        reviewSelection.controlSize = .small
        reviewSelection.target = self; reviewSelection.action = #selector(reviewSelectionChanged)
        resultButtons = NSStackView(views: [reviewSelection, reviewButton, add]); resultButtons.spacing = 8
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
        [row, settingsRow!, status, scroll, resultButtons!, result.actions, choices].forEach { stack.addArrangedSubview($0) }
        result.actionsChanged = { [weak self] in self?.refreshLayout() }
        stack.translatesAutoresizingMaskIntoConstraints = false; addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.widthAnchor.constraint(equalTo: stack.widthAnchor), status.widthAnchor.constraint(equalTo: stack.widthAnchor),
            choices.widthAnchor.constraint(equalTo: stack.widthAnchor),
            settingsRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor), scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)])
        editorHeight = scroll.heightAnchor.constraint(equalToConstant: 96); editorHeight.isActive = true
        add.isEnabled = false; refreshLayout()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(phase: SpeechSessionState.Phase, busy: Bool, inserting: Bool, uncertain: Bool, sourceName: String?, recordEnabled: Bool? = nil, pendingEditable: Bool? = nil) {
        self.phase = phase; self.busy = busy; self.sourceName = sourceName ?? selectedAudioSource?.name ?? "Choose source"
        let idle = (phase == .idle || phase == .ready) && !busy && !inserting
        let recording = phase == .recording
        record.title = recording ? "Stop" : "Record"; record.isEnabled = recordEnabled ?? (idle || recording)
        source.isEnabled = idle; language.isEnabled = idle; refresh.isEnabled = idle; prepare.isEnabled = idle
        let editable = (pendingEditable ?? (phase == .ready)) && !inserting && !uncertain
        if result.isEditable != editable { result.isEditable = editable }
        add.isEnabled = idle && !result.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !inserting && !uncertain
        discard.isEnabled = !inserting
        discard.title = phase == .blocked ? "Retry recovery" : (idle ? "Discard" : "Cancel")
        // Selecting all and replacing a retained transcript must not collapse
        // the editor at the moment the user deletes the old text.
        if result.string.isEmpty && !editable { transcriptExpanded = false }
        if !idle { dismissTransientControls(); settingsExpanded = false }
        switch phase {
        case .idle: summary.stringValue = busy ? "Preparing…" : (error ? "Needs attention" : "Ready · \(self.sourceName)")
        case .preparing: summary.stringValue = "Preparing · \(self.sourceName)"
        case .recording: summary.stringValue = "Recording · \(self.sourceName)"
        case .stopping: summary.stringValue = "Stopping capture…"
        case .transcribing: summary.stringValue = "Transcribing on this Mac…"
        case .recovering: summary.stringValue = "Finishing cleanup…"
        case .blocked: summary.stringValue = "Capture needs recovery"
        case .inserting: summary.stringValue = "Adding to draft…"
        case .ready: summary.stringValue = inserting ? "Adding to draft…" : (error ? "Review required" : "Transcript retained")
        }
        summary.toolTip = legacy ? nil : self.sourceName + " · " + (language.titleOfSelectedItem ?? "")
        refreshLayout()
    }
    func showMessage(_ text: String, error: Bool = false) {
        self.error = error; status.stringValue = text; details.toolTip = legacy ? nil : text
        details.image = NSImage(systemSymbolName: error ? "exclamationmark.circle" : "info.circle", accessibilityDescription: "Transcription details")
        if phase == .idle { summary.stringValue = busy ? "Preparing…" : (error ? "Needs attention" : "Ready · \(sourceName)") }
        if error && phase == .ready { summary.stringValue = "Review required" }
        if phase == .preparing { summary.stringValue = text }
        refreshLayout()
    }
    func setElapsed(_ seconds: Int) {
        clock.stringValue = String(format: "%02d:%02d / 02:00", seconds / 60, seconds % 60)
    }
    func setTranscript(_ text: String) {
        // No assignment while editing unless the content actually changed.
        if result.string != text { result.string = text; result.undoManager?.removeAllActions() }
        if text.isEmpty && !result.isEditable { transcriptExpanded = false }
        refreshLayout()
    }
    func textDidChange(_ notification: Notification) {
        guard result.isEditable else { return }
        editAction?(result.string)
    }
    func resizeForContentHeight(_ height: CGFloat) {
        let next = min(120, max(48, height * 0.25))
        if editorHeight.constant != next { editorHeight.constant = next; refreshLayout() }
    }
    private func refreshLayout() {
        let pending = !result.string.isEmpty
        clock.isHidden = phase != .recording
        review.isHidden = !pending && !transcriptExpanded
        review.title = transcriptExpanded ? "Hide transcript" : "Review transcript"
        discard.isHidden = phase == .idle && !busy && !pending
        settings.isEnabled = (phase == .idle || phase == .ready) && !busy
        settingsRow.isHidden = !settingsExpanded
        status.isHidden = !detailsExpanded
        scroll.isHidden = !transcriptExpanded
        resultButtons.isHidden = !transcriptExpanded
        if !transcriptExpanded { result.dismissActions() }
        source.isHidden = legacy; language.isHidden = legacy
        sourceButton.isHidden = !legacy; languageSegments.isHidden = !legacy
        sourceButton.title = source.titleOfSelectedItem ?? "Choose source"
        sourceButton.setAccessibilityValue(sourceButton.title)
        sourceButton.isEnabled = source.isEnabled && source.numberOfItems > 0
        languageSegments.selectedSegment = language.indexOfSelectedItem
        languageSegments.isEnabled = language.isEnabled
        reviewSelection.isHidden = legacy || reviewSelection.numberOfItems < 2
        reviewButton.isHidden = !legacy || reviewSelection.numberOfItems < 2
        reviewButton.title = reviewSelection.titleOfSelectedItem ?? "Pending text"
        settings.toolTip = settingsExpanded ? "Close audio settings" : "Audio source, language and preparation"
        let next = Self.compactHeight + (settingsExpanded ? 32 : 0) + (detailsExpanded ? 56 : 0)
            + (transcriptExpanded ? editorHeight.constant + 32 : 0) + (openChoice == nil ? 0 : choices.listHeight + 4)
            + (result.actions.isHidden ? 0 : 28)
        if preferredHeight != next { preferredHeight = next; heightChanged?() }
    }
    func setSharingMode(_ mode: ChatSharingMode) {
        let next = mode == .legacy
        guard next != legacy else { return }
        closeChoices(); legacy = next
        result.usesInlineActions = next
        summary.toolTip = next ? nil : sourceName + " · " + (language.titleOfSelectedItem ?? "")
        details.toolTip = next ? nil : status.stringValue
        refreshLayout()
    }
    func closeChoices(restoreFocus: Bool = false) {
        guard let previous = openChoice else { return }
        openChoice = nil; choices.dismiss(); refreshLayout()
        if restoreFocus { window?.makeFirstResponder(previous == .source ? sourceButton : reviewButton) }
    }
    func dismissTransientControls() { closeChoices(); result.dismissActions() }
    private func show(_ choice: Choice) {
        guard legacy else { return }
        if openChoice == choice { closeChoices(restoreFocus: true); return }
        let control = choice == .source ? source : reviewSelection
        guard control.isEnabled, control.numberOfItems > 0 else { return }
        result.dismissActions()
        openChoice = choice
        choices.display(control.itemTitles, selected: control.indexOfSelectedItem,
                        label: choice == .source ? "Audio sources" : "Transcript segments")
        refreshLayout()
    }
    @objc private func showSources() { show(.source) }
    @objc private func showReviews() { show(.review) }
    private func commitChoice(_ index: Int) {
        guard let choice = openChoice else { return }
        let control = choice == .source ? source : reviewSelection
        guard control.itemArray.indices.contains(index), control.isEnabled else { closeChoices(); return }
        control.selectItem(at: index); closeChoices(restoreFocus: true)
        if choice == .source { sourceSelected() } else { reviewSelectionChanged() }
    }
    @objc private func selectSegment() {
        closeChoices()
        language.selectItem(at: languageSegments.selectedSegment)
        languageSelected()
    }
    func showSourceSettings() {
        if !settingsExpanded { toggleSettings() }
    }
    @objc func toggleSettings() {
        closeChoices()
        settingsExpanded.toggle(); transcriptExpanded = false; detailsExpanded = false; refreshLayout()
    }
    @objc func toggleTranscript() {
        closeChoices()
        guard !result.string.isEmpty || transcriptExpanded else { return }
        transcriptExpanded.toggle(); settingsExpanded = false; detailsExpanded = false; refreshLayout()
    }
    @objc private func toggleDetails() {
        closeChoices()
        detailsExpanded.toggle(); settingsExpanded = false; transcriptExpanded = false; refreshLayout()
    }
    func setReviewItems(_ identifiers: [String], selected: String?) {
        let existing = reviewSelection.itemArray.compactMap { $0.representedObject as? String }
        if existing != identifiers || reviewSelection.numberOfItems == 0 {
            if openChoice == .review { closeChoices() }
            reviewSelection.removeAllItems(); reviewSelection.addItem(withTitle: "Pending text")
            for (index, id) in identifiers.enumerated() {
                reviewSelection.addItem(withTitle: "Check draft · segment \(index + 1)")
                reviewSelection.lastItem?.representedObject = id
            }
        }
        reviewSelection.selectItem(at: selected.flatMap { identifiers.firstIndex(of: $0).map { $0 + 1 } } ?? 0)
    }
    @objc private func reviewSelectionChanged() { reviewSelectionAction?(reviewSelection.selectedItem?.representedObject as? String) }
    var selectedAudioSource: AudioSource? { source.selectedItem?.representedObject as? AudioSource }
    func setSources(_ sources: [AudioSource], savedBundle: String?) {
        if openChoice == .source { closeChoices() }
        let prior = selectedAudioSource
        let counts = Dictionary(grouping: sources, by: \.name).mapValues(\.count)
        let menu = NSMenu()
        for audio in sources {
            let title = audio.name + ((counts[audio.name] ?? 0) > 1 ? " (PID \(audio.pid))" : "")
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = audio; menu.addItem(item)
        }
        source.menu = menu
        let matches = menu.items.filter { ($0.representedObject as? AudioSource)?.bundleID == savedBundle }
        if let prior {
            source.select(menu.items.first { ($0.representedObject as? AudioSource).map { $0.bundleID == prior.bundleID && $0.pid == prior.pid } == true })
        } else {
            source.select(!loadedSources && matches.count == 1 ? matches[0] : nil)
        }
        loadedSources = true
        refreshLayout()
    }
    @objc private func recordClicked() { recordAction?() }
    @objc private func prepareClicked() { prepareAction?() }
    @objc private func refreshClicked() { refreshAction?() }
    @objc private func addClicked() { addAction?() }
    @objc private func discardClicked() { discardAction?() }
    @objc private func sourceSelected() { sourceAction?() }
    @objc private func languageSelected() { languageAction?() }
    @objc private func closePanel() { closeAction?() }
}
