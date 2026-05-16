import XCTest
@testable import TmuxMobile

final class SSHTmuxClientTests: XCTestCase {
    func testParseSessionsLine() throws {
        let raw = "$0|main|1|3\n$2|build|0|1\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed, [
            TmuxSession(id: 0, name: "main", attached: true, windows: 3),
            TmuxSession(id: 2, name: "build", attached: false, windows: 1),
        ])
    }

    func testParseSessionsIgnoresBlankAndMalformed() throws {
        let raw = "\n$1|only-three-fields|0\n$3|good|1|2\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed, [
            TmuxSession(id: 3, name: "good", attached: true, windows: 2),
        ])
    }

    func testParseSessionsHandlesDashesInName() throws {
        let raw = "$10|my-session-with-dashes|1|5\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed.first?.name, "my-session-with-dashes")
        XCTAssertEqual(parsed.first?.windows, 5)
    }

    func testParseSessionsHandlesCRLFLineEndings() throws {
        // SSH exec channels commonly emit \r\n line endings; the parser must
        // strip them before converting the trailing field to Int.
        let raw = "$0|main|1|3\r\n$2|build|0|1\r\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed, [
            TmuxSession(id: 0, name: "main", attached: true, windows: 3),
            TmuxSession(id: 2, name: "build", attached: false, windows: 1),
        ])
    }

    func testPathPrefix() {
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("/opt/homebrew/bin"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("/usr/local/bin"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.hasSuffix(" "))
    }
}
