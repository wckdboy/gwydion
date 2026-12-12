import CoreGraphics
import Foundation
import GwydionCore
import GwydionNetworking
import ImageIO
import UniformTypeIdentifiers

/// Synthetic images for the demo feeds (issue #44), drawn on the device so the demo needs no network.
///
/// Wraps the image pipeline's client: requests for `demo.gwydion.invalid` (a reserved name that can never
/// resolve, RFC 2606) are answered locally with an abstract gradient PNG; every other request goes to `fallback`
/// unchanged. Demo video attachments point at the same reserved host, so no player ever streams them
/// (`MediaReferencePolicy` refuses `.invalid`).
public struct DemoMediaHTTPClient: HTTPClient {
    public static let host = "demo.gwydion.invalid"
    private let fallback: any HTTPClient

    public init(fallback: any HTTPClient) {
        self.fallback = fallback
    }

    public func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard request.url.host?.lowercased() == Self.host else {
            return try await fallback.perform(request)
        }
        guard let png = DemoMediaRenderer.png(for: request.url) else {
            throw GwydionError.notFound(String(localized: "No demo image at \(request.url.path).", bundle: .module))
        }
        return HTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], body: png, finalURL: request.url)
    }
}

enum DemoMediaRenderer {
    /// `…/media/<name>-<width>x<height>.png` → a deterministic abstract image of that size (at most 2400 px).
    static func png(for url: URL) -> Data? {
        let stem = url.deletingPathExtension().lastPathComponent
        guard url.pathExtension.lowercased() == "png",
              let sizePart = stem.split(separator: "-").last
        else { return nil }
        let dims = sizePart.split(separator: "x").compactMap { Int($0) }
        guard dims.count == 2, (16...2400).contains(dims[0]), (16...2400).contains(dims[1]) else { return nil }
        return render(seed: stem, width: dims[0], height: dims[1])
    }

    static func render(seed: String, width: Int, height: Int) -> Data? {
        let hash = ContentHasher.sha256Hex(seed)
        func unit(_ offset: Int) -> CGFloat {
            let start = hash.index(hash.startIndex, offsetBy: offset * 2)
            let byte = Int(hash[start..<hash.index(start, offsetBy: 2)], radix: 16) ?? 0
            return CGFloat(byte) / 255
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        // Calm, muted graphite-and-colour gradients that suit the app's palette.
        let hue = unit(0)
        func color(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            let (r, g, bl) = hsb(h.truncatingRemainder(dividingBy: 1), s, b)
            return CGColor(colorSpace: space, components: [r, g, bl, a]) ?? CGColor(gray: b, alpha: a)
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if let gradient = CGGradient(
            colorsSpace: space,
            colors: [color(hue, 0.45, 0.35), color(hue + 0.08, 0.35, 0.62), color(hue + 0.16, 0.25, 0.85)] as CFArray,
            locations: [0, 0.55, 1]
        ) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
        }
        let shortest = CGFloat(min(width, height))
        for index in 0..<5 {
            let radius = shortest * (0.18 + unit(index + 1) * 0.35)
            let center = CGPoint(x: unit(index + 6) * rect.width, y: unit(index + 11) * rect.height)
            context.setFillColor(color(hue + 0.5 + unit(index + 16) * 0.2, 0.25, 0.95, 0.18))
            context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
        // A horizon line, so landscape and portrait demos read as different "photos".
        context.setFillColor(color(hue + 0.6, 0.2, 0.2, 0.35))
        context.fill(CGRect(x: 0, y: 0, width: rect.width, height: rect.height * (0.18 + unit(21) * 0.2)))

        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func hsb(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let i = Int(h * 6) % 6
        let f = h * 6 - CGFloat(Int(h * 6))
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}
