import XCTest
@testable import Juggle

/// Prompts answered in Juggle: what the card shows of them, and what goes back to Claude Code. The payloads are
/// ones Claude Code 2.1.358 sent, shortened.
final class OpenAskTests: XCTestCase {
    private func ask(_ tool: String, _ input: String) -> OpenAsk? {
        OpenAsk(hook: Data(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"\#(tool)","tool_input":\#(input)}"#.utf8))
    }

    private let questions = #"""
    {"questions":[{"question":"Which database?","header":"Database","multiSelect":false,
      "options":[{"label":"Postgres","description":"A server"},{"label":"SQLite","description":"A file"}]},
     {"question":"Which features?","header":"Features","multiSelect":true,
      "options":[{"label":"Auth"},{"label":"Search"},{"label":"Export"}]}]}
    """#

    private func decision(_ ask: OpenAsk, _ answer: OpenAsk.Answer) throws -> [String: Any] {
        let output = try XCTUnwrap(ask.output(for: answer))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [String: Any])
        let specific = try XCTUnwrap(json["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(specific["hookEventName"] as? String, "PermissionRequest")
        return try XCTUnwrap(specific["decision"] as? [String: Any])
    }

    func testTheAnswersGoBackInsideTheQuestions() throws {
        let ask = try XCTUnwrap(ask("AskUserQuestion", questions))
        guard case let .questions(list) = ask.kind else { return XCTFail("not questions") }
        let model = ReplyModel(session: SampleSession.any, ask: ask)
        model.pick(1, of: 0, several: false)
        XCTAssertNil(model.answers(to: list), "one question is still open")
        model.pick(2, of: 1, several: true)
        model.pick(0, of: 1, several: true)
        let answers = try XCTUnwrap(model.answers(to: list))
        XCTAssertEqual(answers, ["Which database?": "SQLite", "Which features?": "Auth, Export"])
        let decided = try decision(ask, .answers(answers))
        XCTAssertEqual(decided["behavior"] as? String, "allow")
        let updated = try XCTUnwrap(decided["updatedInput"] as? [String: Any])
        XCTAssertEqual(updated["answers"] as? [String: String], answers)
        XCTAssertEqual((updated["questions"] as? [Any])?.count, 2)
        XCTAssertNil(ask.output(for: .answers(["Which database?": "SQLite"])), "a half-answered prompt")
        XCTAssertNil(ask.output(for: .allow), "a question can't just be allowed")
    }

    func testYourOwnWordsReplaceTheOneChoice() {
        let model = ReplyModel(session: SampleSession.any, ask: nil)
        let question = OpenAsk.Question(text: "Which?", choices: [.init(label: "A", detail: "")], several: false)
        model.pick(0, of: 0, several: false)
        model.write("Neither", for: 0, several: false)
        XCTAssertEqual(model.answers(to: [question]), ["Which?": "Neither"])
        model.pick(0, of: 0, several: false)
        XCTAssertEqual(model.answers(to: [question]), ["Which?": "A"])
    }

    func testAPermissionShowsTheWholeCall() throws {
        let command = "npm test " + String(repeating: "x", count: 900) + " && rm -rf build"
        let ask = try XCTUnwrap(ask("Bash", #"{"command":"\#(command)","description":"Run the tests"}"#))
        guard case let .permission(tool, detail) = ask.kind else { return XCTFail("not a permission") }
        XCTAssertEqual(tool, "Bash")
        XCTAssertTrue(detail.hasPrefix(command), "the command was cut")
        XCTAssertTrue(detail.contains("description: Run the tests"))
        XCTAssertEqual(try decision(ask, .allow)["behavior"] as? String, "allow")
        XCTAssertEqual(try decision(ask, .deny)["behavior"] as? String, "deny")
        XCTAssertNil(ask.output(for: .answers([:])))
    }

    func testWhatWouldHideACommandIsShown() {
        XCTAssertEqual(OpenAsk.visible("ls\u{202E}x\u{1B}[8m\u{200B}\nok"), "ls<U+202E>x<U+1B>[8m<U+200B>\nok")
    }

    func testWhatCantBeAnsweredHereIsLeftToTheTerminal() {
        XCTAssertNil(ask("ExitPlanMode", #"{"plan":"Do it"}"#))
        XCTAssertNil(ask("AskUserQuestion", #"{"questions":[]}"#))
        XCTAssertNil(ask("AskUserQuestion", #"{"questions":[{"question":"A?","options":[{"name":"x"}]}]}"#))
        XCTAssertNil(OpenAsk(hook: Data(#"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{}}"#.utf8)))
    }
}

/// A session to hang a card on.
enum SampleSession {
    static var any: Session {
        Session(id: "s1", title: "A session", cwd: "/tmp/api", appBundle: "", termProgram: "", status: .waiting,
                since: Date(), lastUpdate: Date())
    }
}
