#if os(iOS)
import GwydionDesignSystem
import SwiftUI
import WebKit

/// A space, full screen: the website in its own isolated web view, under Gwydion's glass chrome (ADR-0006).
///
/// The chrome always shows the page's real host and whether the connection is secure, and offers back, forward,
/// reload, share, open in the browser and "Sign out and clear data". The optional time note counts the time this
/// space has been on screen, from Gwydion's own clock, independent of the page.
public struct WebSpaceBrowser: View {
    let space: WebSpace
    let library: WebSpaceLibrary
    let onClose: () -> Void
    /// Close the space first, then clear its data (the store can only be deleted once the web view is gone).
    let onSignOut: () -> Void

    @State private var model = WebSpaceBrowserModel()
    @State private var lowDataMode: Bool?
    @State private var confirmingSignOut = false
    @State private var showingAbout = false
    @State private var activeSeconds: TimeInterval = 0
    @State private var activeSince: Date? = Date()
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    public init(space: WebSpace, library: WebSpaceLibrary, onClose: @escaping () -> Void, onSignOut: @escaping () -> Void) {
        self.space = space
        self.library = library
        self.onClose = onClose
        self.onSignOut = onSignOut
    }

    private var shareURL: URL { model.currentURL ?? space.startURL }

    public var body: some View {
        NavigationStack {
            content
                .toolbar { toolbar }
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar, .bottomBar)
        }
        .tint(GwydionColor.accent)
        .task { lowDataMode = await LowDataMode.isOn() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if activeSince == nil { activeSince = Date() }
            } else if let since = activeSince {
                activeSeconds += Date().timeIntervalSince(since)
                activeSince = nil
            }
        }
        .confirmationDialog(
            Text("Sign out of \(space.title) and clear its data?", bundle: .module),
            isPresented: $confirmingSignOut,
            titleVisibility: .visible
        ) {
            Button(LocalizedStringResource("Sign Out and Clear Data", bundle: .module), role: .destructive) { onSignOut() }
            Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text("Deletes this space’s sign-in, cookies and site data from this device. The space stays in your list.", bundle: .module)
        }
        .modifier(LeaveDialog(model: model, space: space, library: library, fromPopup: false))
        .modifier(PageDialogAlert(model: model, fromPopup: false))
        .modifier(FileUploadPicker(model: model, uploads: library.uploads, fromPopup: false))
        .sheet(item: $model.popup) { popup in
            PopupSheet(popup: popup, model: model, space: space, library: library)
        }
        .sheet(isPresented: $showingAbout) {
            WebSpaceAboutView(space: library.space(id: space.id) ?? space, signOut: {
                showingAbout = false
                confirmingSignOut = true
            })
        }
    }

    @ViewBuilder
    private var content: some View {
        ZStack {
            GwydionBackdrop()
            if let lowDataMode {
                // No accessibility label here: on a representable it can turn the whole page into one element and
                // hide the website from VoiceOver. The chrome around it is labelled instead.
                WebSpaceWebView(space: space, library: library, model: model, lowDataMode: lowDataMode)
            } else {
                ProgressView()
            }
            if let error = model.loadError {
                StateMessage(
                    Text("The page didn’t load", bundle: .module),
                    message: Text(verbatim: error),
                    systemImage: "wifi.exclamationmark"
                ) {
                    Button(LocalizedStringResource("Try Again", bundle: .module)) { model.reloadOrStop() }
                        .gwydionPrimaryButton()
                    Button(LocalizedStringResource("Open in Browser", bundle: .module)) { openURL(shareURL) }
                        .gwydionSecondaryButton()
                }
                .background { GwydionBackdrop() }
            }
        }
        .overlay(alignment: .top) {
            if model.isLoading {
                ProgressView(value: model.progress)
                    .progressViewStyle(.linear)
                    .tint(GwydionColor.accent)
                    .accessibilityLabel(Text("Loading page", bundle: .module))
            }
        }
        .overlay(alignment: .bottom) {
            if library.needsIntroduction(space.id) {
                WebSpaceIntroCard(space: space) { library.markIntroduced(space.id) }
                    .padding(GwydionSpacing.m)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(LocalizedStringResource("Close", bundle: .module), systemImage: "xmark", action: onClose)
                .accessibilityIdentifier("space-close")
        }
        ToolbarItem(placement: .principal) {
            originBar
        }
        ToolbarItem(placement: .topBarTrailing) {
            moreMenu
            .accessibilityIdentifier("space-more")
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button(LocalizedStringResource("Back", bundle: .module), systemImage: "chevron.backward") { model.goBack() }
                .disabled(!model.canGoBack)
            Button(LocalizedStringResource("Forward", bundle: .module), systemImage: "chevron.forward") { model.goForward() }
                .disabled(!model.canGoForward)
            Spacer()
            reloadButton
            Spacer()
            ShareLink(item: shareURL) {
                Label { Text("Share Link", bundle: .module) } icon: { Image(systemName: "square.and.arrow.up") }
            }
            Button(LocalizedStringResource("Open in Browser", bundle: .module), systemImage: "safari") { openURL(shareURL) }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button(LocalizedStringResource("Open in Browser", bundle: .module), systemImage: "safari") { openURL(shareURL) }
            ShareLink(item: shareURL) {
                Label { Text("Share Link", bundle: .module) } icon: { Image(systemName: "square.and.arrow.up") }
            }
            Button(LocalizedStringResource("About This Space", bundle: .module), systemImage: "info.circle") { showingAbout = true }
            Divider()
            Button(role: .destructive) {
                confirmingSignOut = true
            } label: {
                Label { Text("Sign Out and Clear Data", bundle: .module) } icon: { Image(systemName: "person.crop.circle.badge.xmark") }
            }
        } label: {
            Label { Text("More", bundle: .module) } icon: { Image(systemName: "ellipsis") }
        }
    }

    private var reloadButton: some View {
        Group {
            if model.isLoading {
                Button(LocalizedStringResource("Stop Loading", bundle: .module), systemImage: "xmark") { model.reloadOrStop() }
            } else {
                Button(LocalizedStringResource("Reload", bundle: .module), systemImage: "arrow.clockwise") { model.reloadOrStop() }
            }
        }
    }

    private var originBar: some View {
        let host: String = model.host ?? space.displayHost
        let isSecure: Bool = model.hasOnlySecureContent && (model.currentURL?.scheme ?? "https") == "https"
        var minutes: ((Date) -> Int)?
        if library.showsSessionTime {
            minutes = { now in minutesProvider(now) }
        }
        return OriginBar(host: host, isSecure: isSecure, openerHost: nil, minutes: minutes)
    }

    /// Minutes this space has been on screen (time in the background is not counted).
    private func minutesProvider(_ now: Date) -> Int {
        let running = activeSince.map { now.timeIntervalSince($0) } ?? 0
        return Int((activeSeconds + running) / 60)
    }
}

