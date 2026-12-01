import SwiftUI
import AppKit
import QuerixCore

struct SQLEditorTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selectedText: String
    @Binding var cursorOffset: Int
    let autocompleteIdentifiers: [String]
    var columnsByTable: [String: [ColumnMetadata]] = [:]
    var tableNames: [String] = []
    var fontSize: CGFloat = 13
    var isActive: Bool = true
    var findTriggerToken: Int = 0
    var errorLineNumber: Int? = nil
    let onRunCurrent: () -> Void
    let onRunAll: () -> Void
    var onRunStatementAtOffset: ((Int) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = ShortcutAwareSQLTextView()
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true

        textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.backgroundColor = .textBackgroundColor

        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.onRunCurrentShortcut = {
            context.coordinator.parent.onRunCurrent()
        }
        textView.onRunAllShortcut = {
            context.coordinator.parent.onRunAll()
        }

        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.lastFontSize = fontSize
        context.coordinator.applySyntaxHighlighting()
        context.coordinator.updateActiveStatementHighlight()

        scrollView.documentView = textView

        let ruler = SQLGutterRulerView(scrollView: scrollView, orientation: .verticalRuler, textView: textView)
        ruler.ruleThickness = 44
        ruler.onRunStatementAtOffset = { offset in
            context.coordinator.parent.onRunStatementAtOffset?(offset)
        }
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        context.coordinator.rulerView = ruler

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let fontChanged = context.coordinator.lastFontSize != fontSize
        let triggerFind = context.coordinator.lastFindTriggerToken != findTriggerToken
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }

        if triggerFind {
            context.coordinator.lastFindTriggerToken = findTriggerToken
            let item = NSMenuItem()
            item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            textView.performFindPanelAction(item)
        }

        if fontChanged {
            context.coordinator.lastFontSize = fontSize
            textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            context.coordinator.applySyntaxHighlighting()
        }
        context.coordinator.rulerView?.errorLineNumber = errorLineNumber
        context.coordinator.rulerView?.needsDisplay = true
        if !isActive, let window = textView.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
        if textView.string != text && !context.coordinator.isUpdatingFromDelegate {
            let previousSelection = textView.selectedRange()
            textView.string = text
            context.coordinator.applySyntaxHighlighting()
            if previousSelection.location + previousSelection.length <= (text as NSString).length {
                textView.setSelectedRange(previousSelection)
            }
            context.coordinator.updateActiveStatementHighlight()
            context.coordinator.dismissCompletionPopup()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SQLEditorTextView
        weak var textView: ShortcutAwareSQLTextView?
        var isUpdatingFromDelegate = false
        var lastFontSize: CGFloat = 13
        var lastFindTriggerToken: Int = 0
        var suppressNextAutoCompletion = false
        weak var rulerView: SQLGutterRulerView?
        private var highlightTask: Task<Void, Never>?
        private var lastHighlightedStatementRange: NSRange?
        let completionController = SQLCompletionPopupController()
        private var currentCompletionRange: NSRange = NSRange(location: NSNotFound, length: 0)

        static let sqlKeywords: [String] = [
            "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET",
            "DELETE", "CREATE", "TABLE", "INDEX", "VIEW", "TRIGGER", "FUNCTION", "PROCEDURE",
            "DROP", "ALTER", "ADD", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "FULL", "CROSS", "ON",
            "GROUP", "BY", "ORDER", "HAVING", "LIMIT", "OFFSET", "AS", "AND", "OR", "NOT", "NULL", "IS",
            "IN", "EXISTS", "BETWEEN", "LIKE", "ILIKE", "DISTINCT", "COUNT", "SUM", "AVG", "MIN", "MAX",
            "COALESCE", "CAST", "RETURNING", "BEGIN", "COMMIT", "ROLLBACK", "TRANSACTION",
            "PRIMARY", "KEY", "REFERENCES", "EXPLAIN", "QUERY", "PLAN", "PRAGMA", "WITH", "RECURSIVE",
            "UNION", "ALL", "CASE", "WHEN", "THEN", "ELSE", "END", "SHOW", "TABLES", "DATABASES", "DESCRIBE"
        ]

        private static let keywordRegex = try? NSRegularExpression(
            pattern: "\\b(" + sqlKeywords.joined(separator: "|") + ")\\b",
            options: [.caseInsensitive]
        )
        private static let numberRegex = try? NSRegularExpression(pattern: "\\b\\d+(\\.\\d+)?\\b")
        private static let stringRegex = try? NSRegularExpression(pattern: "'([^']|'')*'")
        private static let lineCommentRegex = try? NSRegularExpression(pattern: "--[^\\n]*")
        private static let blockCommentRegex = try? NSRegularExpression(pattern: "/\\*[\\s\\S]*?\\*/")
        private static let paramRegex = try? NSRegularExpression(pattern: "(\\{\\{[A-Za-z0-9_]+\\}\\}|(?<!:):[A-Za-z_][A-Za-z0-9_]*|\\$\\d+)")

        init(parent: SQLEditorTextView) {
            self.parent = parent
            super.init()
            completionController.onAcceptCandidate = { [weak self] candidate in
                self?.acceptCompletionCandidate(candidate)
            }
        }

        deinit {
            let ctrl = completionController
            MainActor.assumeIsolated {
                ctrl.hide()
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            isUpdatingFromDelegate = true
            parent.text = textView.string
            isUpdatingFromDelegate = false
            scheduleSyntaxHighlighting()
            updateActiveStatementHighlight()
            rulerView?.needsDisplay = true

            if suppressNextAutoCompletion {
                suppressNextAutoCompletion = false
                dismissCompletionPopup()
                return
            }
            refreshAutocompletePopup(manual: false)
        }

        func textDidEndEditing(_ notification: Notification) {
            dismissCompletionPopup()
        }

        private func scheduleSyntaxHighlighting() {
            highlightTask?.cancel()
            guard let textView else { return }
            if textView.string.utf16.count <= 3_000 {
                applySyntaxHighlighting()
                return
            }
            highlightTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000)
                guard !Task.isCancelled else { return }
                self?.applySyntaxHighlighting()
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            let range = textView.selectedRange()
            parent.cursorOffset = range.location
            updateActiveStatementHighlight()
            rulerView?.needsDisplay = true

            if range.length > 0 {
                dismissCompletionPopup()
                let nsText = textView.string as NSString
                if range.location + range.length <= nsText.length {
                    parent.selectedText = nsText.substring(with: range)
                    return
                }
            }
            parent.selectedText = ""

            if completionController.isVisible {
                if currentCompletionRange.location == NSNotFound ||
                    range.location < currentCompletionRange.location ||
                    range.location > currentCompletionRange.location + currentCompletionRange.length {
                    dismissCompletionPopup()
                }
            }
        }

        func dismissCompletionPopup() {
            currentCompletionRange = NSRange(location: NSNotFound, length: 0)
            completionController.hide()
        }

        func refreshAutocompletePopup(manual: Bool) {
            guard let textView else { return }
            let sel = textView.selectedRange()
            guard sel.length == 0 else {
                dismissCompletionPopup()
                return
            }

            let sql = textView.string
            if SQLContextAnalyzer.isInsideCommentOrString(sql: sql, utf16CursorOffset: sel.location) {
                dismissCompletionPopup()
                return
            }

            let nsText = sql as NSString
            guard sel.location <= nsText.length else {
                dismissCompletionPopup()
                return
            }

            var start = sel.location
            while start > 0 {
                let ch = nsText.character(at: start - 1)
                guard let scalar = UnicodeScalar(ch),
                      CharacterSet.alphanumerics.contains(scalar) || scalar == "_" else { break }
                start -= 1
            }

            let tokenRange = NSRange(location: start, length: sel.location - start)
            let partial = nsText.substring(with: tokenRange)
            let charBeforeToken: unichar = (start > 0) ? nsText.character(at: start - 1) : 0
            let isAfterDot = (charBeforeToken == 46) // '.'

            if !manual && partial.isEmpty && !isAfterDot {
                // Auto-trigger on space right after FROM / JOIN / UPDATE / INTO
                let clause = SQLContextAnalyzer.detectClauseExpectation(
                    sql: sql,
                    utf16CursorOffset: sel.location,
                    partialWord: ""
                )
                guard clause == .table && sel.location > 0 && nsText.character(at: sel.location - 1) == 32 else {
                    dismissCompletionPopup()
                    return
                }
            }

            let candidates = SQLContextAnalyzer.rankedCandidates(
                sql: sql,
                utf16CursorOffset: sel.location,
                partialWord: partial,
                columnsByTable: parent.columnsByTable,
                tableNames: parent.tableNames,
                fallbackIdentifiers: parent.autocompleteIdentifiers,
                keywords: Self.sqlKeywords,
                includeTemplates: !isAfterDot
            )

            // Hide if the only completion exactly equals what was already fully typed.
            if !manual, candidates.count == 1, candidates[0].label.caseInsensitiveCompare(partial) == .orderedSame, candidates[0].kind != .template {
                dismissCompletionPopup()
                return
            }

            guard !candidates.isEmpty else {
                dismissCompletionPopup()
                return
            }

            currentCompletionRange = tokenRange
            completionController.show(
                candidates: candidates,
                atCharacterRange: tokenRange,
                in: textView
            )
        }

        func acceptSelectedCompletionIfVisible() -> Bool {
            guard completionController.isVisible,
                  let candidate = completionController.selectedCandidate else {
                return false
            }
            acceptCompletionCandidate(candidate)
            return true
        }

        private func acceptCompletionCandidate(_ candidate: SQLCompletionCandidate) {
            guard let textView else { return }
            let nsLen = (textView.string as NSString).length
            let replaceRange: NSRange
            if currentCompletionRange.location != NSNotFound &&
                currentCompletionRange.location + currentCompletionRange.length <= nsLen {
                replaceRange = currentCompletionRange
            } else {
                replaceRange = textView.selectedRange()
            }

            let insertStr = candidate.insertText
            suppressNextAutoCompletion = true
            if textView.shouldChangeText(in: replaceRange, replacementString: insertStr) {
                textView.textStorage?.replaceCharacters(in: replaceRange, with: insertStr)
                textView.didChangeText()
                let newCursor = replaceRange.location + (insertStr as NSString).length
                textView.setSelectedRange(NSRange(location: newCursor, length: 0))
            }
            dismissCompletionPopup()
        }

        func updateActiveStatementHighlight() {
            guard let textView, let layoutManager = textView.layoutManager else { return }
            let fullLength = (textView.string as NSString).length
            if let prev = lastHighlightedStatementRange, prev.location + prev.length <= fullLength {
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: prev)
            } else if fullLength > 0 {
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: fullLength))
            }
            let offset = textView.selectedRange().location
            if let stmtRange = SQLFormatter.statementRangeAtCursor(in: textView.string, utf16Offset: offset),
               stmtRange.location + stmtRange.length <= fullLength,
               SQLStatementSplitter.split(textView.string).count > 1 {
                layoutManager.addTemporaryAttribute(
                    .backgroundColor,
                    value: NSColor.controlAccentColor.withAlphaComponent(0.06),
                    forCharacterRange: stmtRange
                )
                lastHighlightedStatementRange = stmtRange
            } else {
                lastHighlightedStatementRange = nil
            }
        }

        func textView(
            _ textView: NSTextView,
            completions words: [String],
            forPartialWordRange charRange: NSRange,
            indexOfSelectedItem index: UnsafeMutablePointer<Int>?
        ) -> [String] {
            let nsText = textView.string as NSString
            guard charRange.location + charRange.length <= nsText.length else { return [] }
            let partial = nsText.substring(with: charRange)
            return SQLContextAnalyzer.autocompleteSuggestions(
                sql: textView.string,
                utf16CursorOffset: charRange.location + charRange.length,
                partialWord: partial,
                columnsByTable: parent.columnsByTable,
                fallbackIdentifiers: parent.autocompleteIdentifiers,
                keywords: Self.sqlKeywords
            )
        }

        func applySyntaxHighlighting() {
            guard let textView, let storage = textView.textStorage else { return }
            let fullString = textView.string
            let fullRange = NSRange(location: 0, length: (fullString as NSString).length)
            guard fullRange.length > 0 else { return }
            let selected = textView.selectedRange()
            let baseFont = NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular)
            let boldFont = NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .semibold)

            storage.beginEditing()
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: NSColor.labelColor
            ], range: fullRange)

            apply(Self.keywordRegex, color: .systemBlue, font: boldFont, in: storage, range: fullRange, string: fullString)
            apply(Self.numberRegex, color: .systemPurple, font: nil, in: storage, range: fullRange, string: fullString)
            apply(Self.paramRegex, color: .systemOrange, font: boldFont, in: storage, range: fullRange, string: fullString)
            apply(Self.stringRegex, color: .systemGreen, font: nil, in: storage, range: fullRange, string: fullString)
            apply(Self.lineCommentRegex, color: .secondaryLabelColor, font: nil, in: storage, range: fullRange, string: fullString)
            apply(Self.blockCommentRegex, color: .secondaryLabelColor, font: nil, in: storage, range: fullRange, string: fullString)
            storage.endEditing()

            if selected.location + selected.length <= fullRange.length {
                textView.setSelectedRange(selected)
            }
        }

        private func apply(
            _ regex: NSRegularExpression?,
            color: NSColor,
            font: NSFont?,
            in storage: NSTextStorage,
            range: NSRange,
            string: String
        ) {
            guard let regex else { return }
            for match in regex.matches(in: string, range: range) {
                storage.addAttribute(.foregroundColor, value: color, range: match.range)
                if let font {
                    storage.addAttribute(.font, value: font, range: match.range)
                }
            }
        }
    }
}

