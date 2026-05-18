# SSH 直连终端 + 显式激活模型 + UI 重整 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 iOS TmuxMobile app 里加入 SSH 直连终端 row、用显式激活模型取代自动 LRU warm pool、把抽屉顶部 "+" 改成底部浮起按钮、把 44pt 横标题栏改成浮起 capsule、给 arc switcher 加实时预览、重整 InputBar 左侧布局。

**Architecture:** 引入 `enum WarmKey { case tmux(Int), case direct(UUID) }` 统一 active session 标识，`TerminalSession` 加 `mode` 参数支持 tmux-attach 和 direct-shell 两种启动路径。AppState 拆 `expandSession` 为 `activate / enter / deactivate` 三个动作。视图层把 row 拆出 dot hit area + 主区域两个独立 tap target；标题栏 morph 到一个 32pt capsule；popup 通过 sheet 呈现。

**Tech Stack:** Swift 5.9 / SwiftUI / iOS 17+ / Citadel SSH / SwiftTerm / XCTest

**Spec:** `docs/superpowers/specs/2026-05-18-ssh-terminal-design.md`

---

## File Structure

### New files

| Path | Purpose |
|---|---|
| `TmuxMobile/Models/WarmKey.swift` | `enum WarmKey: Hashable` |
| `TmuxMobile/Models/DirectShell.swift` | `struct DirectShell: Identifiable, Hashable` |
| `TmuxMobile/Models/TerminalMode.swift` | `enum TerminalMode` for TerminalSession startup |
| `TmuxMobile/Views/CapsuleTitleBar.swift` | 浮起 capsule，含右侧 toggle icon |
| `TmuxMobile/Views/BottomCreateButton.swift` | 底部浮起 "+ 新建" 按钮 |
| `TmuxMobile/Views/SessionRowView.swift` | row 的 dot + content 拆分版本（替代 DrawerListView 内的 SessionRow） |
| `TmuxMobile/Views/PopupTerminalView.swift` | 弹窗 sheet 内容 |
| `TmuxMobile/Views/NewSessionTypeSheet.swift` | "新建 tmux / 新建 SSH 直连" 二选一 sheet |
| `TmuxMobile/Views/NewDirectShellSheet.swift` | SSH 直连参数收集 sheet |
| `TmuxMobileTests/WarmKeyTests.swift` | `WarmKey` 单元测试 |
| `TmuxMobileTests/DirectShellTests.swift` | `DirectShell` 单元测试 |
| `TmuxMobileTests/AppStateActivationTests.swift` | 激活状态机 |
| `TmuxMobileTests/AppStatePopupTests.swift` | popup 生命周期 |

### Modified files

| Path | What changes |
|---|---|
| `TmuxMobile/Networking/TerminalSession.swift` | 加 `mode: TerminalMode` 参数；分流启动 payload |
| `TmuxMobile/Models/AppState.swift` | 把 `activeTerminalId: Int?` 升级 `activeKey: WarmKey?`；`warmTerminals` key 类型同步；加 `directShells / popupTerminal / arcPreviewKey`；拆 `expandSession` 为三个动作；`evictIfNeeded` no-op |
| `TmuxMobile/Views/DrawerListView.swift` | 重写 sessionList 渲染（合并 entries）；用 SessionRowView + BottomCreateButton + CapsuleTitleBar 替换原 chrome；ZStack display key 改用 `arcPreviewKey ?? activeKey` |
| `TmuxMobile/Views/ArcSwitcherOverlay.swift` | 输入源改为 `activationOrder`；拖拽中写 `arcPreviewKey` |
| `TmuxMobile/Views/ArcSwitcherModel.swift` | 数据源从 `[TmuxSession]` 变为 `[WarmKey]`；focusedKey 接口 |
| `TmuxMobile/Views/InputBar.swift` | 移除左侧 `keyboardControlStack`；键盘按钮 40×40 单独；⛶ 放到 textFieldArea 内左上角 |
| `TmuxMobile/Views/ScrollbackWheelOverlay.swift` | direct mode 下 `body` 返回 `EmptyView()` |
| `TmuxMobile/Views/TerminalHostView.swift` | 接受 `TerminalSession` 不变；视图层透明度/hit testing 由父决定 |
| `TmuxMobile/ContentView.swift` | 不变 |
| `TmuxMobileTests/ArcSwitcherModelTests.swift` | 改用 `[WarmKey]` 数据源 |
| `TmuxMobileTests/ModelTests.swift` | 加 DirectShell 编码测试 |
| `project.yml` | 把新文件加入 sources（实际由 xcodegen 自动 glob 现有目录） |

### Files NOT touched

- `TmuxMobile/Networking/SSHClient.swift`
- `TmuxMobile/Networking/SSHTmuxClient.swift`
- `TmuxMobile/Networking/SFTPTransferClient.swift`
- `TmuxMobile/Storage/*.swift`
- `TmuxMobile/Voice/*.swift`
- `TmuxMobile/Models/ConnectionConfig.swift`（除可能 deprecate 注释）
- `TmuxMobile/Models/Session.swift`
- `TmuxMobile/Models/FileTransfer.swift`
- `TmuxMobile/Models/TransferManager.swift`
- `TmuxMobile/Views/SettingsView.swift`
- `TmuxMobile/Views/ConnectionStatusBar.swift`
- `TmuxMobile/Views/ServerFileBrowser.swift`
- `TmuxMobile/Views/TransferProgressOverlay.swift`
- `TmuxMobile/Views/InputTextView.swift`

---

## Phase 1: 纯数据类型

新增三个 pure-Swift 类型，先做 TDD。

### Task 1.1: WarmKey

**Files:**
- Create: `TmuxMobile/Models/WarmKey.swift`
- Test: `TmuxMobileTests/WarmKeyTests.swift`

- [ ] **Step 1.1.1: Write failing test**

Create `TmuxMobileTests/WarmKeyTests.swift`:

```swift
import XCTest
@testable import TmuxMobile

final class WarmKeyTests: XCTestCase {
    func testTmuxKeyEqualityBySessionId() {
        XCTAssertEqual(WarmKey.tmux(3), WarmKey.tmux(3))
        XCTAssertNotEqual(WarmKey.tmux(3), WarmKey.tmux(4))
    }

    func testDirectKeyEqualityByUuid() {
        let id = UUID()
        XCTAssertEqual(WarmKey.direct(id), WarmKey.direct(id))
        XCTAssertNotEqual(WarmKey.direct(UUID()), WarmKey.direct(UUID()))
    }

    func testTmuxAndDirectNeverEqualEvenWithSameNumeric() {
        XCTAssertNotEqual(WarmKey.tmux(0), WarmKey.direct(UUID()))
    }

    func testHashableUsableInDictionary() {
        var dict: [WarmKey: String] = [:]
        dict[.tmux(1)] = "tmux-1"
        dict[.direct(UUID())] = "direct"
        XCTAssertEqual(dict.count, 2)
    }

    func testTmuxSessionIdAccessor() {
        XCTAssertEqual(WarmKey.tmux(7).tmuxSessionId, 7)
        XCTAssertNil(WarmKey.direct(UUID()).tmuxSessionId)
    }

    func testDirectUuidAccessor() {
        let id = UUID()
        XCTAssertEqual(WarmKey.direct(id).directShellId, id)
        XCTAssertNil(WarmKey.tmux(0).directShellId)
    }

    func testIsTmuxIsDirect() {
        XCTAssertTrue(WarmKey.tmux(0).isTmux)
        XCTAssertFalse(WarmKey.tmux(0).isDirect)
        XCTAssertTrue(WarmKey.direct(UUID()).isDirect)
        XCTAssertFalse(WarmKey.direct(UUID()).isTmux)
    }
}
```

- [ ] **Step 1.1.2: Run test to verify it fails**

```bash
cd /Users/ant/apple/ios
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/WarmKeyTests 2>&1 | tail -20
```

Expected: build failure ("Cannot find 'WarmKey' in scope")

- [ ] **Step 1.1.3: Implement WarmKey**

Create `TmuxMobile/Models/WarmKey.swift`:

```swift
import Foundation

/// Identifies an activatable session in the app: either a server-side tmux
/// session (addressed by its `$N` numeric id) or an app-local direct SSH
/// shell row (addressed by a UUID).
///
/// Replaces the bare `Int` session id that earlier code used everywhere as
/// "the active session". Letting both kinds coexist in the same dictionary
/// keys and same active-slot avoids parallel state.
enum WarmKey: Hashable {
    case tmux(Int)
    case direct(UUID)

    var tmuxSessionId: Int? {
        if case .tmux(let id) = self { return id }
        return nil
    }

    var directShellId: UUID? {
        if case .direct(let id) = self { return id }
        return nil
    }

    var isTmux: Bool {
        if case .tmux = self { return true }
        return false
    }

    var isDirect: Bool {
        if case .direct = self { return true }
        return false
    }
}
```

- [ ] **Step 1.1.4: Run test to verify it passes**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/WarmKeyTests 2>&1 | tail -20
```

Expected: all 7 tests pass.

- [ ] **Step 1.1.5: Commit**

```bash
git add TmuxMobile/Models/WarmKey.swift TmuxMobileTests/WarmKeyTests.swift
git commit -m "$(cat <<'EOF'
ios: add WarmKey enum for unified session identity

Pure type covering both tmux and direct-shell rows as a single key
into the active-pool dictionaries. Spec § 3.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

### Task 1.2: DirectShell

**Files:**
- Create: `TmuxMobile/Models/DirectShell.swift`
- Test: `TmuxMobileTests/DirectShellTests.swift`

- [ ] **Step 1.2.1: Write failing test**

Create `TmuxMobileTests/DirectShellTests.swift`:

```swift
import XCTest
@testable import TmuxMobile

final class DirectShellTests: XCTestCase {
    func testIdentifiable() {
        let a = DirectShell(id: UUID(), name: "shell", initialCwd: nil)
        XCTAssertEqual(a.id, a.id)
    }

    func testHashableUsableInSet() {
        let id1 = UUID(), id2 = UUID()
        let set: Set<DirectShell> = [
            DirectShell(id: id1, name: "a", initialCwd: nil),
            DirectShell(id: id2, name: "b", initialCwd: "/tmp"),
            DirectShell(id: id1, name: "a", initialCwd: nil),
        ]
        XCTAssertEqual(set.count, 2)
    }

    func testNameMutable() {
        var s = DirectShell(id: UUID(), name: "old", initialCwd: nil)
        s.name = "new"
        XCTAssertEqual(s.name, "new")
    }

    func testInitialCwdOptional() {
        let none = DirectShell(id: UUID(), name: "a", initialCwd: nil)
        let some = DirectShell(id: UUID(), name: "b", initialCwd: "/home/me")
        XCTAssertNil(none.initialCwd)
        XCTAssertEqual(some.initialCwd, "/home/me")
    }
}
```

