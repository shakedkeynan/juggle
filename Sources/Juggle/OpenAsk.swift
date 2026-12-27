import Foundation

/// A prompt a Claude Code session is stopped at, that can be answered in Juggle: a question with its choices, or
/// a call that needs your permission. It comes from Claude Code's PermissionRequest hook, which waits for the
/// answer while the terminal shows the same prompt; whichever is answered first counts.
///
/// Unlike the row's live line it holds the whole call, uncut: nobody should approve what they can't read. It is
/// kept in memory only, for as long as the prompt is open: never saved, searched or logged.
struct OpenAsk: Identifiable {
    struct Choice: Equatable {
        let label: String
        let detail: String
    }

    struct Question: Equatable {
        let text: String
        let choices: [Choice]
        /// More than one choice may be picked.
        let several: Bool
    }

    enum Kind: Equatable {
        case questions([Question])
        /// The tool in words, and everything the call was given.
        case permission(tool: String, detail: String)
    }

    enum Answer: Equatable {
        case allow
        case deny
        /// The answer to each question, by the question's text.
        case answers([String: String])
    }

    let id = UUID()
    let sessionID: String
    let kind: Kind
    /// The call's input as Claude Code sent it: answers go back inside it.
    private let input: [String: Any]

    /// Nil for anything that is not a prompt to answer here. A plan to approve is one: the terminal offers ways
    /// to go on with it that Juggle can't, so it is left to the terminal.
    init?(hook body: Data) {
        guard let event = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              event["hook_event_name"] as? String == "PermissionRequest",
              let session = event["session_id"] as? String, !session.isEmpty,
              let tool = event["tool_name"] as? String, !tool.isEmpty, tool != "ExitPlanMode",
              let input = event["tool_input"] as? [String: Any] else { return nil }
        if tool == "AskUserQuestion" {
            guard let questions = Self.questions(in: input) else { return nil }
            kind = .questions(questions)
        } else {
            let name = LiveWording.mcp(tool).map { "\($0.server): \($0.tool)" } ?? LiveWording.toolWords(tool)
            kind = .permission(tool: name, detail: Self.detail(of: input))
        }
        sessionID = session
        self.input = input
    }

    /// Every question must be understood, or none is offered: a half-answered prompt would go on without the rest.
    private static func questions(in input: [String: Any]) -> [Question]? {
        guard let list = input["questions"] as? [[String: Any]], !list.isEmpty else { return nil }
        var found: [Question] = []
        for item in list {
            guard let text = item["question"] as? String, !text.isEmpty,
                  !found.contains(where: { $0.text == text }), // (answers are told apart by the question's text)
                  let options = item["options"] as? [[String: Any]] else { return nil }
            let choices = options.compactMap { option in
                (option["label"] as? String).map { Choice(label: $0, detail: option["description"] as? String ?? "") }
            }
            guard choices.count == options.count else { return nil }
            found.append(Question(text: text, choices: choices, several: item["multiSelect"] as? Bool ?? false))
        }
        return found
    }

    /// The call's input to read: a command as it is, then every other field under its name.
    static func detail(of input: [String: Any]) -> String {
        var parts: [String] = []
        if let command = input["command"] as? String { parts.append(visible(command)) }
        for key in input.keys.sorted() where !(key == "command" && input[key] is String) {
            guard let value = input[key], !(value is NSNull) else { continue }
            let text: String
            if let string = value as? String {
                text = string
            } else if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) {
                text = String(decoding: data, as: UTF8.self)
            } else {
                text = "\(value)"
            }
            let shown = visible(text)
            parts.append("\(LiveWording.words(key)): " + (shown.contains("\n") ? "\n" + shown : shown))
        }
        return parts.joined(separator: "\n")
    }

    /// Characters that would hide or reorder what is asked (control codes, text direction marks) are shown as
    /// their code, so what you read is what would run.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            let hides = c.properties.generalCategory == .control || c.properties.generalCategory == .format
            if hides, c != "\n", c != "\t", c != "\u{200D}" {
                out.append(contentsOf: "<U+\(String(c.value, radix: 16, uppercase: true))>".unicodeScalars)
            } else {
                out.append(c)
            }
        }
        return String(out)
    }

    /// What the hook prints for an answer. Nil when the answer doesn't fit the prompt.
    func output(for answer: Answer) -> Data? {
        let decision: [String: Any]
        switch (answer, kind) {
        case (.allow, .permission):
            decision = ["behavior": "allow"]
        case (.deny, _):
            decision = ["behavior": "deny", "message": "The user declined this from Juggle."]
        case let (.answers(answers), .questions(questions)):
            guard questions.allSatisfy({ answers[$0.text]?.isEmpty == false }) else { return nil }
            var updated = input
            updated["answers"] = answers
            decision = ["behavior": "allow", "updatedInput": updated]
        default:
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: [
            "hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision],
        ])
    }
}

extension SessionStore {
    // MARK: - Prompts answered here

    /// The prompt a session is stopped at, when it can be answered here.
    func openAsk(of id: String) -> OpenAsk? { openAsks.first { $0.sessionID == id } }

    /// A PermissionRequest hook that waits: its session needs you now, and the prompt can be answered here. What
    /// is not a prompt to answer here lets the hook go at once; the terminal has its own prompt.
    func hold(_ reply: HookServer.HeldReply, body: Data, headers: [String: String]) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard headers["x-entrypoint"] == "cli", headers["x-juggle-source"] == nil,
              let ask = OpenAsk(hook: body), let p = try? decoder.decode(HookPayload.self, from: body) else {
            reply.send()
            return
        }
        let now = Date()
        let live = self.ask(for: p, id: ask.sessionID, now: now)
        upsert(ask.sessionID, payload: p, headers: headers, now: now) { s in
            s.status = .waiting
            s.failed = false
            s.live = live
        }
        reply.onGone = { [weak self] in self?.forget(ask.id) }
        heldReplies[ask.id] = reply
        openAsks.append(ask)
    }

    /// Gives your answer to the session. False when it no longer waits for one (answered in its terminal, say).
    @discardableResult
    func answer(_ ask: OpenAsk, _ answer: OpenAsk.Answer) -> Bool {
        guard let output = ask.output(for: answer), let reply = heldReplies[ask.id] else { return false }
        reply.send(output)
        forget(ask.id)
        guard let i = sessions.firstIndex(where: { $0.id == ask.sessionID }) else { return true }
        // Another prompt of the same session (two subagents, say) still needs you.
        guard openAsk(of: ask.sessionID) == nil else { return true }
        var list = sessions
        list[i].status = .thinking
        list[i].unseen = false
        list[i].live = nil
        list[i].since = Date()
        list[i].lastUpdate = Date()
        sessions = sorted(list)
        return true
    }

    private func forget(_ id: UUID) {
        heldReplies[id] = nil
        openAsks.removeAll { $0.id == id }
    }

    /// The prompts of sessions that no longer wait: answered in the terminal, interrupted, or gone. Their hooks
    /// are let go without an answer.
    func dropSettledAsks() {
        let waiting = Set(sessions.lazy.filter { $0.status == .waiting }.map(\.id))
        for ask in openAsks where !waiting.contains(ask.sessionID) {
            heldReplies[ask.id]?.send()
            forget(ask.id)
        }
    }
}
