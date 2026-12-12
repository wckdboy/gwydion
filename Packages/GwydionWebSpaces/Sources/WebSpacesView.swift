import GwydionDesignSystem
import SwiftUI

/// The honest label for a space (GWYDION.md §9): what it is, where the sign-in lives, and what Gwydion does not do.
struct WebSpaceHonestLabel: View {
    let space: WebSpace

    var body: some View {
        Text("This is the \(space.title) website, signed in only inside Gwydion. Gwydion does not read or rank its posts.", bundle: .module)
    }
}

/// Spaces: the user's web spaces, each opening its website full screen in its own isolated browser (ADR-0006).
/// Shown only while Settings → Experimental → Web spaces is on.
public struct WebSpacesView: View {
    let library: WebSpaceLibrary
    @State private var showingAdd = false
    @State private var openSpace: WebSpace?
    @State private var pendingRemoval: WebSpace?
    @State private var pendingSignOut: WebSpace?
    @Environment(\.openURL) private var openURL

    public init(library: WebSpaceLibrary) {
        self.library = library
    }

    public var body: some View {
        NavigationStack {
            List {
                Group {
                    if library.spaces.isEmpty {
                        Section {
                            StateMessage(
                                Text("No spaces yet", bundle: .module),
                                message: Text("A space opens a website, such as X or Instagram, in its own browser with its own sign-in. Gwydion never reads it or mixes it into your editions.", bundle: .module),
                                systemImage: "globe"
                            ) {
                                Button(LocalizedStringResource("Add Space", bundle: .module)) { showingAdd = true }
                                    .gwydionPrimaryButton()
                                    .accessibilityIdentifier("add-space-empty")
                            }
                        }
                    } else {
                        Section {
                            ForEach(library.spaces) { space in
                                row(space)
                            }
                            .onMove { library.move(fromOffsets: $0, toOffset: $1) }
                        } footer: {
                            Text("Each space is the real website, with its own sign-in stored separately on this device. The site’s own cookies and tracking apply inside it. Gwydion does not read, rank or save its pages.", bundle: .module)
                        }
                    }
                    Section {
                        Toggle(isOn: Binding(get: { library.showsSessionTime }, set: { library.showsSessionTime = $0 })) {
                            Text("Show time in space", bundle: .module)
                        }
                        .accessibilityIdentifier("spaces-session-time")
                    } footer: {
                        Text("A quiet note in a space’s toolbar, such as “You’ve been here 12 min”. Gwydion counts it, not the website.", bundle: .module)
                    }
                }
                .glassRows()
            }
            .gwydionBackdrop()
            .navigationTitle(Text("Spaces", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(LocalizedStringResource("Add Space", bundle: .module), systemImage: "plus") { showingAdd = true }
                        .accessibilityIdentifier("add-space")
                }
            }
            .sheet(isPresented: $showingAdd) {
                AddWebSpaceView(library: library)
            }
            #if os(iOS)
            .fullScreenCover(item: $openSpace) { space in
                WebSpaceBrowser(
                    space: space,
                    library: library,
                    onClose: { openSpace = nil },
                    onSignOut: {
                        openSpace = nil
                        Task { await library.signOut(spaceID: space.id) }
                    }
                )
            }
            #endif
            .confirmationDialog(
                Text("Remove \(pendingRemoval?.title ?? "")?", bundle: .module),
                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                titleVisibility: .visible,
                presenting: pendingRemoval
            ) { space in
                Button(LocalizedStringResource("Remove Space", bundle: .module), role: .destructive) {
                    Task { await library.remove(spaceID: space.id) }
                }
                Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
            } message: { _ in
                Text("Its sign-in, cookies and site data are deleted from this device.", bundle: .module)
            }
            .confirmationDialog(
                Text("Sign out of \(pendingSignOut?.title ?? "") and clear its data?", bundle: .module),
                isPresented: Binding(get: { pendingSignOut != nil }, set: { if !$0 { pendingSignOut = nil } }),
                titleVisibility: .visible,
                presenting: pendingSignOut
            ) { space in
                Button(LocalizedStringResource("Sign Out and Clear Data", bundle: .module), role: .destructive) {
                    Task { await library.signOut(spaceID: space.id) }
                }
                Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
            } message: { _ in
                Text("Deletes this space’s sign-in, cookies and site data from this device. The space stays in your list.", bundle: .module)
            }
            .task { await library.resumePendingRemovals() }
        }
    }

