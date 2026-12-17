#if os(macOS)
import AppKit
import SwiftUI
import TextExpanderAppleCore
import TextExpanderAppleUI

public enum HelpLegalTab: String, CaseIterable, Identifiable {
    case help = "Help & Macros"
    case shortcuts = "Shortcut Keys"
    case privacy = "Privacy & Security"
    case legal = "Legal & Licenses"
    case about = "About"

    public var id: String { rawValue }
}

/// Plain-English entry describing one of SnipVane's trigger Match Modes for everyday users.
public struct MatchModeGuideItem: Identifiable, Equatable, Sendable {
    public let boundary: AppleTriggerBoundary
    public let title: String
    public let badge: String
    public let plainSummary: String
    public let howToUse: String
    public let expandsExample: String
    public let doesNotExpandExample: String
    public let bestFor: String

    public var id: AppleTriggerBoundary { boundary }
}

/// Structured native block parsed from a bundled Markdown or plain-text document so Help, Privacy,
/// and Legal tabs render with consistent macOS typography (no raw `#`, `**`, `---`, or pipe-table markup).
public enum HelpDocumentBlock: Equatable, Sendable {
    case title(String)
    case heading(String)
    case paragraph(String)
    case bullet(String)
    case numbered(String, String)
    case note(String)
    case tableHeader([String])
    case tableRow([String])
    case command(String)
    case divider
}