// MARK: - Native Floating SQL Completion Panel

@MainActor
final class SQLCompletionPopupController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var onAcceptCandidate: ((SQLCompletionCandidate) -> Void)?

    private var panel: NSPanel?
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private var candidates: [SQLCompletionCandidate] = []
    private var clickMonitor: Any?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var selectedCandidate: SQLCompletionCandidate? {
        let row = tableView.selectedRow
        guard candidates.indices.contains(row) else { return candidates.first }
        return candidates[row]
    }

    override init() {
        super.init()
        setupPanel()
    }

    private func setupPanel() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("completion"))
        column.width = 336
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(handleRowClick)
        tableView.doubleAction = #selector(handleRowClick)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let effectView = NSVisualEffectView()
        effectView.material = .popover
        effectView.state = .active
        effectView.blendingMode = .behindWindow
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 8
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -4),
            scrollView.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 4),
            scrollView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -4)
        ])

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 350, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.hasShadow = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .popUpMenu
        p.contentView = effectView
        self.panel = p
    }

    func show(candidates: [SQLCompletionCandidate], atCharacterRange range: NSRange, in textView: NSTextView) {
        guard let parentWindow = textView.window, let panel else { return }
        self.candidates = candidates
        tableView.reloadData()
        if !candidates.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }

        let visibleRows = min(candidates.count, 8)
        let panelHeight = CGFloat(visibleRows) * 25 + 10
        let panelWidth: CGFloat = 352

        var actualRange = NSRange(location: range.location, length: 0)
        let screenCaretRect = textView.firstRect(forCharacterRange: NSRange(location: range.location + range.length, length: 0), actualRange: &actualRange)

        var originX = screenCaretRect.origin.x
        var originY = screenCaretRect.origin.y - panelHeight - 4

        if let screen = parentWindow.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if originY < visible.minY {
                originY = screenCaretRect.maxY + 4
            }
            if originX + panelWidth > visible.maxX {
                originX = max(visible.minX, visible.maxX - panelWidth - 8)
            }
        }

        panel.setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight), display: true)
        if panel.parent !== parentWindow {
            parentWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        installClickMonitorIfNeeded(parentWindow: parentWindow)
    }

    func hide() {
        removeClickMonitor()
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        candidates = []
    }

    func moveSelection(delta: Int) {
        guard !candidates.isEmpty else { return }
        let current = tableView.selectedRow
        let count = candidates.count
        let next = current < 0 ? 0 : ((current + delta) % count + count) % count
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    @objc private func handleRowClick() {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard candidates.indices.contains(row) else { return }
        onAcceptCandidate?(candidates[row])
    }

    private func installClickMonitorIfNeeded(parentWindow: NSWindow) {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel {
                self.hide()
            }
            return event
        }
    }

    private func removeClickMonitor() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        candidates.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard candidates.indices.contains(row) else { return nil }
        let item = candidates[row]

        let cellID = NSUserInterfaceItemIdentifier("SQLCompletionCell")
        let container: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView {
            container = reused
        } else {
            container = NSTableCellView()
            container.identifier = cellID

            let badge = NSTextField(labelWithString: "")
            badge.tag = 1
            badge.alignment = .center
            badge.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 4
            badge.layer?.masksToBounds = true
            badge.translatesAutoresizingMaskIntoConstraints = false

            let title = NSTextField(labelWithString: "")
            title.tag = 2
            title.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
            title.lineBreakMode = .byTruncatingTail
            title.translatesAutoresizingMaskIntoConstraints = false

            let detail = NSTextField(labelWithString: "")
            detail.tag = 3
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = .secondaryLabelColor
            detail.alignment = .right
            detail.lineBreakMode = .byTruncatingTail
            detail.translatesAutoresizingMaskIntoConstraints = false

            container.addSubview(badge)
            container.addSubview(title)
            container.addSubview(detail)

            NSLayoutConstraint.activate([
                badge.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
                badge.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                badge.widthAnchor.constraint(equalToConstant: 18),
                badge.heightAnchor.constraint(equalToConstant: 16),

                title.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
                title.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: detail.leadingAnchor, constant: -8),

                detail.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
                detail.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                detail.widthAnchor.constraint(lessThanOrEqualToConstant: 140)
            ])
        }

        if let badge = container.viewWithTag(1) as? NSTextField {
            badge.stringValue = item.kind.badgeLetter
            let color: NSColor
            switch item.kind {
            case .column: color = .systemBlue
            case .table: color = .systemPurple
            case .keyword: color = .systemOrange
            case .function: color = .systemGreen
            case .template: color = .systemTeal
            }
            badge.textColor = color
            badge.layer?.backgroundColor = color.withAlphaComponent(0.16).cgColor
        }
        if let title = container.viewWithTag(2) as? NSTextField {
            title.stringValue = item.label
        }
        if let detail = container.viewWithTag(3) as? NSTextField {
            detail.stringValue = item.detail
        }

        return container
    }
}

