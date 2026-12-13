// Copyright 2026 Crispvane Labs Contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Normalized searchable representation of a SnipVane snippet evaluated strictly in volatile memory.
/// Never logs or persists user search queries to disk.
public struct SnippetSearchDocument: Sendable, Equatable {
    public let trigger: String
    public let replacement: String
    public let boundary: AppleTriggerBoundary
    public let caseMode: AppleCaseMode
    public let relativePath: String
    public let filename: String
    public let updatedDateISO: String
    public let tags: Set<String>
    public let headers: [String]
    public let hasMacro: Bool

    public init(
        entry: CompactIndexEntry,
        relativePath: String = "",
        updatedDateISO: String = "",
        extraTags: [String] = []
    ) {
        self.trigger = entry.trigger
        self.replacement = entry.replacement
        self.boundary = entry.boundary
        self.caseMode = entry.caseMode
        self.relativePath = relativePath
        self.filename = relativePath.isEmpty ? "" : (relativePath as NSString).lastPathComponent
        self.updatedDateISO = updatedDateISO

        var extractedTags = SnippetSearchEngine.extractPlainTags(from: entry.replacement)
        for raw in extraTags {
            let normalized = SnippetSearchEngine.normalizeTag(raw)
            if !normalized.isEmpty {
                extractedTags.insert(normalized)
            }
        }
        self.tags = extractedTags
        self.headers = SnippetSearchEngine.extractATXHeaders(from: entry.replacement)
        self.hasMacro = SnippetSearchEngine.containsDynamicMacro(entry.replacement)
    }
}

public enum SnippetSearchPredicate: Sendable, Equatable {
    case term(String)
    case phrase(String)
    case prefix(String)
    case around(left: String, right: String, distance: Int)
    case hasTag
    case isUntagged
    case tag(pattern: String, isPrefix: Bool)
    case inTitle(value: String, isPrefix: Bool)
    case filename(value: String, isPrefix: Bool)
    case fileExtension(String)
    case afterDate(Int)
    case beforeDate(Int)
    case trigger(value: String, isPrefix: Bool)
    case matchBoundary(AppleTriggerBoundary)
    case caseMode(AppleCaseMode)
    case hasMacro
}

/// Recursive-descent Boolean AST shared across Tockslip (Android/macOS) and Sheafmark (macOS)
/// with precedence: `( )` -> `-` / `NOT` -> `AND` (or implicit space) -> `OR` / `|`.
public indirect enum SnippetSearchAST: Sendable, Equatable {
    case matchAll
    case matchNone
    case and(SnippetSearchAST, SnippetSearchAST)
    case or(SnippetSearchAST, SnippetSearchAST)
    case not(SnippetSearchAST)
    case predicate(SnippetSearchPredicate)

    public func evaluate(against document: SnippetSearchDocument) -> Bool {
        let ctx = SnippetSearchEvaluationContext(document: document)
        return evaluate(in: ctx)
    }

    internal func evaluate(in ctx: SnippetSearchEvaluationContext) -> Bool {
        switch self {
        case .matchAll:
            return true
        case .matchNone:
            return false
        case .and(let lhs, let rhs):
            return lhs.evaluate(in: ctx) && rhs.evaluate(in: ctx)
        case .or(let lhs, let rhs):
            return lhs.evaluate(in: ctx) || rhs.evaluate(in: ctx)
        case .not(let inner):
            return !inner.evaluate(in: ctx)
        case .predicate(let pred):
            return ctx.matches(pred)
        }
    }
}

public struct ParsedSnippetSearchQuery: Sendable, Equatable {
    public let rawInput: String
    public let ast: SnippetSearchAST
    public let unsupportedNotices: [String]

    public var isEmpty: Bool {
        rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func matches(_ document: SnippetSearchDocument) -> Bool {
        ast.evaluate(against: document)
    }
}

public struct SnippetSearchOperatorHelpEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let category: String
    public let syntax: String
    public let behavior: String
    public let example: String
    public let insertTemplate: String

    public init(
        id: String,
        category: String,
        syntax: String,
        behavior: String,
        example: String,
        insertTemplate: String
    ) {
        self.id = id
        self.category = category
        self.syntax = syntax
        self.behavior = behavior
        self.example = example
        self.insertTemplate = insertTemplate
    }
}

