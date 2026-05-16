# tmux-mobile No-Daemon Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Mac Python daemon with direct `tmux` over SSH; fix the half-black terminal and tap-anywhere-collapse bugs; bring back a persistent input bar (docked + floating modes); add an arc-shaped fast session switcher.

**Architecture:** iOS SwiftUI app. New `SSHTmuxClient` actor runs `PATH=/opt/homebrew/bin:/usr/local/bin:$PATH tmux …` over the existing Citadel `SSHTransport`. New `TerminalScreen` view wraps the live terminal with an explicit `TerminalHeader`, the (newly added) `InputBar`, and an `ArcSwitcherOverlay`. The Mac side ends up empty.

**Tech Stack:** Swift 5.9, SwiftUI (iOS 17+), Citadel 0.9.2 (SSH), SwiftTerm 1.13.0 (terminal emulator), XCTest, xcodegen.

**Spec:** `docs/superpowers/specs/2026-05-16-tmux-mobile-no-daemon-design.md`

---

## How to run tests

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj \
           -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' \
           test
```

## How to build for the iPad

```bash
cd ios && xcodegen          # only after editing project.yml
xcodebuild -project ios/TmuxMobile.xcodeproj \
           -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build \
           build
xcrun devicectl device install app \
           --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
           /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

(iPad UDID `38A98258-…` is the user's iPad Pro 2018; substitute as needed.)

---

# Phase 1 — bug fixes + cleanup foundation

Daemon stays running on the Mac but the iPad no longer talks to it. After Phase 1: the existing scrollback view is gone, the live terminal fills the screen properly, the tap-anywhere-collapse hazard is replaced with an explicit `←` button, and the iPad gets its session list from `tmux ls` over SSH.

## Task 1: Add `SSHTmuxClient` alongside existing `TmuxMobileClient`

**Files:**
- Create: `ios/TmuxMobile/Networking/SSHTmuxClient.swift`
- Create: `ios/TmuxMobileTests/SSHTmuxClientTests.swift`

This task adds the new client without removing the old one. Build stays green; AppState is still wired to `TmuxMobileClient`.

- [ ] **Step 1: Write the failing parser tests**

Create `ios/TmuxMobileTests/SSHTmuxClientTests.swift`:

```swift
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

    func testParseSessionsHandlesPipesInName() throws {
        // tmux session names cannot contain `|` (we already validate at create
        // time), so a 4-element split is safe.
        let raw = "$10|my-session-with-dashes|1|5\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed.first?.name, "my-session-with-dashes")
        XCTAssertEqual(parsed.first?.windows, 5)
    }

    func testPathPrefix() {
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("/opt/homebrew/bin"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("/usr/local/bin"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.hasSuffix(" "))
    }
}
```

- [ ] **Step 2: Run tests to confirm they fail**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 | tail -20
```

Expected: build error "Cannot find 'SSHTmuxClient' in scope".

- [ ] **Step 3: Create `SSHTmuxClient.swift`**

```swift
import Foundation

/// Direct SSH-tmux client. No daemon required. Every method runs one remote
/// command on the user's Mac via the existing `SSHTransport`.
///
/// PATH is set explicitly so the SSH non-interactive shell can find tmux
/// regardless of the user's `.zshrc` / `.zshenv` / `.profile`. We cover both
/// Apple Silicon (`/opt/homebrew/bin`) and Intel (`/usr/local/bin`) Homebrew
/// layouts and append whatever the SSH session already has on `$PATH`.
actor SSHTmuxClient {
    /// Prepended to every remote command. Exposed `internal` for unit tests.
    static let pathPrefix = "PATH=/opt/homebrew/bin:/usr/local/bin:$PATH "

    private let transport: SSHTransport

    init(transport: SSHTransport = SSHTransport()) {
        self.transport = transport
    }

    func connect(config: ConnectionConfig, password: String) async throws {
        try await transport.connect(
            host: config.host,
            port: config.port,
            username: config.username,
            password: password
        )
    }

    func disconnect() async {
        await transport.disconnect()
    }

    var isConnected: Bool {
        get async { await transport.isConnected }
    }

    // MARK: - Session operations

    /// `tmux list-sessions -F "..."` — returns the live session list.
    func listSessions() async throws -> [TmuxSession] {
        let cmd = Self.pathPrefix
            + "tmux list-sessions -F "
            + "'#{session_id}|#{session_name}|#{session_attached}|#{session_windows}' "
            + "2>/dev/null || true"
        let raw = try await transport.run(cmd)
        return Self.parseSessions(raw)
    }

    /// `tmux new-session -d -s NAME`. Caller re-fetches list afterwards.
    func createSession(name: String) async throws {
        let quoted = shellSingleQuote(name)
        let cmd = Self.pathPrefix + "tmux new-session -d -s \(quoted)"
        _ = try await transport.run(cmd)
    }

    /// `tmux kill-session -t $N`.
    func killSession(id: Int) async throws {
        let cmd = Self.pathPrefix + "tmux kill-session -t \(shellSingleQuote("$\(id)"))"
        _ = try await transport.run(cmd)
    }

    /// `tmux rename-session -t $N NEW`.
    func renameSession(id: Int, newName: String) async throws {
        let cmd = Self.pathPrefix
            + "tmux rename-session -t \(shellSingleQuote("$\(id)")) "
            + shellSingleQuote(newName)
        _ = try await transport.run(cmd)
    }

    // MARK: - Parser

    /// Parse `tmux list-sessions -F` output into [TmuxSession].
    /// Format: `$N|name|attached|windows` per line. Blank and malformed lines
    /// are dropped silently.
    static func parseSessions(_ raw: String) -> [TmuxSession] {
        var out: [TmuxSession] = []
        for line in raw.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 4 else { continue }
            guard parts[0].hasPrefix("$"),
                  let id = Int(parts[0].dropFirst())
            else { continue }
            guard let attached = Int(parts[2]),
                  let windows = Int(parts[3])
            else { continue }
            out.append(TmuxSession(
                id: id,
                name: String(parts[1]),
                attached: attached == 1,
                windows: windows
            ))
        }
        return out
    }
}
```

- [ ] **Step 4: Update `Models/Session.swift` to include the slim memberwise init the tests need**

The current `TmuxSession` has an auto-generated init that takes every field. After we slim it in Task 3, that init disappears. For now, add an explicit memberwise init that takes only the four fields used by the parser so the test compiles even before slimming:

Modify `ios/TmuxMobile/Models/Session.swift` — add this initializer to the existing `TmuxSession` struct (under the existing fields, before `enum CodingKeys`):

```swift
    /// Slim init used by the no-daemon `SSHTmuxClient` parser. Other fields
    /// get neutral defaults; they'll be removed entirely in Task 3.
    init(id: Int, name: String, attached: Bool, windows: Int) {
        self.id = id
        self.name = name
        self.attached = attached
        self.windows = windows
        self.status = .unknown
        self.lastChangeAt = nil
        self.preview = []
        self.logFile = nil
        self.logTotalLines = 0
        self.logSizeBytes = nil
    }
```

- [ ] **Step 5: Run tests to verify they pass**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 | grep -E "(Test Suite|passed|failed|error:)" | tail -20
```

Expected: `Test Suite 'SSHTmuxClientTests' passed`, all four tests pass. Other tests still pass.

- [ ] **Step 6: Regenerate the Xcode project so xcodegen picks up the new files**

The new files live in tracked source directories, but if you're using xcodegen rules that require regen for new files:

```bash
cd ios && xcodegen
```

- [ ] **Step 7: Commit**

```bash
git add ios/TmuxMobile/Networking/SSHTmuxClient.swift \
        ios/TmuxMobile/Models/Session.swift \
        ios/TmuxMobileTests/SSHTmuxClientTests.swift \
        ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "ios: add SSHTmuxClient (parser + remote calls), keeps TmuxMobileClient

First step toward dropping the Mac daemon. SSHTmuxClient runs
'PATH=... tmux <subcmd>' over the existing SSHTransport — no
.zshrc/.zshenv dependency. Parser tested for happy / malformed /
edge cases.

TmuxMobileClient still wired into AppState (next task swaps it).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 2: Swap AppState to use `SSHTmuxClient`

**Files:**
- Modify: `ios/TmuxMobile/Models/AppState.swift`

After this task: AppState pulls the session list with `SSHTmuxClient.listSessions()` instead of `TmuxMobileClient.getSessions()`. The 3-second polling loop is replaced by pull-to-refresh + on-foreground refresh. `TmuxMobileClient.swift` is unused but still compiles.

- [ ] **Step 1: Replace the `client` field**

In `ios/TmuxMobile/Models/AppState.swift`, find:

```swift
    private let client = TmuxMobileClient()