- [ ] **Step 1.2.2: Run test to verify it fails**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/DirectShellTests 2>&1 | tail -10
```

Expected: "Cannot find 'DirectShell' in scope".

- [ ] **Step 1.2.3: Implement DirectShell**

Create `TmuxMobile/Models/DirectShell.swift`:

```swift
import Foundation

/// One row in the drawer that represents a "direct SSH terminal":
/// an SSH PTY running a fresh shell (not tmux-attached). Identified by
/// a stable UUID. Holds only the row-level metadata — the live PTY is
/// owned by `TerminalSession` in the warm pool when activated.
///
/// Intentionally NOT `Codable` — direct shells do not persist across app
/// launches (per spec § 3 + 9).
struct DirectShell: Identifiable, Hashable {
    let id: UUID
    var name: String
    var initialCwd: String?
}
```

- [ ] **Step 1.2.4: Run test to verify it passes**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/DirectShellTests 2>&1 | tail -10
```

Expected: all 4 tests pass.

- [ ] **Step 1.2.5: Commit**

```bash
git add TmuxMobile/Models/DirectShell.swift TmuxMobileTests/DirectShellTests.swift
git commit -m "$(cat <<'EOF'
ios: add DirectShell row model

In-memory row metadata for SSH direct terminals. UUID-identified,
not Codable (no persistence). Spec § 3.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

### Task 1.3: TerminalMode

**Files:**
- Create: `TmuxMobile/Models/TerminalMode.swift`

No new tests — this enum is consumed by `TerminalSession` which is integration-tested manually.

- [ ] **Step 1.3.1: Implement TerminalMode**

Create `TmuxMobile/Models/TerminalMode.swift`:

```swift
import Foundation

/// How a `TerminalSession` should bootstrap once the PTY is negotiated.
///
/// - `.tmuxAttach(sessionId:)` — write `tmux attach -t '$N'\n` as the
///   first payload. Used by every row that comes from `tmux ls`.
/// - `.directShell(initialCwd:)` — let the default login shell run.
///   If `initialCwd` is non-nil, prefix it with `cd '<path>'; clear\n`
///   so the terminal lands cleanly in the requested directory.
enum TerminalMode: Equatable {
    case tmuxAttach(sessionId: Int)
    case directShell(initialCwd: String?)
}
```

- [ ] **Step 1.3.2: Build to verify it compiles**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 1.3.3: Commit**

```bash
git add TmuxMobile/Models/TerminalMode.swift
git commit -m "$(cat <<'EOF'
ios: add TerminalMode enum for session startup strategy

Drives whether TerminalSession writes "tmux attach" or a "cd; clear"
prefix after PTY negotiation. Spec § 4.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 2: TerminalSession 加 mode 参数

只改 `TerminalSession.swift`。callers 仍传当前的 tmux 路径，下个 phase 才接入 direct。

### Task 2.1: 接入 mode 参数

**Files:**
- Modify: `TmuxMobile/Networking/TerminalSession.swift`

- [ ] **Step 2.1.1: 改 init 签名 + 启动 payload 分流**

In `TmuxMobile/Networking/TerminalSession.swift`, replace the `sessionId` property and `init` with mode-driven equivalents:

Find (lines 22-48):
```swift
@MainActor
final class TerminalSession {
    let sessionId: Int

    /// Bytes received from the remote PTY (stdout + stderr merged).
    var onBytes: ((Data) -> Void)?
    /// Fired once when the session ends. `error` is nil on a clean close.
    var onClose: ((Error?) -> Void)?

    private let config: ConnectionConfig
    private let password: String

    private var client: Citadel.SSHClient?
    private var outbound: TTYStdinWriter?
    private var task: Task<Void, Never>?
    private var closeContinuation: AsyncStream<Void>.Continuation?
    private var hasFiredOnClose = false

    /// True once the SSH PTY is negotiated and ready to accept input. The
    /// view layer can use this to avoid prematurely consuming the user's
    /// input when the PTY hasn't been established yet.
    var isReady: Bool { outbound != nil }

    init(sessionId: Int, config: ConnectionConfig, password: String) {
        self.sessionId = sessionId
        self.config = config
        self.password = password
    }
```

Replace with:
```swift
@MainActor
final class TerminalSession {
    let mode: TerminalMode

    /// Bytes received from the remote PTY (stdout + stderr merged).
    var onBytes: ((Data) -> Void)?
    /// Fired once when the session ends. `error` is nil on a clean close.
    var onClose: ((Error?) -> Void)?

    private let config: ConnectionConfig
    private let password: String

    private var client: Citadel.SSHClient?
    private var outbound: TTYStdinWriter?
    private var task: Task<Void, Never>?
    private var closeContinuation: AsyncStream<Void>.Continuation?
    private var hasFiredOnClose = false

    /// True once the SSH PTY is negotiated and ready to accept input. The
    /// view layer can use this to avoid prematurely consuming the user's
    /// input when the PTY hasn't been established yet.
    var isReady: Bool { outbound != nil }

    /// Convenience for callers that just want the tmux session number when
    /// `mode == .tmuxAttach`.
    var tmuxSessionId: Int? {
        if case .tmuxAttach(let sid) = mode { return sid }
        return nil
    }

    init(mode: TerminalMode, config: ConnectionConfig, password: String) {
        self.mode = mode
        self.config = config
        self.password = password
    }
```

- [ ] **Step 2.1.2: 替换启动 payload 分流**

Find (around line 86-94):
```swift
                try await client.withPTY(req) { inbound, outbound in
                    await MainActor.run { self?.outbound = outbound }

                    // First input: attach to the requested tmux session.
                    let attachCmd = "tmux attach -t \(shellSingleQuote("$\(sid)"))\n"
                    var attachBuf = ByteBuffer()
                    attachBuf.writeBytes(attachCmd.utf8)
                    try await outbound.write(attachBuf)
```

Replace `let sid = sessionId` near line 54 first. Find:
```swift
    func start(cols: Int, rows: Int) {
        guard task == nil else { return }
        let sid = sessionId
        let cfg = config
        let pw = password
```

Replace with:
```swift
    func start(cols: Int, rows: Int) {
        guard task == nil else { return }
        let modeCopy = mode
        let cfg = config
        let pw = password
```

Then in the `withPTY` block, replace the `attachCmd` section with:
```swift
                try await client.withPTY(req) { inbound, outbound in
                    await MainActor.run { self?.outbound = outbound }

                    // First input depends on mode.
                    let bootstrap: String?
                    switch modeCopy {
                    case .tmuxAttach(let sid):
                        bootstrap = "tmux attach -t \(shellSingleQuote("$\(sid)"))\n"
                    case .directShell(let cwd):
                        if let cwd, !cwd.isEmpty {
                            bootstrap = "cd \(shellSingleQuote(cwd)); clear\n"
                        } else {
                            bootstrap = nil
                        }
                    }
                    if let bootstrap {
                        var buf = ByteBuffer()
                        buf.writeBytes(bootstrap.utf8)
                        try await outbound.write(buf)
                    }
```

- [ ] **Step 2.1.3: 适配 AppState 唯一 caller（暂时保留 sessionId 旧 API surface）**

We don't want to break AppState yet — that's phase 3. Apply a backward-compatible bridge: add a convenience initializer that AppState's existing `expandSession` can keep calling.

Append after the new `init` above (before `start`):
```swift
    /// Backward-compatible convenience for the (now-legacy) tmux-only init
    /// site. Once AppState is migrated to WarmKey, this can be removed.
    convenience init(sessionId: Int, config: ConnectionConfig, password: String) {
        self.init(mode: .tmuxAttach(sessionId: sessionId), config: config, password: password)
    }

    /// Backward-compatible sessionId accessor (tmux-only).
    var sessionId: Int { tmuxSessionId ?? -1 }
```

- [ ] **Step 2.1.4: Build to verify nothing broke**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 2.1.5: Run existing tests to verify no regression**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -20
```

Expected: all tests pass (new + existing).

- [ ] **Step 2.1.6: Commit**

```bash
git add TmuxMobile/Networking/TerminalSession.swift
git commit -m "$(cat <<'EOF'
ios: TerminalSession — mode-driven startup payload

Add TerminalMode parameter (tmuxAttach vs directShell). Direct mode
optionally injects "cd <cwd>; clear" after PTY negotiation. Keep
backward-compat convenience init/accessor for AppState until phase 3.

Spec § 4.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 3: AppState — 字段迁移 + 激活动作

### Task 3.1: 升级 activeTerminalId / warmTerminals 类型到 WarmKey

**Files:**
- Modify: `TmuxMobile/Models/AppState.swift`
- Modify: `TmuxMobile/Views/DrawerListView.swift`
- Modify: `TmuxMobile/Views/ArcSwitcherOverlay.swift`
- Modify: `TmuxMobile/Views/ScrollbackWheelOverlay.swift`

This phase is the broadest type-rename. Approach: change AppState fields + all call sites in one commit. Use grep to find every reference.

- [ ] **Step 3.1.1: 改 AppState 字段**

In `TmuxMobile/Models/AppState.swift`, around line 47:

Find:
```swift
    var activeTerminalId: Int? = nil
```

Replace with:
```swift
    var activeKey: WarmKey? = nil

    /// Backward-compat alias — returns the tmux session id if active is tmux.
    var activeTerminalId: Int? {
        activeKey?.tmuxSessionId
    }
```

Find (around line 53):
```swift
    var warmTerminals: [Int: TerminalSession] = [:]
```

Replace with:
```swift
    var warmTerminals: [WarmKey: TerminalSession] = [:]
```

Find (around line 58):
```swift
    private(set) var warmOrder: [Int] = []
```

Replace with:
```swift
    private(set) var activationOrder: [WarmKey] = []

    /// Backward-compat alias.
    var warmOrder: [Int] { activationOrder.compactMap { $0.tmuxSessionId } }
```

Find (around line 60-67):
```swift
    /// Backward-compat alias for code that still reads `expandedSessionId`.
    var expandedSessionId: Int? { activeTerminalId }

    /// The currently-displayed warm terminal, if any.
    var activeTerminal: TerminalSession? {
        guard let id = activeTerminalId else { return nil }
        return warmTerminals[id]
    }
```

Replace with:
```swift
    /// Backward-compat alias.
    var expandedSessionId: Int? { activeTerminalId }

    /// The currently-displayed warm terminal, if any.
    var activeTerminal: TerminalSession? {
        guard let key = activeKey else { return nil }
        return warmTerminals[key]
    }
```

- [ ] **Step 3.1.2: 改 expandSession / closeWarm / collapseSession / switchTo / isWarm 等以适配 WarmKey**

