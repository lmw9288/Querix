import SwiftUI
import AppKit

struct SQLEditorTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selectedText: String
    let autocompleteIdentifiers: [String]
    let onRunShortcut: () -> Void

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
        textView.onExecuteShortcut = {
            context.coordinator.parent.onRunShortcut()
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
            "EXPLAIN", "QUERY", "PLAN", "PRAGMA", "WITH", "UNION", "ALL", "CASE", "WHEN", "THEN", "ELSE", "END"
        ]

        init(parent: SQLEditorTextView) {
            self.parent = parent
        }

        nonisolated func textDidChange(_ notification: Notification) {
            MainActor.assumeIsolated {
                guard let textView else { return }
                isUpdatingFromDelegate = true
                parent.text = textView.string
                isUpdatingFromDelegate = false
                applySyntaxHighlighting()
            }
        }

        nonisolated func textViewDidChangeSelection(_ notification: Notification) {
            MainActor.assumeIsolated {
                guard let textView else { return }
                let range = textView.selectedRange()
                if range.length > 0 {
                    let nsText = textView.string as NSString
                    if range.location + range.length <= nsText.length {
                        parent.selectedText = nsText.substring(with: range)
                        return
                    }
                }
                parent.selectedText = ""
            }
        }

        nonisolated func textView(
            _ textView: NSTextView,
            completions words: [String],
            forPartialWordRange charRange: NSRange,
            indexOfSelectedItem index: UnsafeMutablePointer<Int>?
        ) -> [String] {
            MainActor.assumeIsolated {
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
        }

        func applySyntaxHighlighting() {
            guard let textView, let storage = textView.textStorage else { return }
            let fullString = textView.string
            let fullRange = NSRange(location: 0, length: (fullString as NSString).length)
            let selected = textView.selectedRange()

            storage.beginEditing()
            storage.setAttributes([
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: NSColor.labelColor
            ], range: fullRange)

            let keywordPattern = "\\b(" + Self.sqlKeywords.joined(separator: "|") + ")\\b"
            applyRegex(keywordPattern, options: [.caseInsensitive], color: .systemBlue, font: .monospacedSystemFont(ofSize: 13, weight: .semibold), in: storage, string: fullString)
            applyRegex("\\b\\d+(\\.\\d+)?\\b", options: [], color: .systemPurple, font: nil, in: storage, string: fullString)
            applyRegex("'([^']|'')*'", options: [], color: .systemGreen, font: nil, in: storage, string: fullString)
            applyRegex("--[^\\n]*", options: [], color: .secondaryLabelColor, font: nil, in: storage, string: fullString)
            applyRegex("/\\*[\\s\\S]*?\\*/", options: [], color: .secondaryLabelColor, font: nil, in: storage, string: fullString)
            storage.endEditing()

            if selected.location + selected.length <= fullRange.length {
                textView.setSelectedRange(selected)
            }
        }

        private func applyRegex(
            _ pattern: String,
            options: NSRegularExpression.Options,
            color: NSColor,
            font: NSFont?,
            in storage: NSTextStorage,
            string: String
        ) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            let fullRange = NSRange(location: 0, length: (string as NSString).length)
            for match in regex.matches(in: string, range: fullRange) {
                storage.addAttribute(.foregroundColor, value: color, range: match.range)
                if let font {
                    storage.addAttribute(.font, value: font, range: match.range)
                }
            }
        }
    }
}

final class ShortcutAwareSQLTextView: NSTextView {
    var onExecuteShortcut: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let isCommand = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        if isCommand && (event.keyCode == 36 || event.keyCode == 76) {
            onExecuteShortcut?()
            return
        }
        super.keyDown(with: event)
    }
}
