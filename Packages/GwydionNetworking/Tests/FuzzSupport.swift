import Foundation

// Deterministic fuzzing helpers (issue #52). Each test target that fuzzes keeps its own copy of this file, since
// SwiftPM test targets cannot share sources; keep the copies identical.

/// SplitMix64: the same seed gives the same inputs on every run and machine, so a failure reproduces from the
/// seed printed with it.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum Fuzz {
    /// One to four random edits of `input`: truncation, deletion, duplication, a flipped byte, or an insertion
    /// from `dictionary` (tokens that matter to the format under test). May produce invalid UTF-8.
    static func mutate(_ input: [UInt8], dictionary: [[UInt8]], using rng: inout SeededGenerator) -> [UInt8] {
        var bytes = input
        for _ in 0..<Int.random(in: 1...4, using: &rng) {
            let position = bytes.isEmpty ? 0 : Int.random(in: 0...bytes.count, using: &rng)
            switch Int.random(in: 0..<6, using: &rng) {
            case 0:
                bytes = Array(bytes.prefix(position))
            case 1 where !bytes.isEmpty:
                let end = min(bytes.count, position + Int.random(in: 1...16, using: &rng))
                bytes.removeSubrange(min(position, bytes.count)..<end)
            case 2 where !bytes.isEmpty:
                let start = min(position, bytes.count - 1)
                let end = min(bytes.count, start + Int.random(in: 1...64, using: &rng))
                bytes.insert(contentsOf: bytes[start..<end], at: end)
            case 3 where !bytes.isEmpty:
                bytes[min(position, bytes.count - 1)] = UInt8.random(in: 0...255, using: &rng)
            default:
                bytes.insert(contentsOf: dictionary.randomElement(using: &rng) ?? [], at: position)
            }
        }
        return bytes
    }

    /// `mutate` on the UTF-8 of `input`, decoded leniently (invalid sequences become U+FFFD).
    static func mutate(_ input: String, dictionary: [String], using rng: inout SeededGenerator) -> String {
        String(decoding: mutate(Array(input.utf8), dictionary: dictionary.map { Array($0.utf8) }, using: &rng), as: UTF8.self)
    }

    /// Wall-clock seconds `body` takes, for "finishes in bounded time" checks.
    static func seconds<T>(_ body: () throws -> T) rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        _ = try body()
        let elapsed = clock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }
}
