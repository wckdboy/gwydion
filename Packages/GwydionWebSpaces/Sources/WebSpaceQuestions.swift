import Foundation

/// A request to leave the space, waiting for the user's answer.
struct LeaveRequest: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let reason: LeaveReason
    /// The popup window asked, so the question is shown over the popup.
    let fromPopup: Bool
}

/// A page's own `alert()` or `confirm()`, shown natively with the page's host so it cannot pose as Gwydion.
/// `finish` answers WebKit exactly once.
@MainActor
final class PageDialog: Identifiable {
    let id = UUID()
    let host: String
    let message: String
    let isConfirm: Bool
    /// Asked by the popup window, so it is shown over the popup.
    let fromPopup: Bool
    private var complete: ((Bool) -> Void)?

    init(host: String, message: String, isConfirm: Bool, fromPopup: Bool, complete: @escaping (Bool) -> Void) {
        self.host = host
        self.message = message
        self.isConfirm = isConfirm
        self.fromPopup = fromPopup
        self.complete = complete
    }

    var isAnswered: Bool { complete == nil }

    func finish(_ confirmed: Bool) {
        complete?(confirmed)
        complete = nil
    }

    /// "x.com says", or "This page says" when the frame has no host (a sandboxed or `data:` frame).
    var title: String {
        host.isEmpty ? String(localized: "This page says", bundle: .module) : String(localized: "\(host) says", bundle: .module)
    }
}

/// A file picker the page asked for (`<input type=file>`). Files only: no camera or photo-library access.
/// `finish` answers WebKit exactly once.
@MainActor
final class FilePickRequest: Identifiable {
    let id = UUID()
    let allowsMultiple: Bool
    /// Asked by the popup window, so the picker is shown over the popup.
    let fromPopup: Bool
    private var complete: (([URL]?) -> Void)?

    init(allowsMultiple: Bool, fromPopup: Bool, complete: @escaping ([URL]?) -> Void) {
        self.allowsMultiple = allowsMultiple
        self.fromPopup = fromPopup
        self.complete = complete
    }

    var isAnswered: Bool { complete == nil }

    func finish(_ urls: [URL]?) {
        complete?(urls)
        complete = nil
    }
}

/// What a space's page is waiting on the user for: at most one dialog, one file pick and one leave question.
///
/// Every dialog and file pick is answered exactly once, so WebKit is never left waiting: one that is replaced,
/// belongs to a popup that closes, or is left when the space closes is answered with its default (cancel, `false`,
/// no files).
@MainActor
struct WebSpaceQuestions {
    private(set) var pageDialog: PageDialog?
    private(set) var filePick: FilePickRequest?
    var leaveRequest: LeaveRequest?

    /// Shows a page's dialog; one still waiting is answered with its default first.
    mutating func present(_ dialog: PageDialog) {
        pageDialog?.finish(false)
        pageDialog = dialog
    }

    /// Answers the dialog on screen, if it is still `dialog` (or any dialog when `nil`).
    mutating func finishPageDialog(_ confirmed: Bool, ifStill dialog: PageDialog? = nil) {
        if let dialog, pageDialog !== dialog {
            dialog.finish(confirmed)
            return
        }
        let current = pageDialog
        pageDialog = nil
        current?.finish(confirmed)
    }

    /// Shows a file picker; one still waiting is cancelled first.
    mutating func present(_ request: FilePickRequest) {
        filePick?.finish(nil)
        filePick = request
    }

    mutating func finishFilePick(_ urls: [URL]?) {
        let current = filePick
        filePick = nil
        current?.finish(urls)
    }

    /// Asks to leave the space. While a question is showing, new ones are ignored, so a page cannot swap the address
    /// under the user's finger (a link and its new-window request can also ask for the same address twice). While
    /// the popup is open, the page under it cannot ask: its question could not be shown, and would hold back the
    /// popup's own.
    mutating func requestLeave(_ url: URL, reason: LeaveReason, fromPopup: Bool, popupIsOpen: Bool = false) {
        guard leaveRequest == nil, fromPopup || !popupIsOpen else { return }
        leaveRequest = LeaveRequest(url: url, reason: reason, fromPopup: fromPopup)
    }

    /// The popup is closing: answer what it is still waiting for and drop its question.
    mutating func popupClosed() {
        if pageDialog?.fromPopup == true { finishPageDialog(false) }
        if filePick?.fromPopup == true { finishFilePick(nil) }
        if leaveRequest?.fromPopup == true { leaveRequest = nil }
    }

    /// The space is closing: answer everything.
    mutating func cancelAll() {
        finishPageDialog(false)
        finishFilePick(nil)
        leaveRequest = nil
    }
}
