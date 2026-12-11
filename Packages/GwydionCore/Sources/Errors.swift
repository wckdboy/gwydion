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

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Authentication expired or unauthorized."
        case .forbidden:
            return "Access forbidden by source."
        case let .rateLimited(retryAfter):
            if let retryAfter {
                return "Source rate limited. Retry after \(Int(retryAfter))s."
            }
            return "Source rate limited."
        case .offline:
            return "No network connection available."
        case let .malformed(detail):
            return "Malformed content: \(detail)"
        case let .unsupported(detail):
            return "Unsupported capability: \(detail)"
        case let .unsafeURL(detail):
            return "Blocked unsafe URL: \(detail)"
        case let .responseTooLarge(limit):
            return "Response exceeded maximum allowed size (\(limit) bytes)."
        case let .transient(detail):
            return "Temporary error: \(detail)"
        case let .storage(detail):
            return "Local storage error: \(detail)"
        case let .notFound(detail):
            return "Resource not found: \(detail)"
        }
    }
}
