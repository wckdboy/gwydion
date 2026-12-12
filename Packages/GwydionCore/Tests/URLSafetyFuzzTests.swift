import Foundation
import Testing
@testable import GwydionCore

/// The SSRF host check against every notation an attacker can write an address in (issue #52).
@Suite("URL safety fuzzing")
struct URLSafetyFuzzTests {
    /// Random addresses from every blocked IPv4 range.
    static func privateIPv4(using rng: inout SeededGenerator) -> UInt32 {
        let ranges: [(UInt32, UInt32)] = [
            (0x0000_0000, 0x00FF_FFFF), (0x0A00_0000, 0x0AFF_FFFF), (0x7F00_0000, 0x7FFF_FFFF), (0x6440_0000, 0x647F_FFFF),
            (0xA9FE_0000, 0xA9FE_FFFF), (0xAC10_0000, 0xAC1F_FFFF), (0xC0A8_0000, 0xC0A8_FFFF), (0xC000_0000, 0xC000_00FF),
            (0xC612_0000, 0xC613_FFFF), (0xE000_0000, 0xFFFF_FFFF),
        ]
        let (low, high) = ranges.randomElement(using: &rng)!
        return UInt32.random(in: low...high, using: &rng)
    }

    /// One number in decimal, octal (`0` prefix) or hex (`0x`/`0X`), with optional extra leading zeros.
    static func number(_ value: UInt32, using rng: inout SeededGenerator) -> String {
        switch Int.random(in: 0..<4, using: &rng) {
        case 0: return String(value)
        case 1: return "0" + String(value, radix: 8)
        case 2: return (Bool.random(using: &rng) ? "0x" : "0X") + String(value, radix: 16, uppercase: Bool.random(using: &rng))
        default: return "0x" + String(repeating: "0", count: Int.random(in: 1...4, using: &rng)) + String(value, radix: 16)
        }
    }

    /// The `inet_aton` forms of an address: a.b.c.d, a.b.c (16-bit tail), a.b (24-bit tail) and a single 32-bit number.
    static func ipv4Notation(_ ip: UInt32, using rng: inout SeededGenerator) -> String {
        let a = ip >> 24, b = (ip >> 16) & 0xFF, c = (ip >> 8) & 0xFF, d = ip & 0xFF
        let parts: [UInt32]
        switch Int.random(in: 0..<4, using: &rng) {
        case 0: parts = [a, b, c, d]
        case 1: parts = [a, b, ip & 0xFFFF]
        case 2: parts = [a, ip & 0xFF_FFFF]
        default: parts = [ip]
        }
        return parts.map { number($0, using: &rng) }.joined(separator: ".")
    }

    /// IPv6 spellings that embed an IPv4 address: mapped, compatible and NAT64, compressed or expanded.
    static func ipv6Notation(_ ip: UInt32, using rng: inout SeededGenerator) -> String {
        let a = ip >> 24, b = (ip >> 16) & 0xFF, c = (ip >> 8) & 0xFF, d = ip & 0xFF
        let dotted = "\(a).\(b).\(c).\(d)"
        let hex = String(ip >> 16, radix: 16) + ":" + String(ip & 0xFFFF, radix: 16)
        let tail = Bool.random(using: &rng) ? dotted : hex
        let forms = [
            "::ffff:\(tail)", "0:0:0:0:0:ffff:\(tail)", "0000:0000:0000:0000:0000:FFFF:\(tail)", "::\(tail)",
            "64:ff9b::\(tail)", "0064:FF9B:0:0:0:0:\(tail)",
        ]
        return forms.randomElement(using: &rng)!
    }

    /// Spellings that need a URL parser's help: trailing dots, full-width digits, ideographic full stops,
    /// percent-encoding and an IPv6 zone.
    static func decorate(_ host: String, ipv6: Bool, using rng: inout SeededGenerator) -> String {
        var host = host
        if !ipv6 {
            switch Int.random(in: 0..<6, using: &rng) {
            case 0: host += String(repeating: ".", count: Int.random(in: 1...2, using: &rng))
            case 1: host = String(host.map { $0.isASCII && $0.isNumber ? Character(Unicode.Scalar($0.unicodeScalars.first!.value + 0xFEE0)!) : $0 })
            case 2: host = host.replacingOccurrences(of: ".", with: ["\u{3002}", "\u{FF0E}", "\u{FF61}"].randomElement(using: &rng)!)
            case 3: host = host.unicodeScalars.map { $0.properties.numericType != nil ? String(format: "%%%02X", $0.value) : String($0) }.joined()
            default: break
            }
            return host
        }
        if Bool.random(using: &rng) { host += "%25en0" }
        return "[" + host + "]"
    }