```

Replace with:

```swift
    private let client = SSHTmuxClient()
```

- [ ] **Step 2: Remove the 3-second polling loop**

In `AppState.swift`, find `func startListPolling()`:

```swift
    func startListPolling() {
        listPollTask?.cancel()
        listPollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.pollListOnce()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }
```

Replace with a one-shot refresh:

```swift
    /// Pull the live session list from the Mac via `tmux ls` (no daemon).
    /// Cheap enough to call on demand: pull-to-refresh, app foreground, etc.
    func refreshList() async {
        await pollListOnce()
    }
```

- [ ] **Step 3: Update `pollListOnce` to use the new client + slim parsing**

Find:

```swift
    private func pollListOnce() async {
        do {
            let response = try await client.getSessions()
            await applyGetResponse(response)
        } catch {
            await handleClientError(error)
        }
    }
```

Replace with:

```swift
    private func pollListOnce() async {
        do {
            let fresh = try await client.listSessions()
            if self.sessions != fresh {
                self.sessions = fresh
                await StateCache.shared.saveSessions(fresh)
            }
            if !connection.isOnline {
                connection = .connected
                reconnectBackoff = 5
            }
        } catch {
            await handleClientError(error)
        }
    }
```

Delete the now-unused `applyGetResponse` method entirely.

- [ ] **Step 4: Update `connect` to call `refreshList` instead of `startListPolling`**

In `func connect() async`, find:

```swift
            try await client.connect(config: config, password: password)
            connection = .connected
            reconnectBackoff = 5
            reconnectTask?.cancel()
            reconnectTask = nil
            startListPolling()
```

Replace `startListPolling()` with:

```swift
            try await client.connect(config: config, password: password)
            connection = .connected
            reconnectBackoff = 5
            reconnectTask?.cancel()
            reconnectTask = nil
            await refreshList()
```

- [ ] **Step 5: Update `disconnect` to drop the poll task reference**

Find:

```swift
    func disconnect() async {
        listPollTask?.cancel()
        reconnectTask?.cancel()
        listPollTask = nil
        reconnectTask = nil
        if activeTerminal != nil {
            collapseSession()
        }
        await client.disconnect()
        connection = .disconnected
    }
```

Replace with:

```swift
    func disconnect() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        if activeTerminal != nil {
            collapseSession()
        }
        await client.disconnect()
        connection = .disconnected
    }
```

- [ ] **Step 6: Delete the `listPollTask` field**

Find:

```swift
    private var listPollTask: Task<Void, Never>?
```

Delete it.

- [ ] **Step 7: Update background/foreground handlers**

Find:

```swift
    private func didEnterBackground() async {
        listPollTask?.cancel()
        listPollTask = nil
        if activeTerminal != nil {
            collapseSession()
        }
    }

    private func willEnterForeground() async {
        if case .connected = connection {
            startListPolling()
        } else {
            await connect()
        }
    }
```

Replace with:

```swift
    private func didEnterBackground() async {
        if activeTerminal != nil {
            collapseSession()
        }
    }

    private func willEnterForeground() async {
        if case .connected = connection {
            await refreshList()
        } else {
            await connect()
        }
    }
```

- [ ] **Step 8: Update `handleClientError`**

Find:

```swift
    private func handleClientError(_ error: Error) async {
        connection = .error(error.localizedDescription)
        listPollTask?.cancel()
        listPollTask = nil
        await client.disconnect()
        scheduleReconnect()
    }
```

Replace with:

```swift
    private func handleClientError(_ error: Error) async {
        connection = .error(error.localizedDescription)
        await client.disconnect()
        scheduleReconnect()
    }
