import Foundation
import GwydionCore

/// Serves the synthetic demo bundle for `.demo` sources. Makes no network calls.
public struct DemoFeedConnector: FeedConnector {
    public let capabilities: ConnectorCapabilities = [.readTimeline]
    private let bundle: DemoFeedFixtures.Bundle

    public init(bundle: DemoFeedFixtures.Bundle) {
        self.bundle = bundle
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchPage {
        guard let items = bundle.itemsBySourceID[request.source.id] else {
            throw GwydionError.notFound(String(localized: "No demo content for source \(request.source.id).", bundle: .module))
        }
        return FetchPage(items: Array(items.prefix(request.pageSize)))
    }
}