    private func row(_ space: WebSpace) -> some View {
        Button {
            #if os(iOS)
            openSpace = space
            #else
            openURL(space.startURL)
            #endif
        } label: {
            HStack(spacing: GwydionSpacing.s) {
                SourceGlyph(title: space.title)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: space.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(GwydionColor.ink)
                    Text(verbatim: space.displayHost)
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                }
                Spacer(minLength: GwydionSpacing.xs)
                // GWYDION.md §4: social spaces are clearly labelled Web.
                StatusLabel(Text("Web", bundle: .module), systemImage: "globe")
            }
            .frame(minHeight: GwydionSpacing.touchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(space.title), website \(space.displayHost)", bundle: .module))
        .accessibilityHint(Text("Opens the website in its own space.", bundle: .module))
        .accessibilityIdentifier("space-row")
        .swipeActions(edge: .trailing) {
            Button(LocalizedStringResource("Remove", bundle: .module), systemImage: "trash", role: .destructive) { pendingRemoval = space }
            Button(LocalizedStringResource("Sign Out", bundle: .module), systemImage: "person.crop.circle.badge.xmark") { pendingSignOut = space }
        }
        .contextMenu {
            Button(LocalizedStringResource("Sign Out and Clear Data", bundle: .module), systemImage: "person.crop.circle.badge.xmark") { pendingSignOut = space }
            Button(LocalizedStringResource("Remove Space", bundle: .module), systemImage: "trash", role: .destructive) { pendingRemoval = space }
        }
    }
}

/// Add a space: a suggested platform, or any HTTPS website.
struct AddWebSpaceView: View {
    let library: WebSpaceLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        ForEach(WebSpaceCatalog.suggestions) { suggestion in
                            Button {
                                library.add(suggestion)
                                dismiss()
                            } label: {
                                HStack(spacing: GwydionSpacing.s) {
                                    SourceGlyph(title: suggestion.title)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: suggestion.title)
                                            .foregroundStyle(GwydionColor.ink)
                                        Text(verbatim: suggestion.startURL.host(percentEncoded: false) ?? "")
                                            .font(.footnote)
                                            .foregroundStyle(GwydionColor.muted)
                                    }
                                    Spacer()
                                    if library.spaces.contains(where: { $0.catalogID == suggestion.id }) {
                                        StatusLabel(Text("Added", bundle: .module), systemImage: "checkmark")
                                    }
                                }
                                .frame(minHeight: GwydionSpacing.touchTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("suggested-space-\(suggestion.id)")
                        }
                    } header: {
                        Text("Suggested", bundle: .module)
                    } footer: {
                        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                            Text("Adding a platform again makes a second, separate space, for example for another account.", bundle: .module)
                            ForEach(WebSpaceCatalog.exclusions) { exclusion in
                                Text(verbatim: "\(exclusion.title): \(exclusion.reason)")
                            }
                            if !WebSpaceCatalog.exclusions.isEmpty {
                                Text("You can still add those websites below.", bundle: .module)
                            }
                        }
                    }
                    Section {
                        TextField(text: $address, prompt: Text(verbatim: "example.com")) {
                            Text("Website address", bundle: .module)
                        }
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .submitLabel(.done)
                        .onSubmit(addCustom)
                        .accessibilityLabel(Text("Website address", bundle: .module))
                        .accessibilityIdentifier("space-address")
                        TextField(text: $name, prompt: Text("Name (optional)", bundle: .module)) {
                            Text("Name", bundle: .module)
                        }
                        .accessibilityLabel(Text("Name (optional)", bundle: .module))
                        .accessibilityIdentifier("space-name")
                        if let error {
                            StatusLabel(Text(verbatim: error), systemImage: "exclamationmark.triangle", tone: .caution)
                                .accessibilityIdentifier("space-address-error")
                        }
                        Button(LocalizedStringResource("Add Website", bundle: .module), action: addCustom)
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                            .frame(minHeight: GwydionSpacing.touchTarget)
                            .accessibilityIdentifier("add-custom-space")
                    } header: {
                        Text("Any website", bundle: .module)
                    } footer: {
                        Text("Secure (https) websites only. It opens in its own space with its own sign-in; links to other websites open in your browser after asking.", bundle: .module)
                    }
                }
                .glassRows()
            }
            .gwydionBackdrop()
            .navigationTitle(Text("Add Space", bundle: .module))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedStringResource("Cancel", bundle: .module)) { dismiss() }
                }
            }
            .onChange(of: address) { error = nil }
        }
    }

    private func addCustom() {
        switch library.addCustom(address: address, title: name) {
        case .success:
            dismiss()
        case let .failure(failure):
            error = WebSpaceAddress.message(for: failure)
        }
    }
}

/// What a space is, what it stores and which websites open inside it.
struct WebSpaceAboutView: View {
    let space: WebSpace
    let signOut: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        WebSpaceHonestLabel(space: space)
                        Text("Its sign-in, cookies and site data are stored separately on this device, apart from Safari and your other spaces. Gwydion never copies or exports them.", bundle: .module)
                        Text("The website’s own cookies, tracking and privacy policy apply inside the space.", bundle: .module)
                    }
                    .font(.callout)
                    Section {
                        ForEach(space.allowedHosts, id: \.self) { host in
                            Text(verbatim: host).font(.callout.monospaced())
                        }
                    } header: {
                        Text("Opens inside this space", bundle: .module)
                    }
                    Section {
                        ForEach(WebSpaceCatalog.sharedSignInHosts, id: \.self) { host in
                            Text(verbatim: host).font(.callout.monospaced())
                        }
                    } header: {
                        Text("Sign-in pages, in every space", bundle: .module)
                    } footer: {
                        Text("“Sign in with Google” and “Sign in with Apple” pages open inside every space, with that space’s own sign-in. Links to any other website ask before opening in your browser.", bundle: .module)
                    }
                    Section {
                        Button(LocalizedStringResource("Sign Out and Clear Data", bundle: .module), role: .destructive, action: signOut)
                            .frame(minHeight: GwydionSpacing.touchTarget)
                    }
                }
                .glassRows()
            }
            .gwydionBackdrop()
            .navigationTitle(Text(verbatim: space.title))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringResource("Done", bundle: .module)) { dismiss() }
                }
            }
        }
    }
}