```

- [ ] **Step 9: Update `testConnection` to use the new client**

Find:

```swift
    func testConnection() async -> String? {
        guard config.isUsable else { return "Connection details not configured" }
        let password = currentPassword()
        do {
            let probe = TmuxMobileClient()
            try await probe.connect(config: config, password: password)
            _ = try await probe.getSessions()
            await probe.disconnect()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
```

Replace with:

```swift
    func testConnection() async -> String? {
        guard config.isUsable else { return "Connection details not configured" }
        let password = currentPassword()
        do {
            let probe = SSHTmuxClient()
            try await probe.connect(config: config, password: password)
            _ = try await probe.listSessions()
            await probe.disconnect()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
```

- [ ] **Step 10: Update CRUD method bodies to call SSHTmuxClient's new method shapes**

The new `createSession` / `killSession` / `renameSession` on `SSHTmuxClient` return `Void` instead of `Int?`. Update AppState's wrappers:

Find:

```swift
    @discardableResult
    func createSession(name: String) async -> String? {
        guard !name.isEmpty else { return "Name is empty" }
        do {
            _ = try await client.createSession(name: name)
            await pollListOnce()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
```

Replace the `_ = try await ...` line — it's already void-compatible, no change needed beyond confirming. The current body works as-is. Same for `killSession` and `renameSession`. **Verify the file compiles.**

- [ ] **Step 11: Build to verify**

```bash
cd ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
                     -destination 'generic/platform=iOS' \
                     -configuration Debug \
                     -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
                     | grep -E "(error:|BUILD)" | tail -10
```

Expected: `** BUILD SUCCEEDED **`. No errors.

- [ ] **Step 12: Run unit tests**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 \
           | grep -E "(Test Suite|passed|failed|error:)" | tail -20
```

Expected: all existing tests still pass.

- [ ] **Step 13: Commit**

```bash
git add ios/TmuxMobile/Models/AppState.swift
git commit -m "ios: AppState uses SSHTmuxClient + on-demand refresh

Removes the 3-second polling loop. refreshList() pulls one fresh
session list via 'tmux ls'; called from connect, foreground, and
(in a later task) pull-to-refresh. TmuxMobileClient is now dead
code (deleted in Task 3).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 3: Slim `TmuxSession` + delete obsolete types

**Files:**
- Modify: `ios/TmuxMobile/Models/Session.swift`
- Delete: `ios/TmuxMobile/Models/HistoryResponse.swift`
- Delete: `ios/TmuxMobile/Networking/TmuxMobileClient.swift`
- Modify: `ios/TmuxMobileTests/ModelTests.swift`
- Modify: `ios/TmuxMobile/Views/ListView.swift` (SessionRow uses removed fields)
- Modify: `ios/TmuxMobile/Storage/StateCache.swift` (Codable shape changes)

After this task: TmuxSession is just `id, name, attached, windows`. All daemon-specific Swift types are gone.

- [ ] **Step 1: Rewrite `Session.swift`**

Replace the entire file with:

```swift
import Foundation

/// One tmux session as reported by `tmux list-sessions`.
///
/// Slim model — id, name, attached, windows. The daemon-derived fields
/// (preview/status/last_change_at/log_*) are gone along with the daemon.
struct TmuxSession: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let attached: Bool
    let windows: Int
}
```

- [ ] **Step 2: Delete `HistoryResponse.swift`**

```bash
rm ios/TmuxMobile/Models/HistoryResponse.swift
```

- [ ] **Step 3: Delete `TmuxMobileClient.swift`**

```bash
rm ios/TmuxMobile/Networking/TmuxMobileClient.swift
```

- [ ] **Step 4: Rewrite `ModelTests.swift`**

Replace the entire file with:

```swift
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
}
```

- [ ] **Step 5: Simplify `SessionRow` in `ListView.swift`**

The row currently reads `session.status` (gone) and `session.preview` (gone). Replace the entire `private struct SessionRow` definition with:

```swift
private struct SessionRow: View {
    let session: TmuxSession
    /// Reserved for future use (re-introduce a pinned-header style).
    /// Currently no visual difference between expanded and collapsed rows
    /// since the expanded row was replaced by TerminalHeader.
    let isExpanded: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(session.name)
                .font(.title3.bold())
                .lineLimit(1)
            if session.attached {
                Image(systemName: "person.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("\(session.windows)w")
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15))
                .clipShape(Capsule())
            Spacer()
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}
```

- [ ] **Step 6: Build to verify**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | head -20
```

If you see errors about `applyGetResponse` or `TmuxMobileClient`, double-check that Task 2 was committed before starting Task 3. Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 7: Run unit tests**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 \
           | grep -E "(Test Suite|passed|failed|error:)" | tail -20
```

Expected: ModelTests + SSHTmuxClientTests all pass.

- [ ] **Step 8: Regenerate Xcode project for the deleted files**

```bash
cd ios && xcodegen
```

- [ ] **Step 9: Commit**

```bash
git add ios/TmuxMobile/Models/Session.swift \
        ios/TmuxMobile/Models/HistoryResponse.swift \
        ios/TmuxMobile/Networking/TmuxMobileClient.swift \
        ios/TmuxMobileTests/ModelTests.swift \
        ios/TmuxMobile/Views/ListView.swift \
        ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "ios: slim TmuxSession + delete dead daemon types

TmuxSession is now { id, name, attached, windows }. The preview /
status / lastChangeAt / log_* fields were daemon-derived and now
have no source. HistoryResponse.swift and TmuxMobileClient.swift
are entirely unused after Task 2 and get deleted. SessionRow
loses its preview lines + status dot.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 4: Extract `TerminalScreen` + `TerminalHeader`; fix tap-anywhere-collapse

**Files:**
- Create: `ios/TmuxMobile/Views/TerminalScreen.swift`
- Create: `ios/TmuxMobile/Views/TerminalHeader.swift`
- Modify: `ios/TmuxMobile/Views/ListView.swift`

After this task: tapping the header centre does nothing; only the explicit `←` button or `Done` button collapses.

- [ ] **Step 1: Create `TerminalHeader.swift`**

```swift
import SwiftUI

/// Slim 44pt header pinned above the live terminal.
///
/// Layout: `← back | name + attached + windows | Done`.
/// The centre text is non-interactive — the only collapse affordances are
/// the `←` button (left) and the `Done` button (right). This removes the
/// previous "tap anywhere on the row to collapse" hazard.
struct TerminalHeader: View {
    let session: TmuxSession
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to session list")

            HStack(spacing: 6) {
                Text(session.name)
                    .font(.headline)
                    .lineLimit(1)
                if session.attached {
                    Image(systemName: "person.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("\(session.windows)w")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(Capsule())
            }

            Spacer()

            Button("Done", action: onBack)
                .font(.body)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Close session")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Color(.systemBackground))
    }
}
```

- [ ] **Step 2: Create `TerminalScreen.swift`**

```swift
import SwiftUI

/// Wraps the live terminal experience: pinned header at top, terminal body
/// filling the rest. Future tasks add the input bar (Phase 2) and the arc
/// switcher overlay (Phase 4) inside this view's ZStack.
struct TerminalScreen: View {
    @Environment(AppState.self) private var appState
    let session: TmuxSession
    let terminal: TerminalSession

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                TerminalHeader(session: session, onBack: appState.collapseSession)
                Divider()
                TerminalHostView(session: terminal)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
```

- [ ] **Step 3: Replace `ListView.expandedLayout` to use `TerminalScreen`**

Find in `ios/TmuxMobile/Views/ListView.swift`:

```swift
    @ViewBuilder
    private func expandedLayout(for session: TmuxSession) -> some View {
        VStack(spacing: 0) {
            SessionRow(session: session, isExpanded: true)
                .matchedGeometryEffect(id: rowID(session.id), in: rowNamespace, isSource: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(.systemBackground))
                .contentShape(Rectangle())
                .onTapGesture {
                    appState.collapseSession()
                }
                .overlay(alignment: .bottom) {
                    Divider()
                }
            if let terminal = appState.activeTerminal, terminal.sessionId == session.id {
                TerminalHostView(session: terminal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                    .transition(.opacity)
            } else {
                Color.black
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .transition(.opacity)
    }
```

Replace with:

```swift
    @ViewBuilder
    private func expandedLayout(for session: TmuxSession) -> some View {
        if let terminal = appState.activeTerminal, terminal.sessionId == session.id {
            TerminalScreen(session: session, terminal: terminal)
                .transition(.opacity)
        } else {
            // Brief gap between expandSession() and AppState wiring up the
            // TerminalSession. Show black so there's no flash.
            Color.black.transition(.opacity)
        }
    }
```

- [ ] **Step 4: Drop the now-unused `rowNamespace` and `rowID`**

In `ListView.swift`, find and delete:

```swift
    @Namespace private var rowNamespace
```

And:

```swift
    private func rowID(_ id: Int) -> String { "session-row-\(id)" }
```

Also remove the `matchedGeometryEffect` modifier from the row in `collapsedLayout` — find:

```swift
                    SessionRow(session: session, isExpanded: false)
                        .matchedGeometryEffect(id: rowID(session.id), in: rowNamespace, isSource: true)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
```

Replace with:

```swift
                    SessionRow(session: session, isExpanded: false)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
```

- [ ] **Step 5: Build to verify**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -10
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 6: Regenerate Xcode project**

```bash
cd ios && xcodegen
```

- [ ] **Step 7: Commit**

```bash
git add ios/TmuxMobile/Views/TerminalScreen.swift \
        ios/TmuxMobile/Views/TerminalHeader.swift \
        ios/TmuxMobile/Views/ListView.swift \
        ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "ios: TerminalScreen + TerminalHeader; tap-collapse hazard gone

The pinned-row expanded layout (with a row that doubled as a
collapse target) is replaced by an explicit 44pt TerminalHeader
with a left chevron + right Done button. Centre is non-interactive,
so the user can read the session name without accidentally
collapsing.

Drops matchedGeometryEffect since the row and the header are
different views now; the expand animation is the default
.transition(.opacity) for v1.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 5: Fix `TerminalHostView` half-black layout bug

**Files:**
- Modify: `ios/TmuxMobile/Views/TerminalHostView.swift`

After this task: PTY isn't opened until SwiftTerm reports a non-zero cols/rows, so tmux paints into the full screen on first attach instead of the top sliver.

- [ ] **Step 1: Add the gate in `sizeChanged`**

Find:

```swift
        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            MainActor.assumeIsolated {
                guard let session = self.session else { return }
                if !self.didStartSession {
                    self.didStartSession = true
                    session.start(cols: newCols, rows: newRows)
                } else {
                    session.resize(cols: newCols, rows: newRows)
                }
            }
        }
```

Replace with:

```swift
        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            MainActor.assumeIsolated {
                guard let session = self.session else { return }
                // Gate: don't open a PTY at a garbage size. SwiftTerm reports
                // (0, 0) on its first layout pass before the font has been
                // measured; opening a PTY then makes tmux paint into a tiny
                // grid and the rest of the screen stays black.
                guard newCols > 0, newRows > 0 else { return }
                if !self.didStartSession {
                    self.didStartSession = true
                    session.start(cols: newCols, rows: newRows)
                } else {
                    session.resize(cols: newCols, rows: newRows)
                }
            }
        }
```

- [ ] **Step 2: Build**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -5
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Install on iPad and smoke-test**

```bash
xcrun devicectl device install app \
    --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
    /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

Manual checks on iPad:
1. Tap a session → terminal should fill the entire area below the header (no top-half-only).
2. Tap the centre of the header → nothing happens (no collapse).
3. Tap `←` button → collapses back to list.
4. Tap `Done` button → collapses back to list.
5. Pull down on the session list → refreshes (calls `tmux ls`).

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/TerminalHostView.swift
git commit -m "ios: fix half-black terminal by gating PTY start on cols>0

SwiftTerm fires sizeChanged(0, 0) on first layout before its font
is measured. The old code opened a PTY at the clamped 20x5 minimum
and tmux painted to that tiny grid — the rest of the screen stayed
black. Now we wait for the first non-zero size before calling
session.start. The brief gap shows SwiftTerm's black background,
matching the post-attach look.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 6: Add pull-to-refresh to ListView

**Files:**
- Modify: `ios/TmuxMobile/Views/ListView.swift`

- [ ] **Step 1: Add `.refreshable` to the `List`**

In `ListView.swift`, find the `List { ForEach(...) }` block inside `collapsedLayout` and add `.refreshable`:

```swift
            List {
                ForEach(appState.sessions) { session in
                    SessionRow(session: session, isExpanded: false)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.expandSession(session.id)
                        }
                        .contextMenu {
                            // ... (existing context menu) ...
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            // ... (existing swipe actions) ...
                        }
                }
            }
            .listStyle(.plain)
            .refreshable {
                await appState.refreshList()
            }
            .transition(.opacity)
```

(Note: don't repeat the contextMenu / swipeActions blocks — just add `.refreshable { ... }` after `.listStyle(.plain)`.)

- [ ] **Step 2: Build + install + smoke-test**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -3
xcrun devicectl device install app \
    --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
    /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

Manual: pull down on the list → spinner appears → list updates with current `tmux ls` output.

- [ ] **Step 3: Commit**

```bash
git add ios/TmuxMobile/Views/ListView.swift
git commit -m "ios: pull-to-refresh on session list

Drives AppState.refreshList(), which fans out to
SSHTmuxClient.listSessions(). Replaces the old 3-second poll loop
that was removed in Task 2.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

# Phase 2 — input bar, docked only

After Phase 2: a 44pt input bar sits below the terminal. Text field, mic button (hold-to-talk → transcript appended to field), send button writes into the active PTY.

## Task 7: Add input-bar state to AppState + ConnectionConfig

**Files:**
- Modify: `ios/TmuxMobile/Models/ConnectionConfig.swift`
- Modify: `ios/TmuxMobile/Models/AppState.swift`
- Modify: `ios/TmuxMobileTests/ModelTests.swift`

- [ ] **Step 1: Define `InputBarMode` + persist it**

Add to the top of `ios/TmuxMobile/Models/ConnectionConfig.swift`, above the `struct ConnectionConfig`:

```swift
/// Where the input bar lives inside TerminalScreen. Phase 3 adds the
/// .floating case; Phase 2 ships only .docked.
enum InputBarMode: Codable, Equatable, Sendable {
    case docked
    // Phase 3 will add: case floating(origin: CGPoint)
}
```

Add a stored property to `ConnectionConfig` (next to `autoScrollToBottom`):

```swift
    var inputBarMode: InputBarMode
```

Update `static let defaults`:

```swift
    static let defaults = ConnectionConfig(
        host: "",
        port: 22,
        username: "",
        historyTail: 2000,
        speechLocale: "en-US",
        autoEnter: true,
        autoScrollToBottom: false,
        inputBarMode: .docked
    )
```

Update the custom `init(from decoder:)` — add at the end:

```swift
        inputBarMode = (try? c.decode(InputBarMode.self, forKey: .inputBarMode)) ?? d.inputBarMode
```

Update the memberwise `init`:

```swift
    init(host: String, port: Int, username: String, historyTail: Int,
         speechLocale: String, autoEnter: Bool, autoScrollToBottom: Bool,
         inputBarMode: InputBarMode) {
        self.host = host
        self.port = port
        self.username = username
        self.historyTail = historyTail
        self.speechLocale = speechLocale
        self.autoEnter = autoEnter
        self.autoScrollToBottom = autoScrollToBottom
        self.inputBarMode = inputBarMode
    }
```

- [ ] **Step 2: Add `inputText` + `sendInputToActiveTerminal` to AppState**

In `ios/TmuxMobile/Models/AppState.swift`, find the `// MARK: - UI state` section and add (after `activeTerminal`):

```swift
    /// Composition state for the input bar. Bound to its text field.
    var inputText: String = ""
```

Add a new section before `// MARK: - App lifecycle`:

```swift
    // MARK: - Input bar

    /// Send the composed `inputText` into the active terminal's PTY.
    /// Optionally appends a newline (per `config.autoEnter`). Clears the
    /// field on success. No-op if there's no active terminal or the text
    /// is empty.
    func sendInputToActiveTerminal() {
        guard let t = activeTerminal, !inputText.isEmpty else { return }
        let payload = config.autoEnter ? inputText + "\n" : inputText
        t.write(ArraySlice(Array(payload.utf8)))
        inputText = ""
    }
```

- [ ] **Step 3: Write failing tests**

In `ios/TmuxMobileTests/ModelTests.swift`, add:

```swift
    func testConnectionConfigDefaultsInputBarMode() {
        XCTAssertEqual(ConnectionConfig.defaults.inputBarMode, .docked)
    }

    func testConnectionConfigInputBarModeRoundtrip() throws {
        var c = ConnectionConfig.defaults
        c.inputBarMode = .docked
        let data = try JSONEncoder().encode(c)
        let decoded = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        XCTAssertEqual(decoded.inputBarMode, .docked)
    }

    func testConnectionConfigDecodeMissingInputBarModeFallsBackToDocked() throws {
        // Older config files won't have the field.
        let json = """
        {"host":"x","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoEnter":true,"autoScrollToBottom":false}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        XCTAssertEqual(decoded.inputBarMode, .docked)
    }
```

- [ ] **Step 4: Run tests + build**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 \
           | grep -E "(Test Suite|passed|failed|error:)" | tail -10
```

Expected: all tests pass, including the three new ones.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Models/ConnectionConfig.swift \
        ios/TmuxMobile/Models/AppState.swift \
        ios/TmuxMobileTests/ModelTests.swift
git commit -m "ios: AppState.inputText + sendInputToActiveTerminal; InputBarMode

Composition state for the input bar lives on AppState as inputText.
sendInputToActiveTerminal writes the composed string into the active
PTY (with optional newline per config.autoEnter) and clears the field.

InputBarMode enum + ConnectionConfig persistence prepared. Phase 2
ships only .docked; Phase 3 will add .floating(origin:).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 8: Build the `InputBar` view (docked only)

**Files:**
- Create: `ios/TmuxMobile/Views/InputBar.swift`

- [ ] **Step 1: Write the view**

```swift
import SwiftUI

/// Persistent input bar for the live terminal.
///
/// Phase 2 ships docked-at-bottom only. Phase 3 will add a floating mode
/// driven by a drag handle. The composition state lives on `AppState.inputText`
/// so it survives view rebuilds.
///
/// Send semantics: writes the text (with `\n` if `config.autoEnter`) into the
/// active PTY, then clears the field. Voice (hold-to-talk) APPENDS the
/// transcript to the field — never auto-sends.
struct InputBar: View {
    @Environment(AppState.self) private var appState
    @State private var speech = SpeechRecognizer()
    @FocusState private var fieldFocused: Bool

    private var canSend: Bool {
        appState.activeTerminal != nil && !appState.inputText.isEmpty
    }

    var body: some View {
        @Bindable var bindableAppState = appState
        VStack(spacing: 0) {
            if speech.isRecording {
                voiceStrip
            }
            Divider()
            HStack(spacing: 8) {
                handle
                TextField("Type a command…",
                          text: $bindableAppState.inputText,
                          axis: .vertical)
                    .focused($fieldFocused)
                    .textFieldStyle(.plain)
                    .submitLabel(.send)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 18)
                            .fill(Color(.secondarySystemBackground))
                    )
                    .disabled(appState.activeTerminal == nil)
                    .onSubmit { send() }

                MicButton(
                    enabled: appState.activeTerminal != nil,
                    isRecording: speech.isRecording,
                    onStart: { Task { await speech.start(locale: appState.config.speechLocale) } },
                    onEnd: {
                        let final = speech.transcript
                        speech.stop()
                        if !final.isEmpty {
                            if appState.inputText.isEmpty {
                                appState.inputText = final
                            } else if appState.inputText.hasSuffix(" ") {
                                appState.inputText += final
                            } else {
                                appState.inputText += " " + final
                            }
                        }
                    },
                    onCancel: { speech.cancel() }
                )

                SendButton(enabled: canSend, action: send)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))
        }
    }

    private var voiceStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform").foregroundStyle(.red)
            Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color.red.opacity(0.08))
    }

    /// Drag handle stub. Phase 3 wires this up to floating-mode gestures;
    /// for Phase 2 it's just a visible affordance with no behaviour.
    private var handle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.tertiary)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
            .accessibilityLabel("Input bar handle")
    }

    private func send() {
        appState.sendInputToActiveTerminal()
    }
}

