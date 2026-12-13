// Copyright 2026 Crispvane Labs Contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import XCTest
@testable import TextExpanderAppleCore

final class SnippetSearchEngineTests: XCTestCase {

    private func makeDoc(
        trigger: String,
        replacement: String,
        boundary: AppleTriggerBoundary = .wordBoundary,
        caseMode: AppleCaseMode = .exact,
        relativePath: String = "snippets/sample.md",
        updatedDateISO: String = "2026-12-12",
        extraTags: [String] = []
    ) -> SnippetSearchDocument {
        let entry = CompactIndexEntry(
            trigger: trigger,
            replacement: replacement,
            boundary: boundary,
            caseMode: caseMode
        )
        return SnippetSearchDocument(
            entry: entry,
            relativePath: relativePath,
            updatedDateISO: updatedDateISO,
            extraTags: extraTags
        )
    }

    func testEmptyQueryMatchesAll() {
        let doc = makeDoc(trigger: ";sig", replacement: "Kind regards")
        XCTAssertTrue(SnippetSearchEngine.matches(query: "", document: doc))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "   ", document: doc))
    }

    func testCoreBooleanAndOrNotPrecedenceAndGrouping() {
        let docA = makeDoc(trigger: ";koha", replacement: "Koha Z3950 cataloguing workflow")
        let docB = makeDoc(trigger: ";alma", replacement: "Alma cataloguing draft")
        let docC = makeDoc(trigger: ";folio", replacement: "FOLIO archive workflow")

        // Implicit and explicit AND
        XCTAssertTrue(SnippetSearchEngine.matches(query: "koha z3950", document: docA))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "koha AND z3950", document: docA))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "koha AND alma", document: docA))

        // OR and pipe |
        XCTAssertTrue(SnippetSearchEngine.matches(query: "koha OR alma", document: docB))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "koha | folio", document: docC))

        // Negation: -term, -"phrase", -(group), NOT term
        XCTAssertTrue(SnippetSearchEngine.matches(query: "(koha OR alma) -draft", document: docA))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "(koha OR alma) -draft", document: docB))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "-(draft OR archive)", document: docB))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "-(draft OR archive)", document: docC))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "-(draft OR archive)", document: docA))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "koha NOT draft", document: docA))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "alma NOT draft", document: docB))
    }

    func testExactPhraseAndPrefixWildcard() {
        let doc = makeDoc(trigger: ";reg", replacement: "Kind   regards,\nLibrary Operations Team")

        XCTAssertTrue(SnippetSearchEngine.matches(query: "\"kind regards\"", document: doc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "\"regards kind\"", document: doc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "-\"kind regards\"", document: doc))

        XCTAssertTrue(SnippetSearchEngine.matches(query: "librar*", document: doc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "cat*", document: doc))
    }

    func testAroundProximityOperator() {
        let closeDoc = makeDoc(trigger: ";arch", replacement: "Archival metadata preserves community narratives faithfully")
        let farDoc = makeDoc(trigger: ";far", replacement: "Archival one two three four five six seven eight narratives")

        XCTAssertTrue(SnippetSearchEngine.matches(query: "archival AROUND(4) narratives", document: closeDoc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "archival AROUND(2) narratives", document: farDoc))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "archival AROUND(10) narratives", document: farDoc))
    }

    func testTagAndUntaggedTriageOperators() {
        let tagged = makeDoc(
            trigger: ";work",
            replacement: "# Weekly Review\nSend report to https://example.org/docs#section #work/ops #urgent C# #42"
        )
        let untagged = makeDoc(
            trigger: ";plain",
            replacement: "# Heading Only\nPlain snippet with C# and #123 and https://example.org#top"
        )

        // CommonMark plain-tag rules: ignores ATX header, URL fragment, C#, and pure numbers
        XCTAssertEqual(tagged.tags, Set(["work/ops", "urgent"]))
        XCTAssertTrue(untagged.tags.isEmpty)

        XCTAssertTrue(SnippetSearchEngine.matches(query: "has:tag", document: tagged))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "is:tagged", document: tagged))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "has:tag", document: untagged))

        XCTAssertTrue(SnippetSearchEngine.matches(query: "-has:tag", document: untagged))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "is:untagged", document: untagged))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "is:untagged", document: tagged))

        XCTAssertTrue(SnippetSearchEngine.matches(query: "tag:work/*", document: tagged))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "#work*", document: tagged))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "tag:urgent", document: tagged))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "has:tag -tag:urgent", document: tagged))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "has:tag -#archive", document: tagged))
    }

    func testScopedFieldsAndDateRangeOperators() {
        let doc = makeDoc(
            trigger: ";meet",
            replacement: "# Weekly Standup\nAgenda items for Q4",
            relativePath: "work/2026_12_meet.md",
            updatedDateISO: "2026-12-10"
        )

        XCTAssertTrue(SnippetSearchEngine.matches(query: "intitle:\"weekly standup\"", document: doc))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "inheader:stand*", document: doc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "intitle:agenda", document: doc))

        XCTAssertTrue(SnippetSearchEngine.matches(query: "filename:2026_12_meet", document: doc))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "inpath:work", document: doc))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "ext:md", document: doc))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "filetype:md", document: doc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "ext:txt", document: doc))

        XCTAssertTrue(SnippetSearchEngine.matches(query: "after:2026-12-01 before:2026-12-31", document: doc))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "after:2026-12-10 before:2026-12-10", document: doc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "after:2026-12-11", document: doc))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "before:2026-12-09", document: doc))
    }

    func testSnipVaneSpecificOperators() {
        let macroDelim = makeDoc(
            trigger: ";date",
            replacement: "Today is {{date}} $|",
            boundary: .delimiter,
            caseMode: .propagateCase
        )
        let plainImm = makeDoc(
            trigger: "jj",
            replacement: "Standard text",
            boundary: .immediate,
            caseMode: .exact
        )

        XCTAssertTrue(SnippetSearchEngine.matches(query: "trigger:;d* match:delimiter case:propagate has:macro", document: macroDelim))
        XCTAssertFalse(SnippetSearchEngine.matches(query: "match:word", document: macroDelim))
        XCTAssertTrue(SnippetSearchEngine.matches(query: "trigger:jj match:immediate case:exact -has:macro", document: plainImm))
    }

    func testSecurityGuardsAndUnsupportedOperatorNotices() {
        let doc = makeDoc(trigger: ";test", replacement: "Hello world")

        // Oversized query (> 2048 UTF-8 bytes) fails closed
        let hugeQuery = String(repeating: "a ", count: 1_200)
        let hugeParsed = SnippetSearchEngine.parse(hugeQuery)
        XCTAssertFalse(hugeParsed.matches(doc))
        XCTAssertFalse(hugeParsed.unsupportedNotices.isEmpty)

        // Excessive parenthesis nesting (> 32) fails closed
        let deepParens = String(repeating: "(", count: 40) + "hello" + String(repeating: ")", count: 40)
        let deepParsed = SnippetSearchEngine.parse(deepParens)
        XCTAssertFalse(deepParsed.matches(doc))
        XCTAssertFalse(deepParsed.unsupportedNotices.isEmpty)

        // Leading wildcard & invalid date produce clean notices
        let leadingWildcard = SnippetSearchEngine.parse("*world")
        XCTAssertFalse(leadingWildcard.unsupportedNotices.isEmpty)

        let badDate = SnippetSearchEngine.parse("after:not-a-date")
        XCTAssertFalse(badDate.unsupportedNotices.isEmpty)

        // Static catalog is populated and covers all categories
        XCTAssertFalse(SnippetSearchOperatorCatalog.operators.isEmpty)
        for category in SnippetSearchOperatorCatalog.categoryOrder {
            XCTAssertTrue(SnippetSearchOperatorCatalog.operators.contains { $0.category == category })
        }
    }
}