    @Test("Private addresses are refused in every notation", arguments: 0..<4)
    func privateAddressNotations(seed: UInt64) throws {
        var rng = SeededGenerator(seed: 0x55F0_0000 + seed)
        var checked = 0
        for _ in 0..<1_500 {
            let ip = Self.privateIPv4(using: &rng)
            let ipv6 = Bool.random(using: &rng)
            let literal = ipv6 ? Self.ipv6Notation(ip, using: &rng) : Self.ipv4Notation(ip, using: &rng)
            let host = Self.decorate(literal, ipv6: ipv6, using: &rng)
            let userinfo = ["", "user@", "user:pw@", "example.com@"].randomElement(using: &rng)!
            let port = ["", ":443", ":8080", ":0"].randomElement(using: &rng)!
            guard let url = URL(string: "https://\(userinfo)\(host)\(port)/feed.xml") else { continue }
            checked += 1
            #expect(throws: GwydionError.self, "accepted \(url.absoluteString) (\(literal))") {
                try URLValidator.validateFetchURL(url)
            }
            if let parsed = url.host(percentEncoded: false) {
                #expect(URLValidator.isLocalOrPrivateHost(parsed), "host \(parsed) of \(url.absoluteString)")
            }
        }
        #expect(checked > 1_000, "the generator should mostly produce parseable URLs")
    }

    @Test("Public addresses stay allowed in the same notations")
    func publicAddressNotations() throws {
        var rng = SeededGenerator(seed: 0x55F0_0100)
        let publics: [UInt32] = [0x0808_0808, 0x0101_0101, 0x5DB8_D822, 0xC0A9_0001, 0xAC20_0001, 0x6480_0001]
        for _ in 0..<500 {
            let ip = publics.randomElement(using: &rng)!
            let literal = Self.ipv4Notation(ip, using: &rng)
            #expect(!URLValidator.isLocalOrPrivateHost(literal), "\(literal)")
            #expect(!URLValidator.isLocalOrPrivateHost("::ffff:\(ip >> 24).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)"))
        }
    }

    @Test("Local names are refused in any case, with trailing dots and as IDNA look-alikes", arguments: [
        "localhost", "LOCALHOST.", "printer.local", "x.LOCAL..", "db.internal", "nas.home.arpa", "ip6-localhost",
        "ⓛⓞⓒⓐⓛⓗⓞⓢⓣ", "loc%61lhost", "a.localhost",
    ])
    func localNames(host: String) throws {
        let url = try #require(URL(string: "https://\(host)/feed"))
        #expect(throws: GwydionError.self) { try URLValidator.validateFetchURL(url) }
    }

    @Test("Whatever the validator accepts is https, credential-free and public")
    func acceptedURLsAreSafe() {
        var rng = SeededGenerator(seed: 0x55F0_0200)
        let schemes = ["https://", "HTTPS://", "http://", "javascript:", "file://", "ftp://", "https:", "https:/", "//", ""]
        let userinfos = ["", "u@", "u:p@", "@", "a@b@", "example.com@", "%40@"]
        let hosts = [
            "example.com", "127.0.0.1", "[::1]", "0x7f.1", "2130706433", "10.1.2.3", "169.254.169.254", "[fe80::1%25en0]",
            "[::ffff:10.0.0.1]", "localhost", "evil.com#@example.com", "example.com\\@127.0.0.1", "１２７.０.０.１", "",
            "xn--nxasmq6b.com", "example.com.", "[64:ff9b::7f00:1]", "%31%30.0.0.1", "0177.0.0.1", "192.168.1.1.",
        ]
        let tails = ["", "/", "/feed.xml", ":443/x", ":99999/", "?q=1", "#frag", "/../../etc", "%00"]
        for _ in 0..<5_000 {
            let raw = schemes.randomElement(using: &rng)! + userinfos.randomElement(using: &rng)! + hosts.randomElement(using: &rng)!
                + tails.randomElement(using: &rng)!
            guard let url = URL(string: raw), let accepted = try? URLValidator.validateFetchURL(url) else { continue }
            #expect(accepted.scheme?.lowercased() == "https", "\(raw)")
            #expect(accepted.user == nil && accepted.password == nil, "\(raw)")
            let host = accepted.host(percentEncoded: false) ?? ""
            #expect(!host.isEmpty && !URLValidator.isLocalOrPrivateHost(host), "\(raw) → host \(host)")
        }
    }

    @Test("The host check never crashes on arbitrary text")
    func arbitraryHosts() {
        var rng = SeededGenerator(seed: 0x55F0_0300)
        let alphabet = Array("0123456789abcdefxX.:[]%-_~ \u{0}\u{3002}１ⓛ😀")
        for _ in 0..<5_000 {
            let host = String((0..<Int.random(in: 0...64, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
            _ = URLValidator.isLocalOrPrivateHost(host)
        }
        _ = URLValidator.isLocalOrPrivateHost(String(repeating: "1.", count: 100_000))
        _ = URLValidator.isLocalOrPrivateHost(String(repeating: ":", count: 100_000))
    }

    @Test("Every IPv4-embedding IPv6 form of a private address is private")
    func embeddedIPv4() {
        var rng = SeededGenerator(seed: 0x55F0_0400)
        for _ in 0..<2_000 {
            let ip = Self.privateIPv4(using: &rng)
            let v4 = [UInt8(ip >> 24), UInt8((ip >> 16) & 0xFF), UInt8((ip >> 8) & 0xFF), UInt8(ip & 0xFF)]
            for prefix: [UInt8] in [Array(repeating: 0, count: 10) + [0xFF, 0xFF], Array(repeating: 0, count: 12), [0, 0x64, 0xFF, 0x9B] + Array(repeating: 0, count: 8)] {
                #expect(URLValidator.isPrivateAddress(.v6(prefix + v4)))
            }
            #expect(URLValidator.isPrivateAddress(.v4(ip)))
        }
        #expect(URLValidator.isPrivateAddress(.v6([1, 2, 3])), "a malformed address is treated as private")
    }
}
