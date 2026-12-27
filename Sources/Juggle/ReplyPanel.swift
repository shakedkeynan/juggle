import AppKit
import Combine
import SwiftUI

/// The reply card's window: beside the widget, on every Space, with the keyboard while it is open. Like the list
/// it never activates Juggle, so the app you were in stays the one in front.
final class ReplyPanel {
    private let store: SessionStore
    private let panel: FloatingPanel
    private var model: ReplyModel?
    private var host: NSHostingView<AnyView>?
    private var watches: Set<AnyCancellable> = []
    /// Where the card hangs: its top corner nearest the widget.
    private var corner = NSPoint.zero
    private var onLeft = true
    private var visible = NSRect.zero

    init(store: SessionStore) {
        self.store = store
        panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // (the card draws its own)
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.allowsKey = true
        panel.appearance = NSAppearance(named: .darkAqua)
    }

    /// Opens the card for a session, its top at `corner` (its right one when it stands to the left of the widget).
    func open(_ session: Session, corner: NSPoint, onLeft: Bool, visible: NSRect) {
        let model = ReplyModel(session: session, ask: store.openAsk(of: session.id))
        self.model = model
        self.corner = corner
        self.onLeft = onLeft
        self.visible = visible
        let card = ReplyCard(model: model,
                             onAnswer: { [weak self] in self?.answer($0) },
                             onSend: { [weak self] in self?.send($0) },
                             onGo: { [weak self] in self?.go() },
                             onClose: { [weak self] in self?.close() })
        let host = NSHostingView(rootView: AnyView(card.padding(Metrics.shadowRoom)))
        host.sizingOptions = []
        self.host = host
        panel.contentView = host
        watches = []
        // (After the change has been drawn: the card's height is its content's.)
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.fit() }.store(in: &watches)
        store.$openAsks.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] in self?.asksChanged($0) }.store(in: &watches)
        fit()
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func close() {
        watches = []
        model = nil
        panel.orderOut(nil)
        panel.contentView = nil
        host = nil
    }

    private func fit() {
        guard let host else { return }
        host.layoutSubtreeIfNeeded()
        let room = Metrics.shadowRoom
        let size = host.fittingSize
        let card = NSSize(width: ReplyCard.width, height: size.height - 2 * room)
        let x = onLeft ? corner.x - card.width : corner.x
        let top = min(max(corner.y, visible.minY + Metrics.edge + card.height), visible.maxY - Metrics.edge)
        panel.setFrame(NSRect(x: (x - room).rounded(), y: (top - card.height - room).rounded(),
                              width: card.width + 2 * room, height: size.height.rounded(.up)), display: true)
    }

    /// The prompt on the card was answered somewhere else: there is nothing left to answer here.
    private func asksChanged(_ asks: [OpenAsk]) {
        guard let model, let ask = model.ask, model.phase == .writing, !asks.contains(where: { $0.id == ask.id }) else { return }
        end("Already answered.", good: true)
    }

    private func answer(_ answer: OpenAsk.Answer) {
        guard let model, let ask = model.ask, model.phase == .writing else { return }
        model.phase = .sending
        guard store.answer(ask, answer) else {
            end("It no longer waits for this answer.", good: false)
            return
        }
        // Another prompt of the same session comes next on the card.
        if store.openAsk(of: ask.sessionID) != nil {
            open(model.session, corner: corner, onLeft: onLeft, visible: visible)
            return
        }
        switch answer {
        case .allow: end("Allowed.", good: true)
        case .deny: end("Denied.", good: true)
        case .answers: end("Answer sent.", good: true)
        }
    }

    private func send(_ text: String) {
        guard let model else { return }
        model.phase = .sending
        store.send(text, to: model.session) { [weak self] outcome in
            guard let self, self.model === model else { return }
            switch outcome {
            case .sent: self.end("Message sent.", good: true)
            case .reworded: self.end("Sent, but the words may have changed on the way. Check the session.", good: false)
            case let .failed(why): self.end(why, good: false)
            }
        }
    }

    /// Says how it ended; when it ended well, the card goes by itself.
    private func end(_ words: String, good: Bool) {
        guard let model else { return }
        model.phase = .ended(words, good: good)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        guard good else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if let self, self.model === model { self.close() }
        }
    }

    private func go() {
        guard let session = model?.session else { return }
        close()
        store.jump(to: session)
    }
}

extension PanelController {
    /// A click on a session: one stopped at a prompt that can be answered here opens the reply card; any other is
    /// gone to.
    func openSession(_ session: Session) {
        if store.openAsk(of: session.id) != nil { reply(to: session) } else { store.jump(to: session) }
    }

    /// Opens the reply card beside the widget: at the height of the pointer when it is on the widget (it is on the
    /// session's row), else at the widget's top.
    func reply(to session: Session) {
        guard let screen = widgetScreen else { return }
        let beside = expanded ? listRect : circleRect
        let onLeft = beside.midX > screen.visibleFrame.midX
        let mouse = NSEvent.mouseLocation
        let level = mouse.y >= beside.minY && mouse.y <= beside.maxY ? mouse.y + Metrics.row / 2 : beside.maxY
        let corner = NSPoint(x: onLeft ? beside.minX - Metrics.gap : beside.maxX + Metrics.gap, y: level)
        replies.open(session, corner: corner, onLeft: onLeft, visible: screen.visibleFrame)
    }
}