/// 100% static, offline, Zero-PII catalog of SnipVane Master Search operators (unified with Tockslip & Sheafmark).
public enum SnippetSearchOperatorCatalog {
    public static let categoryOrder: [String] = [
        "Core Boolean",
        "Wildcard & Proximity",
        "Tags & Triage",
        "Scoped Fields & Dates",
        "SnipVane Snippet Filters",
    ]

    public static let operators: [SnippetSearchOperatorHelpEntry] = [
        // Core Boolean
        SnippetSearchOperatorHelpEntry(
            id: "bool-and",
            category: "Core Boolean",
            syntax: "term1 term2  or  term1 AND term2",
            behavior: "Matches snippets containing every listed term (case-insensitive).",
            example: "invoice AND payment",
            insertTemplate: "AND "
        ),
        SnippetSearchOperatorHelpEntry(
            id: "bool-or",
            category: "Core Boolean",
            syntax: "term1 OR term2  (also |)",
            behavior: "Matches snippets containing either term (use uppercase OR or |).",
            example: "greeting OR signature",
            insertTemplate: "OR "
        ),
        SnippetSearchOperatorHelpEntry(
            id: "bool-not",
            category: "Core Boolean",
            syntax: "-term, -\"phrase\", -(...), or NOT term",
            behavior: "Excludes matches for a term, exact phrase, operator, or group (no space after -).",
            example: "(email OR reply) -draft",
            insertTemplate: "-"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "exact-phrase",
            category: "Core Boolean",
            syntax: "\"exact phrase\"",
            behavior: "Matches the exact contiguous phrase across trigger, replacement, or filename.",
            example: "\"kind regards\"",
            insertTemplate: "\"\""
        ),
        SnippetSearchOperatorHelpEntry(
            id: "group-parens",
            category: "Core Boolean",
            syntax: "(expr1 OR expr2) expr3",
            behavior: "Controls evaluation order: ( ) first, then - / NOT, then AND, then OR / |.",
            example: "(;sig OR ;meet) -archive",
            insertTemplate: "()"
        ),

        // Wildcard & Proximity
        SnippetSearchOperatorHelpEntry(
            id: "prefix-wildcard",
            category: "Wildcard & Proximity",
            syntax: "prefix*",
            behavior: "Matches words starting with the prefix (leading *suffix is unsupported).",
            example: "sched*",
            insertTemplate: "*"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "around-proximity",
            category: "Wildcard & Proximity",
            syntax: "term1 AROUND(N) term2",
            behavior: "Matches when term1 and term2 appear within N words of each other (1 to 100).",
            example: "thank AROUND(4) feedback",
            insertTemplate: "AROUND(5) "
        ),

        // Tags & Triage
        SnippetSearchOperatorHelpEntry(
            id: "has-tag",
            category: "Tags & Triage",
            syntax: "has:tag  (aliases: has:tags, is:tagged)",
            behavior: "Filters to snippets containing at least one #tag.",
            example: "has:tag",
            insertTemplate: "has:tag"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "untagged",
            category: "Tags & Triage",
            syntax: "-has:tag  (alias: is:untagged)",
            behavior: "Filters to untagged snippets (zero tags).",
            example: "is:untagged",
            insertTemplate: "is:untagged"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "specific-tag",
            category: "Tags & Triage",
            syntax: "tag:<name>  or  #<name>",
            behavior: "Matches snippets carrying that tag (supports wildcards like tag:work* or tag:team/*).",
            example: "tag:work*",
            insertTemplate: "tag:"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "exclude-tag",
            category: "Tags & Triage",
            syntax: "-tag:<name>  or  -#<name>",
            behavior: "Excludes snippets carrying that tag.",
            example: "has:tag -tag:archive",
            insertTemplate: "-tag:"
        ),

        // Scoped Fields & Dates
        SnippetSearchOperatorHelpEntry(
            id: "intitle",
            category: "Scoped Fields & Dates",
            syntax: "intitle:<term>  (alias: inheader:<term>)",
            behavior: "Matches trigger, first line of replacement, ATX Markdown headers (#..######), or filename stem.",
            example: "intitle:\"weekly notes\"",
            insertTemplate: "intitle:"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "filename",
            category: "Scoped Fields & Dates",
            syntax: "filename:<term>  (alias: inpath:<term>)",
            behavior: "Matches against the snippet .md filename or relative subfolder path.",
            example: "filename:meet",
            insertTemplate: "filename:"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "filetype",
            category: "Scoped Fields & Dates",
            syntax: "ext:<ext>  (alias: filetype:<ext>)",
            behavior: "Matches files by extension (for example, ext:md).",
            example: "ext:md",
            insertTemplate: "ext:md"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "date-range",
            category: "Scoped Fields & Dates",
            syntax: "after:YYYY-MM-DD  /  before:YYYY-MM-DD",
            behavior: "Filters snippets by their file modified date (inclusive).",
            example: "after:2026-12-01",
            insertTemplate: "after:2026-12-01"
        ),

        // SnipVane Snippet Filters
        SnippetSearchOperatorHelpEntry(
            id: "trigger-scope",
            category: "SnipVane Snippet Filters",
            syntax: "trigger:<text>",
            behavior: "Matches only against the snippet trigger keyword (supports prefix wildcard trigger:;m*).",
            example: "trigger:;m*",
            insertTemplate: "trigger:"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "match-mode",
            category: "SnipVane Snippet Filters",
            syntax: "match:word | match:delimiter | match:immediate",
            behavior: "Filters snippets by their expansion boundary mode (wordBoundary, delimiter, or immediate).",
            example: "match:delimiter",
            insertTemplate: "match:delimiter"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "case-mode",
            category: "SnipVane Snippet Filters",
            syntax: "case:exact | case:insensitive | case:propagate",
            behavior: "Filters snippets by their case-sensitivity mode.",
            example: "case:propagate",
            insertTemplate: "case:exact"
        ),
        SnippetSearchOperatorHelpEntry(
            id: "has-macro",
            category: "SnipVane Snippet Filters",
            syntax: "has:macro  (or -has:macro)",
            behavior: "Filters snippets containing dynamic macros ({{date}}, {{time}}, {{clipboard}}, {{snippet:...}}, or $|).",
            example: "has:macro",
            insertTemplate: "has:macro"
        ),
    ]
}