/// Lock and host, plus the calm time note. The host is the page's real address, never its title.
private struct OriginBar: View {
    /// The page's host; `nil` for a popup with no web address of its own (blank, filled in by its opener).
    let host: String?
    let isSecure: Bool
    /// A popup's opener, shown as "Opened by x.com".
    let openerHost: String?
    let minutes: ((Date) -> Int)?

    var body: some View {
        VStack(spacing: 0) {
            Label {
                Group {
                    if let host {
                        Text(verbatim: host)
                    } else {
                        Text("No web address", bundle: .module)
                    }
                }
                .lineLimit(1)
                .truncationMode(.head)
            } icon: {
                Image(systemName: isSecure ? "lock.fill" : "exclamationmark.triangle.fill")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isSecure ? GwydionColor.ink : GwydionColor.caution)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier("space-origin")
            if let openerHost {
                Text("Opened by \(openerHost)", bundle: .module)
                    .font(.caption2)
                    .foregroundStyle(GwydionColor.muted)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .accessibilityIdentifier("popup-opener")
            }
            if let minutes {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let value = minutes(context.date)
                    if value >= 1 {
                        Text("You’ve been here \(value) min", bundle: .module)
                            .font(.caption2)
                            .foregroundStyle(GwydionColor.muted)
                            .accessibilityLabel(Text("Time in this space: \(value) minutes", bundle: .module))
                    }
                }
            }
        }
        .frame(maxWidth: 260)
    }

    private var accessibilityLabel: Text {
        guard let host else { return Text("Not secure: no web address", bundle: .module) }
        return isSecure
            ? Text("Secure connection to \(host)", bundle: .module)
            : Text("Not fully secure: \(host)", bundle: .module)
    }
}

/// The honest label, shown the first time a space opens (and again after signing out).
struct WebSpaceIntroCard: View {
    let space: WebSpace
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.s) {
            Label {
                WebSpaceHonestLabel(space: space)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "globe").foregroundStyle(GwydionColor.accent)
            }
            Button(LocalizedStringResource("Got It", bundle: .module), action: dismiss)
                .gwydionSecondaryButton()
                .frame(minHeight: GwydionSpacing.touchTarget)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .glassCard()
        .frame(maxWidth: GwydionSpacing.readableWidth)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-intro")
    }
}

