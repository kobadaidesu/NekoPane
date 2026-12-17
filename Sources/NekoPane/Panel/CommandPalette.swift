import AppKit

@MainActor
final class CommandPalette: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    struct Entry {
        let title: String
        let keys: String
        let run: () -> Void

        init(_ title: String, _ keys: String = "", run: @escaping () -> Void) {
            self.title = title
            self.keys = keys
            self.run = run
        }
    }

    let search = NSSearchField()
    private let list = NSTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: localized("No results", "該当する項目がありません"))
    private let resultsTop: CGFloat = 54
    private var verticalPadding: CGFloat { resultsTop + 12 }
    var preferredHeight: CGFloat { verticalPadding + 7 * list.rowHeight }
    private var all: [Entry] = []
    private var filtered: [Entry] = []
    var dismiss: (() -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        search.font = .systemFont(ofSize: 17)
        search.controlSize = .large
        search.focusRingType = .none
        search.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("action"))
        column.resizingMask = .autoresizingMask
        list.addTableColumn(column)
        list.setAccessibilityLabel(localized("Search results", "検索結果"))
        list.headerView = nil
        list.rowHeight = 32
        list.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        list.selectionHighlightStyle = .regular
        list.backgroundColor = .clear
        list.style = .plain
        list.delegate = self
        list.dataSource = self
        list.target = self
        list.action = #selector(choose)
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        addSubview(search)
        addSubview(scroll)
        addSubview(empty)
        isHidden = true
    }

    func present(_ actions: [Entry], prompt: String) {
        all = actions
        search.stringValue = ""
        search.placeholderString = prompt
        search.setAccessibilityLabel(prompt)
        isHidden = false
        filter()
        window?.makeFirstResponder(search)
    }

    func close() {
        all.removeAll()
        filtered.removeAll()
        list.reloadData()
        isHidden = true
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    private func filter() {
        let query = search.stringValue
        filtered = all.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        list.reloadData()
        scroll.isHidden = filtered.isEmpty
        empty.isHidden = !filtered.isEmpty
        if !filtered.isEmpty {
            list.selectRowIndexes([0], byExtendingSelection: false)
            list.scrollRowToVisible(0)
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard !isHidden, (search.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
        switch event.keyCode {
        case 53: dismiss?()
        case 36, 76: choose()
        case 125, 126:
            guard !filtered.isEmpty else { return true }
            let amount = event.keyCode == 125 ? 1 : -1
            let next = (list.selectedRow + amount + filtered.count) % filtered.count
            list.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            list.scrollRowToVisible(next)
        default: return false
        }
        return true
    }

    @objc private func choose() {
        guard filtered.indices.contains(list.selectedRow) else { return }
        let action = filtered[list.selectedRow].run
        dismiss?()
        action()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = filtered[row]
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: item.title)
        label.font = .systemFont(ofSize: 14)
        label.lineBreakMode = .byTruncatingTail
        cell.textField = label
        let keys = NSTextField(labelWithString: item.keys)
        keys.font = .systemFont(ofSize: 13)
        keys.textColor = .secondaryLabelColor
        keys.setContentCompressionResistancePriority(.required, for: .horizontal)
        for field in [label, keys] {
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -8),
            keys.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -9),
            keys.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    override func layout() {
        super.layout()
        search.frame = NSRect(x: 14, y: 14, width: bounds.width - 28, height: 32)
        scroll.frame = NSRect(x: 12, y: resultsTop, width: bounds.width - 24,
                              height: max(0, bounds.height - verticalPadding))
        empty.frame = NSRect(x: 12, y: floor(scroll.frame.midY) - 10, width: bounds.width - 24, height: 20)
        list.sizeLastColumnToFit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