internal struct SnippetSearchEvaluationContext {
    let document: SnippetSearchDocument
    let loweredTrigger: String
    let loweredCombinedText: String
    let normalizedPhraseText: String
    let loweredWords: [String]
    let loweredTitleAndHeaders: String
    let loweredRelativePath: String
    let loweredFilename: String
    let dateYMDInt: Int

    init(document: SnippetSearchDocument) {
        self.document = document
        self.loweredTrigger = document.trigger.precomposedStringWithCompatibilityMapping.lowercased()
        let tagBlob = document.tags.sorted().map { "#\($0) \($0)" }.joined(separator: " ")
        let headerBlob = document.headers.joined(separator: "\n")
        let combined = "\(document.trigger)\n\(document.replacement)\n\(document.relativePath)\n\(tagBlob)"
        let lowered = combined.precomposedStringWithCompatibilityMapping.lowercased()
        self.loweredCombinedText = lowered
        self.normalizedPhraseText = lowered
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        self.loweredWords = lowered
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        let firstLine = document.replacement.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let filenameStem = (document.filename as NSString).deletingPathExtension
        let titleComposite = "\(document.trigger)\n\(firstLine)\n\(filenameStem)\n\(headerBlob)"
        self.loweredTitleAndHeaders = titleComposite.precomposedStringWithCompatibilityMapping.lowercased()
        self.loweredRelativePath = document.relativePath.precomposedStringWithCompatibilityMapping.lowercased()
        self.loweredFilename = document.filename.precomposedStringWithCompatibilityMapping.lowercased()
        self.dateYMDInt = SnippetSearchEngine.parseYMDInt(String(document.updatedDateISO.prefix(10))) ?? 0
    }