final class SQLGutterRulerView: NSRulerView {
    private weak var textView: NSTextView?
    var errorLineNumber: Int?
    var onRunStatementAtOffset: ((Int) -> Void)?
    private var playTargets: [(rect: NSRect, offset: Int)] = []

    init(scrollView: NSScrollView, orientation: NSRulerView.Orientation, textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: orientation)
        self.clientView = textView
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return }

        NSColor.controlBackgroundColor.withAlphaComponent(0.55).setFill()
        bounds.fill()
        NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
        let borderPath = NSBezierPath()
        borderPath.move(to: NSPoint(x: bounds.maxX - 0.5, y: bounds.minY))
        borderPath.line(to: NSPoint(x: bounds.maxX - 0.5, y: bounds.maxY))
        borderPath.lineWidth = 1
        borderPath.stroke()

        playTargets.removeAll(keepingCapacity: true)
        let nsText = textView.string as NSString
        guard nsText.length > 0 else { return }

        // Compute statement start line numbers for inline play triggers
        var statementStartLines: [Int: Int] = [:]
        var cursor = 0
        var lineNum = 1
        var lineStartOffsets: [Int: Int] = [1: 0]
        while cursor < nsText.length {
            if nsText.character(at: cursor) == 10 {
                lineNum += 1
                lineStartOffsets[lineNum] = cursor + 1
            }
            cursor += 1
        }
        // Simple semicolon splitter to place run triangle at first non-empty line of each statement
        var inStatement = false
        for (ln, offset) in lineStartOffsets.sorted(by: { $0.key < $1.key }) {
            let lr = nsText.lineRange(for: NSRange(location: offset, length: 0))
            let lineStr = nsText.substring(with: lr).trimmingCharacters(in: .whitespacesAndNewlines)
            if lineStr.isEmpty || lineStr.hasPrefix("--") {
                continue
            }
            if !inStatement {
                statementStartLines[ln] = offset
                inStatement = true
            }
            if lineStr.hasSuffix(";") {
                inStatement = false
            }
        }

        let visibleRect = scrollView?.contentView.bounds ?? textView.visibleRect
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: container)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

        let selectedLoc = textView.selectedRange().location
        let activeLineRange = nsText.lineRange(for: NSRange(location: min(selectedLoc, nsText.length), length: 0))

        // Find starting line number for charRange.location
        var currentLine = 1
        if charRange.location > 0 {
            let prefix = nsText.substring(to: min(charRange.location, nsText.length))
            currentLine = prefix.filter { $0 == "\n" }.count + 1
        }

        var idx = charRange.location
        let endIdx = min(nsText.length, charRange.location + charRange.length)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let activeFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)

        while idx <= endIdx {
            let lineRange = nsText.lineRange(for: NSRange(location: min(idx, nsText.length), length: 0))
            let lineGlyphRange = layoutManager.glyphRange(forCharacterRange: NSRange(location: lineRange.location, length: min(1, max(0, nsText.length - lineRange.location))), actualCharacterRange: nil)
            var lineRect = layoutManager.lineFragmentRect(forGlyphAt: max(0, min(lineGlyphRange.location, max(0, layoutManager.numberOfGlyphs - 1))), effectiveRange: nil, withoutAdditionalLayout: true)
            lineRect.origin.y += textView.textContainerInset.height - visibleRect.origin.y

            let isCurrent = (lineRange.location == activeLineRange.location)
            let isError = (errorLineNumber == currentLine)

            if isCurrent {
                NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
                NSRect(x: 0, y: lineRect.origin.y, width: bounds.width - 1, height: lineRect.height).fill()
            }

            if let stmtOffset = statementStartLines[currentLine], onRunStatementAtOffset != nil {
                let triRect = NSRect(x: 4, y: lineRect.origin.y + (lineRect.height - 9) / 2, width: 9, height: 9)
                let tri = NSBezierPath()
                tri.move(to: NSPoint(x: triRect.minX + 1, y: triRect.minY + 1))
                tri.line(to: NSPoint(x: triRect.maxX - 1, y: triRect.midY))
                tri.line(to: NSPoint(x: triRect.minX + 1, y: triRect.maxY - 1))
                tri.close()
                NSColor.systemGreen.withAlphaComponent(isCurrent ? 0.95 : 0.55).setFill()
                tri.fill()
                playTargets.append((NSRect(x: 0, y: lineRect.origin.y, width: 16, height: lineRect.height), stmtOffset))
            }

            if isError {
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: NSRect(x: 5, y: lineRect.origin.y + (lineRect.height - 6) / 2, width: 6, height: 6)).fill()
            }

            let label = "\(currentLine)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: isCurrent ? activeFont : font,
                .foregroundColor: isError ? NSColor.systemRed : (isCurrent ? NSColor.controlAccentColor : NSColor.secondaryLabelColor)
            ]
            let size = label.size(withAttributes: attrs)
            label.draw(
                at: NSPoint(x: bounds.width - size.width - 6, y: lineRect.origin.y + (lineRect.height - size.height) / 2),
                withAttributes: attrs
            )

            currentLine += 1
            let nextLoc = lineRange.location + lineRange.length
            if nextLoc <= idx || nextLoc > endIdx { break }
            idx = nextLoc
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let hit = playTargets.first(where: { $0.rect.contains(pt) }) {
            onRunStatementAtOffset?(hit.offset)
            return
        }
        super.mouseDown(with: event)
    }
}

