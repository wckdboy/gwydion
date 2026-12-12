import AuthenticationServices
import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Connects a Mastodon or Bluesky account. Sign-in happens on the provider's own page in an
/// ephemeral web-authentication session (no shared Safari cookies); Gwydion never sees passwords.
struct ConnectAccountView: View {
    enum Provider: Hashable, Identifiable {
        var id: Self { self }
        case mastodon, bluesky
    }

    let model: AppModel
    let provider: Provider
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var input = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    /// Server software found through NodeInfo when sign-in starts (Mastodon-compatible servers only).
    @State private var detectedSoftware: ServerSoftware?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        TextField(text: $input) { Text(fieldLabel) }
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .onSubmit(connect)
                            .onChange(of: input) { detectedSoftware = nil }
                    } footer: {
                        Text(verbatim: footer)
                    }
                    Section {
                        Label { Text(verbatim: permissionSummary) } icon: { Image(systemName: "lock.shield") }
                            .font(.footnote)
                            .foregroundStyle(GwydionColor.muted)
                    }
                    if let detectedSoftware {
                        Section {
                            Label {
                                Text("Server software: \(detectedSoftware.displayName)", bundle: .module)
                            } icon: {
                                Image(systemName: "server.rack")
                            }
                            .font(.footnote)
                            .foregroundStyle(GwydionColor.ink)
                            .accessibilityIdentifier("server-software")
                        }
                    }
                    if isWorking {
                        Section {
                            ProgressView {
                                provider == .mastodon
                                    ? Text("Contacting your server…", bundle: .module)
                                    : Text("Looking up your account…", bundle: .module)
                            }
                        }
                    }
                    if let errorMessage {
                        Section { StatusLabel(Text(verbatim: errorMessage), systemImage: "exclamationmark.triangle", tone: .critical) }
                    }
                }
                .glassRows()
            }
            .gwydionBackdrop()
            .navigationTitle(
                provider == .mastodon
                    ? LocalizedStringResource("Connect Mastodon", bundle: .module)
                    : LocalizedStringResource("Connect Bluesky", bundle: .module)
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(LocalizedStringResource("Cancel", bundle: .module)) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringResource("Continue", bundle: .module), action: connect)
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
                }
            }
        }
    }

    private var fieldLabel: String {
        provider == .mastodon ? String(localized: "Server, e.g. mastodon.social", bundle: .module) : String(localized: "Handle, e.g. alice.bsky.social", bundle: .module)
    }

    private var footer: String {
        provider == .mastodon
            ? String(localized: "Works with Mastodon and Mastodon-compatible servers such as GoToSocial, Pixelfed, Akkoma and Pleroma. You will sign in on your server’s own page. Gwydion registers itself there as an app called Gwydion.", bundle: .module)
            : String(localized: "You will sign in on Bluesky’s own page. Gwydion never sees your password.", bundle: .module)
    }

    private var permissionSummary: String {
        provider == .mastodon
            ? String(localized: "Read-only: your home timeline and basic profile. Gwydion cannot post, like, follow or read direct messages.", bundle: .module)
            : String(localized: "Read-only: your following timeline. Gwydion cannot post, like, follow or read messages.", bundle: .module)
    }

    private func connect() {
        Task {
            isWorking = true
            errorMessage = nil
            detectedSoftware = nil
            defer { isWorking = false }
            do {
                switch provider {
                case .mastodon:
                    let submitted = input
                    let pending = try await model.beginMastodonLogin(server: submitted)
                    // The field may have changed while the server was checked: never show another server's software.
                    guard input == submitted else { return }
                    detectedSoftware = pending.software
                    let callback = try await authenticate(pending.authorizationURL)
                    try await model.completeMastodonLogin(pending, callbackURL: callback)
                case .bluesky:
                    let pending = try await model.beginBlueskyLogin(handle: input)
                    let callback = try await authenticate(pending.authorizationURL)
                    try await model.completeBlueskyLogin(pending, callbackURL: callback)
                }
                dismiss()
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                errorMessage = String(localized: "Sign-in was cancelled. Nothing was saved.", bundle: .module)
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