    func matches(_ predicate: SnippetSearchPredicate) -> Bool {
        switch predicate {
        case .term(let raw):
            let needle = raw.precomposedStringWithCompatibilityMapping.lowercased()
            guard !needle.isEmpty else { return true }
            return loweredCombinedText.contains(needle)

        case .phrase(let raw):
            let needle = raw.precomposedStringWithCompatibilityMapping
                .lowercased()
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !needle.isEmpty else { return true }
            return normalizedPhraseText.contains(needle)

        case .prefix(let rawStem):
            let stem = rawStem.precomposedStringWithCompatibilityMapping.lowercased()
            guard !stem.isEmpty else { return true }
            if loweredWords.contains(where: { $0.hasPrefix(stem) }) {
                return true
            }
            return SnippetSearchEngine.containsTokenPrefix(in: loweredCombinedText, prefix: stem)

        case .around(let leftRaw, let rightRaw, let distance):
            let left = leftRaw.precomposedStringWithCompatibilityMapping.lowercased()
            let right = rightRaw.precomposedStringWithCompatibilityMapping.lowercased()
            guard !left.isEmpty, !right.isEmpty else { return true }
            var leftPositions: [Int] = []
            var rightPositions: [Int] = []
            for (idx, word) in loweredWords.enumerated() {
                if word == left || word.hasPrefix(left) { leftPositions.append(idx) }
                if word == right || word.hasPrefix(right) { rightPositions.append(idx) }
            }
            let maxDelta = max(1, distance + 1)
            for lPos in leftPositions {
                for rPos in rightPositions where abs(lPos - rPos) <= maxDelta {
                    return true
                }
            }
            return false

        case .hasTag:
            return !document.tags.isEmpty

        case .isUntagged:
            return document.tags.isEmpty

        case .tag(let pattern, let isPrefix):
            let normalized = SnippetSearchEngine.normalizeTag(pattern)
            guard !normalized.isEmpty else { return !document.tags.isEmpty }
            if isPrefix {
                return document.tags.contains { $0.hasPrefix(normalized) }
            }
            return document.tags.contains(normalized)

        case .inTitle(let value, let isPrefix):
            let needle = value.precomposedStringWithCompatibilityMapping.lowercased()
            guard !needle.isEmpty else { return true }
            if isPrefix {
                return SnippetSearchEngine.containsTokenPrefix(in: loweredTitleAndHeaders, prefix: needle)
            }
            return loweredTitleAndHeaders.contains(needle)

        case .filename(let value, let isPrefix):
            let needle = value.precomposedStringWithCompatibilityMapping.lowercased()
            guard !needle.isEmpty else { return true }
            if isPrefix {
                return loweredFilename.hasPrefix(needle)
                    || SnippetSearchEngine.containsTokenPrefix(in: loweredRelativePath, prefix: needle)
            }
            return loweredFilename.contains(needle) || loweredRelativePath.contains(needle)

        case .fileExtension(let rawExt):
            let clean = rawExt.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !clean.isEmpty else { return true }
            return loweredRelativePath.hasSuffix(".\(clean)")

        case .afterDate(let minYMD):
            return dateYMDInt > 0 && dateYMDInt >= minYMD

        case .beforeDate(let maxYMD):
            return dateYMDInt > 0 && dateYMDInt <= maxYMD

        case .trigger(let value, let isPrefix):
            let needle = value.precomposedStringWithCompatibilityMapping.lowercased()
            guard !needle.isEmpty else { return true }
            if isPrefix {
                return loweredTrigger.hasPrefix(needle)
            }
            return loweredTrigger.contains(needle)

        case .matchBoundary(let expected):
            return document.boundary == expected

        case .caseMode(let expected):
            return document.caseMode == expected

        case .hasMacro:
            return document.hasMacro
        }
    }
}

/// Unified Tockslip + Sheafmark recursive-descent Boolean & Master Search engine for SnipVane.
public enum SnippetSearchEngine {
    public static let maxQueryUTF8Bytes = 2_048
    public static let maxNestingDepth = 32

    public static func parse(_ query: String) -> ParsedSnippetSearchQuery {
        if query.utf8.count > maxQueryUTF8Bytes {
            return ParsedSnippetSearchQuery(
                rawInput: query,
                ast: .matchNone,
                unsupportedNotices: ["Search query exceeds maximum length (\(maxQueryUTF8Bytes) bytes)."]
            )
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedSnippetSearchQuery(rawInput: query, ast: .matchAll, unsupportedNotices: [])
        }

        let rawTokens = tokenize(trimmed)
        var notices: [String] = []
        let lexTokens = buildLexTokens(from: rawTokens, notices: &notices)
        guard !lexTokens.isEmpty else {
            return ParsedSnippetSearchQuery(
                rawInput: query,
                ast: notices.isEmpty ? .matchAll : .matchNone,
                unsupportedNotices: notices
            )
        }

        var parser = RecursiveDescentParser(tokens: lexTokens)
        let ast = parser.parseRoot()
        if parser.overflowed {
            notices.append("Search query nesting exceeds maximum depth (\(maxNestingDepth)).")
            return ParsedSnippetSearchQuery(rawInput: query, ast: .matchNone, unsupportedNotices: notices)
        }
        return ParsedSnippetSearchQuery(rawInput: query, ast: ast, unsupportedNotices: notices)
    }