/// Deterministic, zero-dependency converter from bundled Markdown/plain-text governance documents
/// into clean native SwiftUI blocks and styled `AttributedString` runs.
public enum HelpDocumentRenderer {
    public static func parse(_ raw: String) -> [HelpDocumentBlock] {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var blocks: [HelpDocumentBlock] = []
        var paragraphBuffer: [String] = []
        var inCodeFence = false
        var codeBuffer: [String] = []
        var index = 0

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: " ")
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
            paragraphBuffer.removeAll()
        }

        while index < lines.count {
            let rawLine = lines[index]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                if inCodeFence {
                    let body = codeBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty {
                        blocks.append(.command(body))
                    }
                    codeBuffer.removeAll()
                    inCodeFence = false
                } else {
                    inCodeFence = true
                }
                index += 1
                continue
            }

            if inCodeFence {
                codeBuffer.append(rawLine)
                index += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            // Setext underline headings (e.g. LICENSE "=====" or "-----")
            if index + 1 < lines.count {
                let nextTrimmed = lines[index + 1].trimmingCharacters(in: .whitespaces)
                if isRepeatedChar(nextTrimmed, char: "=", minCount: 3) {
                    flushParagraph()
                    blocks.append(.title(trimmed))
                    index += 2
                    continue
                }
                if isRepeatedChar(nextTrimmed, char: "-", minCount: 3), !trimmed.hasPrefix("|") {
                    flushParagraph()
                    blocks.append(.heading(trimmed))
                    index += 2
                    continue
                }
            }

            // Horizontal rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                flushParagraph()
                if blocks.last != .divider {
                    blocks.append(.divider)
                }
                index += 1
                continue
            }

            // ATX headings (#, ##, ###, ...)
            if let heading = parseATXHeading(trimmed) {
                flushParagraph()
                if heading.level == 1 {
                    blocks.append(.title(heading.text))
                } else {
                    blocks.append(.heading(heading.text))
                }
                index += 1
                continue
            }

            // Markdown pipe tables
            if trimmed.hasPrefix("|"), trimmed.hasSuffix("|") {
                flushParagraph()
                if isTableSeparatorRow(trimmed) {
                    index += 1
                    continue
                }
                let cells = parseTableCells(trimmed)
                let nextIsSeparator = (index + 1 < lines.count) && isTableSeparatorRow(lines[index + 1].trimmingCharacters(in: .whitespaces))
                if nextIsSeparator {
                    blocks.append(.tableHeader(cells))
                } else if !cells.isEmpty {
                    blocks.append(.tableRow(cells))
                }
                index += 1
                continue
            }

            // Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                flushParagraph()
                let noteBody = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !noteBody.isEmpty {
                    blocks.append(.note(noteBody))
                }
                index += 1
                continue
            }

            // Unordered bullet (- ... or * ...)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                let item = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !item.isEmpty {
                    blocks.append(.bullet(item))
                }
                index += 1
                continue
            }

            // Ordered list item (1. ...)
            if let numbered = parseNumberedItem(trimmed) {
                flushParagraph()
                blocks.append(.numbered(numbered.prefix, numbered.body))
                index += 1
                continue
            }

            // Metadata key-value lines ending with Markdown hard break ("  ") stay on their own paragraph
            if rawLine.hasSuffix("  ") {
                flushParagraph()
                blocks.append(.paragraph(trimmed))
                index += 1
                continue
            }

            paragraphBuffer.append(trimmed)
            index += 1
        }

        flushParagraph()
        if inCodeFence {
            let body = codeBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                blocks.append(.command(body))
            }
        }
        return blocks
    }

    /// Converts inline Markdown (`**bold**`, `*italic*`, `` `code` ``, `[label](url)`) into clean native
    /// `AttributedString` runs using the app's unified `.callout` font without any raw Markdown symbols.
    public static func inlineAttributedString(_ raw: String, baseFont: Font = .callout) -> AttributedString {
        let normalized = stripLinksAndBackticks(raw)
        var result = AttributedString()
        var remaining = normalized[...]

        while !remaining.isEmpty {
            if remaining.hasPrefix("**"),
               let closing = remaining.dropFirst(2).range(of: "**")
            {
                let boldText = String(remaining[remaining.index(remaining.startIndex, offsetBy: 2)..<closing.lowerBound])
                var segment = AttributedString(boldText)
                segment.font = baseFont.bold()
                result.append(segment)
                remaining = remaining[closing.upperBound...]
                continue
            }

            if remaining.hasPrefix("*"),
               !remaining.hasPrefix("**"),
               let closing = remaining.dropFirst(1).range(of: "*")
            {
                let italicText = String(remaining[remaining.index(after: remaining.startIndex)..<closing.lowerBound])
                if !italicText.isEmpty && !italicText.hasPrefix(" ") && !italicText.hasSuffix(" ") {
                    var segment = AttributedString(italicText)
                    segment.font = baseFont.italic()
                    result.append(segment)
                    remaining = remaining[closing.upperBound...]
                    continue
                }
            }

            // Consume up to the next potential '*' marker
            let nextStar = remaining.dropFirst().firstIndex(of: "*") ?? remaining.endIndex
            var segment = AttributedString(String(remaining[..<nextStar]))
            segment.font = baseFont
            result.append(segment)
            remaining = remaining[nextStar...]
        }

        return result
    }

    /// Plain-text projection of a parsed document (useful for verifying zero raw Markdown markers remain).
    public static func plainText(from markdown: String) -> String {
        parse(markdown).compactMap { block -> String? in
            switch block {
            case .title(let text), .heading(let text), .paragraph(let text), .note(let text), .command(let text):
                return String(inlineAttributedString(text).characters)
            case .bullet(let text):
                return "• " + String(inlineAttributedString(text).characters)
            case .numbered(let prefix, let text):
                return "\(prefix) " + String(inlineAttributedString(text).characters)
            case .tableHeader(let cells), .tableRow(let cells):
                return cells.map { String(inlineAttributedString($0).characters) }.joined(separator: " — ")
            case .divider:
                return nil
            }
        }.joined(separator: "\n")
    }

    private static func stripLinksAndBackticks(_ text: String) -> String {
        var output = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "[",
               let closeBracket = text[text.index(after: i)...].firstIndex(of: "]")
            {
                let afterBracket = text.index(after: closeBracket)
                if afterBracket < text.endIndex,
                   text[afterBracket] == "(",
                   let closeParen = text[text.index(after: afterBracket)...].firstIndex(of: ")")
                {
                    let label = String(text[text.index(after: i)..<closeBracket])
                    let url = String(text[text.index(after: afterBracket)..<closeParen])
                    if label == url || !url.contains("://") {
                        output += label
                    } else {
                        output += "\(label) (\(url))"
                    }
                    i = text.index(after: closeParen)
                    continue
                }
            }
            if text[i] != "`" {
                output.append(text[i])
            }
            i = text.index(after: i)
        }
        return output
    }

    private static func isRepeatedChar(_ text: String, char: Character, minCount: Int) -> Bool {
        text.count >= minCount && text.allSatisfy { $0 == char }
    }

    private static func isHorizontalRule(_ text: String) -> Bool {
        let stripped = text.replacingOccurrences(of: " ", with: "")
        return isRepeatedChar(stripped, char: "-", minCount: 3)
            || isRepeatedChar(stripped, char: "*", minCount: 3)
            || isRepeatedChar(stripped, char: "_", minCount: 3)
    }

    private static func parseATXHeading(_ text: String) -> (level: Int, text: String)? {
        var hashes = 0
        var idx = text.startIndex
        while idx < text.endIndex && text[idx] == "#" && hashes < 6 {
            hashes += 1
            idx = text.index(after: idx)
        }
        guard hashes > 0, idx < text.endIndex, text[idx] == " " else { return nil }
        let content = String(text[text.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (hashes, content)
    }

    private static func isTableSeparatorRow(_ text: String) -> Bool {
        guard text.hasPrefix("|"), text.hasSuffix("|") else { return false }
        let inner = text.dropFirst().dropLast()
        let parts = inner.split(separator: "|")
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { part in
            let t = part.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && t.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func parseTableCells(_ text: String) -> [String] {
        text.dropFirst().dropLast()
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func parseNumberedItem(_ text: String) -> (prefix: String, body: String)? {
        guard let dotIdx = text.firstIndex(of: ".") else { return nil }
        let digits = text[..<dotIdx]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        let afterDot = text.index(after: dotIdx)
        guard afterDot < text.endIndex, text[afterDot] == " " else { return nil }
        let body = String(text[text.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return nil }
        return ("\(digits).", body)
    }
}

/// User-facing Help, Macro Cheat Sheet, Privacy Notice, ACL-Compliant Disclaimers,
/// Open-Source Licenses, Trademark Notice, and Zero-PII Diagnostics window.
public struct HelpAndLegalView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: AppleVaultViewModel
    @ObservedObject var expander: GlobalMacExpander
    @ObservedObject var shortcuts: AppShortcutController
    @Binding var selectedTab: HelpLegalTab
    let onOpenShortcutSettings: () -> Void
    let onDismiss: () -> Void

    @State private var copiedNotice: String = ""

    private var palette: SnipVaneMonochromePalette {
        SnipVaneMonochromePalette(colorScheme: colorScheme)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("SnipVane — Help, Privacy & Legal")
                    .font(.title3.bold())
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("Done") {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accentBlue)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.canvas)

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 1)

            TabView(selection: $selectedTab) {
                helpTab
                    .tabItem { Label("Help & Macros", systemImage: "questionmark.circle") }
                    .tag(HelpLegalTab.help)

                shortcutKeysTab
                    .tabItem { Label("Shortcut Keys", systemImage: "keyboard") }
                    .tag(HelpLegalTab.shortcuts)

                privacyTab
                    .tabItem { Label("Privacy & Security", systemImage: "hand.raised.fill") }
                    .tag(HelpLegalTab.privacy)

                legalTab
                    .tabItem { Label("Legal & Licenses", systemImage: "doc.text.fill") }
                    .tag(HelpLegalTab.legal)

                aboutTab
                    .tabItem { Label("About", systemImage: "info.circle") }
                    .tag(HelpLegalTab.about)
            }
            .padding(16)
        }
        .frame(width: 700, height: 610)
        .background(palette.canvas)
        .foregroundStyle(palette.ink)
        .tint(palette.accentBlue)
        .groupBoxStyle(SnipVaneMonochromeGroupBoxStyle(colorScheme: colorScheme))
    }

    public static let matchModeGuideItems: [MatchModeGuideItem] = [
        MatchModeGuideItem(
            boundary: .wordBoundary,
            title: "Word Boundary (Space)",
            badge: "Recommended Default",
            plainSummary: "Waits until you finish typing your shortcut and press Space, Return, Tab, or punctuation (such as . or ,). Your space or punctuation is kept automatically.",
            howToUse: "Type your shortcut as its own word, then press Space, Return, Tab, or punctuation to expand it.",
            expandsExample: "\"ty \" → \"Thank you! \"   •   \"hello ty.\" → \"hello Thank you!.\"   •   \"(ty)\" → \"(Thank you!)\"",
            doesNotExpandExample: "\"party \" stays \"party \" (never interrupts another word containing \"ty\").",
            bestFor: "Everyday phrases, greetings, email sign-offs, and short letter triggers like \"ty\" or \"omw\"."
        ),
        MatchModeGuideItem(
            boundary: .delimiter,
            title: "Delimiter (After Space)",
            badge: "Instant After Space",
            plainSummary: "Expands immediately the moment you type the last letter of your shortcut—no Spacebar needed afterward—as long as it starts right after a Space, Return (new line), Tab, or in an empty text box.",
            howToUse: "Start in an empty box, on a new line, or after pressing Space, then type your shortcut. It replaces right away on the last character.",
            expandsExample: "Empty box \"ty\" → \"Thank you!\"   •   \"hello ty\" → \"hello Thank you!\"   •   New line \"ty\" → \"Thank you!\"",
            doesNotExpandExample: "\"party\" stays \"party\"   •   \"hello.ty\" stays \"hello.ty\" (punctuation before the shortcut does not trigger it).",
            bestFor: "Fast typing with no extra space afterward—ideal when inserting names, dates, or quick replies on the spot."
        ),
        MatchModeGuideItem(
            boundary: .immediate,
            title: "Immediate (Anywhere)",
            badge: "Instant Everywhere",
            plainSummary: "Expands immediately on the last letter no matter what sits right before it—even attached to another word, number, or symbol.",
            howToUse: "Use a unique symbol prefix like \";\" or \"@\" so it never fires by mistake, then type it anywhere.",
            expandsExample: "\";addr\" expands immediately anywhere—even right after text or symbols like \"home;addr\".",
            doesNotExpandExample: "Watch out: Avoid plain-letter shortcuts like \"ty\" here, because typing \"party\" would turn into \"parThank you!\".",
            bestFor: "Unique symbol shortcuts (such as \";sig\", \";date\", or \"@@\") that you want to work inside URLs, forms, or code."
        ),
    ]

    public static func shortMatchHint(for boundary: AppleTriggerBoundary) -> String {
        switch boundary {
        case .wordBoundary:
            return "Word Boundary: Press Space, Return, Tab, or punctuation after the trigger to expand (safest default)."
        case .delimiter:
            return "Delimiter: Expands instantly on the last letter after a Space, new line, Tab, or empty box (no Space needed after)."
        case .immediate:
            return "Immediate: Expands instantly anywhere, even mid-word (best with unique prefixes like ;sig or @@)."
        }
    }

    // MARK: - Tab 1: Help & Macros

    private var helpTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Quick Start") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Create a snippet with a short trigger (for example, ;date or ty) and a replacement phrase.")
                        Text("2. Choose a Match mode (Word Boundary is the safest default) and test it immediately in the Live Test Pad.")
#if MAC_APP_STORE
                        Text("3. Click Copy on any snippet in the Vault or Menu Bar icon to expand macros and copy the result to your clipboard.")
                        Text("4. Choose a custom Markdown folder anytime via Change Folder… (persisted securely with macOS Security-Scoped Bookmarks).")
#else
                        Text("3. For typing expansion across all macOS apps, click Enable Global Expansion… and toggle SnipVane on under System Settings → Privacy & Security → Accessibility.")
                        Text("4. Press Backspace immediately after an expansion to undo it and restore your original trigger. If Return or Tab completed the trigger, this only works in apps that let SnipVane check the text before the cursor.")
#endif
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Match Modes — Choosing When a Snippet Expands") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("When creating a snippet, the Match menu controls when SnipVane swaps your shortcut for the full phrase. Imagine you create a snippet where typing \"ty\" expands to \"Thank you!\":")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)

                        ForEach(Self.matchModeGuideItems) { item in
                            matchModeCard(item)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Quick Pick — Not Sure Which One to Choose?")
                                .font(.callout.bold())
                                .foregroundStyle(.primary)
                            Text("• Start with Word Boundary (Space) if you want SnipVane to wait until you press Space or punctuation.")
                            Text("• Pick Delimiter (After Space) if you want instant expansion without pressing Space afterward, while staying safe inside normal words.")
                            Text("• Pick Immediate (Anywhere) only for unique shortcuts like ;sig or @@ that you want to expand even attached to another word.")
                            Text("• Tip: Try any snippet safely in the Live Test Pad on the right side of the main window before using it in emails or documents.")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.outline, lineWidth: 1)
                )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Master Search Operators & Commands") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SnipVane Search supports full Boolean logic, exact phrases, prefix wildcards, word proximity, tag triage, scoped field filters, date filters, and snippet mode filters—evaluated strictly in memory and never logged to disk.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("Syntax & precedence: Do not put a space after a minus sign or colon (for example, write -draft and tag:work). Evaluation order: ( ) first, then - / NOT, then AND (or space), then OR / |.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        ForEach(SnippetSearchOperatorCatalog.categoryOrder, id: \.self) { category in
                            let items = SnippetSearchOperatorCatalog.operators.filter { $0.category == category }
                            if !items.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(category)
                                        .font(.callout.bold())
                                        .foregroundStyle(.primary)
                                        .padding(.top, 2)
                                    ForEach(items) { item in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.syntax)
                                                .font(.callout.bold())
                                                .foregroundStyle(.primary)
                                            Text("\(item.behavior) Example: \(item.example)")
                                                .font(.callout)
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .padding(6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(palette.outline, lineWidth: 1)
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Macros & Cursor Placement") {
                    VStack(alignment: .leading, spacing: 6) {
                        macroRow("{{date}}", "Inserts today's date (YYYY-MM-DD).")
                        macroRow("{{time}}", "Inserts the current local time (HH:mm).")
                        macroRow("{{clipboard}}", "Inserts current plain-text clipboard content.")
                        macroRow("{{snippet:;other}}", "Embeds another snippet by trigger (recursion-guarded).")
                        macroRow("$|", "Places the text cursor at this position after expansion.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Markdown (.md) Snippets Folder") {
                    VStack(alignment: .leading, spacing: 6) {
#if MAC_APP_STORE
                        Text("Each snippet is saved as an individual .md file in SnipVane's App Sandbox Documents container by default, or in any folder you choose via Change Folder… (persisted with macOS Security-Scoped Bookmarks). Adding or editing any .md file automatically updates SnipVane.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
#else
                        Text("Each snippet is saved as an individual .md file in your selected folder (default: ~/Documents/SnipVane). Adding or editing any .md file in Finder or another editor automatically updates SnipVane.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
#endif
                        Text("""
                        ---
                        trigger: ;meet
                        boundary: wordBoundary
                        caseMode: exact
                        ---
                        Notes {{date}}:
                        - $|
                        """)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.outline, lineWidth: 1)
                )
                        Text("Valid boundary values in YAML frontmatter: wordBoundary (Space/punctuation after), delimiter (instant after Space/new line/Tab), or immediate (instant anywhere). Plain .md files without YAML frontmatter also work automatically: the filename becomes the trigger and the file body becomes the replacement.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Keyboard Shortcuts & Troubleshooting") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("• Shortcut Keys start unassigned by default on a fresh install. View all app functions alphabetically under Help → Shortcut Keys, or assign custom shortcuts under Settings → Shortcut Keys…")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
#if MAC_APP_STORE
                        Text("• App Sandbox Folder Access: Use Change Folder… to grant persistent read/write access to any folder on your Mac via macOS Security-Scoped Bookmarks.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
#else
                        Text("• Password Protection: SnipVane automatically pauses and clears its volatile buffer whenever macOS Secure Input is active (password fields, Keychain, terminal sudo).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("• After Updating SnipVane: If system-wide expansion stops after replacing SnipVane.app, toggle SnipVane off and back on in System Settings → Privacy & Security → Accessibility.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
#endif
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
            .padding(.trailing, 8)
        }
    }

    private func matchModeCard(_ item: MatchModeGuideItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(item.title)
                    .font(.callout.bold())
                Text(item.badge)
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.surface, in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(palette.outline, lineWidth: 1)
                    )
                    .foregroundStyle(palette.ink)
            }
            Text(item.plainSummary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text("How to use: \(item.howToUse)")
                Text("Expands: \(item.expandsExample)")
                Text("Stays untouched: \(item.doesNotExpandExample)")
                Text("Best for: \(item.bestFor)")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(palette.outline, lineWidth: 1)
        )
    }

    private func macroRow(_ token: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(token)
                .font(.callout.bold())
                .frame(width: 145, alignment: .leading)
            Text(desc)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Tab 2: Shortcut Keys Guide (Alphabetical)

    private var shortcutKeysTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                GroupBox("Shortcut Keys Guide (Alphabetical)") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 10) {
                            Text("All SnipVane functions start with no shortcut keys assigned by default on a fresh install. Assign or change any shortcut anytime in Settings → Shortcut Keys…")
                                .font(.callout)
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Customize in Settings…") {
                                onOpenShortcutSettings()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accentBlue)
                        }

                        ForEach(AppShortcutAction.alphabeticalActions) { action in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(action.title)
                                            .font(.callout.bold())
                                            .foregroundStyle(palette.ink)
                                        Text(action.area)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(palette.surface, in: Capsule())
                                            .overlay(
                                                Capsule()
                                                    .stroke(palette.outline, lineWidth: 1)
                                            )
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                    Text(action.summary)
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                Text(shortcuts.displayText(for: action))
                                    .font(.system(.caption, design: .monospaced).bold())
                                    .foregroundStyle(palette.ink)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .frame(minWidth: 94)
                                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(palette.outline, lineWidth: 1)
                                    )
                            }
                            .padding(8)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(palette.outline, lineWidth: 1)
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
            .padding(.trailing, 8)
        }
    }

    // MARK: - Tab 3: Privacy & Security

    private var privacyTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Local-First & Zero-Telemetry Summary") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("• Zero Developer Servers & Zero Telemetry: SnipVane collects no analytics, crash telemetry, advertising identifiers, or keystroke logs.")
                        Text("• Deterministic Local Engine (Zero ADM / Zero Generative AI): In line with Australian Privacy Act 1988 (Cth) APP 1.7–1.9 (10 December 2026) and EU AI Act Art. 50, SnipVane performs strictly deterministic local text replacement with no automated decision-making or cloud AI inference.")
                        Text("• Volatile Keystroke Buffers & Secure Input: Live keystrokes are held only in bounded in-memory buffers and cleared immediately in password/Secure Input fields.")
                        Text("• Full Local Data Ownership: Snippets are plain .md files under your chosen folder. You can erase all local snippets, cache, and Keychain items anytime via Delete All Local Snippets & Cache (two-step failsafe).")
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                bundledDocumentBox(
                    title: "Privacy Policy",
                    filename: "PRIVACY.md",
                    fallback: "SnipVane operates 100% local-first with zero developer-operated servers and zero personal data collection."
                )

                bundledDocumentBox(
                    title: "Security & Vulnerability Reporting (EU CRA Art. 14)",
                    filename: "SECURITY.md",
                    fallback: "Report suspected security vulnerabilities privately via GitHub Private Vulnerability Reporting on crispvane-labs/snipvane."
                )
            }
            .padding(.trailing, 8)
        }
    }

    // MARK: - Tab 3: Legal & Licenses

    private var legalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Copyright, Warranty & Australian Consumer Law (ACL)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Copyright © 2026 Crispvane Labs Contributors. Dual-licensed under MIT OR Apache-2.0.")
                            .font(.callout.bold())
                        Text("Warranty and liability disclaimers apply only to the maximum extent permitted by applicable law and never exclude, restrict, or modify any non-excludable statutory consumer guarantee, right, or remedy under the Australian Consumer Law (Schedule 2 to the Competition and Consumer Act 2010 (Cth)) or equivalent mandatory consumer protection laws.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("Independent Software Non-Affiliation: SnipVane is an independent software project and is not affiliated with, endorsed by, or sponsored by Apple Inc., Alphabet Inc., Google LLC, Microsoft Corporation, Mozilla Foundation, or Huawei Device Co. All trademarks remain the property of their respective owners.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                bundledDocumentBox(
                    title: "Trademark & Brand Notice",
                    filename: "TRADEMARK_NOTICE.md",
                    fallback: "The SnipVane name, logo, and icon assets are reserved and not licensed under MIT or Apache-2.0."
                )

                bundledDocumentBox(
                    title: "Open-Source License",
                    filename: "LICENSE",
                    fallback: "Dual-licensed under MIT OR Apache-2.0."
                )

                bundledDocumentBox(
                    title: "Third-Party Open-Source Notices",
                    filename: "THIRD_PARTY_NOTICES.md",
                    fallback: "Third-party open-source component notices are included in the repository Third-Party Open-Source Notices."
                )
            }
            .padding(.trailing, 8)
        }
    }

    // MARK: - Tab 4: About & Diagnostics

    private var aboutTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("SnipVane")
                        .font(.title2.bold())
                    Text("Version \(appVersionString) • macOS Native (\(architectureDescription))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Copyright © 2026 Crispvane Labs Contributors • MIT OR Apache-2.0")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            GroupBox("Zero-PII Runtime Diagnostics") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• Active Snippets: \(model.entries.count)")