private struct MicButton: View {
    let enabled: Bool
    let isRecording: Bool
    let onStart: () -> Void
    let onEnd: () -> Void
    let onCancel: () -> Void

    @State private var isPressed = false

    var body: some View {
        Image(systemName: isRecording ? "mic.fill" : "mic")
            .font(.system(size: 22))
            .foregroundStyle(buttonForeground)
            .frame(width: 44, height: 44)
            .background(Circle().fill(isRecording ? Color.red.opacity(0.15) : Color.clear))
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.05)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { state in
                        switch state {
                        case .second(true, _):
                            if !isPressed && enabled {
                                isPressed = true
                                onStart()
                            }
                        default:
                            break
                        }
                    }
                    .onEnded { _ in
                        if isPressed {
                            onEnd()
                            isPressed = false
                        }
                    }
            )
            .opacity(enabled ? 1 : 0.35)
            .allowsHitTesting(enabled)
    }

    private var buttonForeground: Color {
        if !enabled { return .gray }
        return isRecording ? .red : .primary
    }
}

private struct SendButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(enabled ? Color.accentColor : Color.gray.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
```

- [ ] **Step 2: Build**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -5
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Regenerate Xcode project**

```bash
cd ios && xcodegen
```

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift \
        ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "ios: InputBar view (docked only)

Text field + hold-to-talk mic + send. Bound to AppState.inputText
and dispatches AppState.sendInputToActiveTerminal which writes
into the active PTY. Voice transcript is APPENDED to the field —
user reviews then taps send.

Not yet mounted in TerminalScreen (next task).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 9: Mount `InputBar` inside `TerminalScreen`

**Files:**
- Modify: `ios/TmuxMobile/Views/TerminalScreen.swift`

- [ ] **Step 1: Update `TerminalScreen`'s body**

Find the existing `body` and replace with:

```swift
    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                TerminalHeader(session: session, onBack: appState.collapseSession)
                Divider()
                TerminalHostView(session: terminal)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                InputBar()
            }
        }
    }
