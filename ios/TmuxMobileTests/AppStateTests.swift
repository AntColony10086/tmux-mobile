import SwiftUI
import UIKit
import XCTest
@testable import TmuxMobile

@MainActor
final class AppStateTests: XCTestCase {

    func testEnterSetsActiveKey() {
        let appState = makeAppState()
        let host = SSHHost(label: "Test", host: "localhost", port: 22, username: "test")
        let tab = SSHTab(id: UUID(), hostId: host.id, label: "Test")
        let key = WarmKey.direct(tab.id)

        appState.savedHosts = [host]
        appState.tabs = [tab]
        let session = stubSession(host: host)
        appState.warmTerminals[key] = session

        appState.enter(key)
        XCTAssertEqual(appState.activeKey, key)
    }

    func testPreviousActiveKeyPopulatedOnEnter() {
        let appState = makeAppState()
        let host = SSHHost(label: "Test", host: "localhost", port: 22, username: "test")
        let tabA = SSHTab(id: UUID(), hostId: host.id, label: "A")
        let tabB = SSHTab(id: UUID(), hostId: host.id, label: "B")
        let keyA = WarmKey.direct(tabA.id)
        let keyB = WarmKey.direct(tabB.id)

        appState.savedHosts = [host]
        appState.tabs = [tabA, tabB]
        appState.warmTerminals[keyA] = stubSession(host: host)
        appState.warmTerminals[keyB] = stubSession(host: host)

        appState.enter(keyA)
        XCTAssertEqual(appState.activeKey, keyA)
        XCTAssertNil(appState.previousActiveKey)

        appState.enter(keyB)
        XCTAssertEqual(appState.activeKey, keyB)
        XCTAssertEqual(appState.previousActiveKey, keyA)
    }

    func testSwapToPreviousPingPongs() {
        let appState = makeAppState()
        let host = SSHHost(label: "Test", host: "localhost", port: 22, username: "test")
        let tabA = SSHTab(id: UUID(), hostId: host.id, label: "A")
        let tabB = SSHTab(id: UUID(), hostId: host.id, label: "B")
        let keyA = WarmKey.direct(tabA.id)
        let keyB = WarmKey.direct(tabB.id)

        appState.savedHosts = [host]
        appState.tabs = [tabA, tabB]
        appState.warmTerminals[keyA] = stubSession(host: host)
        appState.warmTerminals[keyB] = stubSession(host: host)

        appState.enter(keyA)
        appState.enter(keyB)
        XCTAssertEqual(appState.activeKey, keyB)

        appState.swapToPrevious()
        XCTAssertEqual(appState.activeKey, keyA)

        appState.swapToPrevious()
        XCTAssertEqual(appState.activeKey, keyB)
    }

    func testSwapToPreviousNoOpWhenPreviousIsNotWarm() {
        let appState = makeAppState()
        let host = SSHHost(label: "Test", host: "localhost", port: 22, username: "test")
        let tabA = SSHTab(id: UUID(), hostId: host.id, label: "A")
        let tabB = SSHTab(id: UUID(), hostId: host.id, label: "B")
        let keyA = WarmKey.direct(tabA.id)
        let keyB = WarmKey.direct(tabB.id)

        appState.savedHosts = [host]
        appState.tabs = [tabA, tabB]
        appState.warmTerminals[keyA] = stubSession(host: host)
        appState.activeKey = keyA
        appState.previousActiveKey = keyB

        appState.swapToPrevious()
        XCTAssertEqual(appState.activeKey, keyA)
    }

    func testDeactivateClearsActiveKey() {
        let appState = makeAppState()
        let host = SSHHost(label: "Test", host: "localhost", port: 22, username: "test")
        let tab = SSHTab(id: UUID(), hostId: host.id, label: "Test")
        let key = WarmKey.direct(tab.id)

        appState.savedHosts = [host]
        appState.tabs = [tab]
        appState.warmTerminals[key] = stubSession(host: host)
        appState.activeKey = key
        appState.drawerExpanded = true

        appState.deactivate(key)
        XCTAssertNil(appState.activeKey)
        XCTAssertFalse(appState.drawerExpanded)
        XCTAssertNil(appState.warmTerminals[key])
    }

    func testHostCRUD() {
        let appState = makeAppState()
        let host = SSHHost(label: "Dev", host: "10.0.0.1", port: 22, username: "ant")
        appState.addHost(host)
        XCTAssertEqual(appState.savedHosts.count, 1)

        var updated = host
        updated.label = "Prod"
        appState.updateHost(updated)
        XCTAssertEqual(appState.savedHosts.first?.label, "Prod")

        appState.removeHost(host)
        XCTAssertEqual(appState.savedHosts.count, 0)
    }

    func testTabManagement() {
        let appState = makeAppState()
        let host = SSHHost(label: "Dev", host: "10.0.0.1", port: 22, username: "ant")
        appState.savedHosts = [host]

        appState.connectToHost(host)
        XCTAssertEqual(appState.tabs.count, 1)
        XCTAssertTrue(appState.drawerExpanded)

        let tab = appState.tabs.first!
        appState.closeTab(tab)
        XCTAssertEqual(appState.tabs.count, 0)
        XCTAssertFalse(appState.drawerExpanded)
    }

