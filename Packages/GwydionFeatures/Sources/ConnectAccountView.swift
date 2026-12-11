import AuthenticationServices
import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Connects a Mastodon or Bluesky account. Sign-in happens on the provider's own page in an
/// ephemeral web-authentication session (no shared Safari cookies); Gwydion never sees passwords.
struct ConnectAccountView: View {
    enum Provider: Hashable {
        case mastodon, bluesky
    }

    let model: AppModel
    let provider: Provider
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var input = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(fieldLabel, text: $input)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit(connect)
                } footer: {
                    Text(footer)
                }
                Section {
                    Label(permissionSummary, systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                }
                if isWorking {
                    Section { ProgressView(provider == .mastodon ? "Contacting your server…" : "Looking up your account…") }
                }
                if let errorMessage {
                    Section { StatusLabel(errorMessage, systemImage: "exclamationmark.triangle", tone: .critical) }
                }
            }
            .navigationTitle(provider == .mastodon ? "Connect Mastodon" : "Connect Bluesky")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue", action: connect)
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
                }
            }
        }
    }

    private var fieldLabel: String {
        provider == .mastodon ? String(localized: "Server, e.g. mastodon.social") : String(localized: "Handle, e.g. alice.bsky.social")
    }

    private var footer: String {
        provider == .mastodon
            ? String(localized: "You will sign in on your server’s own page. Gwydion registers itself there as an app called Gwydion.")
            : String(localized: "You will sign in on Bluesky’s own page. Gwydion never sees your password.")
    }

    private var permissionSummary: String {
        provider == .mastodon
            ? String(localized: "Read-only: your home timeline and basic profile. Gwydion cannot post, like, follow or read direct messages.")
            : String(localized: "Read-only: your following timeline. Gwydion cannot post, like, follow or read messages.")
    }

    private func connect() {
        Task {
            isWorking = true
            errorMessage = nil
            defer { isWorking = false }
            do {
                switch provider {
                case .mastodon:
                    let pending = try await model.beginMastodonLogin(server: input)
                    let callback = try await authenticate(pending.authorizationURL)
                    try await model.completeMastodonLogin(pending, callbackURL: callback)
                case .bluesky:
                    let pending = try await model.beginBlueskyLogin(handle: input)
                    let callback = try await authenticate(pending.authorizationURL)
                    try await model.completeBlueskyLogin(pending, callbackURL: callback)
                }
                dismiss()
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                errorMessage = String(localized: "Sign-in was cancelled. Nothing was saved.")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func authenticate(_ url: URL) async throws -> URL {
        try await webAuthenticationSession.authenticate(
            using: url,
            callback: .customScheme(OAuthSupport.callbackScheme),
            preferredBrowserSession: .ephemeral,
            additionalHeaderFields: [:]
        )
    }
}
