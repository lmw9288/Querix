import SwiftUI
import AppKit

struct SQLEditorTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selectedText: String
    @Binding var cursorOffset: Int
    let autocompleteIdentifiers: [String]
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

        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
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
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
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
            applySyntaxHighlighting()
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
            let prefix = nsText.substring(with: charRange).lowercased()
            guard !prefix.isEmpty else { return [] }

            let identifierMatches = parent.autocompleteIdentifiers.filter {
                $0.lowercased().hasPrefix(prefix)
            }
            let keywordMatches = Self.sqlKeywords.filter {
                $0.lowercased().hasPrefix(prefix)
            }
            return Array(NSOrderedSet(array: identifierMatches + keywordMatches)) as? [String] ?? []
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
        super.keyDown(with: event)
    }
}