/// Leaving the space: an address outside it, an insecure page, another app's link or a download.
private struct LeaveDialog: ViewModifier {
    @Bindable var model: WebSpaceBrowserModel
    let space: WebSpace
    let library: WebSpaceLibrary
    let fromPopup: Bool
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text("Leave \(space.title)?", bundle: .module),
            isPresented: Binding(
                get: { model.questions.leaveRequest.map { $0.fromPopup == fromPopup } ?? false },
                set: { if !$0 { model.questions.leaveRequest = nil } }
            ),
            titleVisibility: .visible,
            presenting: model.questions.leaveRequest
        ) { request in
            switch request.reason {
            case .otherWebsite:
                Button(LocalizedStringResource("Open in Browser", bundle: .module)) { openURL(request.url) }
                if let host = WebSpaceHosts.siteHost(of: request.url) {
                    Button(LocalizedStringResource("Allow \(host) in This Space", bundle: .module)) {
                        library.allow(host: host, in: space.id)
                        if request.fromPopup, let popup = model.popup {
                            popup.webView.load(URLRequest(url: request.url))
                        } else {
                            model.load(request.url)
                        }
                    }
                }
            case .insecure, .download:
                Button(LocalizedStringResource("Open in Browser", bundle: .module)) { openURL(request.url) }
            case .otherApp:
                Button(LocalizedStringResource("Open", bundle: .module)) { openURL(request.url) }
            }
            Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
        } message: { request in
            let address = request.url.host(percentEncoded: false) ?? request.url.absoluteString
            switch request.reason {
            case .otherWebsite:
                Text("\(address) is not part of this space. In your browser, the browser’s own sign-in and cookies apply.", bundle: .module)
            case .insecure:
                Text("This page is not secure (http). Spaces open only secure websites.", bundle: .module)
            case .otherApp:
                Text("This link opens outside Gwydion: \(request.url.absoluteString)", bundle: .module)
            case .download:
                Text("Spaces don’t save files. You can open the download in your browser.", bundle: .module)
            }
        }
    }
}

/// The page's `alert()` / `confirm()`, titled with the page's host.
private struct PageDialogAlert: ViewModifier {
    @Bindable var model: WebSpaceBrowserModel
    let fromPopup: Bool

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: model.questions.pageDialog?.title ?? ""),
            isPresented: Binding(
                get: { model.questions.pageDialog.map { $0.fromPopup == fromPopup } ?? false },
                set: { if !$0 { model.questions.finishPageDialog(false) } }
            ),
            presenting: model.questions.pageDialog
        ) { dialog in
            if dialog.isConfirm {
                Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {
                    model.questions.finishPageDialog(false, ifStill: dialog)
                }
            }
            Button(LocalizedStringResource("OK", bundle: .module)) {
                model.questions.finishPageDialog(true, ifStill: dialog)
            }
        } message: { dialog in
            Text(verbatim: dialog.message)
        }
    }
}

/// `<input type=file>`: a Files picker. Picked files are copied into a temporary folder the web view can read
/// (`WebSpaceUploads`, cleared when the space closes).
private struct FileUploadPicker: ViewModifier {
    @Bindable var model: WebSpaceBrowserModel
    let uploads: WebSpaceUploads
    let fromPopup: Bool

    func body(content: Content) -> some View {
        content.fileImporter(
            isPresented: Binding(
                get: { model.questions.filePick.map { $0.fromPopup == fromPopup } ?? false },
                set: { if !$0 { model.questions.finishFilePick(nil) } }
            ),
            allowedContentTypes: [.item],
            allowsMultipleSelection: model.questions.filePick?.allowsMultiple ?? false
        ) { result in
            switch result {
            case let .success(urls): model.questions.finishFilePick(try? uploads.copies(of: urls))
            case .failure: model.questions.finishFilePick(nil)
            }
        } onCancellation: {
            model.questions.finishFilePick(nil)
        }
    }
}

/// A popup window (sign-in and similar) over the space, with its own visible origin.
private struct PopupSheet: View {
    let popup: PopupWindow
    let model: WebSpaceBrowserModel
    let space: WebSpace
    let library: WebSpaceLibrary

    var body: some View {
        NavigationStack {
            PopupWebView(webView: popup.webView)
                .ignoresSafeArea(edges: .bottom)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(LocalizedStringResource("Close", bundle: .module), systemImage: "xmark") {
                            model.closePopup?(popup.webView)
                        }
                        .accessibilityIdentifier("popup-close")
                    }
                    ToolbarItem(placement: .principal) {
                        let origin = popup.origin
                        OriginBar(host: origin.host, isSecure: origin.isSecure, openerHost: origin.openerHost, minutes: nil)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
        }
        .modifier(LeaveDialog(model: model, space: space, library: library, fromPopup: true))
        .modifier(PageDialogAlert(model: model, fromPopup: true))
        .modifier(FileUploadPicker(model: model, uploads: library.uploads, fromPopup: true))
        .onDisappear { model.closePopup?(popup.webView) }
    }
}
#endif