Find `expandSession(_ sessionId: Int)` (around line 418-442):
```swift
    func expandSession(_ sessionId: Int) {
        if activeTerminalId == sessionId { return }
        if warmTerminals[sessionId] != nil {
            activeTerminalId = sessionId
            touchLRU(sessionId)
            return
        }
        let session = TerminalSession(
            sessionId: sessionId,
            config: config,
            password: currentPassword()
        )
        session.onClose = { [weak self] _ in
            guard let self else { return }
            self.warmTerminals.removeValue(forKey: sessionId)
            self.warmOrder.removeAll { $0 == sessionId }
            if self.activeTerminalId == sessionId {
                self.activeTerminalId = nil
            }
        }
        warmTerminals[sessionId] = session
        warmOrder.append(sessionId)
        activeTerminalId = sessionId
        evictIfNeeded()
    }
```

Replace with:
```swift
    /// Legacy: bring a tmux session to the foreground (auto-warming if
    /// needed). Phase 4 will deprecate this in favour of activate/enter.
    func expandSession(_ sessionId: Int) {
        let key = WarmKey.tmux(sessionId)
        if activeKey == key { return }
        if warmTerminals[key] != nil {
            activeKey = key
            touchLRU(key)
            return
        }
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: sessionId),
            config: config,
            password: currentPassword()
        )
        session.onClose = { [weak self] _ in
            guard let self else { return }
            self.warmTerminals.removeValue(forKey: key)
            self.activationOrder.removeAll { $0 == key }
            if self.activeKey == key {
                self.activeKey = nil
            }
        }
        warmTerminals[key] = session
        activationOrder.append(key)
        activeKey = key
        evictIfNeeded()
    }
```

Find `collapseSession` (around line 446-448):
```swift
    func collapseSession() {
        activeTerminalId = nil
    }
```

Replace with:
```swift
    func collapseSession() {
        activeKey = nil
    }
```

Find `closeWarm(_ sessionId: Int)` (around line 465-473):
```swift
    func closeWarm(_ sessionId: Int) {
        guard let t = warmTerminals[sessionId] else { return }
        t.close()
        warmTerminals.removeValue(forKey: sessionId)
        warmOrder.removeAll { $0 == sessionId }
        if activeTerminalId == sessionId {
            activeTerminalId = nil
        }
    }
```

Replace with:
```swift
    func closeWarm(_ sessionId: Int) {
        deactivate(.tmux(sessionId))
    }

    /// Tear down a specific warm session by key.
    func deactivate(_ key: WarmKey) {
        guard let t = warmTerminals[key] else { return }
        t.close()
        warmTerminals.removeValue(forKey: key)
        activationOrder.removeAll { $0 == key }
        if activeKey == key {
            activeKey = nil
        }
    }
```

Find `switchTo` and `isWarm` (around line 477-484):
```swift
    func switchTo(_ newId: Int) {
        expandSession(newId)
    }

    func isWarm(_ sessionId: Int) -> Bool {
        warmTerminals[sessionId] != nil
    }
```

Replace with:
```swift
    func switchTo(_ newId: Int) {
        expandSession(newId)
    }

    /// True if a tmux session has a warm PTY.
    func isWarm(_ sessionId: Int) -> Bool {
        warmTerminals[.tmux(sessionId)] != nil
    }

    /// True if any key (tmux or direct) is currently activated.
    func isWarm(_ key: WarmKey) -> Bool {
        warmTerminals[key] != nil
    }
```

Find `touchLRU` and `evictIfNeeded` (around line 486-498):
```swift
    private func touchLRU(_ id: Int) {
        warmOrder.removeAll { $0 == id }
        warmOrder.append(id)
    }

    private func evictIfNeeded() {
        let limit = max(1, config.maxWarmSessions)
        while warmTerminals.count > limit {
            // Drop the oldest entry that isn't currently in the foreground.
            guard let oldest = warmOrder.first(where: { $0 != activeTerminalId }) else { break }
            closeWarm(oldest)
        }
    }
```

Replace with:
```swift
    private func touchLRU(_ key: WarmKey) {
        activationOrder.removeAll { $0 == key }
        activationOrder.append(key)
    }

    /// LRU eviction was used while warm-pool was implicit; with explicit
    /// activation (spec § 3) the user decides what's warm. Kept as a no-op
    /// to avoid breaking existing call sites — remove in a follow-up clean.
    private func evictIfNeeded() {
        // Intentional no-op; see spec § 3 / 9.
    }
```

Find `tearDownAllWarm` (around line 500-506):
```swift
    private func tearDownAllWarm() {
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        warmOrder.removeAll()
        activeTerminalId = nil
        inScrollback = false
    }
```

Replace with:
```swift
    private func tearDownAllWarm() {
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        activationOrder.removeAll()
        activeKey = nil
        inScrollback = false
    }
```

- [ ] **Step 3.1.3: 适配 DrawerListView**

In `TmuxMobile/Views/DrawerListView.swift`, find the `activeIndex` computed property (around line 22-25):
```swift
    private var activeIndex: Int? {
        guard let id = appState.activeTerminalId else { return nil }
        return appState.sessions.firstIndex(where: { $0.id == id })
    }
```

This stays the same — `activeTerminalId` is now a back-compat alias. No change needed.

Find the warm pool ForEach (around line 286-298):
```swift
            ZStack {
                ForEach(appState.warmOrder, id: \.self) { id in
                    if let terminal = appState.warmTerminals[id] {
                        TerminalHostView(
                            session: terminal,
                            isActive: id == appState.activeTerminalId
                        )
                        .id(id)
                        .opacity(id == appState.activeTerminalId ? 1 : 0)
                        .allowsHitTesting(id == appState.activeTerminalId)
                    }
                }
            }
```

Replace with:
```swift
            ZStack {
                ForEach(appState.activationOrder, id: \.self) { key in
                    if let terminal = appState.warmTerminals[key] {
                        TerminalHostView(
                            session: terminal,
                            isActive: key == appState.activeKey
                        )
                        .id(key)
                        .opacity(key == appState.activeKey ? 1 : 0)
                        .allowsHitTesting(key == appState.activeKey)
                    }
                }
            }
```

- [ ] **Step 3.1.4: 适配 ArcSwitcherOverlay**

Read `TmuxMobile/Views/ArcSwitcherOverlay.swift` to find any references to `activeTerminalId`, `warmOrder`, `warmTerminals`, or `expandedSessionId`. Update sites to use `activeKey` / `activationOrder` / `warmTerminals[WarmKey]` as appropriate. The exact edits depend on the file's current shape — apply minimal changes to compile.

If the overlay still uses tmux-Int session ids (e.g., `appState.switchTo(targetId)`), keep it as-is for now — it still works through the legacy `switchTo(_:Int)` API. Phase 9 will rewrite this layer for activated-only filter + preview.

- [ ] **Step 3.1.5: 适配 ScrollbackWheelOverlay**

Same approach. If it reads `appState.activeTerminalId` or `appState.activeTerminal`, those still work via aliases.

- [ ] **Step 3.1.6: Build to verify everything compiles**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -20
```

If there are compile errors, address each one — they should all be in view code that reads the old Int-based fields. The fix is either:
- Read from the back-compat `activeTerminalId` / `warmOrder` aliases (no change at call site)
- Migrate to `activeKey` / `activationOrder` (cleaner)

Use the back-compat aliases unless the change is straightforward.

- [ ] **Step 3.1.7: Run tests**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: all tests pass.

- [ ] **Step 3.1.8: Commit**

```bash
git add TmuxMobile/Models/AppState.swift TmuxMobile/Views/
git commit -m "$(cat <<'EOF'
ios: AppState — upgrade activeTerminalId/warmTerminals to WarmKey

Replace bare Int session id with WarmKey enum. Backward-compat aliases
(activeTerminalId, warmOrder, expandedSessionId) preserve existing call
sites. evictIfNeeded becomes a no-op — warm pool now user-controlled.
deactivate(WarmKey) exposed publicly.

Spec § 3.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

### Task 3.2: AppState — activate / enter 拆分 + 测试

**Files:**
- Modify: `TmuxMobile/Models/AppState.swift`
- Create: `TmuxMobileTests/AppStateActivationTests.swift`

- [ ] **Step 3.2.1: 加 activate / enter 方法**

In `TmuxMobile/Models/AppState.swift`, after `expandSession` (around line 442), append:

```swift
    /// Open a warm PTY for the given key. Idempotent — if already warm,
    /// does nothing. Does NOT bring the session to the foreground (use
    /// `enter` for that).
    ///
    /// For tmux: opens an SSH PTY and runs `tmux attach`.
    /// For direct: opens an SSH PTY, runs `cd <initialCwd>; clear` if set.
    func activate(_ key: WarmKey) {
        if warmTerminals[key] != nil { return }

        let mode: TerminalMode
        switch key {
        case .tmux(let sid):
            mode = .tmuxAttach(sessionId: sid)
        case .direct(let id):
            let shell = directShells.first(where: { $0.id == id })
            mode = .directShell(initialCwd: shell?.initialCwd)
        }

        let session = TerminalSession(mode: mode, config: config, password: currentPassword())
        session.onClose = { [weak self] _ in
            guard let self else { return }
            self.warmTerminals.removeValue(forKey: key)
            self.activationOrder.removeAll { $0 == key }
            if self.activeKey == key {
                self.activeKey = nil
            }
            if let tmuxId = key.tmuxSessionId, self.popupActiveForTmuxId == tmuxId {
                self.closePopup()
            }
        }
        warmTerminals[key] = session
        activationOrder.append(key)
    }

    /// Bring an already-activated key to the foreground. If not activated,
    /// no-op (UI is expected to gate this — a tap on an unactivated row
    /// shows the "activate first" hint).
    func enter(_ key: WarmKey) {
        guard warmTerminals[key] != nil else { return }
        activeKey = key
        touchLRU(key)
    }

    /// Hide the active session (return to list). Warm pool untouched.
    func collapseToList() {
        activeKey = nil
    }
```

- [ ] **Step 3.2.2: Write failing tests**

Create `TmuxMobileTests/AppStateActivationTests.swift`:

