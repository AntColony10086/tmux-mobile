import XCTest
@testable import TmuxMobile

final class ModelTests: XCTestCase {

    func testGetResponseDecoding() throws {
        let json = """
        {
            "version": 1,
            "scanned_at": "2026-05-16T10:00:00Z",
            "sessions": [
                {
                    "id": 0,
                    "name": "main",
                    "attached": true,
                    "windows": 3,
                    "status": "outputting",
                    "last_change_at": "2026-05-16T09:59:50Z",
                    "preview": ["line1", "line2", "line3"],
                    "log_file": "s0.log",
                    "log_total_lines": 1247,
                    "log_size_bytes": 89123
                },
                {
                    "id": 5,
                    "name": "build",
                    "attached": false,
                    "windows": 1,
                    "status": "idle",
                    "last_change_at": null,
                    "preview": [],
                    "log_file": null,
                    "log_total_lines": 0,
                    "log_size_bytes": null
                }
            ]
        }
        """
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(GetResponse.self, from: data)
        XCTAssertEqual(response.version, 1)
        XCTAssertEqual(response.sessions.count, 2)
        XCTAssertEqual(response.sessions[0].id, 0)
        XCTAssertEqual(response.sessions[0].name, "main")
        XCTAssertTrue(response.sessions[0].attached)
        XCTAssertEqual(response.sessions[0].status, .outputting)
        XCTAssertEqual(response.sessions[0].preview, ["line1", "line2", "line3"])
        XCTAssertEqual(response.sessions[0].logTotalLines, 1247)
        XCTAssertEqual(response.sessions[1].status, .idle)
        XCTAssertEqual(response.sessions[1].logTotalLines, 0)
        XCTAssertNil(response.sessions[1].logSizeBytes)
    }

    func testHistoryResponseDecoding() throws {
        let json = """
        {"lines":["new line"],"total":1248,"truncated":false}
        """
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(HistoryResponse.self, from: data)
        XCTAssertEqual(response.lines, ["new line"])
        XCTAssertEqual(response.total, 1248)
        XCTAssertFalse(response.truncated)
    }

    func testHistoryResponseDecodingTruncated() throws {
        let json = """
        {"lines":["a","b","c"],"total":3,"truncated":true}
        """
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(HistoryResponse.self, from: data)
        XCTAssertTrue(response.truncated)
        XCTAssertEqual(response.lines.count, 3)
    }

    func testSendResponseDecoding() throws {
        let okJSON = #"{"ok": true}"#.data(using: .utf8)!
        let ok = try JSONDecoder().decode(SendResponse.self, from: okJSON)
        XCTAssertTrue(ok.ok)
        XCTAssertNil(ok.error)

        let errJSON = #"{"ok": false, "error": "session not found"}"#.data(using: .utf8)!
        let err = try JSONDecoder().decode(SendResponse.self, from: errJSON)
        XCTAssertFalse(err.ok)
        XCTAssertEqual(err.error, "session not found")
    }

    func testStatusUnknownFallback() throws {
        // Decoder should not throw for unrecognised statuses.
        let json = """
        {
            "version": 1,
            "scanned_at": null,
            "sessions": [
                {"id":0,"name":"x","attached":false,"windows":1,"status":"weird","preview":[],"log_total_lines":0}
            ]
        }
        """.data(using: .utf8)!
        let response = try JSONDecoder().decode(GetResponse.self, from: json)
        XCTAssertEqual(response.sessions[0].status, .unknown)
    }

    func testShellSingleQuoteSimple() {
        XCTAssertEqual(shellSingleQuote("yes"), "'yes'")
    }

    func testShellSingleQuoteWithSpaces() {
        XCTAssertEqual(shellSingleQuote("hello world"), "'hello world'")
    }

    func testShellSingleQuoteWithSingleQuote() {
        // `don't` -> `'don'\''t'`
        XCTAssertEqual(shellSingleQuote("don't"), "'don'\\''t'")
    }

    func testShellSingleQuoteWithMultipleSingleQuotes() {
        // `it's a 'test'` ->  'it'\''s a '\''test'\'''
        XCTAssertEqual(shellSingleQuote("it's a 'test'"), "'it'\\''s a '\\''test'\\'''")
    }

    func testShellSingleQuoteWithDangerousCharacters() {
        let dangerous = "$(rm -rf /); echo `id`; \"hello\""
        let quoted = shellSingleQuote(dangerous)
        // Must begin and end with a single quote, must contain no unescaped backticks/dollar-substitutions.
        XCTAssertTrue(quoted.hasPrefix("'"))
        XCTAssertTrue(quoted.hasSuffix("'"))
        // The original content (minus quote handling) must round-trip when interpreted by sh.
        // We can't actually exec sh here, but we can assert the only special chars in the outer
        // string are single quotes used as quote-toggles.
        XCTAssertFalse(quoted.contains("''"))  // never two unescaped quotes back-to-back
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
}