```

- [ ] **Step 2: Build + install + smoke test**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -3
xcrun devicectl device install app \
    --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
    /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

Manual checks:
1. Open a session — input bar visible at bottom.
2. Type "echo hello" → tap ➤ — `echo hello` appears in tmux and runs.
3. Hold mic, say "list files" → release — text "list files" appears in field (not sent).
4. Tap field — soft keyboard rises, input bar moves with keyboard.

- [ ] **Step 3: Commit**

```bash
git add ios/TmuxMobile/Views/TerminalScreen.swift
git commit -m "ios: mount InputBar in TerminalScreen (docked)

Composes the live screen as Header / Divider / Terminal / InputBar
in a single VStack. The terminal shrinks to make room for the bar
on layout; SwiftTerm's layoutSubviews handles the resize cleanly.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

# Phase 3 — floating input bar

After Phase 3: long-pressing the handle and dragging promotes the bar to a floating pill. Position is remembered. Double-tap re-docks.

## Task 10: Extend `InputBarMode` with `.floating(origin:)`

**Files:**
- Modify: `ios/TmuxMobile/Models/ConnectionConfig.swift`
- Modify: `ios/TmuxMobileTests/ModelTests.swift`

- [ ] **Step 1: Add the floating case + manual Codable**

`InputBarMode` becomes:

```swift
/// Where the input bar lives inside TerminalScreen.
enum InputBarMode: Equatable, Sendable {
    case docked
    /// `origin` is the bar's top-left in screen coordinates.
    case floating(origin: CGPoint)
}

// CGPoint isn't Codable out of the box, and the associated value makes
// auto-synthesis impossible anyway. Manual Codable:
extension InputBarMode: Codable {
    private enum Kind: String, Codable {
        case docked
        case floating
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case x
        case y
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .docked:
            self = .docked
        case .floating:
            let x = try c.decode(Double.self, forKey: .x)
            let y = try c.decode(Double.self, forKey: .y)
            self = .floating(origin: CGPoint(x: x, y: y))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .docked:
            try c.encode(Kind.docked, forKey: .kind)
        case .floating(let origin):
            try c.encode(Kind.floating, forKey: .kind)
            try c.encode(Double(origin.x), forKey: .x)
            try c.encode(Double(origin.y), forKey: .y)
        }
    }
}
```

- [ ] **Step 2: Add a tests for the floating round-trip**

In `ModelTests.swift`, add:

```swift
    func testInputBarModeFloatingRoundtrip() throws {
        let mode: InputBarMode = .floating(origin: CGPoint(x: 120.5, y: 420))
        let data = try JSONEncoder().encode(mode)
        let decoded = try JSONDecoder().decode(InputBarMode.self, from: data)
        XCTAssertEqual(decoded, mode)
    }

    func testInputBarModeDockedRoundtrip() throws {
        let mode: InputBarMode = .docked
        let data = try JSONEncoder().encode(mode)
        let decoded = try JSONDecoder().decode(InputBarMode.self, from: data)
        XCTAssertEqual(decoded, mode)
    }
```

- [ ] **Step 3: Run tests**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 \
           | grep -E "(Test Suite|passed|failed|error:)" | tail -10
```

Expected: all tests pass.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Models/ConnectionConfig.swift \
        ios/TmuxMobileTests/ModelTests.swift
git commit -m "ios: InputBarMode.floating(origin:) + Codable

CGPoint isn't Codable, plus the associated value forces a manual
Codable conformance anyway. Tested both .docked and
.floating(origin:) round-trip through JSON.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 11: Floating layout + drag gestures

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`
- Modify: `ios/TmuxMobile/Views/TerminalScreen.swift`

- [ ] **Step 1: Replace the `handle` view body in `InputBar`**

In `InputBar.swift`, find the existing `handle` computed property and replace its body with this version (which wires up the long-press-drag and double-tap gestures):

```swift
    private var handle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.tertiary)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
            .accessibilityLabel("Input bar handle")
            .gesture(
                // Long-press (0.3s) then drag → floating mode at finger position.
                LongPressGesture(minimumDuration: 0.3)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        if case .second(true, let drag?) = value {
                            appState.config.inputBarMode = .floating(origin: drag.location)
                        }
                    }
            )
            .simultaneousGesture(
                // Double-tap → re-dock.
                TapGesture(count: 2).onEnded {
                    if case .floating = appState.config.inputBarMode {
                        appState.config.inputBarMode = .docked
                    }
                }
            )
    }
```

- [ ] **Step 2: Update `TerminalScreen` to layer based on mode**

Replace the `body`:

```swift
    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                TerminalHeader(session: session, onBack: appState.collapseSession)
                Divider()
                TerminalHostView(session: terminal)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if case .docked = appState.config.inputBarMode {
                    InputBar()
                }
            }
            if case .floating(let origin) = appState.config.inputBarMode {
                InputBar()
                    .frame(maxWidth: 320)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.systemBackground))
                            .shadow(radius: 6, y: 2)
                    )
                    .position(x: origin.x, y: origin.y)
            }
        }
    }
```

- [ ] **Step 3: Build + install + smoke test**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -3
xcrun devicectl device install app \
    --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
    /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

Manual:
1. Long-press the handle (≡) and drag → bar detaches and follows finger.
2. Release somewhere mid-screen → bar stays floating there.
3. Re-open the app → bar is in the same floating position.
4. Double-tap the handle → bar snaps back to docked.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift \
        ios/TmuxMobile/Views/TerminalScreen.swift
git commit -m "ios: floating input bar via long-press + drag

Long-press the ≡ handle then drag → bar enters floating mode at
the drag location; subsequent drags reposition. Position is
persisted in ConnectionConfig.inputBarMode. Double-tap handle =
back to docked. TerminalScreen layers the bar in a ZStack overlay
when floating.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 12: Keyboard avoidance for floating bar

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

The docked bar gets keyboard avoidance from SwiftUI for free (the parent VStack is inside the safe area). The floating bar needs to manually move above the keyboard when its text field is focused.

- [ ] **Step 1: Observe keyboard frame**

In `ios/TmuxMobile/Views/InputBar.swift`, add at the top of the file (after `import SwiftUI`):

```swift
import UIKit
import Combine

/// Lightweight publisher of the soft keyboard's top Y in screen coords,
/// or .infinity when the keyboard is hidden.
final class KeyboardObserver: ObservableObject {
    @Published var topY: CGFloat = .infinity

    private var cancellables = Set<AnyCancellable>()

    init() {
        let willShow = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillShowNotification)
            .map { note -> CGFloat in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return .infinity }
                return frame.origin.y
            }
        let willHide = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillHideNotification)
            .map { _ in CGFloat.infinity }
        willShow.merge(with: willHide)
            .receive(on: RunLoop.main)
            .assign(to: \.topY, on: self)
            .store(in: &cancellables)
    }
}
```

- [ ] **Step 2: Use it from `TerminalScreen`'s floating overlay**

The docked bar gets keyboard avoidance from SwiftUI for free (it lives inside the safe area). Only the floating overlay needs explicit keyboard tracking. Update the floating layout in `TerminalScreen.swift`:

```swift
            if case .floating(let origin) = appState.config.inputBarMode {
                FloatingInputBarContainer(origin: origin)
            }
```

Add at the bottom of `TerminalScreen.swift`:

```swift
private struct FloatingInputBarContainer: View {
    @Environment(AppState.self) private var appState
    @StateObject private var keyboard = KeyboardObserver()
    let origin: CGPoint

    var body: some View {
        let yClamp = min(origin.y, max(60, keyboard.topY - 30))
        InputBar()
            .frame(maxWidth: 320)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.systemBackground))
                    .shadow(radius: 6, y: 2)
            )
            .position(x: origin.x, y: yClamp)
            .animation(.easeOut(duration: 0.2), value: yClamp)
    }
}
```

- [ ] **Step 3: Build + install + smoke test**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -3
xcrun devicectl device install app \
    --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
    /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

Manual: float the bar in the lower-third of the screen → tap the field → keyboard rises and the bar floats up to stay visible.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift \
        ios/TmuxMobile/Views/TerminalScreen.swift