```swift
import XCTest
@testable import TmuxMobile

@MainActor
final class AppStateActivationTests: XCTestCase {
    // Use a sub-spy AppState instance — we can't drive real SSH, so we
    // just verify the state transitions visible through the public API.
    // For tests that don't need real PTYs, we just create direct shells
    // (they need a UUID, not server round-trip) and don't actually call
    // activate (which would try real SSH).
    //
    // The shape we test here: directShells CRUD, key derivation,
    // collapseToList, deactivate-while-active-clears-active.

    func testCreateDirectShellAppendsToList() {
        let s = AppState.shared
        s.directShells.removeAll()
        let id = s.createDirectShell(name: "shell-1", cwd: nil)
        XCTAssertEqual(s.directShells.count, 1)
        XCTAssertEqual(s.directShells.first?.id, id)
        XCTAssertEqual(s.directShells.first?.name, "shell-1")
        XCTAssertNil(s.directShells.first?.initialCwd)
    }

    func testCreateDirectShellWithCwd() {
        let s = AppState.shared
        s.directShells.removeAll()
        let id = s.createDirectShell(name: "log", cwd: "/var/log")
        XCTAssertEqual(s.directShells.first(where: { $0.id == id })?.initialCwd, "/var/log")
    }

    func testRemoveDirectShellRemovesEntry() {
        let s = AppState.shared
        s.directShells.removeAll()
        let id = s.createDirectShell(name: "a", cwd: nil)
        s.removeDirectShell(id: id)
        XCTAssertTrue(s.directShells.isEmpty)
    }

    func testCollapseToListClearsActiveKey() {
        let s = AppState.shared
        s.activeKey = .tmux(5)
        s.collapseToList()
        XCTAssertNil(s.activeKey)
    }

    func testDeactivateClearsActiveKeyIfMatched() {
        let s = AppState.shared
        s.activeKey = .tmux(7)
        s.warmTerminals[.tmux(7)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 7),
            config: s.config,
            password: ""
        )
        s.deactivate(.tmux(7))
        XCTAssertNil(s.activeKey)
        XCTAssertNil(s.warmTerminals[.tmux(7)])
    }

    func testDeactivateOtherDoesNotClearActiveKey() {
        let s = AppState.shared
        s.activeKey = .tmux(3)
        s.warmTerminals[.tmux(3)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 3),
            config: s.config,
            password: ""
        )
        s.warmTerminals[.tmux(9)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 9),
            config: s.config,
            password: ""
        )
        s.deactivate(.tmux(9))
        XCTAssertEqual(s.activeKey, .tmux(3))
    }

    func testEnterUnactivatedKeyIsNoOp() {
        let s = AppState.shared
        s.activeKey = nil
        s.warmTerminals.removeAll()
        s.enter(.tmux(11))  // not warm
        XCTAssertNil(s.activeKey)
    }

    func testIsWarmByWarmKey() {
        let s = AppState.shared
        s.warmTerminals.removeAll()
        XCTAssertFalse(s.isWarm(.tmux(1)))
        s.warmTerminals[.tmux(1)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 1),
            config: s.config,
            password: ""
        )
        XCTAssertTrue(s.isWarm(.tmux(1)))
        XCTAssertFalse(s.isWarm(.tmux(2)))
    }
}
```

- [ ] **Step 3.2.3: 加 createDirectShell / removeDirectShell + directShells 字段**

In `TmuxMobile/Models/AppState.swift`, add the `directShells` storage near other state fields (after line 107 where `sessions` is defined):

Find:
```swift
    // MARK: - Cached data

    var sessions: [TmuxSession] = []
```

Replace with:
```swift
    // MARK: - Cached data

    var sessions: [TmuxSession] = []

    /// User-created direct SSH terminal rows (in-memory only — not
    /// persisted across app launches, per spec § 3 + 9).
    var directShells: [DirectShell] = []
```

Then after the existing CRUD section (after `renameSession`, around line 359), add:

```swift
    // MARK: - Direct shell CRUD

    /// Append a new direct-shell row to the drawer. Returns its UUID.
    /// Does NOT open an SSH connection — call `activate(.direct(id))` to
    /// connect.
    @discardableResult
    func createDirectShell(name: String, cwd: String?) -> UUID {
        let shell = DirectShell(id: UUID(), name: name, initialCwd: cwd)
        directShells.append(shell)
        return shell.id
    }

    /// Remove a direct-shell row from the drawer. If it's currently
    /// active, the connection is torn down and the active foreground
    /// returns to the list.
    func removeDirectShell(id: UUID) {
        deactivate(.direct(id))
        directShells.removeAll { $0.id == id }
    }
```

- [ ] **Step 3.2.4: Run tests**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/AppStateActivationTests 2>&1 | tail -15
```

Expected: all 8 tests pass.

- [ ] **Step 3.2.5: Commit**

```bash
git add TmuxMobile/Models/AppState.swift TmuxMobileTests/AppStateActivationTests.swift
git commit -m "$(cat <<'EOF'
ios: AppState — activate/enter/deactivate + directShells CRUD

Split the implicit expandSession into three explicit actions per spec
§ 3. Adds directShells in-memory storage and create/remove APIs.
expandSession kept as a legacy bridge.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 4: AppState — Popup + Arc Preview 字段

### Task 4.1: 加 popup 字段 + open/close + 自动关闭联动

**Files:**
- Modify: `TmuxMobile/Models/AppState.swift`
- Create: `TmuxMobileTests/AppStatePopupTests.swift`

- [ ] **Step 4.1.1: 加 popup 字段 + 方法**

In `TmuxMobile/Models/AppState.swift`, after the `directShells` line (added above), add:

```swift
    /// Currently-open temporary SSH terminal popup, if any. Always direct
    /// shell mode. Bound to a single tmux session — closes automatically
    /// when that session is no longer active. Spec § 4.
    var popupTerminal: TerminalSession? = nil

    /// Which tmux session id the popup is currently bound to. Used to
    /// auto-close when the user navigates away. Nil iff popupTerminal is nil.
    var popupActiveForTmuxId: Int? = nil

    /// Non-nil during right-edge arc switcher drag — the key that the
    /// finger is currently focused on. The drawer uses
    /// `arcPreviewKey ?? activeKey` to decide which TerminalHost to show.
    var arcPreviewKey: WarmKey? = nil
```

Then after the direct shell CRUD section, add popup management:

```swift
    // MARK: - Popup terminal

    /// Open a temporary direct-shell popup over the current tmux session.
    /// Reads `pane_current_path` and starts the shell there. Does nothing
    /// if active is not a tmux session, or if a popup is already open.
    func openPopupFromCurrentTmux() async {
        guard let tmuxId = activeKey?.tmuxSessionId else { return }
        guard popupTerminal == nil else { return }

        let path = await paneCurrentPath(forSessionId: tmuxId)
        let session = TerminalSession(
            mode: .directShell(initialCwd: path),
            config: config,
            password: currentPassword()
        )
        session.onClose = { [weak self] _ in
            self?.closePopup()
        }
        popupTerminal = session
        popupActiveForTmuxId = tmuxId
    }

    /// Tear down the popup. Idempotent.
    func closePopup() {
        popupTerminal?.close()
        popupTerminal = nil
        popupActiveForTmuxId = nil
    }
```

- [ ] **Step 4.1.2: 修改 collapseToList / enter / deactivate / tearDownAllWarm 联动关闭 popup**

Find the new `collapseToList` (added in Task 3.2):
```swift
    func collapseToList() {
        activeKey = nil
    }
```

Replace with:
```swift
    func collapseToList() {
        if popupTerminal != nil {
            closePopup()
        }
        activeKey = nil
    }
```

Find `enter`:
```swift
    func enter(_ key: WarmKey) {
        guard warmTerminals[key] != nil else { return }
        activeKey = key
        touchLRU(key)
    }
```

Replace with:
```swift
    func enter(_ key: WarmKey) {
        guard warmTerminals[key] != nil else { return }
        // Auto-close popup if we're switching away from its tmux host.
        if let tmuxId = popupActiveForTmuxId, key.tmuxSessionId != tmuxId {
            closePopup()
        }
        activeKey = key
        touchLRU(key)
    }
```

Find `deactivate`:
```swift
    func deactivate(_ key: WarmKey) {
        guard let t = warmTerminals[key] else { return }
        t.close()
        warmTerminals.removeValue(forKey: key)
        activationOrder.removeAll { $0 == key }
        if activeKey == key {
            activeKey = nil
        }
    }
```

Replace with:
```swift
    func deactivate(_ key: WarmKey) {
        guard let t = warmTerminals[key] else { return }
        t.close()
        warmTerminals.removeValue(forKey: key)
        activationOrder.removeAll { $0 == key }
        if let tmuxId = key.tmuxSessionId, popupActiveForTmuxId == tmuxId {
            closePopup()
        }
        if activeKey == key {
            activeKey = nil
        }
    }
```

Find `tearDownAllWarm`:
```swift
    private func tearDownAllWarm() {
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        activationOrder.removeAll()
        activeKey = nil
        inScrollback = false
    }
```

Replace with:
```swift
    private func tearDownAllWarm() {
        closePopup()
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        activationOrder.removeAll()
        activeKey = nil
        inScrollback = false
    }
```

- [ ] **Step 4.1.3: Write popup tests**

Create `TmuxMobileTests/AppStatePopupTests.swift`:

```swift
import XCTest
@testable import TmuxMobile

@MainActor
final class AppStatePopupTests: XCTestCase {
    private func makeFakePopupTerminal() -> TerminalSession {
        TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: AppState.shared.config,
            password: ""
        )
    }

    func testClosePopupClearsBothFields() {
        let s = AppState.shared
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5
        s.closePopup()
        XCTAssertNil(s.popupTerminal)
        XCTAssertNil(s.popupActiveForTmuxId)
    }

    func testCollapseToListClosesPopup() {
        let s = AppState.shared
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5
        s.collapseToList()
        XCTAssertNil(s.popupTerminal)
        XCTAssertNil(s.activeKey)
    }

    func testEnterDifferentTmuxClosesPopup() {
        let s = AppState.shared
        s.warmTerminals[.tmux(5)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 5),
            config: s.config,
            password: ""
        )
        s.warmTerminals[.tmux(9)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 9),
            config: s.config,
            password: ""
        )
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5

        s.enter(.tmux(9))
        XCTAssertNil(s.popupTerminal)
        XCTAssertEqual(s.activeKey, .tmux(9))
    }

    func testEnterSameTmuxKeepsPopup() {
        let s = AppState.shared
        s.warmTerminals[.tmux(5)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 5),
            config: s.config,
            password: ""
        )
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5

        s.enter(.tmux(5))
        XCTAssertNotNil(s.popupTerminal)
    }

    func testDeactivatePopupHostClosesPopup() {
        let s = AppState.shared
        s.warmTerminals[.tmux(5)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 5),
            config: s.config,
            password: ""
        )
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5

        s.deactivate(.tmux(5))
        XCTAssertNil(s.popupTerminal)
    }
}
```

- [ ] **Step 4.1.4: Run tests**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/AppStatePopupTests 2>&1 | tail -15
```

Expected: all 5 tests pass.

- [ ] **Step 4.1.5: Commit**

```bash
git add TmuxMobile/Models/AppState.swift TmuxMobileTests/AppStatePopupTests.swift
git commit -m "$(cat <<'EOF'
ios: AppState — popup terminal + arc preview fields

