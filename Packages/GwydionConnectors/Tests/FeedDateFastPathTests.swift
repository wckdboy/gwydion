import Foundation
import Testing
@testable import GwydionConnectors

/// The formatter-free ISO 8601 path and the letter check in `FeedDateParser` (issue #51) must give exactly what the
/// formatters gave before.
@Suite("FeedDateParser fast path")
struct FeedDateFastPathTests {
    private static var formatter: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }

    private static func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    @Test("Every value the fast path accepts parses to the formatter's instant")
    func matchesFormatter() {
        var state: UInt64 = 51
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % bound
        }
        let offsets = ["Z", "+00:00", "-00:00", "+01:00", "-05:00", "+05:30", "+05:45", "-09:30", "+12:45", "+13:00",
                       "+14:00", "-12:00", "-14:00", "+14:01", "-14:59", "+15:00", "+23:59", "+00:60", "+1:00", "+0100"]
        var accepted = 0
        let formatter = Self.formatter
        for _ in 0..<20_000 {
            let year = [1899, 1900, 1970, 1999, 2000, 2024, 2026, 2100, 2400, 2999, 3000][next(11)]
            let month = next(14)          // 0 and 13 are invalid
            let day = next(33)            // 0, 30/31 in short months and 32 are invalid
            let hour = next(26), minute = next(61), second = next(62)
            let raw = "\(year)-\(Self.two(month))-\(Self.two(day))T\(Self.two(hour)):\(Self.two(minute)):\(Self.two(second))\(offsets[next(offsets.count)])"
            guard let fast = FeedDateParser.internetDateTime(raw) else { continue }
            accepted += 1
            #expect(fast == formatter.date(from: raw), "\(raw)")
        }
        #expect(accepted > 5_000, "the grid must exercise the fast path")
        // Leap days.
        for raw in ["2024-02-29T12:00:00Z", "2000-02-29T00:00:00+01:00", "2026-12-31T23:59:59-14:00", "1900-03-01T00:00:00Z"] {
            #expect(FeedDateParser.internetDateTime(raw) == Self.formatter.date(from: raw), "\(raw)")
            #expect(FeedDateParser.internetDateTime(raw) != nil, "\(raw)")
        }
    }

    @Test("Values outside the fast path's shape fall through to the formatters", arguments: [
        "2026-11-10T09:30:00.250Z", "2026-11-10t09:30:00Z", "2026-11-10T09:30:00z", "2026-11-10 09:30:00Z",
        "2026-02-29T00:00:00Z", "1900-02-29T00:00:00Z", "2026-11-10T24:00:00Z", "2026-11-10T23:59:60Z",
        "2026-11-10T09:30:00+0100", "2026-11-10T09:30:00+15:00", "1899-12-31T23:59:59Z", "3000-01-01T00:00:00Z",
        "２０２６-11-10T09:30:00Z", "2026-11-10T09:30Z", "2026-11-10",
    ])
    func outsideShape(_ raw: String) {
        #expect(FeedDateParser.internetDateTime(raw) == nil)
    }

    @Test("Feeds' ISO dates parse to the same instants as before, fractional seconds included", arguments: [
        "2026-11-10T09:30:00Z", "2026-11-10T11:30:00+02:00", "2026-11-10T09:30:00.250Z", "2026-11-10T09:30:00.250+01:00",
        "2026-11-10T09:30:00+15:00", "2026-11-10T09:30:00+0100",
    ])
    func sameAsFormatters(_ raw: String) {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expected = fractional.date(from: raw) ?? Self.formatter.date(from: raw)
        #expect(FeedDateParser.parse(raw) == expected, "\(raw)")
    }

    @Test("ISO formatters never match a value that starts with a letter", arguments: [
        "Tue, 10 Nov 2026 09:30:00 +0000", "T2026-11-10T09:30:00Z", "Z", "W2026-11-10", "x2026-11-10T09:30:00Z",
    ])
    func lettersNeverISO(_ raw: String) {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        #expect(fractional.date(from: raw) == nil)
        #expect(Self.formatter.date(from: raw) == nil)
    }
}
