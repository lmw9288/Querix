import SwiftUI
import AppKit
import TableForgeCore

struct SQLEditorTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selectedText: String
    @Binding var cursorOffset: Int
    let autocompleteIdentifiers: [String]
    var columnsByTable: [String: [ColumnMetadata]] = [:]
    var fontSize: CGFloat = 13
    let onRunCurrent: () -> Void
    let onRunAll: () -> Void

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
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.backgroundColor = .textBackgroundColor

        textView.delegate = context.coordinator
        textView.onRunCurrentShortcut = {
            context.coordinator.parent.onRunCurrent()
        }
        textView.onRunAllShortcut = {
            context.coordinator.parent.onRunAll()
        }

        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.applySyntaxHighlighting()

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let fontChanged = context.coordinator.lastFontSize != fontSize
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        if fontChanged {
            context.coordinator.lastFontSize = fontSize
            textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            context.coordinator.applySyntaxHighlighting()
        }
        if textView.string != text && !context.coordinator.isUpdatingFromDelegate {
            let previousSelection = textView.selectedRange()
            textView.string = text
            context.coordinator.applySyntaxHighlighting()
            if previousSelection.location + previousSelection.length <= (text as NSString).length {
                textView.setSelectedRange(previousSelection)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SQLEditorTextView
        weak var textView: ShortcutAwareSQLTextView?
        var isUpdatingFromDelegate = false
        var lastFontSize: CGFloat = 13
        private var highlightTask: Task<Void, Never>?

        private static let sqlKeywords: [String] = [
            "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET",
            "DELETE", "CREATE", "TABLE", "INDEX", "VIEW", "DROP", "ALTER", "ADD",
            "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "ON", "GROUP", "BY", "ORDER",
            "HAVING", "LIMIT", "OFFSET", "AS", "AND", "OR", "NOT", "NULL", "IS",
            "IN", "EXISTS", "DISTINCT", "COUNT", "SUM", "AVG", "MIN", "MAX",
            "BEGIN", "COMMIT", "ROLLBACK", "TRANSACTION", "PRIMARY", "KEY", "REFERENCES",
            "EXPLAIN", "QUERY", "PLAN", "PRAGMA", "WITH", "UNION", "ALL", "CASE", "WHEN", "THEN", "ELSE", "END",
            "SHOW", "TABLES", "DATABASES", "DESCRIBE"
        ]

        private static let keywordRegex = try? NSRegularExpression(
            pattern: "\\b(" + sqlKeywords.joined(separator: "|") + ")\\b",
            options: [.caseInsensitive]
        )
        private static let numberRegex = try? NSRegularExpression(pattern: "\\b\\d+(\\.\\d+)?\\b")
        private static let stringRegex = try? NSRegularExpression(pattern: "'([^']|'')*'")
        private static let lineCommentRegex = try? NSRegularExpression(pattern: "--[^\\n]*")
        private static let blockCommentRegex = try? NSRegularExpression(pattern: "/\\*[\\s\\S]*?\\*/")

        private static let baseFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        private static let boldFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)

        init(parent: SQLEditorTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            isUpdatingFromDelegate = true
            parent.text = textView.string
            isUpdatingFromDelegate = false
            scheduleSyntaxHighlighting()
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
            if range.length > 0 {
                let nsText = textView.string as NSString
                if range.location + range.length <= nsText.length {
                    parent.selectedText = nsText.substring(with: range)
                    return
                }
            }
            parent.selectedText = ""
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

            storage.beginEditing()
            storage.setAttributes([
                .font: Self.baseFont,
                .foregroundColor: NSColor.labelColor
            ], range: fullRange)

            apply(Self.keywordRegex, color: .systemBlue, font: Self.boldFont, in: storage, range: fullRange, string: fullString)
            apply(Self.numberRegex, color: .systemPurple, font: nil, in: storage, range: fullRange, string: fullString)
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

final class ShortcutAwareSQLTextView: NSTextView {
    var onRunCurrentShortcut: (() -> Void)?
    var onRunAllShortcut: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isEnter = (event.keyCode == 36 || event.keyCode == 76)
        if isEnter && flags.contains(.command) {
            if flags.contains(.shift) {
                onRunAllShortcut?()
            } else {
                onRunCurrentShortcut?()
            }
            return
        }

        // Cmd+/ toggles "-- " SQL line comments on selected lines (keyCode 44 is '/').
        if event.keyCode == 44 && flags.contains(.command) {
            toggleLineComments()
            return
        }

        // Tab indents selected lines or inserts 2 spaces.
        if event.keyCode == 48 && !flags.contains(.command) && !flags.contains(.control) {
            if flags.contains(.shift) {
                indentSelectedLines(outdent: true)
            } else if selectedRange().length > 0 {
                indentSelectedLines(outdent: false)
            } else {
                insertText("  ", replacementRange: selectedRange())
            }
            return
        }

        super.keyDown(with: event)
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

        let allCommented = lines.allSatisfy {
            let trimmed = $0.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty || trimmed.hasPrefix("--")
        }

        let updatedLines: [String] = lines.map { line in
            if allCommented {
                if let range = line.range(of: "-- ") {
                    return line.replacingCharacters(in: range, with: "")
                }
                if let range = line.range(of: "--") {
                    return line.replacingCharacters(in: range, with: "")
                }
                return line
            } else {
                return line.isEmpty ? line : "-- " + line
            }
        }

        let replacement = updatedLines.joined(separator: "\n") + (hadTrailingNewline ? "\n" : "")
        if shouldChangeText(in: lineRange, replacementString: replacement) {
            replaceCharacters(in: lineRange, with: replacement)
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

        let updatedLines: [String] = lines.map { line in
            if outdent {
                if line.hasPrefix("  ") { return String(line.dropFirst(2)) }
                if line.hasPrefix("\t") || line.hasPrefix(" ") { return String(line.dropFirst()) }
                return line
            } else {
                return "  " + line
            }
        }

        let replacement = updatedLines.joined(separator: "\n") + (hadTrailingNewline ? "\n" : "")
        if shouldChangeText(in: lineRange, replacementString: replacement) {
            replaceCharacters(in: lineRange, with: replacement)
            didChangeText()
            setSelectedRange(NSRange(location: lineRange.location, length: (replacement as NSString).length))
        }
    }
}