    func testConnectToHostDoesNotStartPTYBeforeTerminalViewReportsSize() {
        let appState = AppState.shared
        appState.resetRuntimeForTesting()
        defer {
            appState.terminalSessionFactoryForTesting = nil
            appState.resetRuntimeForTesting()
        }

        var startCalls: [(cols: Int, rows: Int)] = []
        appState.terminalSessionFactoryForTesting = { mode, host, port, username, password in
            let session = TerminalSession(
                mode: mode,
                host: host,
                port: port,
                username: username,
                password: password
            )
            session.startForTesting = { cols, rows in
                startCalls.append((cols, rows))
            }
            return session
        }

        let host = SSHHost(label: "Dev", host: "10.0.0.1", port: 22, username: "ant")
        appState.savedHosts = [host]

        appState.connectToHost(host)

        XCTAssertEqual(appState.warmTerminals.count, 1)
        XCTAssertTrue(
            startCalls.isEmpty,
            "PTY startup must wait for TerminalHostView.sizeChanged so SSH rows/cols match the real iPad viewport."
        )
    }

    func testTerminalHostViewFillsAssignedIPadViewport() {
        let appState = makeAppState()
        let host = SSHHost(label: "Dev", host: "10.0.0.1", port: 22, username: "ant")
        let session = stubSession(host: host)
        session.startForTesting = { _, _ in }

        let viewport = CGSize(width: 1024, height: 768)
        let controller = UIHostingController(
            rootView: TerminalHostView(session: session, isActive: true)
                .environment(appState)
                .frame(width: viewport.width, height: viewport.height)
        )
        let window = UIWindow(frame: CGRect(origin: .zero, size: viewport))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock {
            window.isHidden = true
        }

        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        let terminalView = firstSubview(of: NoKeyboardTerminalView.self, in: controller.view)
        XCTAssertNotNil(terminalView)
        XCTAssertEqual(terminalView?.bounds.width ?? 0, viewport.width, accuracy: 0.5)
        XCTAssertEqual(terminalView?.bounds.height ?? 0, viewport.height, accuracy: 0.5)
    }

    func testContentViewTerminalPageKeepsTerminalFullViewportWhenBottomTabIsVisible() {
        let appState = makeAppState()
        defer {
            appState.terminalSessionFactoryForTesting = nil
            appState.resetRuntimeForTesting()
        }

        var startCalls: [(cols: Int, rows: Int)] = []
        appState.terminalSessionFactoryForTesting = { mode, host, port, username, password in
            let session = TerminalSession(
                mode: mode,
                host: host,
                port: port,
                username: username,
                password: password
            )
            session.startForTesting = { cols, rows in
                startCalls.append((cols, rows))
            }
            return session
        }

        let viewport = CGSize(width: 1024, height: 768)
        let host = SSHHost(label: "Dev", host: "10.0.0.1", port: 22, username: "ant")
        appState.savedHosts = [host]

        let controller = UIHostingController(
            rootView: ContentView()
                .environment(appState)
        )
        let window = UIWindow(frame: CGRect(origin: .zero, size: viewport))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock {
            window.isHidden = true
        }

        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        appState.connectToHost(host)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        let terminalView = firstSubview(of: NoKeyboardTerminalView.self, in: controller.view)
        XCTAssertNotNil(terminalView)

        guard let terminalView else { return }
        let frameInWindow = terminalView.convert(terminalView.bounds, to: window)
        XCTAssertEqual(frameInWindow.minX, 0, accuracy: 0.5)
        XCTAssertEqual(frameInWindow.minY, 0, accuracy: 0.5)
        XCTAssertEqual(frameInWindow.width, viewport.width, accuracy: 0.5)
        XCTAssertEqual(frameInWindow.height, viewport.height, accuracy: 0.5)

        XCTAssertFalse(startCalls.isEmpty)
        XCTAssertGreaterThan(startCalls.last?.cols ?? 0, 80)
        XCTAssertGreaterThan(startCalls.last?.rows ?? 0, 24)
    }

    func testTabsForHostFiltersCorrectly() {
        let appState = makeAppState()
        let hostAId = UUID()
        let hostBId = UUID()

        let tabA = SSHTab(id: UUID(), hostId: hostAId, label: "A")
        let tabB = SSHTab(id: UUID(), hostId: hostBId, label: "B")
        let tabC = SSHTab(id: UUID(), hostId: hostAId, label: "C")

        appState.tabs = [tabA, tabB, tabC]
        XCTAssertEqual(appState.tabs(for: hostAId).count, 2)
        XCTAssertEqual(appState.tabs(for: hostBId).count, 1)
    }

    func testCtrlToggle() {
        let appState = makeAppState()
        XCTAssertFalse(appState.ctrlArmed)
        appState.toggleCtrl()
        XCTAssertTrue(appState.ctrlArmed)
        appState.markCtrlAutoDisarmed()
        XCTAssertFalse(appState.ctrlArmed)
    }

    // MARK: - Helpers

    private func makeAppState() -> AppState {
        let s = AppState.shared
        s.resetRuntimeForTesting()
        return s
    }

    private func stubSession(host: SSHHost) -> TerminalSession {
        TerminalSession(
            mode: .directShell(initialCwd: nil),
            host: host.host,
            port: host.port,
            username: host.username,
            password: ""
        )
    }

    private func firstSubview<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let root = root as? T { return root }
        for subview in root.subviews {
            if let found = firstSubview(of: type, in: subview) {
                return found
            }
        }
        return nil
    }
}
