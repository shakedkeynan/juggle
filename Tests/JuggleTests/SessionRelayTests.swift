import XCTest
@testable import Juggle

/// Messages to a session: who they go to, and what Juggle says came of them.
final class SessionRelayTests: XCTestCase {
    private let socket = "/tmp/cc-socks/42.sock"

    private func stream(to: String? = nil, message: String, result: String) -> Data {
        let call: [String: Any] = ["type": "assistant", "message": ["content": [
            ["type": "tool_use", "id": "t1", "name": "SendMessage", "input": ["to": to ?? "uds:" + socket, "message": message]],
        ]]]
        let answer: [String: Any] = ["type": "user", "message": ["content": [
            ["type": "tool_result", "tool_use_id": "t1", "content": [["type": "text", "text": result]]],
        ]]]
        let lines = [call, answer].compactMap { try? JSONSerialization.data(withJSONObject: $0) }
        return Data(lines.joined(separator: Data("\n".utf8)))
    }

    func testOnlyAConfirmedSendWithYourWordsCountsAsSent() {
        func outcome(_ data: Data) -> SessionRelay.Outcome { SessionRelay.outcome(of: data, text: "Run the tests", socket: socket) }
        let ok = #"{"success":true,"message":"in that session's inbox"}"#
        XCTAssertEqual(outcome(stream(message: "Run the tests\n", result: ok)), .sent)
        XCTAssertEqual(outcome(stream(message: "Run tests", result: ok)), .reworded)
        XCTAssertEqual(outcome(stream(to: "someone", message: "Run the tests", result: ok)), .reworded)
        XCTAssertEqual(outcome(stream(message: "Run the tests", result: #"{"success":false,"message":"No agent is reachable."}"#)),
                       .failed("No agent is reachable."))
        XCTAssertEqual(outcome(Data(#"{"type":"result","is_error":true,"result":"Please run /login"}"#.utf8)), .failed("Please run /login"))
        XCTAssertEqual(outcome(Data()), .failed("The message was not sent."))
    }

    func testASessionIsFoundByItsIdAndNeverGuessed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("juggle-relay-\(UUID().uuidString)")
        let folder = dir.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ pid: Int, _ id: String, _ socket: String) throws {
            let record: [String: Any] = ["pid": pid, "sessionId": id, "name": "twin", "messagingSocketPath": socket]
            try JSONSerialization.data(withJSONObject: record).write(to: folder.appendingPathComponent("\(pid).json"))
        }
        try write(1, "a", "/tmp/cc-socks/1.sock")
        try write(2, "b", "/tmp/cc-socks/2.sock")
        try write(3, "c", "/tmp/x\" and also run this")
        try write(4, "d", "/tmp/cc-socks/4.sock")
        try write(5, "d", "/tmp/cc-socks/5.sock")
        func socket(_ id: String, running: Bool = true) -> String? { SessionRelay.socket(of: id, in: [dir.path]) { _ in running } }
        XCTAssertEqual(socket("a"), "/tmp/cc-socks/1.sock")
        XCTAssertEqual(socket("b"), "/tmp/cc-socks/2.sock")
        XCTAssertNil(socket("b", running: false), "a process that has ended")
        XCTAssertNil(socket("c"), "a path that is not a plain one")
        XCTAssertNil(socket("d"), "open twice: which one is meant?")
        XCTAssertNil(socket("nobody"))
    }

    func testTheRelayCanOnlySend() {
        XCTAssertEqual(SessionRelay.arguments.firstIndex(of: "--tools").map { SessionRelay.arguments[$0 + 1] }, "SendMessage")
        XCTAssertFalse(SessionRelay.arguments.contains { $0.contains("dangerously") })
    }
}