Adds popupTerminal/popupActiveForTmuxId/arcPreviewKey state.
openPopupFromCurrentTmux reads pane_current_path and spawns a direct
shell. closePopup auto-fires on collapse, enter-different-tmux,
deactivate-popup-host, and tearDownAllWarm.

Spec § 4 + 5.5.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 5: SessionRowView — dot + content 拆分

### Task 5.1: 提取 SessionRowView

**Files:**
- Create: `TmuxMobile/Views/SessionRowView.swift`

This task creates the new row but does NOT wire it into DrawerListView yet. Phase 6 will do that.

- [ ] **Step 5.1.1: 写 SessionRowView**

Create `TmuxMobile/Views/SessionRowView.swift`:

```swift
import SwiftUI

/// One row in the drawer list. Two distinct hit areas:
///   - Left circular indicator (44×44) — tap toggles activation.
///   - Right content — tap enters (if activated) or shows the "please
///     activate first" hint (if not activated).
///
/// Spec § 5.1.
struct SessionRowView: View {
    let entry: DrawerEntry
    let isActivated: Bool
    let isActivating: Bool
    let isCurrentlyActive: Bool
    let namespace: Namespace.ID
    /// Hidden when the matched-geometry destination (the capsule title bar)
    /// is showing the same name; prevents double-render during morph.
    let titleHidden: Bool

    let onToggleActivation: () -> Void
    let onTapBody: () -> Void

    @State private var inactiveShakeOffset: CGFloat = 0
    @State private var showActivateHint: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            activationDot
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.commit()
                    onToggleActivation()
                }

            rowContent
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isActivated {
                        onTapBody()
                    } else {
                        triggerNotActivatedHint()
                    }
                }
        }
        .offset(x: inactiveShakeOffset)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isActivated ? Color(.tertiarySystemFill) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isCurrentlyActive ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1)
        )
        .scaleEffect(isActivated ? 1.02 : 1.0)
        .animation(.spring(response: 0.32, dampingFraction: 0.7), value: isActivated)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isCurrentlyActive)
    }

    @ViewBuilder
    private var activationDot: some View {
        if isActivating {
            ProgressView()
                .controlSize(.small)
        } else if isActivated {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 12, height: 12)
        } else {
            Circle()
                .strokeBorder(Color.secondary, lineWidth: 1.5)
                .frame(width: 12, height: 12)
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.iconName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            if !titleHidden {
                Text(entry.displayName)
                    .font(.title3.bold())
                    .lineLimit(1)
                    .matchedGeometryEffect(id: entry.id, in: namespace)
                    .foregroundStyle(isActivated ? .primary : .secondary)
            }

            entry.trailingBadges

            if showActivateHint {
                Text("先激活")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .transition(.opacity)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func triggerNotActivatedHint() {
        Haptics.soft()
        withAnimation(.easeInOut(duration: 0.08).repeatCount(4, autoreverses: true)) {
            inactiveShakeOffset = 6
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            inactiveShakeOffset = 0
        }
        withAnimation(.easeOut(duration: 0.12)) {
            showActivateHint = true
        }
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.18)) {
                    showActivateHint = false
                }
            }
        }
    }
}

/// Unified DrawerEntry: either a tmux session (server-derived) or a direct
/// shell row (app-owned). Both render through the same row component.
enum DrawerEntry: Identifiable, Hashable {
    case tmux(TmuxSession)
    case direct(DirectShell)

    var id: WarmKey {
        switch self {
        case .tmux(let s): return .tmux(s.id)
        case .direct(let d): return .direct(d.id)
        }
    }

    var displayName: String {
        switch self {
        case .tmux(let s): return s.name
        case .direct(let d): return d.name
        }
    }

    var iconName: String {
        switch self {
        case .tmux: return "square.grid.2x2"
        case .direct: return "chevron.right.square"
        }
    }

    @ViewBuilder
    var trailingBadges: some View {
        switch self {
        case .tmux(let s):
            if s.attached {
                Image(systemName: "person.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text("\(s.windows)w")
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15))
                .clipShape(Capsule())
        case .direct:
            EmptyView()
        }
    }
}
```

- [ ] **Step 5.1.2: Build to verify it compiles**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED. (May emit a warning about unused public type; ignore.)

- [ ] **Step 5.1.3: Commit**

```bash
git add TmuxMobile/Views/SessionRowView.swift
git commit -m "$(cat <<'EOF'
ios: SessionRowView with dot toggle + body tap separation

New row component with two hit areas: left dot toggles activation,
body taps enter (or shake-hint if unactivated). Activated rows get
fill + stroke + scale 1.02. DrawerEntry unifies tmux + direct.

Wiring into DrawerListView in next phase. Spec § 5.1.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 6: BottomCreateButton + 替换抽屉顶部 +

### Task 6.1: BottomCreateButton

**Files:**
- Create: `TmuxMobile/Views/BottomCreateButton.swift`

- [ ] **Step 6.1.1: 写 BottomCreateButton**

Create `TmuxMobile/Views/BottomCreateButton.swift`:

```swift
import SwiftUI

/// Floating rectangular "+ 新建" button at the bottom of the drawer.
/// Replaces the old top-right "+" in `DrawerListView.listHeader`.
///
/// Spec § 5.2.
struct BottomCreateButton: View {
    let enabled: Bool
    let onTap: () -> Void

    @State private var isPressed = false

    var body: some View {
        Button {
            Haptics.tap()
            withAnimation(.spring(response: 0.18, dampingFraction: 0.6)) {
                isPressed = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) {
                    isPressed = false
                }
            }
            onTap()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                Text("新建")
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.accentColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.accentColor.opacity(0.2), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .scaleEffect(isPressed ? 0.96 : 1.0)
            .padding(.horizontal, max(20, UIScreen.main.bounds.width * 0.08))
            .padding(.bottom, 12)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
    }
}
```

- [ ] **Step 6.1.2: Build**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 6.1.3: Commit**

```bash
git add TmuxMobile/Views/BottomCreateButton.swift
git commit -m "$(cat <<'EOF'
ios: BottomCreateButton — floating + 新建 at bottom of drawer

Replaces drawer header "+" with a floating accent-filled rectangular
button at the bottom (84% width). Spring tap animation + haptic.

Wiring into DrawerListView in next task. Spec § 5.2.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

### Task 6.2: NewSessionTypeSheet + NewDirectShellSheet

**Files:**
- Create: `TmuxMobile/Views/NewSessionTypeSheet.swift`
- Create: `TmuxMobile/Views/NewDirectShellSheet.swift`

- [ ] **Step 6.2.1: 写 NewSessionTypeSheet**

Create `TmuxMobile/Views/NewSessionTypeSheet.swift`:

```swift
import SwiftUI

/// Two-option chooser shown when the user taps the bottom "+ 新建" button.
/// Routes to either NewSessionTypeSheet's tmux flow (NameInputSheet) or
/// the SSH direct shell flow (NewDirectShellSheet).
///
/// Implemented as a `.confirmationDialog` from the host view.
enum NewSessionType {
    case tmux
    case directShell
}
```

- [ ] **Step 6.2.2: 写 NewDirectShellSheet**

Create `TmuxMobile/Views/NewDirectShellSheet.swift`:

```swift
import SwiftUI

/// Collects parameters for a new SSH direct shell row. Name is required,
/// initial cwd is optional. Spec § 5.2.
struct NewDirectShellSheet: View {
    let onCommit: (_ name: String, _ cwd: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var cwd: String = ""
    @FocusState private var focused: Field?

    enum Field { case name, cwd }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedCwd: String? {
        let t = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("e.g. shell-1", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .focused($focused, equals: .name)
                }
                Section {
                    TextField("e.g. /var/log (optional)", text: $cwd)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .focused($focused, equals: .cwd)
                } header: {
                    Text("Initial working directory")
                } footer: {
                    Text("Leave blank to start in your home directory.")
                }
            }
            .navigationTitle("New SSH terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCommit(trimmedName, trimmedCwd)
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty)
                }
            }
            .onAppear { focused = .name }
        }
    }
}
```

- [ ] **Step 6.2.3: Build**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 6.2.4: Commit**

```bash
git add TmuxMobile/Views/NewSessionTypeSheet.swift TmuxMobile/Views/NewDirectShellSheet.swift
git commit -m "$(cat <<'EOF'
ios: New-session type chooser + direct shell input sheet

Spec § 5.2: confirmationDialog with two options (tmux / SSH direct),
plus a Form-based sheet for the SSH direct case (name + optional cwd).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 7: CapsuleTitleBar

### Task 7.1: 写 CapsuleTitleBar

**Files:**
- Create: `TmuxMobile/Views/CapsuleTitleBar.swift`

- [ ] **Step 7.1.1: 写 CapsuleTitleBar**

Create `TmuxMobile/Views/CapsuleTitleBar.swift`:

```swift
import SwiftUI

/// Floating capsule title bar shown when a session is active. Replaces
/// the old 44pt horizontal title strip. Sits at the top of the safe area
/// with .ultraThinMaterial; tap = collapse to list. For tmux sessions,
/// the right side has a toggle icon (terminal.fill ↔ xmark) that opens
/// or closes the popup.
///
/// Spec § 5.3.
struct CapsuleTitleBar: View {
    let displayName: String
    /// True iff the currently-displayed key is a tmux session (the popup
    /// icon shows). False for direct shells (icon hidden).
    let isTmuxSession: Bool
    /// True iff a popup is currently open (toggles icon to xmark).
    let isPopupOpen: Bool
    let namespaceId: WarmKey?
    let namespace: Namespace.ID

