import XCTest
@testable import TmuxMobile

@MainActor
final class AppStateLRUTests: XCTestCase {

    func testPreviousActiveKeyPopulatedOnEnter() {
        let appState = makeAppState()
        let keyA = WarmKey.tmux(1)
        let keyB = WarmKey.tmux(2)
        appState.warmTerminals[keyA] = stubSession()
        appState.warmTerminals[keyB] = stubSession()

        appState.enter(keyA)
        XCTAssertEqual(appState.activeKey, keyA)
        XCTAssertNil(appState.previousActiveKey)

        appState.enter(keyB)
        XCTAssertEqual(appState.activeKey, keyB)
        XCTAssertEqual(appState.previousActiveKey, keyA)
    }

    func testSwapToPreviousPingPongs() {
        let appState = makeAppState()
        let keyA = WarmKey.tmux(1)
        let keyB = WarmKey.tmux(2)
        appState.warmTerminals[keyA] = stubSession()
        appState.warmTerminals[keyB] = stubSession()

        appState.enter(keyA)
        appState.enter(keyB)
        XCTAssertEqual(appState.activeKey, keyB)
        XCTAssertEqual(appState.previousActiveKey, keyA)

        appState.swapToPrevious()
        XCTAssertEqual(appState.activeKey, keyA)
        XCTAssertEqual(appState.previousActiveKey, keyB)

        appState.swapToPrevious()
        XCTAssertEqual(appState.activeKey, keyB)
        XCTAssertEqual(appState.previousActiveKey, keyA)
    }

    func testSwapToPreviousNoOpWhenPreviousIsNotWarm() {
        let appState = makeAppState()
        let keyA = WarmKey.tmux(1)
        let keyB = WarmKey.tmux(2)
        appState.warmTerminals[keyA] = stubSession()
        // keyB is NOT warm
        appState.activeKey = keyA
        appState.previousActiveKey = keyB

        appState.swapToPrevious()
        XCTAssertEqual(appState.activeKey, keyA)
    }

    func testLastEnteredAtUpdatesOnEnter() {
        let appState = makeAppState()
        let keyA = WarmKey.tmux(1)
        appState.warmTerminals[keyA] = stubSession()

        let before = Date()
        appState.enter(keyA)
        let after = Date()

        let recorded = appState.lastEnteredAt[keyA]
        XCTAssertNotNil(recorded)
        XCTAssertGreaterThanOrEqual(recorded!, before)
        XCTAssertLessThanOrEqual(recorded!, after)
    }

    func testEvictLeastRecentlyUsedSkipsActiveAndPrevious() {
        let appState = makeAppState()
        let keyA = WarmKey.tmux(1)
        let keyB = WarmKey.tmux(2)
        let keyC = WarmKey.tmux(3)

        appState.warmTerminals[keyA] = stubSession()
        appState.warmTerminals[keyB] = stubSession()
        appState.warmTerminals[keyC] = stubSession()
        appState.lastEnteredAt[keyA] = Date(timeIntervalSince1970: 100)
        appState.lastEnteredAt[keyB] = Date(timeIntervalSince1970: 200)
        appState.lastEnteredAt[keyC] = Date(timeIntervalSince1970: 300)
        appState.activeKey = keyA
        appState.previousActiveKey = keyB

        appState.evictLeastRecentlyUsed()
        XCTAssertNil(appState.warmTerminals[keyC])
        XCTAssertNotNil(appState.warmTerminals[keyA])
        XCTAssertNotNil(appState.warmTerminals[keyB])
    }

    // MARK: - Helpers

    private func makeAppState() -> AppState {
        let s = AppState.shared
        s.warmTerminals = [:]
        s.lastEnteredAt = [:]
        s.activeKey = nil
        s.previousActiveKey = nil
        return s
    }

    private func stubSession() -> TerminalSession {
        TerminalSession(
            mode: .tmuxAttach(sessionId: 999),
            config: AppState.shared.config,
            password: ""
        )
    }
}