git commit -m "ios: floating input bar dodges the soft keyboard

KeyboardObserver publishes the keyboard's top Y; the floating
container clamps the bar's vertical position to stay above the
keyboard (with a 30pt margin). Docked mode already gets this for
free via SwiftUI's safe-area handling.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

# Phase 4 — arc switcher

After Phase 4: swipe in from the right edge anywhere during a live session → an arc appears centred on your finger with up to 5 sessions visible. Drag along the arc to focus; release to switch; release off-arc to cancel.

## Task 13: Add `AppState.switchTo(_:)` + identity-stable TerminalHostView

**Files:**
- Modify: `ios/TmuxMobile/Models/AppState.swift`
- Modify: `ios/TmuxMobile/Views/TerminalScreen.swift`

- [ ] **Step 1: Add `switchTo(_:)`**

In `AppState.swift`, add to the "Terminal lifecycle" section (after `collapseSession`):

```swift
    /// Switch the live terminal to another session. Closes the current PTY
    /// and opens a new one for `newId`. The view layer relies on
    /// `expandedSessionId` being part of `TerminalHostView`'s SwiftUI identity
    /// so the underlying UIView is rebuilt for the new session.
    func switchTo(_ newId: Int) {
        guard newId != expandedSessionId else { return }
        expandSession(newId)   // expandSession already collapses any prior terminal
    }
```

- [ ] **Step 2: Make `TerminalHostView` identity stable by sessionId**

In `TerminalScreen.swift`, find:

```swift
                TerminalHostView(session: terminal)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
```

Replace with:

```swift
                TerminalHostView(session: terminal)
                    .id(terminal.sessionId)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
```

The `.id(terminal.sessionId)` tells SwiftUI that this view is a different instance when the session changes; the UIViewRepresentable will tear down + recreate the SwiftTerm UIView, which is exactly what we want during a switch.

- [ ] **Step 3: Build**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -3
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Models/AppState.swift \
        ios/TmuxMobile/Views/TerminalScreen.swift
git commit -m "ios: AppState.switchTo + identity-stable TerminalHostView

switchTo(_:) is just expandSession with a same-id guard. The new
.id(terminal.sessionId) on TerminalHostView makes SwiftUI rebuild
the underlying UIView on switch, so the new PTY starts cleanly
without leaking state from the old one.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 14: Arc math + data model

**Files:**
- Create: `ios/TmuxMobile/Views/ArcSwitcherModel.swift`
- Create: `ios/TmuxMobileTests/ArcSwitcherModelTests.swift`

Pure-Swift module — no view code, all unit-testable.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import TmuxMobile

final class ArcSwitcherModelTests: XCTestCase {
    private let sessions = [
        TmuxSession(id: 0, name: "a", attached: false, windows: 1),
        TmuxSession(id: 1, name: "b", attached: false, windows: 1),
        TmuxSession(id: 2, name: "c", attached: false, windows: 1),
        TmuxSession(id: 3, name: "d", attached: false, windows: 1),
        TmuxSession(id: 4, name: "e", attached: false, windows: 1),
        TmuxSession(id: 5, name: "f", attached: false, windows: 1),
        TmuxSession(id: 6, name: "g", attached: false, windows: 1),
    ]

    func testWindowSizeIsAtMostFive() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertLessThanOrEqual(model.visibleSessions.count, 5)
    }

    func testWindowCentersOnCurrent() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.visibleSessions.map(\.id), [1, 2, 3, 4, 5])
    }

    func testWindowClampsLeftWhenCurrentNearStart() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 0)
        XCTAssertEqual(model.visibleSessions.map(\.id), [0, 1, 2, 3, 4])
    }

    func testWindowClampsRightWhenCurrentNearEnd() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 6)
        XCTAssertEqual(model.visibleSessions.map(\.id), [2, 3, 4, 5, 6])
    }

    func testScrollUpAdvancesWindow() {
        var model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        model.scroll(by: 1)  // visible slides up: drop top, add bottom
        XCTAssertEqual(model.visibleSessions.map(\.id), [2, 3, 4, 5, 6])
    }

    func testScrollDownAdvancesWindow() {
        var model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        model.scroll(by: -1)
        XCTAssertEqual(model.visibleSessions.map(\.id), [0, 1, 2, 3, 4])
    }

    func testScrollClampsAtEnds() {
        var model = ArcSwitcherModel(sessions: sessions, currentId: 0)
        model.scroll(by: -5)
        XCTAssertEqual(model.visibleSessions.first?.id, 0)
    }

    func testFocusedIndexFromAngle() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        // arc spans -60° (top) to +60° (bottom), 5 items.
        // index 0 → -60°, index 4 → +60°.
        XCTAssertEqual(model.indexForAngle(degrees: -60), 0)
        XCTAssertEqual(model.indexForAngle(degrees: -30), 1)
        XCTAssertEqual(model.indexForAngle(degrees: 0), 2)
        XCTAssertEqual(model.indexForAngle(degrees: 30), 3)
        XCTAssertEqual(model.indexForAngle(degrees: 60), 4)
        // out of range clamps:
        XCTAssertEqual(model.indexForAngle(degrees: -100), 0)
        XCTAssertEqual(model.indexForAngle(degrees: 100), 4)
    }

    func testAngleForIndex() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.angleForIndex(0), -60, accuracy: 0.01)
        XCTAssertEqual(model.angleForIndex(2), 0, accuracy: 0.01)
        XCTAssertEqual(model.angleForIndex(4), 60, accuracy: 0.01)
    }

    func testFewerThanFiveSessionsAllVisible() {
        let small = Array(sessions.prefix(3))
        let model = ArcSwitcherModel(sessions: small, currentId: 1)
        XCTAssertEqual(model.visibleSessions.count, 3)
    }

    func testEmptySessions() {
        let model = ArcSwitcherModel(sessions: [], currentId: 0)
        XCTAssertTrue(model.visibleSessions.isEmpty)
    }
}
```

- [ ] **Step 2: Run them to confirm they fail**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 \
           | grep -E "(Test Suite|passed|failed|error:)" | tail -10
```

Expected: build error "Cannot find 'ArcSwitcherModel' in scope".

- [ ] **Step 3: Create `ArcSwitcherModel.swift`**

```swift
import Foundation

/// Pure-Swift model for the arc session switcher. No view code; tested in
/// isolation. Holds the visible 5-session window centred on the current
/// session, exposes angle ↔ index conversion, and supports scrolling the
/// window past the visible window when the user has >5 sessions.
struct ArcSwitcherModel {
    static let visibleCapacity = 5
    /// Total angular span of the arc, in degrees.
    static let angleSpanDegrees: Double = 120
    /// Half-span; the arc goes from -halfSpan to +halfSpan.
    static var halfSpanDegrees: Double { angleSpanDegrees / 2 }

    let sessions: [TmuxSession]
    private(set) var visibleSessions: [TmuxSession]
    private var windowStart: Int  // index into `sessions` of first visible item

    init(sessions: [TmuxSession], currentId: Int) {
        self.sessions = sessions
        if sessions.isEmpty {
            self.visibleSessions = []
            self.windowStart = 0
            return
        }
        let cap = Self.visibleCapacity
        let total = sessions.count
        if total <= cap {
            self.windowStart = 0
            self.visibleSessions = sessions
            return
        }
        let currentIdx = sessions.firstIndex(where: { $0.id == currentId }) ?? 0
        // Center the window on the current session, clamped to bounds.
        var start = currentIdx - cap / 2
        if start < 0 { start = 0 }
        if start + cap > total { start = total - cap }
        self.windowStart = start
        self.visibleSessions = Array(sessions[start..<(start + cap)])
    }

    /// Slide the visible window by `delta` items. Positive = forward
    /// (skip toward end), negative = backward. Clamps at array ends.
    mutating func scroll(by delta: Int) {
        guard sessions.count > Self.visibleCapacity else { return }
        let total = sessions.count
        var s = windowStart + delta
        if s < 0 { s = 0 }
        if s + Self.visibleCapacity > total { s = total - Self.visibleCapacity }
        windowStart = s
        visibleSessions = Array(sessions[s..<(s + Self.visibleCapacity)])
    }

    /// Snap a touch angle (degrees, where 0° = horizontal-left, -90° = up,
    /// +90° = down) to the nearest visible-index. Out-of-range clamps.
    func indexForAngle(degrees: Double) -> Int {
        guard !visibleSessions.isEmpty else { return 0 }
        let half = Self.halfSpanDegrees
        let clamped = max(-half, min(half, degrees))
        let n = visibleSessions.count
        if n == 1 { return 0 }
        // Map -half … +half to 0 … n-1.
        let normalized = (clamped + half) / Self.angleSpanDegrees   // 0…1
        let idx = Int(round(normalized * Double(n - 1)))
        return max(0, min(n - 1, idx))
    }

    /// Inverse of `indexForAngle`. Returns the angle (degrees) at which
    /// `index` is placed.
    func angleForIndex(_ index: Int) -> Double {
        let n = visibleSessions.count
        if n <= 1 { return 0 }
        let normalized = Double(index) / Double(n - 1)              // 0…1
        return normalized * Self.angleSpanDegrees - Self.halfSpanDegrees
    }
}
```

