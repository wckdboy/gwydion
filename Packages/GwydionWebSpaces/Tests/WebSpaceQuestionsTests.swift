import Foundation
import Testing
@testable import GwydionWebSpaces

// Issue #43 / ADR-0006: a page's dialogs, file picks and leave questions. Every WebKit callback is answered exactly
// once, and a waiting question cannot be swapped under the user's finger.

@MainActor
private final class Answers {
    var dialogs: [Bool] = []
    var picks: [[URL]?] = []

    func dialog(_ host: String = "x.com", popup: Bool = false) -> PageDialog {
        PageDialog(host: host, message: "hi", isConfirm: true, fromPopup: popup) { self.dialogs.append($0) }
    }

    func pick(popup: Bool = false) -> FilePickRequest {
        FilePickRequest(allowsMultiple: false, fromPopup: popup) { self.picks.append($0) }
    }
}

@MainActor
@Suite("Web space page questions")
struct WebSpaceQuestionsTests {
    @Test("A new dialog answers the waiting one with cancel first")
    func replacedDialogCancelled() {
        let answers = Answers()
        var questions = WebSpaceQuestions()
        let first = answers.dialog(), second = answers.dialog()
        questions.present(first)
        questions.present(second)
        #expect(answers.dialogs == [false])
        #expect(first.isAnswered && !second.isAnswered)
        #expect(questions.pageDialog === second)
        questions.finishPageDialog(true, ifStill: second)
        #expect(answers.dialogs == [false, true])
        #expect(questions.pageDialog == nil)
    }

    @Test("Answering a dialog that was already replaced leaves the current one showing")
    func staleAnswerIgnored() {
        let answers = Answers()
        var questions = WebSpaceQuestions()
        let first = answers.dialog(), second = answers.dialog()
        questions.present(first)
        questions.present(second)
        questions.finishPageDialog(true, ifStill: first)
        #expect(answers.dialogs == [false]) // `first` was answered once, when replaced
        #expect(questions.pageDialog === second)
    }

    @Test("A new file pick cancels the waiting one")
    func replacedPickCancelled() {
        let answers = Answers()
        var questions = WebSpaceQuestions()
        questions.present(answers.pick())
        questions.present(answers.pick())
        #expect(answers.picks.count == 1 && answers.picks[0] == nil)
        let file = URL(fileURLWithPath: "/tmp/a.txt")
        questions.finishFilePick([file])
        #expect(answers.picks.count == 2 && answers.picks[1] == [file])
    }

    @Test("Closing the popup answers its dialog and file pick, and drops its leave question")
    func popupClosed() {
        let answers = Answers()
        var questions = WebSpaceQuestions()
        questions.present(answers.dialog(popup: true))
        questions.present(answers.pick(popup: true))
        questions.requestLeave(URL(string: "https://example.com")!, reason: .otherWebsite, fromPopup: true)
        questions.popupClosed()
        #expect(answers.dialogs == [false])
        #expect(answers.picks.count == 1 && answers.picks[0] == nil)
        #expect(questions.pageDialog == nil && questions.filePick == nil && questions.leaveRequest == nil)
    }

    @Test("Closing the popup keeps the main page's questions")
    func popupClosedKeepsMain() {
        let answers = Answers()
        var questions = WebSpaceQuestions()
        let main = answers.dialog()
        questions.present(main)
        questions.requestLeave(URL(string: "https://example.com")!, reason: .otherWebsite, fromPopup: false)
        questions.popupClosed()
        #expect(answers.dialogs.isEmpty)
        #expect(questions.pageDialog === main)
        #expect(questions.leaveRequest != nil)
    }

    @Test("Closing the space answers everything")
    func cancelAll() {
        let answers = Answers()
        var questions = WebSpaceQuestions()
        questions.present(answers.dialog())
        questions.present(answers.pick())
        questions.requestLeave(URL(string: "https://example.com")!, reason: .otherWebsite, fromPopup: false)
        questions.cancelAll()
        #expect(answers.dialogs == [false])
        #expect(answers.picks.count == 1)
        #expect(questions.leaveRequest == nil)
    }

    @Test("While a leave question is showing, new requests cannot replace its address")
    func leaveQuestionNotSwapped() {
        var questions = WebSpaceQuestions()
        let shown = URL(string: "https://news.example.org/story")!
        questions.requestLeave(shown, reason: .otherWebsite, fromPopup: false)
        questions.requestLeave(URL(string: "https://evil.example/")!, reason: .otherWebsite, fromPopup: false)
        questions.requestLeave(URL(string: "mailto:a@example.com")!, reason: .otherApp, fromPopup: true)
        #expect(questions.leaveRequest?.url == shown)
        #expect(questions.leaveRequest?.reason == .otherWebsite)
        questions.leaveRequest = nil
        questions.requestLeave(URL(string: "https://evil.example/")!, reason: .otherWebsite, fromPopup: false)
        #expect(questions.leaveRequest?.url == URL(string: "https://evil.example/"))
    }

    @Test("While the popup is open, the page under it cannot ask to leave")
    func pageUnderPopupCannotAsk() {
        var questions = WebSpaceQuestions()
        questions.requestLeave(URL(string: "https://evil.example/")!, reason: .otherWebsite, fromPopup: false, popupIsOpen: true)
        #expect(questions.leaveRequest == nil)
        questions.requestLeave(URL(string: "https://example.com/")!, reason: .otherWebsite, fromPopup: true, popupIsOpen: true)
        #expect(questions.leaveRequest?.url == URL(string: "https://example.com/"))
    }

    @Test("A dialog from a frame with no host is titled “This page says”")
    func dialogTitle() {
        let answers = Answers()
        #expect(answers.dialog("x.com").title == "x.com says")
        #expect(answers.dialog("").title == "This page says")
    }
}
