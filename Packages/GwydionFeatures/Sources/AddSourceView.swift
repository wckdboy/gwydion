import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// An address handed to Add Source from outside the sheet; each request is new, even for the same address.
struct AddressRequest: Equatable {
    let id = UUID()
    let address: String
}

/// Add Source: a picker of the documented providers (ADR-0004) above one address field. Picking a
/// provider focuses the field with that provider's hint; typing recognises the platform live, offline.
/// Platforms without a public feed say why instead of offering a broken add.
struct AddSourceView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var group = String(localized: "General", bundle: .module)
    @State private var picked: SourcePlatform?
    @State private var isWorking = false
    @State private var candidates: [DiscoveredFeed] = []
    @State private var errorMessage: String?
    @State private var connecting: ConnectAccountView.Provider?
    @FocusState private var addressFocused: Bool

    /// A later address from the "Add a source" shortcut while this sheet is already open: replaces the field.
    private let request: AddressRequest?

    init(model: AppModel, initialAddress: String = "", request: AddressRequest? = nil) {
        self.model = model
        self.request = request
        _address = State(initialValue: initialAddress)
    }

    /// Maps an empty field or the translated default back to the stored default group.
    private var storedGroupName: String {
        let trimmed = group.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == String(localized: "General", bundle: .module) ? defaultGroupName : group
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Live, offline recognition of the typed text (`nil` while the field is empty).
    private var recognition: ProviderRecognition? {
        trimmedAddress.isEmpty ? nil : model.recognizeSource(trimmedAddress)
    }

    /// True when the typed text is known to be impossible to add (closed platform, Reddit, YouTube…).
    private var isRefused: Bool {
        switch recognition {
        case .unsupported?: true
        case let .plan(plan)?: !model.providerAvailability.isAvailable(plan.platform)
        default: false
        }
    }

    /// The platform whose hint and example lead the form: the detected one, else the picked one.
    private var hintPlatform: SourcePlatform {
        switch recognition {
        case let .plan(plan)? where model.providerAvailability.isAvailable(plan.platform) && plan.platform != .web:
            return plan.platform
        case .plan?, .unsupported?:
            // Another service (or one that cannot be added) was typed: the picked hint no longer applies.
            return isRefused ? .web : picked ?? .web
        case .invalid?, nil:
            return picked ?? .web
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        TextField(text: $address) { Text(verbatim: placeholder) }
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .focused($addressFocused)
                            .onSubmit(find)
                            .accessibilityLabel(Text("Address", bundle: .module))
                            .accessibilityIdentifier("source-address")
                        detection
                        TextField(LocalizedStringResource("Group", bundle: .module), text: $group)
                    } footer: {
                        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                            Text(verbatim: hintPlatform.addHint)
                                .accessibilityIdentifier("provider-hint")
                            Text("Gwydion uses only feeds each service documents, or the standard feed links on a page. Only secure (https) public addresses are allowed.", bundle: .module)
                        }
                    }
                    if isWorking {
                        Section { ProgressView(LocalizedStringResource("Looking for feeds…", bundle: .module)) }
                    }
                    if let errorMessage {
                        Section {
                            StatusLabel(Text(verbatim: errorMessage), systemImage: "exclamationmark.triangle", tone: .critical)
                        }
                    }
                    if !candidates.isEmpty {
                        Section(LocalizedStringResource("Feeds found", bundle: .module)) {
                            ForEach(candidates, id: \.url) { feed in candidateRow(feed) }
                        }
                    }
                    if let signIn = signInProvider {
                        Section {
                            Button {
                                connecting = signIn
                            } label: {
                                Label(
                                    signIn == .mastodon
                                        ? LocalizedStringResource("Sign in to read your Mastodon home timeline", bundle: .module)
                                        : LocalizedStringResource("Sign in to read your Bluesky home timeline", bundle: .module),
                                    systemImage: "person.crop.circle.badge.plus"
                                )
                                .frame(minHeight: GwydionSpacing.touchTarget)
                            }
                        }
                    }
                    Section {
                        ProviderGrid(recipes: model.providerAvailability.offeredRecipes, selection: picked) { platform in
                            picked = platform
                            errorMessage = nil
                            addressFocused = true
                        }
                        .listRowInsets(EdgeInsets(top: GwydionSpacing.s, leading: GwydionSpacing.s, bottom: GwydionSpacing.s, trailing: GwydionSpacing.s))
                    } header: {
                        Text("Services", bundle: .module)
                    } footer: {
                        Text("Pick a service to see what to paste, or just paste an address: Gwydion recognises the service by itself.", bundle: .module)
                    }
                    Section {
                        DisclosureGroup {
                            ForEach(unavailable, id: \.name) { entry in
                                VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                                    Text(verbatim: entry.name).font(.subheadline.weight(.semibold)).foregroundStyle(GwydionColor.ink)
                                    Text(verbatim: entry.reason).font(.footnote).foregroundStyle(GwydionColor.muted)
                                }
                                .accessibilityElement(children: .combine)
                                .padding(.vertical, GwydionSpacing.xxs)
                            }
                        } label: {
                            Text("Why some services are missing", bundle: .module)
                        }
                    }
                }
                .glassRows()
            }
            .gwydionBackdrop()
            .navigationTitle(Text("Add source", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedStringResource("Cancel", bundle: .module)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringResource("Find", bundle: .module), action: find)
                        .disabled(trimmedAddress.isEmpty || isWorking || isRefused)
                }
            }
            .onChange(of: address) {
                errorMessage = nil
                candidates = []
            }
            .onChange(of: request) { _, request in
                guard let request, !request.address.isEmpty else { return }
                address = request.address
            }
            .sheet(item: $connecting) { provider in ConnectAccountView(model: model, provider: provider) }
        }
    }

    private var placeholder: String {
        let example = ProviderCatalog.recipe(for: hintPlatform)?.exampleInputs.first
        return example.map { String(localized: "e.g. \($0)", bundle: .module) }
            ?? String(localized: "Website or feed address", bundle: .module)
    }

    /// Mastodon (and GoToSocial, which documents the Mastodon client API) and Bluesky also offer a
    /// home-timeline sign-in.
    private var signInProvider: ConnectAccountView.Provider? {
        switch hintPlatform {
        case .mastodon, .gotosocial: .mastodon
        case .bluesky: .bluesky
        default: nil
        }
    }

    /// Providers that are asked for but not offered, with their reasons (ADR-0004).
    private var unavailable: [(name: String, reason: String)] {
        var entries = ProviderCatalog.excluded.map { (name: $0.name, reason: $0.reason) }
        if !model.providerAvailability.youTubeEnabled {
            // One YouTube entry while it is switched off: "turned off" covers channels and playlists alike.
            entries = ProviderCatalog.excluded.filter { $0.id != "youtube-playlists" }.map { (name: $0.name, reason: $0.reason) }
            entries.insert((name: SourcePlatform.youtube.displayName, reason: model.providerAvailability.unavailableReason(.youtube)), at: 0)
        }
        // Robots.txt services the user has not turned on (issue #36), each pointing to its Settings switch.
        for platform in SourcePlatform.robotsOptIn where !model.providerAvailability.isAvailable(platform) {
            entries.append((name: platform.displayName, reason: model.providerAvailability.unavailableReason(platform)))
        }
        return entries
    }

    /// What the typed text was recognised as, updated on every keystroke without network access.
    @ViewBuilder
    private var detection: some View {
        switch recognition {
        case let .plan(plan)?:
            if model.providerAvailability.isAvailable(plan.platform) {
                let probed = Self.probedPlatforms(plan)
                Label {
                    if plan.platform != .web, probed.isEmpty {
                        Text("Recognised: \(plan.platform.displayName)", bundle: .module)
                    } else if plan.platform != .web {
                        // A fediverse handle may be Mastodon or GoToSocial; the server tells which.
                        let names = ([plan.platform] + probed.filter { $0 != plan.platform }).map(\.displayName)
                        Text("Recognised: \(names.formatted(.list(type: .or)))", bundle: .module)
                    } else if !probed.isEmpty {
                        // `/c/name` is a Lemmy community or a PeerTube channel; the server tells which.
                        Text("Recognised: \(probed.map(\.displayName).formatted(.list(type: .or)))", bundle: .module)
                    } else {
                        Text("Website or feed: Gwydion will look for its feed", bundle: .module)
                    }
                } icon: {
                    Image(systemName: (plan.platform == .web ? probed.first : nil)?.symbolName ?? plan.platform.symbolName)
                }
                .font(.footnote)
                .foregroundStyle(GwydionColor.muted)
                .accessibilityIdentifier("detected-platform")
            } else {
                StatusLabel(Text(verbatim: model.providerAvailability.unavailableReason(plan.platform)), systemImage: "hand.raised", tone: .caution)
                    .accessibilityIdentifier("detected-platform")
            }
        case let .unsupported(name, reason)?:
            StatusLabel(
                Text(verbatim: model.providerAvailability.heldBack(named: name).map { model.providerAvailability.unavailableReason($0) } ?? reason),
                systemImage: "nosign",
                tone: .caution
            )
                .accessibilityIdentifier("detected-platform")
        case .invalid?, nil:
            EmptyView()
        }
    }

    /// Platforms whose documented feed path the plan probes, in plan order (for ambiguous addresses).
    private static func probedPlatforms(_ plan: ProviderPlan) -> [SourcePlatform] {
        var seen = Set<SourcePlatform>()
        return plan.steps.compactMap { step -> SourcePlatform? in
            if case let .probe(_, platform) = step, seen.insert(platform).inserted { return platform }
            return nil
        }
    }

    private func candidateRow(_ feed: DiscoveredFeed) -> some View {
        Button {
            Task {
                isWorking = true
                await model.subscribe(to: feed, group: storedGroupName)
                isWorking = false
                dismiss()
            }
        } label: {
            VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                if let title = feed.title ?? feed.url.host {
                    Text(verbatim: title).foregroundStyle(GwydionColor.ink)
                } else {
                    Text("Feed", bundle: .module)
                }
                PlatformBadge(platform: feed.platform)
                Text(verbatim: "\(feed.provider.localizedDisplayName) · \(feed.url.absoluteString)")
                    .font(.caption)
                    .foregroundStyle(GwydionColor.muted)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(minHeight: GwydionSpacing.touchTarget)
        }
        .disabled(isWorking)
    }

    private func find() {
        guard !trimmedAddress.isEmpty, !isRefused, !isWorking else { return }
        Task {
            isWorking = true
            errorMessage = nil
            candidates = []
            let query = trimmedAddress
            do {
                let found = try await model.discoverFeeds(from: query)
                // The field may have changed while resolving: never offer results for another address.
                if query == trimmedAddress { candidates = found }
            } catch {
                if query == trimmedAddress { errorMessage = error.localizedDescription }
            }
            isWorking = false
        }
    }
}

/// The provider picker: one tile per offered recipe, symbol plus name, in catalog order.
private struct ProviderGrid: View {
    let recipes: [ProviderRecipe]
    let selection: SourcePlatform?
    let pick: (SourcePlatform) -> Void
    @ScaledMetric(relativeTo: .body) private var tileWidth: CGFloat = 96

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: GwydionSpacing.xs)], spacing: GwydionSpacing.xs) {
            ForEach(recipes) { recipe in
                tile(recipe.platform)
            }
        }
    }

    private func tile(_ platform: SourcePlatform) -> some View {
        let isSelected = selection == platform
        return Button {
            pick(platform)
        } label: {
            VStack(spacing: GwydionSpacing.xxs) {
                Image(systemName: platform.symbolName)
                    .font(.title3)
                    .frame(height: 28)
                Text(verbatim: platform.displayName)
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isSelected ? GwydionColor.canvas : GwydionColor.ink)
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(.vertical, GwydionSpacing.xxs)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? AnyShapeStyle(GwydionColor.accent) : AnyShapeStyle(GwydionColor.raised.opacity(0.6)))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(GwydionColor.line, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: platform.displayName))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("provider-\(platform.rawValue)")
    }
}