    let onTapName: () -> Void
    let onTapToggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(displayName)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160)
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.commit()
                    onTapName()
                }
                .matchedGeometryEffectIfPossible(id: namespaceId, in: namespace)

            if isTmuxSession {
                Button {
                    Haptics.commit()
                    onTapToggle()
                } label: {
                    Image(systemName: isPopupOpen ? "xmark" : "terminal.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(isPopupOpen ? "Close popup terminal" : "Open popup terminal")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 32)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .animation(.easeInOut(duration: 0.18), value: isPopupOpen)
    }
}

private extension View {
    /// matchedGeometryEffect is unconditional in the SwiftUI API; this
    /// helper makes it a no-op when the id is nil (e.g. arc preview
    /// switching to a key whose source row isn't in the namespace).
    @ViewBuilder
    func matchedGeometryEffectIfPossible(id: WarmKey?, in ns: Namespace.ID) -> some View {
        if let id {
            self.matchedGeometryEffect(id: id, in: ns)
        } else {
            self
        }
    }
}
```

- [ ] **Step 7.1.2: Build**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 7.1.3: Commit**

```bash
git add TmuxMobile/Views/CapsuleTitleBar.swift
git commit -m "$(cat <<'EOF'
ios: CapsuleTitleBar — floating pill replacement for 44pt title strip

ultraThinMaterial capsule, name on left + popup-toggle icon on right
(tmux only). symbolEffect.replace between terminal.fill and xmark.
matchedGeometryEffect-safe (handles nil id during arc preview).

Wiring into DrawerListView in phase 8. Spec § 5.3.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 8: DrawerListView — 整合所有新组件

This is the largest single change: rewrite `DrawerListView` to use SessionRowView, BottomCreateButton, CapsuleTitleBar, and the new entries + activation model.

### Task 8.1: 重写 DrawerListView

**Files:**
- Modify: `TmuxMobile/Views/DrawerListView.swift`

- [ ] **Step 8.1.1: 重写整个文件**

Replace the entire contents of `TmuxMobile/Views/DrawerListView.swift` with:

```swift
import SwiftUI

/// Root view that owns both the session list and the live-terminal drawer.
struct DrawerListView: View {
    @Environment(AppState.self) private var appState

    @State private var showCreateTypeDialog = false
    @State private var showNewTmuxSheet = false
    @State private var showNewDirectShellSheet = false
    @State private var renameTarget: DrawerEntry?
    @State private var killTarget: DrawerEntry?
    @State private var crudError: String?
    @State private var crudErrorTask: Task<Void, Never>?

    @StateObject private var keyboard = KeyboardObserver()

    @Namespace private var drawerNS

    /// The key whose terminal currently fills the drawer. `arcPreviewKey`
    /// wins during a right-edge arc drag; otherwise the committed `activeKey`.
    private var displayKey: WarmKey? {
        appState.arcPreviewKey ?? appState.activeKey
    }

    /// Unified entries: tmux first (server order), then direct (creation order).
    private var entries: [DrawerEntry] {
        appState.sessions.map(DrawerEntry.tmux) +
            appState.directShells.map(DrawerEntry.direct)
    }

    /// Display name for the capsule title bar.
    private var displayName: String? {
        guard let displayKey else { return nil }
        return entries.first(where: { $0.id == displayKey })?.displayName
    }

    /// Distance to push off-screen rows when the drawer opens.
    private var offscreenDistance: CGFloat {
        UIScreen.main.bounds.height
    }

    var body: some View {
        ZStack(alignment: .top) {
            listSurface
                .background(Color(.systemBackground))

            drawerBody
                .opacity(appState.activeKey != nil ? 1 : 0)
                .allowsHitTesting(appState.activeKey != nil)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85),
                   value: appState.activeKey)
        .confirmationDialog("新建", isPresented: $showCreateTypeDialog, titleVisibility: .visible) {
            Button("新建 tmux 会话") { showNewTmuxSheet = true }
            Button("新建 SSH 直连终端") { showNewDirectShellSheet = true }
            Button("取消", role: .cancel) { }
        }
        .sheet(isPresented: $showNewTmuxSheet) {
            NameInputSheet(title: "New tmux session", initial: "", actionLabel: "Create") { name in
                Task {
                    if let err = await appState.createSession(name: name) {
                        flashError(err)
                    }
                }
            }
        }
        .sheet(isPresented: $showNewDirectShellSheet) {
            NewDirectShellSheet { name, cwd in
                _ = appState.createDirectShell(name: name, cwd: cwd)
            }
        }
        .sheet(item: $renameTarget) { entry in
            renameSheet(for: entry)
        }
        .alert(item: $killTarget) { entry in
            killAlert(for: entry)
        }
    }

    // MARK: - List surface (collapsed state)

    private var listSurface: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                listHeader
                    .opacity(appState.activeKey == nil ? 1 : 0)
                    .offset(y: appState.activeKey == nil ? 0 : -offscreenDistance)
                if let crudError {
                    errorBanner(crudError)
                }
                collapsedContent
            }

            if appState.activeKey == nil {
                BottomCreateButton(enabled: appState.connection.isOnline) {
                    showCreateTypeDialog = true
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var listHeader: some View {
        HStack(spacing: 12) {
            Spacer()
            Button {
                Haptics.tap()
                appState.showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title2)
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var collapsedContent: some View {
        if entries.isEmpty {
            emptyState
        } else {
            sessionList
        }
    }

    private var sessionList: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    SessionRowView(
                        entry: entry,
                        isActivated: appState.warmTerminals[entry.id] != nil,
                        isActivating: false,
                        isCurrentlyActive: appState.activeKey == entry.id,
                        namespace: drawerNS,
                        titleHidden: appState.activeKey == entry.id,
                        onToggleActivation: {
                            toggleActivation(for: entry)
                        },
                        onTapBody: {
                            appState.enter(entry.id)
                        }
                    )
                    .padding(.horizontal, 12)
                    .contextMenu {
                        Button { renameTarget = entry } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        if appState.warmTerminals[entry.id] != nil {
                            Button { appState.deactivate(entry.id) } label: {
                                Label("Deactivate", systemImage: "powersleep")
                            }
                        }
                        Button(role: .destructive) { killTarget = entry } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .opacity(rowOpacity(at: idx))
                    .offset(y: rowOffset(at: idx))
                }
            }
            .padding(.bottom, 80)  // leave room for floating create button
        }
        .refreshable {
            await appState.refreshList()
        }
        .transition(.opacity)
    }

    private var activeIndex: Int? {
        guard let key = appState.activeKey else { return nil }
        return entries.firstIndex(where: { $0.id == key })
    }

    private func rowOpacity(at idx: Int) -> Double {
        guard activeIndex != nil else { return 1 }
        return 0
    }

    private func rowOffset(at idx: Int) -> CGFloat {
        guard let activeIdx = activeIndex else { return 0 }
        if idx < activeIdx { return -offscreenDistance }
        if idx > activeIdx { return  offscreenDistance }
        return 0
    }

    private func errorBanner(_ msg: String) -> some View {
        Text(msg)
            .font(.footnote)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.9))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "terminal")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(emptyMessage)
                .font(.headline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if !appState.config.isUsable {
                Button("Open Settings") {
                    Haptics.tap()
                    appState.showSettings = true
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
    }

    private var emptyMessage: String {
        if !appState.config.isUsable {
            return "Configure your SSH connection in Settings to get started."
        }
        switch appState.connection {
        case .connected:
            return "No sessions yet — tap + below to create one."
        case .connecting:
            return "Connecting to the server…"
        case .disconnected, .error:
            return "Offline — showing cached data when available."
        }
    }

    private func flashError(_ msg: String) {
        crudError = msg
        crudErrorTask?.cancel()
        crudErrorTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { crudError = nil }
        }
    }

    private func toggleActivation(for entry: DrawerEntry) {
        let key = entry.id
        if appState.warmTerminals[key] != nil {
            appState.deactivate(key)
        } else {
            appState.activate(key)
        }
    }

    @ViewBuilder
    private func renameSheet(for entry: DrawerEntry) -> some View {
        switch entry {
        case .tmux(let s):
            NameInputSheet(title: "Rename \(s.name)", initial: s.name, actionLabel: "Rename") { newName in
                Task {
                    if let err = await appState.renameSession(id: s.id, newName: newName) {
                        flashError(err)
                    }
                }
            }
        case .direct(let d):
            NameInputSheet(title: "Rename \(d.name)", initial: d.name, actionLabel: "Rename") { newName in
                if let idx = appState.directShells.firstIndex(where: { $0.id == d.id }) {
                    appState.directShells[idx].name = newName
                }
            }
        }
    }

    private func killAlert(for entry: DrawerEntry) -> Alert {
        switch entry {
        case .tmux(let s):
            return Alert(
                title: Text("Kill session?"),
                message: Text("This terminates tmux session \u{201C}\(s.name)\u{201D}. Any unsaved work is lost."),
                primaryButton: .destructive(Text("Kill")) {
                    Task {
                        if let err = await appState.killSession(id: s.id) {
                            flashError(err)
                        }
                    }
                },
                secondaryButton: .cancel()
            )
        case .direct(let d):
            return Alert(
                title: Text("Remove this shell?"),
                message: Text("This deactivates and removes \u{201C}\(d.name)\u{201D} from the drawer."),
                primaryButton: .destructive(Text("Remove")) {
                    appState.removeDirectShell(id: d.id)
                },
                secondaryButton: .cancel()
            )
        }
    }

    // MARK: - Drawer body (active terminal)

    private var drawerBody: some View {
        VStack(spacing: 0) {
            if appState.transfers.activeCount > 0 {
                TransferProgressOverlay()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            ZStack(alignment: .top) {
                TerminalHostsZStack(
                    activationOrder: appState.activationOrder,
                    warmTerminals: appState.warmTerminals,
                    displayKey: displayKey,
                    isPreviewing: appState.arcPreviewKey != nil
                )
                .background(Color.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                capsuleOverlay
            }
            InputBar()
        }
        .padding(.bottom, keyboard.height)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.easeOut(duration: 0.22), value: keyboard.height)
        .overlay(alignment: .topLeading) {
            if appState.arcPreviewKey == nil {
                ScrollbackWheelOverlay()
            }
        }
        .overlay(alignment: .topTrailing) {
            ArcSwitcherOverlay()
        }
        .sheet(isPresented: popupBinding) {
            PopupTerminalView()
        }
    }

    private var popupBinding: Binding<Bool> {
        Binding(
            get: { appState.popupTerminal != nil },
            set: { isOpen in
                if !isOpen && appState.popupTerminal != nil {
                    appState.closePopup()
                }
            }
        )
    }

    @ViewBuilder
    private var capsuleOverlay: some View {
        if let name = displayName {
            CapsuleTitleBar(
                displayName: name,
                isTmuxSession: displayKey?.isTmux == true,
                isPopupOpen: appState.popupTerminal != nil,
                namespaceId: displayKey,
                namespace: drawerNS,
                onTapName: { appState.collapseToList() },
                onTapToggle: {
                    if appState.popupTerminal == nil {
                        Task { await appState.openPopupFromCurrentTmux() }
                    } else {
                        appState.closePopup()
                    }
                }
            )
            .padding(.top, 8)
        }
    }
}

/// Helper that renders all warm TerminalHostViews in a ZStack with
/// opacity/hit-testing keyed off `displayKey` (which can be the arc
/// preview key during a drag).
private struct TerminalHostsZStack: View {
    let activationOrder: [WarmKey]
    let warmTerminals: [WarmKey: TerminalSession]
    let displayKey: WarmKey?
    let isPreviewing: Bool

    var body: some View {
        ZStack {
            ForEach(activationOrder, id: \.self) { key in
                if let terminal = warmTerminals[key] {
                    TerminalHostView(
                        session: terminal,
                        isActive: key == displayKey
                    )
                    .id(key)
                    .opacity(key == displayKey ? 1 : 0)
                    .allowsHitTesting(key == displayKey && !isPreviewing)
                }
            }
        }
    }
}

// MARK: - Name modal (shared by create & rename)

fileprivate struct NameInputSheet: View {
    let title: String
    let initial: String
    let actionLabel: String
    let onCommit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @FocusState private var focused: Bool

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool {
        !trimmed.isEmpty && !trimmed.contains(":") && !trimmed.contains(".")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Session name", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .focused($focused)
                        .onSubmit(commitIfValid)
                }
                Section {
                    Text("Names cannot contain ':' or '.'")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(actionLabel, action: commitIfValid)
                        .disabled(!isValid)
                }
            }
            .onAppear {
                text = initial
                focused = true
            }
        }
    }

    private func commitIfValid() {
        guard isValid else { return }
        onCommit(trimmed)
        dismiss()
    }
}
```

Note: a stub `PopupTerminalView` is referenced — phase 10 creates it.

- [ ] **Step 8.1.2: 加 PopupTerminalView 占位**

Create `TmuxMobile/Views/PopupTerminalView.swift` as a stub for now:

```swift
import SwiftUI

/// Stub — filled in by phase 10.
struct PopupTerminalView: View {
    var body: some View {
        Text("PopupTerminalView placeholder")
            .presentationDetents([.fraction(0.88)])
            .presentationDragIndicator(.visible)
    }
}
```

- [ ] **Step 8.1.3: Build to verify**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -15
```

Address any compile errors (most likely from `entry: DrawerEntry?` being used in Identifier context — `DrawerEntry` is already Identifiable since it has `id: WarmKey`).

Expected eventually: BUILD SUCCEEDED.

- [ ] **Step 8.1.4: Commit**

```bash
git add TmuxMobile/Views/DrawerListView.swift TmuxMobile/Views/PopupTerminalView.swift
git commit -m "$(cat <<'EOF'
ios: DrawerListView — wire up new row + capsule + bottom button + entries

- Replaces top "+" header with bottom floating BottomCreateButton
- Uses SessionRowView (dot toggle + body tap with shake-hint)
- Renders unified DrawerEntry list (tmux + direct, both with rename/delete)
- ZStack uses displayKey = arcPreviewKey ?? activeKey
- Floating CapsuleTitleBar replaces 44pt title strip
- ScrollbackWheelOverlay hidden during arc preview
- Popup sheet wired via popupBinding (stub PopupTerminalView)

Spec § 5.1, 5.2, 5.3, 5.5.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 9: ArcSwitcher — 激活集 + 实时预览

### Task 9.1: 改 ArcSwitcherModel 数据源

**Files:**
- Modify: `TmuxMobile/Views/ArcSwitcherModel.swift`
- Modify: `TmuxMobileTests/ArcSwitcherModelTests.swift`

- [ ] **Step 9.1.1: 改 model 接收的数据类型**

In `TmuxMobile/Views/ArcSwitcherModel.swift`, find the `sessions: [TmuxSession]` and `currentId` fields (lines 43-51):
```swift
    let sessions: [TmuxSession]
    /// Index (into `sessions`) of whichever session was active at drag start.
    /// The float focus offset is computed relative to this.
    let baseIndex: Int

    init(sessions: [TmuxSession], currentId: Int) {
        self.sessions = sessions
        self.baseIndex = sessions.firstIndex(where: { $0.id == currentId }) ?? 0
    }
```

Replace with:
```swift
    /// Activated keys, in the stable order shown by the arc. Each key
    /// corresponds to a warm TerminalSession.
    let keys: [WarmKey]
    /// Names shown next to each key.
    let names: [String]
    /// Index (into `keys`) of whichever key was active at drag start.
    let baseIndex: Int

    init(keys: [WarmKey], names: [String], currentKey: WarmKey?) {
        self.keys = keys
        self.names = names
        self.baseIndex = currentKey.flatMap { ck in keys.firstIndex(of: ck) } ?? 0
    }
```

Then update `VisibleItem`:
```swift
    struct VisibleItem: Equatable {
        let index: Int
        let session: TmuxSession
        let slotOffset: Double
    }
```

Replace with:
```swift
    struct VisibleItem: Equatable {
        let index: Int
        let key: WarmKey
        let name: String
        let slotOffset: Double
    }
```

In `visibleItems`:
```swift
    func visibleItems(dragDy: CGFloat) -> [VisibleItem] {
        let focusFloat = focusedFloatIndex(dragDy: dragDy)
        let halfWindow = Double(Self.visibleHalfWindow) + 0.5
        var out: [VisibleItem] = []
        for (i, s) in sessions.enumerated() {
            let offset = Double(i) - focusFloat
            if abs(offset) <= halfWindow {
                out.append(VisibleItem(index: i, session: s, slotOffset: offset))
            }
        }
        return out
    }
```

Replace with:
```swift
    func visibleItems(dragDy: CGFloat) -> [VisibleItem] {
        let focusFloat = focusedFloatIndex(dragDy: dragDy)
        let halfWindow = Double(Self.visibleHalfWindow) + 0.5
        var out: [VisibleItem] = []
        for (i, key) in keys.enumerated() {
            let offset = Double(i) - focusFloat
            if abs(offset) <= halfWindow {
                out.append(VisibleItem(index: i, key: key, name: names[i], slotOffset: offset))
            }
        }
        return out
    }
```

Inside `focusedFloatIndex` and `focusedIndex`, replace `sessions.count` with `keys.count`, and `sessions.isEmpty` with `keys.isEmpty`.

- [ ] **Step 9.1.2: 更新 ArcSwitcherModelTests**

Open `TmuxMobileTests/ArcSwitcherModelTests.swift`. Replace the existing setup at top:

```swift
    private let sessions = [
        TmuxSession(id: 0, name: "a", attached: false, windows: 1),
        ...
    ]
```

With:

```swift
    private let keys: [WarmKey] = (0..<7).map { .tmux($0) }
    private let names: [String] = ["a", "b", "c", "d", "e", "f", "g"]
```

Then update every test method to construct the model using:
```swift
let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
```

For tests that check `.session`, replace with `.key` and use `WarmKey` comparison.

For example, `testBaseIndexFromCurrentId`:
```swift
func testBaseIndexFromCurrentId() {
    let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
    XCTAssertEqual(model.baseIndex, 3)
}
```

For `testBaseIndexZeroWhenCurrentNotFound`:
```swift
func testBaseIndexZeroWhenCurrentNotFound() {
    let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(99))
    XCTAssertEqual(model.baseIndex, 0)
}
```

For `testEmptySessions`:
```swift
func testEmptySessions() {
    let model = ArcSwitcherModel(keys: [], names: [], currentKey: nil)
    XCTAssertEqual(model.baseIndex, 0)
    XCTAssertEqual(model.focusedIndex(dragDy: 100), 0)
    XCTAssertTrue(model.visibleItems(dragDy: 0).isEmpty)
}
```

For `testFewerSessionsThanWindow`:
```swift
func testFewerSessionsThanWindow() {
    let smallKeys = Array(keys.prefix(3))
    let smallNames = Array(names.prefix(3))
    let model = ArcSwitcherModel(keys: smallKeys, names: smallNames, currentKey: .tmux(1))
    let items = model.visibleItems(dragDy: 0)
    XCTAssertEqual(items.count, 3)
}
```

Adapt other tests similarly — the `.map(\.index)` style still works.

- [ ] **Step 9.1.3: Run tests**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/ArcSwitcherModelTests 2>&1 | tail -20
```

Expected: all tests pass.

- [ ] **Step 9.1.4: Commit**

```bash
git add TmuxMobile/Views/ArcSwitcherModel.swift TmuxMobileTests/ArcSwitcherModelTests.swift
git commit -m "$(cat <<'EOF'
ios: ArcSwitcherModel — input source from [TmuxSession] to [WarmKey]

Arc now iterates activated keys (regardless of tmux vs direct), names
passed in parallel. Tests updated for the new API. Spec § 5.5.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

### Task 9.2: 改 ArcSwitcherOverlay 接入激活集 + 写 arcPreviewKey

**Files:**
- Modify: `TmuxMobile/Views/ArcSwitcherOverlay.swift`

- [ ] **Step 9.2.1: 读现有 ArcSwitcherOverlay**

Read `/Users/ant/apple/ios/TmuxMobile/Views/ArcSwitcherOverlay.swift` to understand the current shape. Apply these surgical edits:

1. Replace the model construction site (where it does `ArcSwitcherModel(sessions:, currentId:)`) with:
   ```swift
   let keys = appState.activationOrder
   let names = keys.map { key -> String in
       switch key {
       case .tmux(let id):
           return appState.sessions.first(where: { $0.id == id })?.name ?? "?"
       case .direct(let id):
           return appState.directShells.first(where: { $0.id == id })?.name ?? "?"
       }
   }
   return ArcSwitcherModel(keys: keys, names: names, currentKey: appState.activeKey)
   ```

2. On drag `.onChanged`, set `appState.arcPreviewKey` to the focused key:
   ```swift
   let focusedIdx = model.focusedIndex(dragDy: dy)
   if focusedIdx < model.keys.count {
       appState.arcPreviewKey = model.keys[focusedIdx]
   }
   ```

3. On drag `.onEnded`:
   ```swift
   defer { appState.arcPreviewKey = nil }
   let target = model.focusedIndex(dragDy: lastDy)
   guard target < model.keys.count else { return }
   let targetKey = model.keys[target]
   if targetKey != appState.activeKey {
       appState.enter(targetKey)
       Haptics.commit()
   }
   ```

4. Where the overlay reads `item.session.name`, change to `item.name`.

5. Where it reads `item.session.id` to compare to active, change to `item.key == appState.activeKey`.

- [ ] **Step 9.2.2: Build**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 9.2.3: Commit**

```bash
git add TmuxMobile/Views/ArcSwitcherOverlay.swift
git commit -m "$(cat <<'EOF'
ios: ArcSwitcherOverlay — activate-only + real-time preview

Source = activationOrder (not all sessions). On drag, writes
arcPreviewKey so the drawer ZStack shows the focused session live.
On release, calls AppState.enter for the commit.

Spec § 5.5.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 10: PopupTerminalView

### Task 10.1: 实现 PopupTerminalView

**Files:**
- Modify: `TmuxMobile/Views/PopupTerminalView.swift`

- [ ] **Step 10.1.1: 替换 stub**

Replace the contents of `TmuxMobile/Views/PopupTerminalView.swift` with:

```swift
import SwiftUI

/// Temporary terminal sheet that floats over a tmux session. Shows a
/// direct-shell PTY rooted at the tmux pane's current path. No header /
/// no path chrome — the shell's own prompt echoes the cwd. Closes via:
///   - capsule ✕ (DrawerListView wires this)
///   - sheet drag-down (system)
///   - capsule name tap → collapseToList (cascades closePopup)
///   - app background
///
/// Spec § 5.4.
struct PopupTerminalView: View {
    @Environment(AppState.self) private var appState

    @StateObject private var keyboard = KeyboardObserver()

    var body: some View {
        VStack(spacing: 0) {
            if let terminal = appState.popupTerminal {
                TerminalHostView(session: terminal, isActive: true)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.black
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            PopupInputBar()
        }
        .padding(.bottom, keyboard.height)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .presentationDetents([.fraction(0.88)])
        .presentationDragIndicator(.visible)
        .presentationBackground(.regularMaterial)
        .interactiveDismissDisabled(false)
    }
}

/// Popup-scoped InputBar that writes to `popupTerminal` instead of the
/// main `activeTerminal`. We reuse the look-and-feel by keeping the
/// component minimal — full keyboard, mic, send. The popup gets its own
/// input composition so it doesn't conflict with the underlying tmux
/// session's `inputText`.
private struct PopupInputBar: View {
    @Environment(AppState.self) private var appState
    @State private var localText: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Type a command…", text: $localText, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                .focused($focused)
                .submitLabel(.send)
                .onSubmit(send)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            Button {
                send()
            } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor, in: Circle())
            }
            .disabled(localText.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func send() {
        guard let t = appState.popupTerminal, !localText.isEmpty else { return }
        Haptics.commit()
        let payload = localText + "\r"
        t.write(ArraySlice(Array(payload.utf8)))
        localText = ""
    }
}
```

- [ ] **Step 10.1.2: Build**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 10.1.3: Commit**

```bash
git add TmuxMobile/Views/PopupTerminalView.swift
git commit -m "$(cat <<'EOF'
ios: PopupTerminalView — 88% sheet, no chrome, scoped InputBar

regularMaterial sheet with .presentationDetents([.fraction(0.88)]).
TerminalHostView fills the body. Local PopupInputBar writes to
popupTerminal (separate from main inputText so the two don't conflict).

Spec § 5.4.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 11: InputBar 左侧布局重整

### Task 11.1: 重整 InputBar

**Files:**
- Modify: `TmuxMobile/Views/InputBar.swift`

This is structural surgery — read the file first, identify the `keyboardControlStack`, the `textFieldArea`, and the layout HStack, then apply targeted edits.

- [ ] **Step 11.1.1: 移除 keyboardControlStack 改用单按钮**

Open `TmuxMobile/Views/InputBar.swift`. Find the `keyboardControlStack` (a VStack containing `expandToggleButton` and `keyboardToggleButton`) — typically around lines 105-130 with `.frame(width: 40, height: 40)`.

Replace the entire `keyboardControlStack` definition with a single keyboard button:

```swift
    private var keyboardToggleButton: some View {
        Button {
            Haptics.tap()
            keyboardVisible.toggle()
        } label: {
            Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")
    }
```

Find the bottom-row HStack (where `keyboardControlStack` was used as the leading child). Replace the `keyboardControlStack` reference with `keyboardToggleButton`.

- [ ] **Step 11.1.2: 把 ⛶ 放到 textFieldArea 内左上角**

Find `textFieldArea` and the `InputTextView` wrapping. The current backspace overlay (`backspaceInputText`) is anchored top-right with `.overlay(alignment: .topTrailing)`. Add a sibling overlay at top-leading:

Find the textFieldArea body (the ZStack or RoundedRectangle wrapper). Add this overlay:

```swift
            .overlay(alignment: .topLeading) {
                expandToggleButton
                    .padding(.top, 6)
                    .padding(.leading, 6)
            }
```

And the new `expandToggleButton` (replacing the old one if it existed in the keyboardControlStack):

```swift
    private var expandToggleButton: some View {
        Button {
            Haptics.tap()
            withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) {
                isExpanded.toggle()
            }
        } label: {
            Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .accessibilityLabel(isExpanded ? "Collapse input" : "Expand input")
    }
```

The expand button is **always visible** (no `if` gating) per user decision.

- [ ] **Step 11.1.3: 调整 text field 内 padding**

The text view's `textContainerInset` (in `AutoResizingTextView` / `InputTextView.swift`) may need a small left-top inset bump so the cursor / text doesn't sit under the ⛶ button. Find the text container inset configuration and add ~24pt to the top inset when needed.

If `InputTextView.swift` exposes `topInset` as a configurable, set it to ~24. Otherwise, adjust the `textContainerInset.top` directly in `AutoResizingTextView`.

- [ ] **Step 11.1.4: Build**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 11.1.5: Commit**

```bash
git add TmuxMobile/Views/InputBar.swift TmuxMobile/Views/InputTextView.swift
git commit -m "$(cat <<'EOF'
ios: InputBar — keyboard button 40×40, expand button inside textfield

- Drop the stacked 40×16+40×16 keyboardControlStack
- Single 40×40 keyboard toggle aligns with mic/send sizes
- ⛶ expand button moves to textfield top-left (mirroring × top-right)
- ⛶ always visible regardless of text content
- Bump text container top inset to clear the ⛶ overlay

Spec § 5.6.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 12: ScrollbackWheelOverlay direct-mode hide

### Task 12.1: 隐藏 direct mode 的滚屏 overlay

**Files:**
- Modify: `TmuxMobile/Views/ScrollbackWheelOverlay.swift`

- [ ] **Step 12.1.1: 读 ScrollbackWheelOverlay**

Open the file. The body likely starts with `var body: some View {`. Wrap the content in an early-return based on the active key being tmux:

- [ ] **Step 12.1.2: 加 direct-mode 早退**

Find the entry point of the overlay's `body`. Wrap with a guard:

```swift
    var body: some View {
        // Direct-shell sessions have no tmux copy-mode, so the scrollback
        // ruler / wheel makes no sense there. Render nothing.
        if appState.activeKey?.isTmux != true {
            EmptyView()
        } else {
            // existing body
            // ...
        }
    }
```

If the existing body is large, refactor it into a private `tmuxBody` and write:

```swift
    var body: some View {
        if appState.activeKey?.isTmux == true {
            tmuxBody
        }
    }
```

- [ ] **Step 12.1.3: Build**

```bash
xcodebuild build -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 12.1.4: Commit**

```bash
git add TmuxMobile/Views/ScrollbackWheelOverlay.swift
git commit -m "$(cat <<'EOF'
ios: ScrollbackWheelOverlay — hide in direct-shell mode

Direct SSH sessions have no tmux copy-mode, so S-PageUp / Ctrl-Y/E
do nothing. Render EmptyView when activeKey is not tmux. Spec § 4 + 9.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Phase 13: Build + device install + 手动验证

### Task 13.1: 完整 build + 测试

- [ ] **Step 13.1.1: 全量测试**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -30
```

Expected: all tests pass.

- [ ] **Step 13.1.2: Device build**

```bash
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'generic/platform=iOS' -allowProvisioningUpdates build 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 13.1.3: 装 + 启动**

```bash
APP=$(find ~/Library/Developer/Xcode/DerivedData -path '*Products/Debug-iphoneos/TmuxMobile.app' | head -1)
echo "APP: $APP"
xcrun devicectl list devices
# Then for each connected device UDID:
# xcrun devicectl device install app --device <UDID> "$APP"
# xcrun devicectl device process launch --device <UDID> com.ant3213468846.tmuxmobile.lj
```

### Task 13.2: 手动验证 checklist

执行 spec § 8 的手动验证清单。每条 ☑ 后才算 done。

- [ ] 新建 tmux 会话 → 未激活 → 点圆点激活 → 进入 → 用 InputBar 输入 → 看到回显
- [ ] 新建 SSH 直连 + cwd → 激活 → 进入 → 第一行是该 cwd 下的 prompt
- [ ] 已激活 2+ row，arc 切换实时预览，松手提交，UI 更新
- [ ] tmux 会话里 capsule ▣ tap → 弹窗起来在 tmux pane_current_path
- [ ] 弹窗里跑 `pwd` 与底层 tmux 一致
- [ ] 弹窗 ✕、capsule ✕、sheet 下拉、collapse、切 session、deactivate 都能关弹窗
- [ ] App 后台 → 前台 → 所有 row 仍在但未激活
- [ ] Direct 模式下 ScrollbackWheelOverlay 不渲染
- [ ] InputBar：⛶ 在 text field 左上角始终可见、键盘按钮 40×40
- [ ] 未激活 row 主区域 tap → shake + "先激活" 提示

### Task 13.3: 最终 commit + tag

如果手动验证全过：

```bash
git log --oneline ^main HEAD  # 应该看到 ~13-15 个 commit
```

合并到 main（如果在 feature branch 上工作）或者保持线性 history。

---

## Self-Review Notes

我已对照 spec 跑了一遍每节，覆盖如下：

| Spec § | 覆盖在 |
|---|---|
| § 2 (用户能看到的变化) | phase 5-12 |
| § 3 (数据模型) | phase 1, 3 |
| § 4 (TerminalSession) | phase 2 |
| § 5.1 (SessionRow) | phase 5 |
| § 5.2 (BottomCreateButton) | phase 6 |
| § 5.3 (CapsuleTitleBar) | phase 7 |
| § 5.4 (PopupTerminalView) | phase 10 |
| § 5.5 (Arc preview) | phase 9 |
| § 5.6 (InputBar) | phase 11 |
| § 6 (data flow) | 隐式覆盖在各 phase |
| § 7 (SSH 直连边界) | 未实现 wrap，无 task |
| § 8 (testing) | phase 1, 3, 4, 9, 13 |
| § 9 (follow-up) | 未实现的项目仍是 follow-up |
| § 10 (兼容性) | phase 3 back-compat aliases |
| § 11 (风险) | 手动验证 checklist 覆盖 |

未做：scrollback wheel 在 direct mode 隐藏（phase 12 已加）；activation 失败 inline 提示（spec self-review 时备注的边界，可放 follow-up；现行实现 onClose 会自动 deactivate 并显示在 row 上 spinner 消失但不会有 alert）。

---

## Execution Handoff

**Plan complete and saved to `docs/superpowers/plans/2026-05-18-ssh-terminal.md`. Two execution options:**

**1. Subagent-Driven (recommended)** — I dispatch a fresh subagent per task, review between tasks, fast iteration. Good for a 13-phase plan like this so context stays focused.

**2. Inline Execution** — Execute tasks in this session using executing-plans. Faster start, but my context will fill up with the full implementation.

**Which approach?**
