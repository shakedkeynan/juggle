import AppKit
import SwiftUI

/// What the reply card is for, and what you have put in it so far.
final class ReplyModel: ObservableObject {
    enum Phase: Equatable {
        case writing, sending
        /// Over: what happened, and whether it went well.
        case ended(String, good: Bool)
    }

    @Published var session: Session
    /// The prompt being answered; nil: the card sends a message.
    @Published var ask: OpenAsk?
    /// The choices picked, by question.
    @Published var picked: [Int: Set<Int>] = [:]
    /// Your own words for a question (in place of its choices, or beside them where several may be picked).
    @Published var own: [Int: String] = [:]
    @Published var message = ""
    @Published var phase = Phase.writing

    init(session: Session, ask: OpenAsk?) {
        self.session = session
        self.ask = ask
    }

    func pick(_ choice: Int, of question: Int, several: Bool) {
        var now = picked[question] ?? []
        if several {
            if now.remove(choice) == nil { now.insert(choice) }
        } else {
            now = [choice]
            own[question] = nil
        }
        picked[question] = now
    }

    func write(_ text: String, for question: Int, several: Bool) {
        own[question] = text
        if !several, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { picked[question] = nil }
    }

    /// The answers in Claude Code's own form (by question; several choices joined by commas). Nil until every
    /// question has one.
    func answers(to questions: [OpenAsk.Question]) -> [String: String]? {
        var all: [String: String] = [:]
        for (i, question) in questions.enumerated() {
            var parts = (picked[i] ?? []).sorted().filter { question.choices.indices.contains($0) }.map { question.choices[$0].label }
            let words = (own[i] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { parts.append(words) }
            guard !parts.isEmpty else { return nil }
            all[question.text] = parts.joined(separator: ", ")
        }
        return all
    }
}

/// The card beside the widget where you answer a session: its open question with the choices as buttons, the call
/// it wants to make with Allow and Deny, or a box for a message.
struct ReplyCard: View {
    @ObservedObject var model: ReplyModel
    var onAnswer: (OpenAsk.Answer) -> Void
    var onSend: (String) -> Void
    var onGo: () -> Void
    var onClose: () -> Void

    static let width: CGFloat = 360
    private static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if case let .ended(words, good) = model.phase {
                Label(words, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(good ? Theme.chipText : Ink.working.colour)
                    .fixedSize(horizontal: false, vertical: true)
                if !good { HStack { Spacer(); CardButton(title: "Go to Session", action: onGo) } }
            } else {
                switch model.ask?.kind {
                case let .questions(questions)?: QuestionsForm(model: model, questions: questions, onAnswer: onAnswer, onGo: onGo)
                case let .permission(tool, detail)?: permission(tool, detail)
                case nil: messageForm
                }
            }
        }
        .padding(Metrics.margin)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(Surface(shape: Self.shape, shadow: (0.34, 12, 6)))
        .disabled(model.phase == .sending)
        .onExitCommand(perform: onClose)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answer \(model.session.shownTitle)")
    }

