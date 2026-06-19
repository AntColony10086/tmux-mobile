import XCTest
import UIKit
@testable import TmuxMobile

final class ModelTests: XCTestCase {

    // MARK: - shellSingleQuote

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

    // MARK: - TerminalMode

    func testTerminalModeDirectShellEqualityByCwd() {
        XCTAssertEqual(TerminalMode.directShell(initialCwd: nil), TerminalMode.directShell(initialCwd: nil))
        XCTAssertEqual(TerminalMode.directShell(initialCwd: "/tmp"), TerminalMode.directShell(initialCwd: "/tmp"))
        XCTAssertNotEqual(TerminalMode.directShell(initialCwd: nil), TerminalMode.directShell(initialCwd: "/tmp"))
    }

    // MARK: - WarmKey

    func testDirectKeyEqualityByUuid() {
        let id = UUID()
        XCTAssertEqual(WarmKey.direct(id), WarmKey.direct(id))
        XCTAssertNotEqual(WarmKey.direct(UUID()), WarmKey.direct(UUID()))
    }

    func testBrowserKeyEqualityByUuid() {
        let id = UUID()
        XCTAssertEqual(WarmKey.browser(id), WarmKey.browser(id))
        XCTAssertNotEqual(WarmKey.browser(UUID()), WarmKey.browser(UUID()))
    }

    func testDirectAndBrowserNeverEqual() {
        XCTAssertNotEqual(WarmKey.direct(UUID()), WarmKey.browser(UUID()))
    }

    func testWarmKeyEncodedStringRoundtrip() {
        let directId = UUID()
        let directKey = WarmKey.direct(directId)
        XCTAssertEqual(WarmKey.fromEncodedString(directKey.encodedString), directKey)

        let browserId = UUID()
        let browserKey = WarmKey.browser(browserId)
        XCTAssertEqual(WarmKey.fromEncodedString(browserKey.encodedString), browserKey)

        XCTAssertNil(WarmKey.fromEncodedString("tmux:5"))
        XCTAssertNil(WarmKey.fromEncodedString("garbage"))
    }

    // MARK: - SSHHost

    func testSSHHostKeychainAccount() {
        let host = SSHHost(label: "Test", host: "example.com", port: 22, username: "ant")
        XCTAssertEqual(host.keychainAccount, "ant@example.com:22")
    }

    func testSSHHostValidity() {
        var host = SSHHost(label: "Test", host: "", port: 22, username: "ant")
        XCTAssertFalse(host.isValid)
        host.host = "example.com"
        XCTAssertTrue(host.isValid)
        host.port = 0
        XCTAssertFalse(host.isValid)
        host.port = 70000
        XCTAssertFalse(host.isValid)
    }

    // MARK: - ConnectionConfig

    func testConnectionConfigDefaults() {
        let c = ConnectionConfig.defaults
        XCTAssertEqual(c.savedHosts, [])
        XCTAssertEqual(c.historyTail, 2000)
        XCTAssertEqual(c.terminalFontSize, 13)
        XCTAssertEqual(c.maxWarmSessions, 5)
        XCTAssertEqual(c.autoScrollToBottom, false)
    }

    func testConnectionConfigTerminalFontSizeClamped() {
        let c = ConnectionConfig(
            savedHosts: [], historyTail: 2000, autoScrollToBottom: false,
            maxWarmSessions: 3, terminalFontSize: 5, inputBarKeys: [],
            recentBrowserPaths: [], keychainAccounts: []
        )
        XCTAssertEqual(c.terminalFontSize, 8) // clamped to min

        let c2 = ConnectionConfig(
            savedHosts: [], historyTail: 2000, autoScrollToBottom: false,
            maxWarmSessions: 3, terminalFontSize: 30, inputBarKeys: [],
            recentBrowserPaths: [], keychainAccounts: []
        )
        XCTAssertEqual(c2.terminalFontSize, 24) // clamped to max
    }

