import Foundation
import GwydionCore

/// A sign-in that has been started but not finished. Holds the PKCE verifier and state in memory
/// only; it is discarded if the user cancels.
public struct PendingMastodonLogin: Sendable {
    public let server: URL
    public let registration: MastodonAppRegistration
    public let state: String
    public let pkce: PKCEPair
    public let authorizationURL: URL
}

/// Actor-isolated account lifecycle (ADR-0002): sign-in, re-authorization, and removal that purges
/// local data and Keychain credentials. Never stores secrets outside the `CredentialStore`.
public actor AccountService {
    private let accounts: any AccountRepository
    private let sources: any SourceRepository
    private let credentials: any CredentialStore
    private let mastodon: MastodonClient
    private let clock: any Clock

    public init(
        accounts: any AccountRepository,
        sources: any SourceRepository,
        credentials: any CredentialStore,
        mastodon: MastodonClient,
        clock: any Clock = SystemClock()
    ) {
        self.accounts = accounts
        self.sources = sources
        self.credentials = credentials
        self.mastodon = mastodon
        self.clock = clock
    }

    public func beginMastodonLogin(serverInput: String) async throws -> PendingMastodonLogin {
        let server = try MastodonClient.serverURL(from: serverInput)
        let registration = try await mastodon.registerApp(server: server)
        let state = OAuthSupport.randomToken()
        let pkce = PKCEPair.generate()
        return PendingMastodonLogin(
            server: server,
            registration: registration,
            state: state,
            pkce: pkce,
            authorizationURL: mastodon.authorizationURL(server: server, registration: registration, state: state, pkce: pkce)
        )
    }

    /// Finishes sign-in from the provider callback, then stores the account, its home-timeline
    /// source and the credential. Signing in again to an existing account replaces its token.
    @discardableResult
    public func completeMastodonLogin(_ pending: PendingMastodonLogin, callbackURL: URL) async throws -> Account {
        let code = try OAuthSupport.authorizationCode(
            from: callbackURL,
            expectedState: pending.state,
            expectedPath: MastodonClient.callbackPath
        )
        let token = try await mastodon.exchangeCode(
            server: pending.server,
            registration: pending.registration,
            code: code,
            pkce: pending.pkce
        )
        let info = try await mastodon.verifyCredentials(server: pending.server, token: token)
        let host = pending.server.host ?? ""
        let handle = info.acct.contains("@") ? info.acct : "\(info.acct)@\(host)"
        let id = Account.makeID(provider: .mastodon, serverURL: pending.server, remoteID: info.id)
        let account = Account(
            id: id,
            provider: .mastodon,
            serverURL: pending.server,
            remoteID: info.id,
            handle: handle,
            displayName: info.displayName,
            createdAt: clock.now()
        )
        let credential = MastodonCredential(serverURL: pending.server, registration: pending.registration, accessToken: token)
        try credentials.save(try JSONEncoder().encode(credential), for: MastodonCredential.key(accountID: id))
        try await accounts.upsertAccount(account)

        let existing = try await sources.listSources().first { $0.accountID == id }
        let profileURL = info.url.flatMap(URL.init(string:)).flatMap { try? URLValidator.validateExternalLinkURL($0) }
            ?? pending.server.appendingPathComponent("@\(info.username)")
        var source = existing ?? Source(
            id: ContentHasher.stableSourceID(feedURL: profileURL),
            accountID: id,
            feedURL: profileURL,
            siteURL: profileURL,
            title: "@\(handle)",
            groupName: "Social",
            provider: .mastodon,
            capabilities: [.readTimeline, .auth, .pagination]
        )
        source.health = .healthy
        source.lastErrorMessage = nil
        try await sources.upsertSource(source)
        return account
    }

    /// Removes an account: revokes the token (best effort), deletes Keychain items, then deletes the
    /// account and its sources (cascading items, cursors, states, search rows, edition entries).
    public func removeAccount(id: String) async throws {
        let key = MastodonCredential.key(accountID: id)
        if let data = try? credentials.load(key),
           let credential = try? JSONDecoder().decode(MastodonCredential.self, from: data)
        {
            await mastodon.revoke(credential: credential)
        }
        try credentials.delete(key)
        try await accounts.removeAccount(id: id)
    }
}