#if MAC_APP_STORE
                    Text("• Distribution Mode: Mac App Store (App Sandbox)")
#else
                    Text("• Accessibility Permission: \(expander.isAccessibilityTrusted ? "Granted" : "Not Granted")")
                    Text("• Global Event Tap: \(expander.isTapRunning ? "Running" : "Stopped")")
                    Text("• Secure Input Active: \(expander.isSecureInputActive ? "Yes (Paused)" : "No")")
#endif
                    Text("• macOS Version: \(ProcessInfo.processInfo.operatingSystemVersionString)")
                    HStack {
                        Button("Copy Zero-PII Diagnostics") {
#if MAC_APP_STORE
                            let summary = """
                            SnipVane \(appVersionString) (Mac App Store Sandbox)
                            macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
                            Snippets: \(model.entries.count)
                            """
#else
                            let summary = """
                            SnipVane \(appVersionString)
                            macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
                            Snippets: \(model.entries.count)
                            AccessibilityTrusted: \(expander.isAccessibilityTrusted)
                            EventTapRunning: \(expander.isTapRunning)
                            SecureInputActive: \(expander.isSecureInputActive)
                            Paused: \(expander.isPaused)
                            """
#endif
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(summary, forType: .string)
                            copiedNotice = "Copied zero-PII diagnostics to clipboard."
                        }
                        .buttonStyle(.bordered)
                        if !copiedNotice.isEmpty {
                            Text(copiedNotice)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            Spacer()
        }
    }

    // MARK: - Helpers

    private var appVersionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var architectureDescription: String {
        switch Bundle.main.executableArchitectures?.map(\.intValue) {
        case [NSBundleExecutableArchitectureARM64]: "Apple silicon"
        case [NSBundleExecutableArchitectureX86_64]: "Intel"
        default: "Universal"
        }
    }

    private func bundledDocumentBox(title: String, filename: String, fallback: String) -> some View {
        let text = loadBundledLegalText(filename) ?? fallback
        let blocks = HelpDocumentRenderer.parse(text)
        return GroupBox(title) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        formattedBlockView(block)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
            .frame(maxHeight: 220)
            .padding(6)
        }
    }

    @ViewBuilder
    private func formattedBlockView(_ block: HelpDocumentBlock) -> some View {
        switch block {
        case .title(let text):
            Text(HelpDocumentRenderer.inlineAttributedString(text, baseFont: .headline))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let text):
            Text(HelpDocumentRenderer.inlineAttributedString(text, baseFont: .callout.bold()))
                .foregroundStyle(.primary)
                .padding(.top, 4)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text):
            Text(HelpDocumentRenderer.inlineAttributedString(text, baseFont: .callout))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let text):
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.callout)
                    .foregroundStyle(.primary)
                Text(HelpDocumentRenderer.inlineAttributedString(text, baseFont: .callout))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .numbered(let prefix, let text):
            HStack(alignment: .top, spacing: 6) {
                Text(prefix)
                    .font(.callout.bold())
                    .foregroundStyle(.primary)
                Text(HelpDocumentRenderer.inlineAttributedString(text, baseFont: .callout))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .note(let text):
            Text(HelpDocumentRenderer.inlineAttributedString(text, baseFont: .callout))
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
                .fixedSize(horizontal: false, vertical: true)
        case .tableHeader(let cells):
            Text(cells.map { String(HelpDocumentRenderer.inlineAttributedString($0).characters) }.joined(separator: "  •  "))
                .font(.callout.bold())
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .tableRow(let cells):
            if let first = cells.first, cells.count > 1 {
                HStack(alignment: .top, spacing: 6) {
                    Text("•")
                        .font(.callout)
                        .foregroundStyle(.primary)
                    Text(HelpDocumentRenderer.inlineAttributedString("**\(first):** " + cells.dropFirst().joined(separator: " — "), baseFont: .callout))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let only = cells.first {
                Text(HelpDocumentRenderer.inlineAttributedString(only, baseFont: .callout))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .command(let text):
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.outline, lineWidth: 1)
                )
                .fixedSize(horizontal: false, vertical: true)
        case .divider:
            Divider()
                .padding(.vertical, 2)
        }
    }

    private func loadBundledLegalText(_ filename: String) -> String? {
        guard let resURL = Bundle.main.resourceURL else { return nil }
        let fileURL = resURL.appendingPathComponent("Legal", isDirectory: true).appendingPathComponent(filename)
        return try? String(contentsOf: fileURL, encoding: .utf8)
    }
}
#endif