- [ ] **Step 4: Run tests**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 \
           | grep -E "(Test Suite|passed|failed|error:)" | tail -20
```

Expected: all `ArcSwitcherModelTests` pass.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Views/ArcSwitcherModel.swift \
        ios/TmuxMobileTests/ArcSwitcherModelTests.swift \
        ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "ios: ArcSwitcherModel + 11 unit tests

Pure-Swift model for the radial session switcher. Owns the 5-item
visible window, angle ↔ index mapping, and scroll-past-5 logic.
Decoupled from view so the gesture/render code in the next task
can stay thin.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 15: Build the `ArcSwitcherOverlay` view

**Files:**
- Create: `ios/TmuxMobile/Views/ArcSwitcherOverlay.swift`
- Modify: `ios/TmuxMobile/Views/TerminalScreen.swift`

- [ ] **Step 1: Create the overlay view**

```swift
import SwiftUI
import UIKit

/// Right-edge swipe-in to summon a radial session switcher.
///
/// Gesture model:
///   - DragGesture(coordinateSpace: .global). If the start point is within
///     `edgeWidth` of the right edge, the overlay enters tracking mode.
///   - During tracking, compute the angle from the start point to the current
///     finger position. Snap to the nearest visible session.
///   - If finger leaves the angular span (top/bottom), scroll the window.
///   - onEnded: if the finger is inside the arc, switch to focused session;
///     otherwise cancel.
struct ArcSwitcherOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to engage.
    static let edgeWidth: CGFloat = 24
    /// Radius of the arc in pt.
    static let radius: CGFloat = 120
    /// Angular distance past the arc edge before scroll fires.
    static let scrollThresholdDegrees: Double = 15

    @State private var anchor: CGPoint? = nil
    @State private var fingerLocation: CGPoint = .zero
    @State private var model: ArcSwitcherModel? = nil
    @State private var lastFocusedIndex: Int? = nil

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let anchor, let model {
                    // Dim the background.
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                    arcContent(anchor: anchor, model: model)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in handleChange(value, screenSize: geo.size) }
                    .onEnded { value in handleEnd(value) }
            )
            .allowsHitTesting(anchor != nil ? true : false)
        }
        // Invisible until the gesture starts — but we still need a tappable
        // edge strip to catch the gesture start. Layered separately to avoid
        // covering the terminal when idle.
        .overlay(alignment: .trailing) {
            if anchor == nil {
                Color.clear
                    .frame(width: Self.edgeWidth)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in handleChange(value, screenSize: .zero) }
                            .onEnded { value in handleEnd(value) }
                    )
            }
        }
    }

    @ViewBuilder
    private func arcContent(anchor: CGPoint, model: ArcSwitcherModel) -> some View {
        let focusedIdx = focusedIndex(anchor: anchor, finger: fingerLocation, model: model)
        ForEach(Array(model.visibleSessions.enumerated()), id: \.element.id) { idx, session in
            let angle = model.angleForIndex(idx)
            let pos = pointOnArc(anchor: anchor, angleDegrees: angle, radius: Self.radius)
            let isFocused = idx == focusedIdx
            VStack(spacing: 4) {
                Circle()
                    .fill(isFocused ? Color.accentColor : Color.gray.opacity(0.6))
                    .frame(width: isFocused ? 18 : 12, height: isFocused ? 18 : 12)
                Text(isFocused ? session.name : String(session.name.prefix(8)))
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(Color.black.opacity(isFocused ? 0.85 : 0.4))
                    )
            }
            .scaleEffect(isFocused ? 1.5 : 1.0)
            .position(pos)
            .animation(.easeOut(duration: 0.12), value: isFocused)
        }
    }

    private func handleChange(_ value: DragGesture.Value, screenSize: CGSize) {
        // Only engage if the gesture started near the right edge.
        if anchor == nil {
            let startsAtEdge: Bool = {
                if screenSize.width > 0 {
                    return value.startLocation.x >= screenSize.width - Self.edgeWidth
                }
                return true   // overlay strip already pre-filtered
            }()
            guard startsAtEdge else { return }
            anchor = value.startLocation
            let sessions = appState.sessions
            let current = appState.expandedSessionId ?? sessions.first?.id ?? 0
            model = ArcSwitcherModel(sessions: sessions, currentId: current)
            haptic.prepare()
        }
        fingerLocation = value.location
        // Possibly scroll the visible window.
        if let anchor, var m = model {
            let angle = currentAngleDegrees(anchor: anchor, finger: fingerLocation)
            if angle < -ArcSwitcherModel.halfSpanDegrees - Self.scrollThresholdDegrees {
                m.scroll(by: -1); model = m
            } else if angle > ArcSwitcherModel.halfSpanDegrees + Self.scrollThresholdDegrees {
                m.scroll(by: 1); model = m
            }
        }
        // Haptic on focus change.
        if let m = model, let anchor {
            let newFocused = focusedIndex(anchor: anchor, finger: fingerLocation, model: m)
            if newFocused != lastFocusedIndex {
                haptic.impactOccurred()
                lastFocusedIndex = newFocused
            }
        }
    }

    private func handleEnd(_ value: DragGesture.Value) {
        defer {
            anchor = nil
            model = nil
            lastFocusedIndex = nil
        }
        guard let anchor, let model else { return }
        let endAngle = currentAngleDegrees(anchor: anchor, finger: value.location)
        let distance = hypot(value.location.x - anchor.x, value.location.y - anchor.y)
        let insideArc =
            abs(endAngle) <= ArcSwitcherModel.halfSpanDegrees + 10 &&
            distance >= Self.radius * 0.4   // need to actually pull in from the edge
        guard insideArc else { return }
        let idx = focusedIndex(anchor: anchor, finger: value.location, model: model)
        guard idx >= 0 && idx < model.visibleSessions.count else { return }
        let targetId = model.visibleSessions[idx].id
        if targetId != appState.expandedSessionId {
            appState.switchTo(targetId)
        }
    }

    private func focusedIndex(anchor: CGPoint, finger: CGPoint, model: ArcSwitcherModel) -> Int {
        let angle = currentAngleDegrees(anchor: anchor, finger: finger)
        return model.indexForAngle(degrees: angle)
    }

    /// Angle from anchor to finger, in degrees. 0° = horizontal-left,
    /// negative = above, positive = below. (Matches ArcSwitcherModel's convention.)
    private func currentAngleDegrees(anchor: CGPoint, finger: CGPoint) -> Double {
        let dx = anchor.x - finger.x     // positive = finger to the left of anchor
        let dy = finger.y - anchor.y     // positive = finger below anchor
        let radians = atan2(dy, dx)
        return radians * 180 / .pi
    }

    private func pointOnArc(anchor: CGPoint, angleDegrees: Double, radius: CGFloat) -> CGPoint {
        let rad = angleDegrees * .pi / 180
        // Arc opens to the LEFT of anchor: dx is negative.
        let dx = -radius * CGFloat(cos(rad))
        let dy = radius * CGFloat(sin(rad))
        return CGPoint(x: anchor.x + dx, y: anchor.y + dy)
    }
}
```

- [ ] **Step 2: Mount it in `TerminalScreen`'s ZStack**

In `TerminalScreen.swift`, update the body to add the overlay above any floating bar:

```swift
    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                TerminalHeader(session: session, onBack: appState.collapseSession)
                Divider()
                TerminalHostView(session: terminal)
                    .id(terminal.sessionId)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if case .docked = appState.config.inputBarMode {
                    InputBar()
                }
            }
            if case .floating(let origin) = appState.config.inputBarMode {
                FloatingInputBarContainer(origin: origin)
            }
            ArcSwitcherOverlay()
        }
    }
