import AppKit

/// A single selection inside the owning content view. Arrow keys only move
/// the highlight; an explicit click or Return delivers the choice.
@MainActor final class InlineChoiceList: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private final class ChoiceTable: NSTableView {
        var confirm: (() -> Void)?
        var cancel: (() -> Void)?
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 36, 76:
                if !event.isARepeat { confirm?() }
            case 53: cancel?()
            default: super.keyDown(with: event)
            }
        }
    }
    private let table = ChoiceTable()
    private var titles: [String] = []
    var favorite: ((Int) -> Bool)?
    var toggleFavorite: ((Int) -> Void)?
    var choose: ((Int) -> Void)?
    var cancelChoice: (() -> Void)?
    private(set) var listHeight: CGFloat = 0
    private var height: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        hasVerticalScroller = true; autohidesScrollers = true
        borderType = .lineBorder
        let column = NSTableColumn(identifier: .init("choice"))
        table.addTableColumn(column)
        table.headerView = nil; table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autoresizingMask = [.width]; table.rowHeight = 22
        table.delegate = self; table.dataSource = self
        table.target = self; table.action = #selector(clicked)
        table.confirm = { [weak self] in self?.confirmHighlight() }
        table.cancel = { [weak self] in self?.cancelChoice?() }
        table.setAccessibilityIdentifier("speech-inline-options")
        documentView = table
        height = heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true; isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    func display(_ options: [String], selected: Int, label: String, takeFocus: Bool = true) {
        titles = options; table.reloadData()
        table.setAccessibilityLabel(label)
        listHeight = CGFloat(min(4, options.count)) * (table.rowHeight + table.intercellSpacing.height) + 4
        height.constant = listHeight; isHidden = false
        let row = options.indices.contains(selected) ? selected : 0
        if options.indices.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        if takeFocus { window?.makeFirstResponder(table) }
    }
    func dismiss() {
        isHidden = true; titles = []; table.reloadData()
        height.constant = 0; listHeight = 0
    }
    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard titles.indices.contains(row) else { return nil }
        let label = NSTextField(labelWithString: titles[row])
        label.lineBreakMode = .byTruncatingMiddle
        label.allowsExpansionToolTips = false
        guard let favorite else { return label }
        let pinned = favorite(row)
        let star = NSButton(title: pinned ? "★" : "☆", target: self, action: #selector(starClicked(_:)))
        star.bezelStyle = .inline; star.tag = row
        star.setAccessibilityLabel((pinned ? "Remove favorite " : "Favorite ") + titles[row])
        star.setAccessibilityIdentifier("source-star-\(row)")
        return NSStackView(views: [star, label])
    }
    @objc private func clicked() {
        if titles.indices.contains(table.clickedRow) { choose?(table.clickedRow) }
    }
    @objc private func starClicked(_ sender: NSButton) {
        guard titles.indices.contains(sender.tag) else { return }
        toggleFavorite?(sender.tag)
    }
    func step(_ delta: Int) {
        guard !titles.isEmpty else { return }
        let row = max(0, min(titles.count - 1, table.selectedRow + delta))
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
    var highlight: Int { table.selectedRow }
    func confirmHighlight() {
        if titles.indices.contains(table.selectedRow) { choose?(table.selectedRow) }
    }
}