final class ShortcutAwareSQLTextView: NSTextView {
    weak var coordinator: SQLEditorTextView.Coordinator?
    var onRunCurrentShortcut: (() -> Void)?
    var onRunAllShortcut: (() -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            coordinator?.dismissCompletionPopup()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isEnter = (event.keyCode == 36 || event.keyCode == 76)

        if isEnter && flags.contains(.command) {
            coordinator?.dismissCompletionPopup()
            if flags.contains(.shift) {
                onRunAllShortcut?()
            } else {
                onRunCurrentShortcut?()
            }
            return
        }

        // Ctrl+Space or Option+Esc manually triggers autocomplete popup
        if (event.keyCode == 49 && flags.contains(.control)) || (event.keyCode == 53 && flags.contains(.option)) {
            coordinator?.refreshAutocompletePopup(manual: true)
            return
        }

        // Completion popup navigation when visible
        if let coordinator, coordinator.completionController.isVisible {
            if event.keyCode == 125 { // Down arrow
                coordinator.completionController.moveSelection(delta: 1)
                return
            }
            if event.keyCode == 126 { // Up arrow
                coordinator.completionController.moveSelection(delta: -1)
                return
            }
            if event.keyCode == 53 { // Escape
                coordinator.dismissCompletionPopup()
                return
            }
            if (isEnter && flags.isEmpty) || (event.keyCode == 48 && flags.isEmpty) {
                if coordinator.acceptSelectedCompletionIfVisible() {
                    return
                }
            }
        }

        // Cmd+/ toggles "-- " SQL line comments on selected lines (keyCode 44 is '/').
        if event.keyCode == 44 && flags.contains(.command) {
            coordinator?.dismissCompletionPopup()
            toggleLineComments()
            return
        }

        // Tab indents selected lines, expands Live Templates (`sf`, `selc`, `agg`, `lj`, `cte`), or inserts 2 spaces.
        if event.keyCode == 48 && !flags.contains(.command) && !flags.contains(.control) {
            if flags.contains(.shift) {
                indentSelectedLines(outdent: true)
            } else if selectedRange().length > 0 {
                indentSelectedLines(outdent: false)
            } else if tryExpandLiveTemplateAtCursor() {
                return
            } else {
                insertText("  ", replacementRange: selectedRange())
            }
            return
        }

        super.keyDown(with: event)
    }