```

- [ ] **Step 3: Build + install + smoke test**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -3
xcrun devicectl device install app \
    --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
    /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

Manual on iPad with ≥2 sessions:
1. Open a session.
2. Swipe in from the right edge → arc appears centred on finger, with up to 5 sessions arranged on a left-opening arc.
3. Move finger up/down → focused item changes; haptic tap on each transition.
4. Release on a session → terminal switches to that session.
5. Release at the right edge (back where you started) → arc disappears, no switch.
6. With >5 sessions, drag past the top/bottom of the arc → visible window scrolls through the rest.

- [ ] **Step 4: Regenerate Xcode project**

```bash
cd ios && xcodegen
```

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Views/ArcSwitcherOverlay.swift \
        ios/TmuxMobile/Views/TerminalScreen.swift \
        ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "ios: ArcSwitcherOverlay — right-edge swipe to switch sessions

Edge-detected DragGesture engages an arc-shaped overlay anchored
at the finger. Items sit on a 120pt-radius, 120°-span arc opening
left. Focused item is at the angle nearest the finger; release
commits to that session via AppState.switchTo. Past the arc edges
the window scrolls through the remaining sessions. UIKit haptic
feedback on each focus change.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

# Phase 5 — Mac-side cleanup

After Phase 5: the Mac directory is empty except for a stub README + an uninstall script for users who previously installed the daemon.

## Task 16: Write `mac/uninstall.sh`

**Files:**
- Modify: `mac/uninstall.sh` (already exists from previous install path)

- [ ] **Step 1: Read the current uninstall.sh to see what's there**

```bash
cat mac/uninstall.sh
```

- [ ] **Step 2: Replace with a comprehensive uninstall**

```bash
cat > mac/uninstall.sh <<'EOF'
#!/usr/bin/env bash
# tmux-mobile uninstaller.
#
# Removes the launchd plist, the data directory, and (with --purge) the
# .zshenv PATH patch installed by earlier versions. Safe to run multiple
# times — every step is idempotent.

set -euo pipefail

LABEL="com.user.tmux-mobile.scanner"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
DATA_DIR="$HOME/Library/Application Support/tmux-mobile"
CLI_DIR="$HOME/.tmux-mobile"
ZSHENV="$HOME/.zshenv"
MARKER="# tmux-mobile: ensure SSH non-interactive sessions can find CLI + tmux"

purge=false
if [[ "${1:-}" == "--purge" ]]; then
    purge=true
fi

echo "Unloading launchd job (if loaded)..."
launchctl bootout "gui/$(id -u)" "$PLIST_PATH" 2>/dev/null || \
    launchctl unload "$PLIST_PATH" 2>/dev/null || true

if [[ -f "$PLIST_PATH" ]]; then
    echo "Removing $PLIST_PATH"
    rm -f "$PLIST_PATH"
fi

if [[ -d "$DATA_DIR" ]]; then
    echo "Removing $DATA_DIR"
    rm -rf "$DATA_DIR"
fi

if [[ -d "$CLI_DIR" ]]; then
    echo "Removing $CLI_DIR"
    rm -rf "$CLI_DIR"
fi

if $purge; then
    if [[ -f "$ZSHENV" ]] && grep -qF "$MARKER" "$ZSHENV"; then
        echo "Stripping tmux-mobile PATH patch from $ZSHENV"
        # Remove the marker line and the export line right after it.
        tmpfile="$(mktemp)"
        awk -v m="$MARKER" '
            $0 == m { skip = 1; next }
            skip == 1 { skip = 0; next }
            { print }
        ' "$ZSHENV" > "$tmpfile"
        mv "$tmpfile" "$ZSHENV"
    fi
fi

echo "Done. tmux-mobile is uninstalled."
$purge || echo "Pass --purge to also strip the .zshenv PATH patch."
EOF
chmod +x mac/uninstall.sh
```

- [ ] **Step 3: Run the uninstaller dry-run** (locally — this is the user's own machine)

```bash
bash mac/uninstall.sh
```

You should see the daemon stop, the plist file disappear, and the data dir get cleaned. (If nothing was installed, all steps are no-ops.)

- [ ] **Step 4: Commit**

```bash
git add mac/uninstall.sh
git commit -m "mac: complete uninstall.sh — plist, data dir, .zshenv patch (--purge)

Unloads the launchd job, removes the plist + data dir + ~/.tmux-mobile
CLI symlinks. With --purge also strips the PATH-patch block from
~/.zshenv that earlier installs added. Idempotent.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 17: Delete the Mac daemon, CLI, dashboard, and plist

**Files:**
- Delete: `mac/scanner.py`, `mac/common.py`, `mac/dashboard.sh`, `mac/install.sh`, `mac/tmux-mobile`, `mac/com.user.tmux-mobile.scanner.plist`
- Delete: `mac/tests/` (Python tests for the deleted code)
- Modify: `mac/README.md` (stub)

- [ ] **Step 1: List what we're about to delete**

```bash
ls -la mac/
```

- [ ] **Step 2: Run uninstall first to be safe**

```bash
bash mac/uninstall.sh --purge
```

- [ ] **Step 3: Delete the Python daemon + CLI + supporting files**

```bash
rm -f mac/scanner.py mac/common.py mac/dashboard.sh mac/install.sh mac/tmux-mobile
rm -f mac/com.user.tmux-mobile.scanner.plist
rm -rf mac/tests
```

- [ ] **Step 4: Rewrite `mac/README.md` as a stub**

```bash
cat > mac/README.md <<'EOF'
# Mac side: nothing to install

Live tmux mobile no longer requires anything on the Mac. The iPad
app talks directly to your Mac's tmux over SSH.

Prerequisites (you almost certainly already have these):

- **tmux installed.** Any version. `brew install tmux` if needed.
- **SSH enabled.** *System Settings → General → Sharing → Remote
  Login → on.*

That's it. The iPad app handles PATH internally by prefixing each
command with `PATH=/opt/homebrew/bin:/usr/local/bin:$PATH`, so it
finds tmux regardless of your shell config.

## Cleaning up an old install

If you previously installed the Python scanner daemon (`install.sh`
in an older version), run:

```bash
./uninstall.sh --purge
```

This unloads the launchd job, removes its plist + data dir + the
`~/.tmux-mobile` CLI directory, and strips the PATH patch that was
appended to `~/.zshenv`. After that, nothing about tmux-mobile
remains on the Mac side.
EOF
```

- [ ] **Step 5: Commit**

```bash
git add mac/
git commit -m "mac: delete scanner daemon, CLI, plist, dashboard

The iPad now drives tmux directly via SSH. The Python daemon, the
launchd job, the dashboard script, and the tmux-mobile CLI all
become dead code. uninstall.sh stays so existing users can clean
up. README is a stub explaining the new (zero) setup story.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

## Task 18: Update top-level README + final verification

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Read the current top-level README**

```bash
cat README.md
```

- [ ] **Step 2: Update it to reflect the no-daemon model**

The current README probably refers to the daemon installation steps. Edit those out. The replacement section:

```markdown
## Setup

**On your Mac:** install `tmux` if you don't have it (`brew install tmux`)
and turn on Remote Login in System Settings → General → Sharing. That's all.

**On your iPad:** install TmuxMobile (the iOS app). Open Settings and
enter your Mac's IP / username / password. The app connects via SSH and
runs `tmux` directly — no daemon needed.

(If you previously installed the Python daemon from an older version of
this repo, run `mac/uninstall.sh --purge` to clean it up.)
```

Replace any references to `install.sh`, scanner.py, launchd, etc. with the above.

- [ ] **Step 3: Final iPad smoke test**

```bash
xcodebuild -project ios/TmuxMobile.xcodeproj -scheme TmuxMobile \
           -destination 'generic/platform=iOS' \
           -configuration Debug \
           -derivedDataPath /tmp/tmuxmobile-build build 2>&1 \
           | grep -E "(error:|BUILD)" | tail -3
xcrun devicectl device install app \
    --device 38A98258-C7AF-55BD-A792-090111FBB6D1 \
    /tmp/tmuxmobile-build/Build/Products/Debug-iphoneos/TmuxMobile.app
```

Manual end-to-end checks:
1. App opens to session list. Pull to refresh — list updates.
2. Create a session → appears.
3. Tap a session → full-screen terminal with header + input bar.
4. Run `vim foo.txt` → editor renders correctly. Arrow keys work.
5. Esc out, type in the input bar, send → text appears in tmux.
6. Hold mic → say a phrase → release → transcript fills field.
7. Long-press the input bar's ≡ handle, drag → bar floats. Double-tap → re-docks.
8. Swipe in from the right edge → arc switcher appears. Pick another session.
9. Tap `←` or `Done` → back to list.

- [ ] **Step 4: Commit**

```bash
git add README.md
git commit -m "docs: top-level README reflects no-daemon setup

Replaces the daemon install instructions with the new (much shorter)
setup story: install tmux, enable Remote Login, enter credentials in
the app. Notes the uninstall path for legacy daemon installs.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```