    func testDefaultInputBarKeysIncludesEnter() {
        let defaults = ConnectionConfig.defaultInputBarKeys
        let enterKey = defaults.first(where: { $0.label == "Enter" })
        XCTAssertNotNil(enterKey)
        XCTAssertEqual(enterKey?.bytes, [0x0D])
    }

    func testContentChromePolicyShowsBottomBarOnHostsAndTerminalPages() {
        XCTAssertTrue(ContentChromePolicy.showsBottomConnectionBar(on: .hosts))
        XCTAssertTrue(ContentChromePolicy.showsBottomConnectionBar(on: .terminal))
    }

    func testAppRequiresFullScreenOnIPad() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIRequiresFullScreen") as? Bool, true)
    }

    func testIPadFullScreenDeclaresAllInterfaceOrientations() {
        let orientations = Set(Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations") as? [String] ?? [])

        XCTAssertTrue(orientations.contains("UIInterfaceOrientationPortrait"))
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationPortraitUpsideDown"))
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationLandscapeLeft"))
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationLandscapeRight"))
    }

    func testTerminalHostViewSizingFillsSwiftUIProposal() {
        let size = TerminalHostViewSizing.resolvedSize(
            proposedWidth: 1024,
            proposedHeight: 768,
            fallback: CGSize(width: 320, height: 480)
        )

        XCTAssertEqual(size, CGSize(width: 1024, height: 768))
    }

    func testTerminalHostViewSizingFallsBackForInvalidProposal() {
        let size = TerminalHostViewSizing.resolvedSize(
            proposedWidth: nil,
            proposedHeight: 0,
            fallback: CGSize(width: 390, height: 844)
        )

        XCTAssertEqual(size, CGSize(width: 390, height: 844))
    }

    func testTerminalHostViewUpdatePolicyDoesNotForceLayoutDuringOrdinarySwiftUIUpdates() {
        XCTAssertFalse(TerminalHostViewUpdatePolicy.forcesLayoutDuringSwiftUIUpdate)
    }

    func testTerminalTextInputUsesOverlayInsteadOfModalSheet() {
        XCTAssertEqual(TerminalTextInputPresentationPolicy.preferredStyle, .overlay)
    }

    func testTerminalTextInputOverlayLiftsOnlyWhenPresented() {
        XCTAssertEqual(
            TerminalTextInputOverlayLayout.lift(
                keyboardHeight: 320,
                viewportHeight: 768,
                composerHeight: 160,
                isPresented: true
            ),
            320
        )
        XCTAssertEqual(
            TerminalTextInputOverlayLayout.lift(
                keyboardHeight: 320,
                viewportHeight: 768,
                composerHeight: 160,
                isPresented: false
            ),
            0
        )
        XCTAssertEqual(
            TerminalTextInputOverlayLayout.lift(
                keyboardHeight: -20,
                viewportHeight: 768,
                composerHeight: 160,
                isPresented: true
            ),
            0
        )
    }

    func testTerminalTextInputOverlayLiftKeepsComposerVisibleWhenKeyboardFrameIsLarge() {
        XCTAssertEqual(
            TerminalTextInputOverlayLayout.lift(
                keyboardHeight: 720,
                viewportHeight: 768,
                composerHeight: 160,
                bottomMargin: 10,
                topMargin: 12,
                isPresented: true
            ),
            586
        )
    }

    func testTerminalViewportSizingKeepsStableSizeWhileKeyboardVisible() {
        let stable = CGSize(width: 1024, height: 768)
        let keyboardReduced = CGSize(width: 1024, height: 520)

        XCTAssertEqual(
            TerminalViewportKeyboardPolicy.terminalSize(
                proposed: keyboardReduced,
                stableSize: stable,
                keyboardVisible: true
            ),
            stable
        )
        XCTAssertEqual(
            TerminalViewportKeyboardPolicy.terminalSize(
                proposed: keyboardReduced,
                stableSize: .zero,
                keyboardVisible: true
            ),
            keyboardReduced
        )
        XCTAssertEqual(
            TerminalViewportKeyboardPolicy.terminalSize(
                proposed: keyboardReduced,
                stableSize: stable,
                keyboardVisible: false
            ),
            keyboardReduced
        )
    }

    func testTerminalHostResizePolicyIgnoresKeyboardRowOnlyChanges() {
        XCTAssertTrue(
            TerminalHostResizePolicy.shouldIgnoreSizeChange(
                newCols: 120,
                newRows: 32,
                lastCols: 120,
                lastRows: 48,
                keyboardVisible: true
            )
        )
        XCTAssertFalse(
            TerminalHostResizePolicy.shouldIgnoreSizeChange(
                newCols: 100,
                newRows: 32,
                lastCols: 120,
                lastRows: 48,
                keyboardVisible: false
            )
        )
        XCTAssertTrue(
            TerminalHostResizePolicy.shouldIgnoreSizeChange(
                newCols: 100,
                newRows: 32,
                lastCols: 120,
                lastRows: 48,
                keyboardVisible: true
            )
        )
        XCTAssertFalse(
            TerminalHostResizePolicy.shouldIgnoreSizeChange(
                newCols: 120,
                newRows: 60,
                lastCols: 120,
                lastRows: 48,
                keyboardVisible: false
            )
        )
        XCTAssertFalse(
            TerminalHostResizePolicy.shouldIgnoreSizeChange(
                newCols: 120,
                newRows: 32,
                lastCols: 0,
                lastRows: 0,
                keyboardVisible: true
            )
        )
    }

    func testTerminalHostResizePolicyIgnoresRowOnlyShrinkBeforeKeyboardObserverUpdates() {
        XCTAssertTrue(
            TerminalHostResizePolicy.shouldIgnoreSizeChange(
                newCols: 120,
                newRows: 32,
                lastCols: 120,
                lastRows: 48,
                keyboardVisible: false
            )
        )
    }

    func testTerminalHostKeyboardTransitionPolicyRechecksLayoutWhenProtectionEnds() {
        XCTAssertTrue(
            TerminalHostKeyboardTransitionPolicy.shouldRecheckLayout(
                previousProtectsGeometry: true,
                currentProtectsGeometry: false
            )
        )
        XCTAssertFalse(
            TerminalHostKeyboardTransitionPolicy.shouldRecheckLayout(
                previousProtectsGeometry: false,
                currentProtectsGeometry: true
            )
        )
        XCTAssertFalse(
            TerminalHostKeyboardTransitionPolicy.shouldRecheckLayout(
                previousProtectsGeometry: true,
                currentProtectsGeometry: true
            )
        )
    }

    func testTerminalProtectedLayoutPolicySkipsSwiftTermLayoutWhileInputMethodOwnsGeometry() {
        XCTAssertFalse(
            TerminalProtectedLayoutPolicy.shouldRunSwiftTermLayout(
                protectsGeometry: true,
                hasReportedStableGrid: true
            )
        )
        XCTAssertTrue(
            TerminalProtectedLayoutPolicy.shouldRunSwiftTermLayout(
                protectsGeometry: true,
                hasReportedStableGrid: false
            )
        )
        XCTAssertTrue(
            TerminalProtectedLayoutPolicy.shouldRunSwiftTermLayout(
                protectsGeometry: false,
                hasReportedStableGrid: true
            )
        )
    }

    func testTerminalHostReplayPolicyReplaysOnlyOnFirstSubscribeOrColumnChange() {
        XCTAssertTrue(
            TerminalHostReplayPolicy.shouldReplay(
                hasSubscriber: false,
                newCols: 120,
                lastCols: 0
            )
        )
        XCTAssertTrue(
            TerminalHostReplayPolicy.shouldReplay(
                hasSubscriber: true,
                newCols: 100,
                lastCols: 120
            )
        )
        XCTAssertFalse(
            TerminalHostReplayPolicy.shouldReplay(
                hasSubscriber: true,
                newCols: 120,
                lastCols: 120
            )
        )
    }

    func testNoKeyboardTerminalViewRemovesSwiftTermSelectionGestures() {
        let view = NoKeyboardTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let recognizers = view.gestureRecognizers ?? []

        XCTAssertFalse(recognizers.contains { $0 is UILongPressGestureRecognizer })
        XCTAssertFalse(recognizers.contains { $0 is UITapGestureRecognizer })
        XCTAssertTrue(view.panGestureRecognizer.isEnabled)
    }

    func testTerminalMouseClickMapsPointToOneBasedSGRSequences() {
        let click = TerminalMouseClick(
            point: CGPoint(x: 319, y: 479),
            bounds: CGRect(x: 0, y: 0, width: 320, height: 480),
            cols: 80,
            rows: 24
        )

        XCTAssertEqual(click?.pressBytes, Array("\u{1B}[<0;80;24M".utf8))
        XCTAssertEqual(click?.releaseBytes, Array("\u{1B}[<0;80;24m".utf8))
    }

    func testTerminalMouseClickRejectsInvalidGeometry() {
        XCTAssertNil(TerminalMouseClick(
            point: .zero,
            bounds: .zero,
            cols: 80,
            rows: 24
        ))
        XCTAssertNil(TerminalMouseClick(
            point: .zero,
            bounds: CGRect(x: 0, y: 0, width: 320, height: 480),
            cols: 0,
            rows: 24
        ))
    }

    func testTerminalSessionBootstrapOnlyChangesDirectoryWhenRequested() {
        let bytes = TerminalSession.bootstrapInput(for: .directShell(initialCwd: "/tmp/a b"))

        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "cd '/tmp/a b'; clear\n")
    }

    func testTerminalSessionBootstrapDoesNotInjectMouseTrackingControlSequences() {
        let bytes = TerminalSession.bootstrapInput(for: .directShell(initialCwd: nil))
        let text = String(decoding: bytes, as: UTF8.self)

        XCTAssertEqual(bytes, [])
        XCTAssertFalse(text.contains("?1000h"))
        XCTAssertFalse(text.contains("?1002h"))
        XCTAssertFalse(text.contains("?1006h"))
    }

    func testConnectionConfigDecodeIgnoresLegacyFields() throws {
        let json = """
        {"savedHosts":[],"historyTail":2000,"autoScrollToBottom":false,
         "maxWarmSessions":3,"terminalFontSize":14,"inputBarKeys":[],
         "recentBrowserPaths":[],"keychainAccounts":[],
         "host":"x","port":22,"username":"u","speechLocale":"en-US",
         "gridColumns":3,"listRefreshMs":1000,"homeLayout":"list"}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        XCTAssertEqual(decoded.terminalFontSize, 14)
        XCTAssertEqual(decoded.savedHosts, [])
    }

    func testConnectionConfigRoundtrip() throws {
        let host = SSHHost(label: "Dev", host: "10.0.0.1", port: 22, username: "ant")
        let original = ConnectionConfig(
            savedHosts: [host], historyTail: 3000, autoScrollToBottom: true,
            maxWarmSessions: 4, terminalFontSize: 16,
            inputBarKeys: ConnectionConfig.defaultInputBarKeys,
            recentBrowserPaths: ["/tmp"], keychainAccounts: ["ant@10.0.0.1:22"]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        XCTAssertEqual(decoded.savedHosts, original.savedHosts)
        XCTAssertEqual(decoded.historyTail, 3000)
        XCTAssertEqual(decoded.terminalFontSize, 16)
        XCTAssertEqual(decoded.maxWarmSessions, 4)
    }
}
