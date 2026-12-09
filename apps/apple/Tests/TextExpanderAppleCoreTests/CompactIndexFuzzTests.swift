import Foundation
import XCTest
@testable import TextExpanderAppleCore

final class CompactIndexFuzzTests: XCTestCase {
    private let sample = [
        CompactIndexEntry(trigger: ";a", replacement: "Alpha", boundary: .immediate, appExclusions: ["com.example.app"]),
        CompactIndexEntry(trigger: "签名", replacement: "👩‍💻 line\nbreak", boundary: .delimiter, caseMode: .propagateCase),
        CompactIndexEntry(trigger: ";empty", replacement: ""),
    ]

    func testDecodesDataThatDoesNotStartAtIndexZero() throws {
        // `Data` slices keep the indices of the buffer they were cut from.
        let slice = (Data(repeating: 0xAA, count: 37) + CompactIndexCodec.encode(sample)).dropFirst(37)
        XCTAssertEqual(try CompactIndexCodec.decode(slice), sample)
    }

    /// The Rust code has a test with the same bytes, because each side reads what the other one wrote.
    func testTheFormatIsTheOneThatTheRustCoreUses() throws {
        let entry = CompactIndexEntry(
            id: UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!,
            trigger: ";\u{E9}👋🏽",
            replacement: "a\n$|",
            boundary: .delimiter,
            caseMode: .propagateCase,
            appExclusions: ["com.example.app"]
        )
        var bytes = Data("TXPX\u{1}\0\u{1}\0\0\0".utf8)
        bytes.append(contentsOf: (0..<16).map { UInt8($0 * 0x11) })
        bytes.append(contentsOf: [2, 2])
        bytes.append(contentsOf: Array("\u{B}\0\0\0;\u{E9}👋🏽".utf8))
        bytes.append(contentsOf: Array("\u{4}\0\0\0a\n$|".utf8))
        bytes.append(contentsOf: Array("\u{1}\0\0\0\u{F}\0\0\0com.example.app".utf8))
        XCTAssertEqual(CompactIndexCodec.encode([entry]), bytes)
        XCTAssertEqual(try CompactIndexCodec.decode(bytes), [entry])
    }

    func testRandomEntriesRoundTrip() throws {
        var generator = SeededGenerator(seed: 7)
        let pieces = ["", "\u{FEFF}", "\u{0}", "a", "é", "e\u{301}", "签", "👨‍👩‍👧‍👦", "🇦🇺", "\r\n", "\n", "\u{202E}", "{{date}}", "$|"]
        func text() -> String {
            (0..<Int.random(in: 0...6, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
        }
        for _ in 0..<300 {
            let entries = (0..<Int.random(in: 0...5, using: &generator)).map { _ in
                CompactIndexEntry(
                    trigger: text(),
                    replacement: text(),
                    boundary: [.immediate, .wordBoundary, .delimiter].randomElement(using: &generator)!,
                    caseMode: [.exact, .caseInsensitive, .propagateCase].randomElement(using: &generator)!,
                    appExclusions: (0..<Int.random(in: 0...2, using: &generator)).map { _ in text() }
                )
            }
            let decoded = try CompactIndexCodec.decode(CompactIndexCodec.encode(entries))
            // Swift treats "é" and "e + accent" as equal, so compare the bytes.
            XCTAssertEqual(decoded.map { Array($0.trigger.utf8) }, entries.map { Array($0.trigger.utf8) })
            XCTAssertEqual(decoded.map { Array($0.replacement.utf8) }, entries.map { Array($0.replacement.utf8) })
            XCTAssertEqual(decoded, entries)
        }
    }

    func testEveryTruncationIsRejected() {
        let data = CompactIndexCodec.encode(sample)
        for length in 0..<data.count {
            XCTAssertThrowsError(try CompactIndexCodec.decode(data.prefix(length)), "\(length) of \(data.count) bytes")
        }
    }

    func testCorruptedFilesNeverCrashOrStall() {
        var generator = SeededGenerator(seed: 99)
        let data = CompactIndexCodec.encode(sample)
        let started = Date()
        var rejected = 0
        for _ in 0..<20_000 {
            var bytes = [UInt8](data)
            for _ in 0..<Int.random(in: 1...6, using: &generator) {
                bytes[Int.random(in: 0..<bytes.count, using: &generator)] = [0x00, 0xFF, UInt8.random(in: 0...255, using: &generator)]
                    .randomElement(using: &generator)!
            }
            if (try? CompactIndexCodec.decode(Data(bytes))) == nil { rejected += 1 }
        }
        XCTAssertGreaterThan(rejected, 10_000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    func testInvalidUtf8IsRejected() {
        var bytes = [UInt8](CompactIndexCodec.encode([CompactIndexEntry(trigger: ";a", replacement: "Alpha")]))
        // The last one, because the random ID at the front can contain the same byte.
        let position = bytes.lastIndex(of: UInt8(ascii: "A"))!
        bytes[position] = 0xC3
        XCTAssertThrowsError(try CompactIndexCodec.decode(Data(bytes))) {
            XCTAssertEqual($0 as? CompactIndexError, .invalidUtf8String)
        }
    }

    func testHugeCountsAreRejectedWithoutAllocating() {
        let header = Data(CompactIndexCodec.magic) + Data([1, 0])
        XCTAssertThrowsError(try CompactIndexCodec.decode(header + Data([0xFF, 0xFF, 0xFF, 0xFF])))
        // One entry whose trigger claims to be 4 GB long.
        let entry = Data(count: 16) + Data([0, 0]) + Data([0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertThrowsError(try CompactIndexCodec.decode(header + Data([1, 0, 0, 0]) + entry))
    }
}