    public static func matches(query: String, document: SnippetSearchDocument) -> Bool {
        parse(query).matches(document)
    }

    // MARK: - Helpers (Tags, Headers, Macros, Dates)

    public static func normalizeTag(_ raw: String) -> String {
        var s = raw.precomposedStringWithCompatibilityMapping.lowercased()
        if s.hasPrefix("#") { s.removeFirst() }
        let trailingSlash = s.hasSuffix("/")
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trailingSlash && !s.isEmpty {
            s.append("/")
        }
        return s
    }

    /// Extracts CommonMark plain-text `#tag` tokens while ignoring ATX headers (`# Heading`),
    /// URL fragments (`https://...#top`), `C#`, and pure numeric tokens (`#42`).
    public static func extractPlainTags(from text: String) -> Set<String> {
        var tags: Set<String> = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "#" {
                // Must be at start of text or preceded by whitespace / opening delimiter (never alphanumeric, `/`, `:` or `#`).
                let validBoundary: Bool
                if i == 0 {
                    validBoundary = true
                } else {
                    let prev = chars[i - 1]
                    validBoundary = prev.isWhitespace || prev == "(" || prev == "[" || prev == "{" || prev == "," || prev == ";"
                }
                if validBoundary {
                    var j = i + 1
                    var token = ""
                    while j < chars.count {
                        let ch = chars[j]
                        if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "/" {
                            token.append(ch)
                            j += 1
                        } else {
                            break
                        }
                    }
                    let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if !cleaned.isEmpty && cleaned.contains(where: { $0.isLetter }) {
                        tags.insert(cleaned.precomposedStringWithCompatibilityMapping.lowercased())
                    }
                    i = j
                    continue
                }
            }
            i += 1
        }
        return tags
    }

    public static func extractATXHeaders(from text: String) -> [String] {
        var headers: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            var hashCount = 0
            for ch in trimmed {
                if ch == "#" { hashCount += 1 } else { break }
            }
            if hashCount >= 1 && hashCount <= 6 {
                let rest = trimmed.dropFirst(hashCount)
                if rest.first == " " || rest.first == "\t" {
                    let title = rest.trimmingCharacters(in: .whitespaces)
                    if !title.isEmpty {
                        headers.append(title)
                    }
                }
            }
        }
        return headers
    }

    public static func containsDynamicMacro(_ text: String) -> Bool {
        if text.contains("$|") { return true }
        if text.contains("{{") && text.contains("}}") { return true }
        return false
    }

    public static func parseYMDInt(_ raw: String) -> Int? {
        let parts = raw.split { $0 == "-" || $0 == "/" }
        guard parts.count == 3,
              parts[0].count == 4,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]),
              (1...12).contains(m),
              (1...31).contains(d)
        else {
            return nil
        }
        return y * 10_000 + m * 100 + d
    }

    internal static func containsTokenPrefix(in haystackLower: String, prefix: String) -> Bool {
        guard !prefix.isEmpty else { return true }
        for token in haystackLower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" && $0 != ";" }) {
            if token.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    // MARK: - Lexer & Recursive-Descent Parser

    private enum LexToken: Equatable {
        case leftParen
        case rightParen
        case andOp
        case orOp
        case notOp
        case atom(SnippetSearchAST)
    }

    private static func tokenize(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false

        for ch in input {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == "|" && !inQuotes {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                result.append("|")
            } else if (ch == "(" || ch == ")") && !inQuotes {
                if current.uppercased() == "AROUND" && ch == "(" {
                    current.append(ch)
                } else if current.uppercased().hasPrefix("AROUND(") && ch == ")" {
                    current.append(ch)
                    result.append(current)
                    current = ""
                } else {
                    if !current.isEmpty {
                        result.append(current)
                        current = ""
                    }
                    result.append(String(ch))
                }
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func buildLexTokens(from rawTokens: [String], notices: inout [String]) -> [LexToken] {
        var out: [LexToken] = []
        var i = 0

        while i < rawTokens.count {
            let tok = rawTokens[i]
            let lower = tok.lowercased()

            // Proximity: `termA AROUND(N) termB`
            if i + 2 < rawTokens.count,
               tok != "(" && tok != ")" && tok != "AND" && tok != "OR" && tok != "NOT" && tok != "|" && tok != "-",
               let distance = parseAroundDistance(rawTokens[i + 1]) {
                let left = stripQuotes(tok)
                let right = stripQuotes(rawTokens[i + 2])
                if !left.isEmpty && !right.isEmpty {
                    out.append(.atom(.predicate(.around(left: left, right: right, distance: distance))))
                    i += 3
                    continue
                }
            }

            if tok == "(" {
                out.append(.leftParen)
                i += 1
                continue
            }
            if tok == ")" {
                out.append(.rightParen)
                i += 1
                continue
            }
            if tok == "AND" {
                out.append(.andOp)
                i += 1
                continue
            }
            if tok == "OR" || tok == "|" {
                out.append(.orOp)
                i += 1
                continue
            }
            if tok == "NOT" {
                out.append(.notOp)
                i += 1
                continue
            }
            if tok == "-" {
                if i + 1 < rawTokens.count, rawTokens[i + 1] == "(" {
                    out.append(.notOp)
                }
                i += 1
                continue
            }

            // Unsupported operators reported cleanly without crashing
            if lower.hasPrefix("define:") || lower.hasPrefix("allintitle:") || lower.hasPrefix("allintext:") || lower.hasPrefix("allinurl:") {
                let prefix = tok.split(separator: ":").first.map(String.init) ?? tok
                notices.append("Operator '\(prefix):' is not supported in SnipVane Search.")
                i += 1
                continue
            }
            if tok.contains("..") && tok.range(of: #"^\d+\.\.\d+$"#, options: .regularExpression) != nil {
                notices.append("Numeric range '\(tok)' is not supported; use after:YYYY-MM-DD or before:YYYY-MM-DD.")
                i += 1
                continue
            }
            if tok.hasPrefix("*") && tok.count > 1 {
                notices.append("Leading wildcard '\(tok)' is not supported; use trailing prefix 'term*'.")
                i += 1
                continue
            }

            let isNegated = tok.hasPrefix("-") && tok.count > 1
            let effectiveTok = isNegated ? String(tok.dropFirst()) : tok
            let effectiveLower = effectiveTok.lowercased()

            if let parsedAtom = parseScopedOrAtomicToken(
                token: effectiveTok,
                lower: effectiveLower,
                isNegated: isNegated,
                notices: &notices
            ) {
                out.append(.atom(isNegated ? .not(parsedAtom) : parsedAtom))
            }
            i += 1
        }
        return out
    }

    private static func parseScopedOrAtomicToken(
        token: String,
        lower: String,
        isNegated: Bool,
        notices: inout [String]
    ) -> SnippetSearchAST? {
        if lower == "has:tag" || lower == "has:tags" || lower == "is:tagged" {
            return .predicate(.hasTag)
        }
        if lower == "is:untagged" || lower == "has:notag" || lower == "has:notags" {
            return .predicate(.isUntagged)
        }
        if lower == "has:macro" || lower == "has:macros" {
            return .predicate(.hasMacro)
        }

        // `tag:<name>` (supports `tag:prefix*` and `tag:parent/*`)
        if lower.hasPrefix("tag:") {
            let rawVal = stripQuotes(String(token.dropFirst("tag:".count)))
            let clean = rawVal.hasPrefix("#") ? String(rawVal.dropFirst()) : rawVal
            guard !clean.isEmpty else { return nil }
            let isSlashWild = clean.hasSuffix("/*")
            let (pattern, isPrefix) = splitTrailingWildcard(clean)
            guard !pattern.isEmpty else { return nil }
            let finalPattern = isSlashWild ? "\(pattern.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/" : pattern.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return .predicate(.tag(pattern: finalPattern, isPrefix: isPrefix || isSlashWild))
        }

        // `#<name>` direct plain-tag shorthand (supports `#prefix*` / `#parent/*`)
        if token.hasPrefix("#") && token.count > 1 {
            let rawVal = String(token.dropFirst())
            let isSlashWild = rawVal.hasSuffix("/*")
            let (pattern, isPrefix) = splitTrailingWildcard(rawVal)
            let cleaned = pattern.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleaned.isEmpty else { return nil }
            let finalPattern = isSlashWild ? "\(cleaned)/" : cleaned
            return .predicate(.tag(pattern: finalPattern, isPrefix: isPrefix || isSlashWild))
        }

        // `intitle:<term>` / `inheader:<term>`
        if lower.hasPrefix("intitle:") || lower.hasPrefix("inheader:") {
            let prefixLen = lower.hasPrefix("intitle:") ? "intitle:".count : "inheader:".count
            let rawVal = stripQuotes(String(token.dropFirst(prefixLen)))
            guard !rawVal.isEmpty else { return nil }
            let (val, isPrefix) = splitTrailingWildcard(rawVal)
            guard !val.isEmpty else { return nil }
            return .predicate(.inTitle(value: val, isPrefix: isPrefix))
        }

        // `filename:<term>` / `inpath:<term>`
        if lower.hasPrefix("filename:") || lower.hasPrefix("inpath:") {
            let prefixLen = lower.hasPrefix("filename:") ? "filename:".count : "inpath:".count
            let rawVal = stripQuotes(String(token.dropFirst(prefixLen)))
            guard !rawVal.isEmpty else { return nil }
            let (val, isPrefix) = splitTrailingWildcard(rawVal)
            guard !val.isEmpty else { return nil }
            return .predicate(.filename(value: val, isPrefix: isPrefix))
        }

        // `filetype:<ext>` / `ext:<ext>`
        if lower.hasPrefix("filetype:") || lower.hasPrefix("ext:") {
            let prefixLen = lower.hasPrefix("filetype:") ? "filetype:".count : "ext:".count
            let val = stripQuotes(String(token.dropFirst(prefixLen)))
            guard !val.isEmpty else { return nil }
            return .predicate(.fileExtension(val))
        }

        // `after:YYYY-MM-DD`
        if lower.hasPrefix("after:") {
            let val = String(token.dropFirst("after:".count))
            if let ymd = parseYMDInt(val) {
                return .predicate(.afterDate(ymd))
            } else {
                notices.append("Invalid date '\(isNegated ? "-" : "")\(token)'; expected after:YYYY-MM-DD.")
                return nil
            }
        }

        // `before:YYYY-MM-DD`
        if lower.hasPrefix("before:") {
            let val = String(token.dropFirst("before:".count))
            if let ymd = parseYMDInt(val) {
                return .predicate(.beforeDate(ymd))
            } else {
                notices.append("Invalid date '\(isNegated ? "-" : "")\(token)'; expected before:YYYY-MM-DD.")
                return nil
            }
        }

        // SnipVane-specific scoped operators: `trigger:`, `match:`, `case:`
        if lower.hasPrefix("trigger:") {
            let rawVal = stripQuotes(String(token.dropFirst("trigger:".count)))
            guard !rawVal.isEmpty else { return nil }
            let (val, isPrefix) = splitTrailingWildcard(rawVal)
            guard !val.isEmpty else { return nil }
            return .predicate(.trigger(value: val, isPrefix: isPrefix))
        }

        if lower.hasPrefix("match:") {
            let val = stripQuotes(String(token.dropFirst("match:".count))).lowercased()
            switch val {
            case "word", "wordboundary", "word_boundary", "boundary", "space":
                return .predicate(.matchBoundary(.wordBoundary))
            case "delimiter", "delim":
                return .predicate(.matchBoundary(.delimiter))
            case "immediate", "anywhere":
                return .predicate(.matchBoundary(.immediate))
            default:
                notices.append("Unknown match mode '\(val)'; use match:word, match:delimiter, or match:immediate.")
                return nil
            }
        }

        if lower.hasPrefix("case:") {
            let val = stripQuotes(String(token.dropFirst("case:".count))).lowercased()
            switch val {
            case "exact":
                return .predicate(.caseMode(.exact))
            case "insensitive", "ignore", "caseinsensitive", "ignorecase":
                return .predicate(.caseMode(.caseInsensitive))
            case "propagate", "match", "propagatecase", "matchcase":
                return .predicate(.caseMode(.propagateCase))
            default:
                notices.append("Unknown case mode '\(val)'; use case:exact, case:insensitive, or case:propagate.")
                return nil
            }
        }

        // Quoted exact phrase `"exact phrase"`
        if token.hasPrefix("\"") && token.hasSuffix("\"") && token.count >= 2 {
            let inner = stripQuotes(token)
            guard !inner.isEmpty else { return nil }
            return .predicate(.phrase(inner))
        }

        // Trailing prefix wildcard `prefix*`
        if token.hasSuffix("*") && token.count > 1 && !token.dropLast().contains("*") {
            let stem = stripQuotes(String(token.dropLast()))
            guard !stem.isEmpty else { return nil }
            return .predicate(.prefix(stem))
        }

        // Plain term
        let cleaned = stripQuotes(token)
        guard !cleaned.isEmpty else { return nil }
        return .predicate(.term(cleaned))
    }

    private struct RecursiveDescentParser {
        let tokens: [LexToken]
        var pos: Int = 0
        var depth: Int = 0
        var overflowed: Bool = false

        mutating func parseRoot() -> SnippetSearchAST {
            var root: SnippetSearchAST?
            while pos < tokens.count && !overflowed {
                if tokens[pos] == .rightParen {
                    pos += 1
                    continue
                }
                guard let expr = parseOr() else {
                    pos += 1
                    continue
                }
                if let existing = root {
                    root = .and(existing, expr)
                } else {
                    root = expr
                }
            }
            if overflowed { return .matchNone }
            return root ?? .matchAll
        }

        // Precedence 4 (lowest): OR / |
        private mutating func parseOr() -> SnippetSearchAST? {
            guard !overflowed, var lhs = parseAnd() else { return nil }
            while !overflowed && pos < tokens.count && tokens[pos] == .orOp {
                pos += 1
                if let rhs = parseAnd() {
                    lhs = .or(lhs, rhs)
                }
            }
            return overflowed ? .matchNone : lhs
        }

        // Precedence 3: explicit AND or implicit whitespace AND
        private mutating func parseAnd() -> SnippetSearchAST? {
            guard !overflowed, var lhs = parseUnary() else { return nil }
            while !overflowed && pos < tokens.count {
                if tokens[pos] == .andOp {
                    pos += 1
                    if let rhs = parseUnary() {
                        lhs = .and(lhs, rhs)
                    }
                    continue
                }
                if tokens[pos] == .orOp || tokens[pos] == .rightParen {
                    break
                }
                if let rhs = parseUnary() {
                    lhs = .and(lhs, rhs)
                } else {
                    break
                }
            }
            return overflowed ? .matchNone : lhs
        }

        // Precedence 2: Unary NOT / -(...)
        private mutating func parseUnary() -> SnippetSearchAST? {
            guard !overflowed, pos < tokens.count else { return nil }
            if tokens[pos] == .notOp {
                guard depth < SnippetSearchEngine.maxNestingDepth else {
                    overflowed = true
                    return .matchNone
                }
                depth += 1
                pos += 1
                let inner = parseUnary()
                depth -= 1
                guard !overflowed, let inner else { return overflowed ? .matchNone : nil }
                return .not(inner)
            }
            return parsePrimary()
        }

        // Precedence 1 (highest): ( ... ) or atomic predicate
        private mutating func parsePrimary() -> SnippetSearchAST? {
            guard !overflowed, pos < tokens.count else { return nil }
            switch tokens[pos] {
            case .leftParen:
                guard depth < SnippetSearchEngine.maxNestingDepth else {
                    overflowed = true
                    return .matchNone
                }
                depth += 1
                pos += 1
                let inner = parseOr()
                depth -= 1
                if pos < tokens.count && tokens[pos] == .rightParen {
                    pos += 1
                }
                return overflowed ? .matchNone : inner
            case .atom(let node):
                pos += 1
                return node
            default:
                return nil
            }
        }
    }

    private static func splitTrailingWildcard(_ value: String) -> (String, Bool) {
        if value.hasSuffix("*") && value.count > 1 && !value.dropLast().contains("*") {
            return (String(value.dropLast()), true)
        }
        return (value, false)
    }

    private static func parseAroundDistance(_ token: String) -> Int? {
        let upper = token.uppercased()
        guard upper.hasPrefix("AROUND("), upper.hasSuffix(")") else { return nil }
        let inner = upper.dropFirst("AROUND(".count).dropLast()
        guard let val = Int(inner), val >= 1, val <= 100 else { return nil }
        return val
    }

    private static func stripQuotes(_ value: String) -> String {
        var s = value
        if s.hasPrefix("\"") { s.removeFirst() }
        if s.hasSuffix("\"") { s.removeLast() }
        return s
    }
}