    private func tryExpandLiveTemplateAtCursor() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let nsText = string as NSString
        guard sel.location <= nsText.length else { return false }
        var start = sel.location
        while start > 0 {
            let ch = nsText.character(at: start - 1)
            guard let scalar = UnicodeScalar(ch),
                  CharacterSet.alphanumerics.contains(scalar) || scalar == "_" else { break }
            start -= 1
        }
        let len = sel.location - start
        guard len >= 2 && len <= 8 else { return false }
        let wordRange = NSRange(location: start, length: len)
        let word = nsText.substring(with: wordRange)
        guard let expanded = SQLSmartLimitAndTemplates.expandAbbreviation(word) else {
            return false
        }
        if shouldChangeText(in: wordRange, replacementString: expanded) {
            textStorage?.replaceCharacters(in: wordRange, with: expanded)
            didChangeText()
            setSelectedRange(NSRange(location: start + (expanded as NSString).length, length: 0))
            return true
        }
        return false
    }

    private func toggleLineComments() {
        let nsText = string as NSString
        let sel = selectedRange()
        let lineRange = nsText.lineRange(for: sel)
        let block = nsText.substring(with: lineRange)
        let hadTrailingNewline = block.hasSuffix("\n")
        var lines = block.components(separatedBy: "\n")
        if hadTrailingNewline { lines.removeLast() }
        guard !lines.isEmpty else { return }

        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allCommented = !nonEmpty.isEmpty && nonEmpty.allSatisfy {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("--")
        }

        let transformed: [String] = lines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            if allCommented {
                if let range = line.range(of: "-- ") {
                    return line.replacingCharacters(in: range, with: "")
                } else if let range = line.range(of: "--") {
                    return line.replacingCharacters(in: range, with: "")
                }
                return line
            } else {
                return "-- \(line)"
            }
        }

        let replacement = transformed.joined(separator: "\n") + (hadTrailingNewline ? "\n" : "")
        if shouldChangeText(in: lineRange, replacementString: replacement) {
            textStorage?.replaceCharacters(in: lineRange, with: replacement)
            didChangeText()
            setSelectedRange(NSRange(location: lineRange.location, length: (replacement as NSString).length))
        }
    }

    private func indentSelectedLines(outdent: Bool) {
        let nsText = string as NSString
        let sel = selectedRange()
        let lineRange = nsText.lineRange(for: sel)
        let block = nsText.substring(with: lineRange)
        let hadTrailingNewline = block.hasSuffix("\n")
        var lines = block.components(separatedBy: "\n")
        if hadTrailingNewline { lines.removeLast() }
        guard !lines.isEmpty else { return }

        let transformed: [String] = lines.map { line in
            if outdent {
                if line.hasPrefix("  ") { return String(line.dropFirst(2)) }
                if line.hasPrefix("\t") || line.hasPrefix(" ") { return String(line.dropFirst()) }
                return line
            } else {
                return "  \(line)"
            }
        }

        let replacement = transformed.joined(separator: "\n") + (hadTrailingNewline ? "\n" : "")
        if shouldChangeText(in: lineRange, replacementString: replacement) {
            textStorage?.replaceCharacters(in: lineRange, with: replacement)
            didChangeText()
            setSelectedRange(NSRange(location: lineRange.location, length: (replacement as NSString).length))
        }
    }
}
