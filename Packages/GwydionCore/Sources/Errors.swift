import Foundation

public enum GwydionError: Error, Sendable, Equatable, LocalizedError {
    case unauthorized
    case forbidden
    case rateLimited(retryAfter: TimeInterval?)
    case offline
    case malformed(String)
    case unsupported(String)
    case unsafeURL(String)
    case responseTooLarge(Int)
    case transient(String)
    case storage(String)
    case notFound(String)
    /// The system refused the request because of the caller's network-access policy, e.g. an image
    /// that may not load over a constrained (Low Data Mode) or expensive network. Not "offline".
    case networkRestricted
    /// The name in the address does not exist (DNS "no such name"). The network works; the address is wrong
    /// or the site is gone. Not "offline". The associated value is the host name, inserted as data.
    case hostNotFound(String)

    /// User-visible message, resolved from this package's `Localizable.xcstrings` (Foundation only).
    /// The associated `detail` strings come from the throwing layer and are inserted as data.
    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return String(localized: "Authentication expired or unauthorized.", bundle: .module)
        case .forbidden:
            return String(localized: "Access forbidden by source.", bundle: .module)
        case let .rateLimited(retryAfter):
            if let retryAfter {
                return String(localized: "Source rate limited. Retry after \(Int(retryAfter))s.", bundle: .module)
            }
            return String(localized: "Source rate limited.", bundle: .module)
        case .offline:
            return String(localized: "No network connection available.", bundle: .module)
        case let .malformed(detail):
            return String(localized: "Malformed content: \(detail)", bundle: .module)
        case let .unsupported(detail):
            return String(localized: "Unsupported capability: \(detail)", bundle: .module)
        case let .unsafeURL(detail):
            return String(localized: "Blocked unsafe URL: \(detail)", bundle: .module)
        case let .responseTooLarge(limit):
            return String(localized: "Response exceeded maximum allowed size (\(limit) bytes).", bundle: .module)
        case let .transient(detail):
            return String(localized: "Temporary error: \(detail)", bundle: .module)
        case let .storage(detail):
            return String(localized: "Local storage error: \(detail)", bundle: .module)
        case let .notFound(detail):
            return String(localized: "Resource not found: \(detail)", bundle: .module)
        case .networkRestricted:
            return String(localized: "Not loaded because Low Data Mode or a cellular data restriction is on.", bundle: .module)
        case let .hostNotFound(host):
            return String(localized: "This address could not be found: \(host)", bundle: .module)
        }
    }
}
