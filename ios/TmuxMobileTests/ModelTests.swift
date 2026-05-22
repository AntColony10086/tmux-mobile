import XCTest
@testable import TmuxMobile

final class ModelTests: XCTestCase {

    func testTmuxSessionDecodingMinimal() throws {
        let json = """
        {"id":2,"name":"work","attached":true,"windows":3}
        """
        let data = json.data(using: .utf8)!
        let s = try JSONDecoder().decode(TmuxSession.self, from: data)
        XCTAssertEqual(s.id, 2)
        XCTAssertEqual(s.name, "work")
        XCTAssertTrue(s.attached)
        XCTAssertEqual(s.windows, 3)
    }

    func testTmuxSessionsArrayRoundtrip() throws {
        let original = [
            TmuxSession(id: 0, name: "a", attached: false, windows: 1),
            TmuxSession(id: 5, name: "b", attached: true, windows: 2),
        ]
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode([TmuxSession].self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testShellSingleQuoteSimple() {
        XCTAssertEqual(shellSingleQuote("yes"), "'yes'")
    }

    func testShellSingleQuoteWithSpaces() {
        XCTAssertEqual(shellSingleQuote("hello world"), "'hello world'")
    }

    func testShellSingleQuoteWithSingleQuote() {
        XCTAssertEqual(shellSingleQuote("don't"), "'don'\\''t'")
    }

    func testShellSingleQuoteWithMultipleSingleQuotes() {
        XCTAssertEqual(
            shellSingleQuote("it's a 'test'"),
            "'it'\\''s a '\\''test'\\'''"
        )
    }

    func testShellSingleQuoteWithDangerousCharacters() {
        let dangerous = "$(rm -rf /); echo `id`; \"hello\""
        let quoted = shellSingleQuote(dangerous)
        XCTAssertTrue(quoted.hasPrefix("'"))
        XCTAssertTrue(quoted.hasSuffix("'"))
        XCTAssertFalse(quoted.contains("''"))
    }

    func testConnectionConfigUsable() {
        var c = ConnectionConfig.defaults
        XCTAssertFalse(c.isUsable)
        c.host = "example.com"
        XCTAssertFalse(c.isUsable)
        c.username = "ant"
        XCTAssertTrue(c.isUsable)
        c.port = 0
        XCTAssertFalse(c.isUsable)
        c.port = 70_000
        XCTAssertFalse(c.isUsable)
    }

    func testConnectionConfigDecodeIgnoresUnknownFields() throws {
        // Older saved configs may still have `inputBarMode` in their JSON.
        // JSONDecoder ignores unknown keys by default — verify a known good
        // config still loads cleanly with that legacy field present.
        let json = """
        {"host":"x","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "inputBarMode":{"kind":"docked"}}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        XCTAssertEqual(decoded.host, "x")
        XCTAssertEqual(decoded.port, 22)
    }

    // MARK: - TerminalMode

    func testTerminalModeTmuxAttachEqualityBySessionId() {
        XCTAssertEqual(TerminalMode.tmuxAttach(sessionId: 3), TerminalMode.tmuxAttach(sessionId: 3))
        XCTAssertNotEqual(TerminalMode.tmuxAttach(sessionId: 3), TerminalMode.tmuxAttach(sessionId: 4))
    }

    func testTerminalModeDirectShellEqualityByCwd() {
        XCTAssertEqual(TerminalMode.directShell(initialCwd: nil), TerminalMode.directShell(initialCwd: nil))
        XCTAssertEqual(TerminalMode.directShell(initialCwd: "/tmp"), TerminalMode.directShell(initialCwd: "/tmp"))
        XCTAssertNotEqual(TerminalMode.directShell(initialCwd: nil), TerminalMode.directShell(initialCwd: "/tmp"))
    }

    func testTerminalModeTmuxAndDirectAreNeverEqual() {
        XCTAssertNotEqual(TerminalMode.tmuxAttach(sessionId: 0), TerminalMode.directShell(initialCwd: nil))
    }

    func testDefaultInputBarKeysIncludesEnter() {
        let defaults = ConnectionConfig.defaultInputBarKeys
        let enterKey = defaults.first(where: { $0.label == "Enter" })
        XCTAssertNotNil(enterKey, "Enter should be in default special keys")
        XCTAssertEqual(enterKey?.bytes, [0x0D], "Enter byte should be 0x0D (CR)")
    }

    func testConnectionConfigDecoderHandlesMissingGridFields() throws {
        let json = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[]}
        """
        let data = json.data(using: .utf8)!
        let config = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        // 0 = auto (resolved at render time by SessionGridView to 2 on
        // iPhone / 4 on iPad). Existing UserDefaults without the field
        // fall back to this default.
        XCTAssertEqual(config.gridColumns, 0)
        XCTAssertEqual(config.cardOrder, [])
    }
}
