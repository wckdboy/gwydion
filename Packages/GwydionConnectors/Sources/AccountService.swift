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
    /// Server software detected through NodeInfo, for display ("Pixelfed"); `nil` if not published.
    public let software: ServerSoftware?
    /// Scopes requested at registration and authorization (narrowest documented for the software).
    public let scopes: String
}

/// Actor-isolated account lifecycle (ADR-0002): sign-in, re-authorization, and removal that purges
/// local data and Keychain credentials. Never stores secrets outside the `CredentialStore`.
public actor AccountService {
    private let accounts: any AccountRepository
    private let sources: any SourceRepository
    private let credentials: any CredentialStore
    private let mastodon: MastodonClient
    private let bluesky: BlueskyAuth?
    private let blueskySessions: BlueskySessionManager?
    private let clock: any Clock

    public init(
        accounts: any AccountRepository,
        sources: any SourceRepository,
        credentials: any CredentialStore,
        mastodon: MastodonClient,
        bluesky: BlueskyAuth? = nil,
        blueskySessions: BlueskySessionManager? = nil,
        clock: any Clock = SystemClock()
    ) {
        self.accounts = accounts
        self.sources = sources
        self.credentials = credentials
        self.mastodon = mastodon
        self.bluesky = bluesky
        self.blueskySessions = blueskySessions
        self.clock = clock
    }

    // MARK: Bluesky

    public func beginBlueskyLogin(handleInput: String) async throws -> PendingBlueskyLogin {
        guard let bluesky else { throw GwydionError.unsupported(String(localized: "Bluesky sign-in is not available.", bundle: .module)) }
        return try await bluesky.begin(handleInput: handleInput)
    }

    @discardableResult
    public func completeBlueskyLogin(_ pending: PendingBlueskyLogin, callbackURL: URL) async throws -> Account {
        guard let bluesky else { throw GwydionError.unsupported(String(localized: "Bluesky sign-in is not available.", bundle: .module)) }
        let credential = try await bluesky.complete(pending, callbackURL: callbackURL)
        // The DID comes from the network (the handle's own server or the resolver): check it before anything is
        // saved, and never trap on it.
        guard let profileURL = URL(string: "https://bsky.app/profile/\(credential.did)") else {
            throw GwydionError.notFound(String(localized: "No Bluesky account was found for \(credential.handle).", bundle: .module))
        }
        let id = Account.makeID(provider: .bluesky, serverURL: credential.pdsURL, remoteID: credential.did)
        let account = Account(
            id: id,
            provider: .bluesky,
            serverURL: credential.pdsURL,
            remoteID: credential.did,
            handle: credential.handle,
            displayName: "",
            createdAt: clock.now()
        )
        try credentials.save(try JSONEncoder().encode(credential), for: BlueskyCredential.key(accountID: id))
        try await accounts.upsertAccount(account)
        var source = try await sources.listSources().first { $0.accountID == id } ?? Source(
            id: ContentHasher.stableSourceID(feedURL: profileURL),
            accountID: id,
            feedURL: profileURL,
            siteURL: profileURL,
            title: "@\(credential.handle)",
            groupName: "Social",
            provider: .bluesky,
            capabilities: [.readTimeline, .auth, .pagination]
        )
        source.health = .healthy
        source.lastErrorMessage = nil
        try await sources.upsertSource(source)
        return account
    }

    /// Starts sign-in to a Mastodon or Mastodon-API-compatible server (ADR-0002, ADR-0004).
    public func beginMastodonLogin(serverInput: String) async throws -> PendingMastodonLogin {
        let server = try MastodonClient.serverURL(from: serverInput)
        // NodeInfo is optional: a server that does not publish it is signed in to as Mastodon.
        let software = try? await mastodon.detectServerSoftware(server: server)
        if let software, software.mastodonAPI == .incompatible {
            throw GwydionError.unsupported(
                String(localized: "\(software.displayName) servers do not offer the Mastodon sign-in Gwydion uses.", bundle: .module)
            )
        }
        let scopes = software?.mastodonAPI.scopes ?? MastodonClient.scopes
        let registration = try await mastodon.registerApp(server: server, scopes: scopes)
        let state = OAuthSupport.randomToken()
        let pkce = PKCEPair.generate()
        return PendingMastodonLogin(
            server: server,
            registration: registration,
            state: state,
            pkce: pkce,
            authorizationURL: mastodon.authorizationURL(server: server, registration: registration, state: state, pkce: pkce, scopes: scopes),
            software: software,
            scopes: scopes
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

    /// Server software of a Mastodon-compatible server, for display before sign-in. `nil` when the
    /// server publishes no NodeInfo.
    public func detectServerSoftware(serverInput: String) async throws -> ServerSoftware? {
        let server = try MastodonClient.serverURL(from: serverInput)
        return try? await mastodon.detectServerSoftware(server: server)
    }

    /// Removes an account: revokes the token (best effort), deletes Keychain items, then deletes the
    /// account and its sources (cascading items, cursors, states, search rows, edition entries).
    public func removeAccount(id: String) async throws {
        let mastodonKey = MastodonCredential.key(accountID: id)
        if let data = try? credentials.load(mastodonKey),
           let credential = try? JSONDecoder().decode(MastodonCredential.self, from: data)
        {
            await mastodon.revoke(credential: credential)
        }
        await blueskySessions?.revoke(accountID: id)
        try credentials.delete(mastodonKey)
        try credentials.delete(BlueskyCredential.key(accountID: id))
        try await accounts.removeAccount(id: id)
    }
}