    private var header: some View {
        HStack(spacing: Metrics.symbolGap) {
            StatusDot(status: model.session.status, size: Metrics.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.session.shownTitle).font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                Text([model.session.originLabel, model.session.project].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11)).ink(.quiet)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).ink(.quiet)
                    .frame(width: 24, height: 24).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
        }
    }

    @ViewBuilder private func permission(_ tool: String, _ detail: String) -> some View {
        Text("Allow \(tool)?").font(.system(size: 13, weight: .semibold)).ink(.ask).fixedSize(horizontal: false, vertical: true)
        WholeText(text: detail)
        HStack(spacing: 8) {
            CardButton(title: "Go to Session", quiet: true, action: onGo)
            Spacer(minLength: 0)
            CardButton(title: "Deny") { onAnswer(.deny) }
            CardButton(title: "Allow Once", main: true) { onAnswer(.allow) }
        }
    }

    @ViewBuilder private var messageForm: some View {
        if model.session.status == .waiting {
            Text("It is waiting at a prompt in its own window. Your message is read after that.")
                .font(.system(size: 11)).ink(.quiet).fixedSize(horizontal: false, vertical: true)
        }
        CardField(prompt: "Message this session", text: $model.message, lines: 2...8, focused: true, onSubmit: send)
        HStack(spacing: 8) {
            CardButton(title: "Go to Session", quiet: true, action: onGo)
            Spacer(minLength: 0)
            CardButton(title: model.phase == .sending ? "Sending\u{2026}" : "Send", main: true, action: send)
                .disabled(model.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func send() {
        let text = model.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, model.phase == .writing { onSend(text) }
    }
}

/// The questions of one prompt, each with its choices. One question with one choice to make is answered by the
/// click on it; anything more is sent with a button.
private struct QuestionsForm: View {
    @ObservedObject var model: ReplyModel
    let questions: [OpenAsk.Question]
    let onAnswer: (OpenAsk.Answer) -> Void
    let onGo: () -> Void

    var body: some View {
        // (Many choices scroll; the buttons under them stay in sight.)
        let rows = questions.reduce(0) { $0 + $1.choices.count + 2 }
        if rows > 9 { ScrollView { list }.frame(height: 380) } else { list }
        HStack(spacing: 8) {
            CardButton(title: "Go to Session", quiet: true, action: onGo)
            Spacer(minLength: 0)
            CardButton(title: "Send Answer", main: true, action: submit).disabled(model.answers(to: questions) == nil)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(questions.indices, id: \.self) { i in question(i) }
        }
    }

    @ViewBuilder private func question(_ i: Int) -> some View {
        let q = questions[i]
        VStack(alignment: .leading, spacing: 6) {
            Text(q.text).font(.system(size: 13, weight: .semibold)).ink(.ask).fixedSize(horizontal: false, vertical: true)
            if q.several { Text("Pick any that apply").font(.system(size: 11)).ink(.quiet) }
            ForEach(q.choices.indices, id: \.self) { c in
                ChoiceRow(choice: q.choices[c], picked: model.picked[i]?.contains(c) == true, several: q.several) {
                    model.pick(c, of: i, several: q.several)
                    if questions.count == 1, !q.several { submit() }
                }
            }
            CardField(prompt: q.several ? "Add something else" : "Or type your own answer",
                      text: Binding(get: { model.own[i] ?? "" }, set: { model.write($0, for: i, several: q.several) }),
                      lines: 1...4, onSubmit: submit)
        }
    }

    private func submit() {
        if let answers = model.answers(to: questions) { onAnswer(.answers(answers)) }
    }
}

private struct ChoiceRow: View {
    let choice: OpenAsk.Choice
    let picked: Bool
    let several: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: several ? (picked ? "checkmark.square.fill" : "square") : (picked ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 12)).foregroundColor(picked ? .white : Ink.quiet.colour)
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.label).font(.system(size: 12, weight: .semibold)).foregroundColor(.white)
                    if !choice.detail.isEmpty { Text(choice.detail).font(.system(size: 11)).ink(.quiet) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(picked ? Theme.violet.opacity(0.35) : hovering ? Theme.violet.opacity(0.20) : Theme.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointer(.pointingHand)
        .accessibilityLabel(choice.detail.isEmpty ? choice.label : "\(choice.label), \(choice.detail)")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// A text shown whole: as tall as it is, or scrolling when it is long.
private struct WholeText: View {
    let text: String

    var body: some View {
        let long = text.count > 420 || text.filter { $0 == "\n" }.count > 8
        Group {
            if long { ScrollView { words }.frame(height: 190) } else { words }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
    }

    private var words: some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(Theme.chipText)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
    }
}

private struct CardField: View {
    let prompt: String
    @Binding var text: String
    let lines: ClosedRange<Int>
    var focused = false
    let onSubmit: () -> Void
    @FocusState private var focus: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundColor(Ink.quiet.colour), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundColor(.white)
            .lineLimit(lines)
            .focused($focus)
            .onSubmit(onSubmit)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.raised))
            .accessibilityLabel(prompt)
            .onAppear { if focused { DispatchQueue.main.async { focus = true } } }
    }
}

private struct CardButton: View {
    let title: String
    var main = false
    /// Only its words.
    var quiet = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(quiet ? Ink.quiet.colour : .white)
                .padding(.horizontal, quiet ? 4 : 12)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(main ? Theme.violetFill : Theme.raised).opacity(quiet ? 0 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .pointer(.pointingHand)
    }
}
