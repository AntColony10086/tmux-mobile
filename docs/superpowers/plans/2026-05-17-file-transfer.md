# SFTP File Transfer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add bidirectional file transfer (upload from device, browse + download from server) to TmuxMobile via Citadel's native SFTP. Upload trigger reuses the InputBar's trailing button — paperclip when text is empty (tap = upload to active pane's cwd, long-press = menu with upload + server-browser), paperplane.fill when text is non-empty (existing send). Live transfers render as rows in a strip above the terminal area.

**Architecture:** Three layers.
1. **Transport** — `SSHTransport.openSFTP()` exposes Citadel's `SFTPClient`; `SSHTmuxClient.paneCurrentPath(forId:)` runs `tmux display -p` to resolve the active pane's working directory.
2. **Domain** — `TransferTask` value type holds per-transfer state; `SFTPTransferClient` streams upload/download in 32 KiB chunks and lists directories; `TransferManager` (an `@Observable`) owns the queue, runs at most 2 concurrent transfers, publishes progress on the main actor.
3. **UI** — `InputBar`'s trailing button switches icon based on `inputText.isEmpty`. New sheets: `.fileImporter` (system) for upload, `ServerFileBrowser` (custom SwiftUI) for download. `TransferProgressOverlay` lives in `DrawerListView.drawerBody` between title bar and terminal Divider, visible only when transfers are in flight.

**Tech stack:** SwiftUI iOS 17+, Citadel 0.9.2 (already in `Package.swift`), `UTType`, `.fileImporter`, `ShareLink`. Build with `xcodebuild`; deploy with `xcrun devicectl device install app`.

**Spec:** `docs/superpowers/specs/2026-05-17-file-transfer-design.md`

**Citadel SFTP API surface** (verified via `ios/build/SourcePackages/checkouts/Citadel/Sources/Citadel/SFTP/Client/SFTPClient.swift`):
- `Citadel.SSHClient.openSFTP(logger:) async throws -> SFTPClient`
- `SFTPClient.listDirectory(atPath:) async throws -> [...]`
- `SFTPClient.openFile(filePath:flags:attributes:) async throws -> SFTPFile`
- `SFTPClient.withFile<R>(filePath:flags:attributes:_:)` — scoped, auto-closes
- `SFTPClient.getRealPath(atPath:)`, `getAttributes`, `createDirectory`, `remove`, `rmdir`, `rename`
- `SFTPClient.close() async throws`

For `SFTPFile`'s exact write/read signatures, read
`ios/build/SourcePackages/checkouts/Citadel/Sources/Citadel/SFTP/Client/SFTPFile.swift` during Task 1.

**Devices for install** (already provisioned + paired):
- iPad Pro 11-inch: `38A98258-C7AF-55BD-A792-090111FBB6D1` (`ant-iPad`)
- iPhone 14 Pro Max: `3555815E-3EB9-5E99-A6B7-7702FBF0777E` (`antcolony`)

Signing team: `3HWPDKM4MC`. Bundle ID: `com.ant3213468846.tmuxmobile.lj`.

---

## File Structure

**New:**
- `ios/TmuxMobile/Models/FileTransfer.swift` — `TransferTask` + `TransferDirection` + `TransferStatus`.
- `ios/TmuxMobile/Models/TransferManager.swift` — `@Observable` queue + concurrency limit + progress publishing.
- `ios/TmuxMobile/Networking/SFTPTransferClient.swift` — thin wrapper over Citadel's `SFTPClient` exposing async `upload(local:remotePath:progress:)`, `download(remotePath:local:progress:)`, `list(remotePath:)`. Lazily opens + reuses the underlying client.
- `ios/TmuxMobile/Views/ServerFileBrowser.swift` — sheet UI for browsing remote dirs and picking a file to download.
- `ios/TmuxMobile/Views/TransferProgressOverlay.swift` — rows for in-flight transfers.

**Modified:**
- `ios/TmuxMobile/Networking/SSHClient.swift` — add `openSFTP()` on `SSHTransport`.
- `ios/TmuxMobile/Networking/SSHTmuxClient.swift` — add `paneCurrentPath(forId:) async throws -> String`.
- `ios/TmuxMobile/Models/AppState.swift` — own a `TransferManager`; expose `transfers` and `paneCurrentPath(for:)`; cache cwd per session for 30 s.
- `ios/TmuxMobile/Views/InputBar.swift` — `SendButton` becomes context-sensitive `TrailingActionButton`. Add `.fileImporter` modifier + long-press menu wiring + a `.sheet` for the server browser.
- `ios/TmuxMobile/Views/DrawerListView.swift` — insert `TransferProgressOverlay` between `drawerTitleBar` and the existing `Divider()` in `drawerBody`.

**Untouched:** Models other than AppState, Voice/, Storage/, ScrollbackWheelOverlay, ArcSwitcherOverlay, TerminalHostView, ConnectionStatusBar, SettingsView, all existing tests.

---

### Task 1: Backbone — models + SFTP wrapper + transport `openSFTP` + pane-cwd query

**Files:**
- Create: `ios/TmuxMobile/Models/FileTransfer.swift`
- Create: `ios/TmuxMobile/Networking/SFTPTransferClient.swift`
- Modify: `ios/TmuxMobile/Networking/SSHClient.swift`
- Modify: `ios/TmuxMobile/Networking/SSHTmuxClient.swift`

- [ ] **Step 1: Read the Citadel SFTPFile API to confirm write/read signatures**

```bash
cat /Users/ant/apple/ios/build/SourcePackages/checkouts/Citadel/Sources/Citadel/SFTP/Client/SFTPFile.swift
```

You'll need the write and read function names + parameter shapes. Common names: `write(_ buffer: ByteBuffer, at: UInt64)` / `read(from: UInt64, length: UInt32)`. Confirm and use the actual signatures in your wrapper.

- [ ] **Step 2: Write `FileTransfer.swift`**

Create `ios/TmuxMobile/Models/FileTransfer.swift`:

```swift
import Foundation

/// Direction of a single file transfer.
enum TransferDirection: Equatable {
    case up   // device → server
    case down // server → device
}

/// Lifecycle of a transfer. `.failed` carries a user-facing message.
/// `.cancelled` is the result of an explicit user cancel.
enum TransferStatus: Equatable {
    case pending
    case inProgress
    case done
    case failed(String)
    case cancelled
}

/// One row in the transfer queue. `bytesSent` and `status` mutate; the rest
/// is set at creation time.
struct TransferTask: Identifiable, Equatable {
    let id: UUID
    let direction: TransferDirection
    /// Local URL — source for upload, destination for download.
    let localURL: URL
    /// Absolute remote path — destination for upload, source for download.
    let remotePath: String
    let bytesTotal: UInt64
    var bytesSent: UInt64
    var status: TransferStatus
    let startedAt: Date

    init(
        direction: TransferDirection,
        localURL: URL,
        remotePath: String,
        bytesTotal: UInt64
    ) {
        self.id = UUID()
        self.direction = direction
        self.localURL = localURL
        self.remotePath = remotePath
        self.bytesTotal = bytesTotal
        self.bytesSent = 0
        self.status = .pending
        self.startedAt = Date()
    }

    /// Human-friendly filename for the progress row.
    var displayName: String {
        switch direction {
        case .up:   return localURL.lastPathComponent
        case .down: return (remotePath as NSString).lastPathComponent
        }
    }

    /// 0.0 … 1.0; clamped. Returns 0 when bytesTotal is 0 to avoid div-by-zero.
    var fraction: Double {
        guard bytesTotal > 0 else { return 0 }
        return min(1.0, Double(bytesSent) / Double(bytesTotal))
    }
}
```

- [ ] **Step 3: Write `SFTPTransferClient.swift`**

Create `ios/TmuxMobile/Networking/SFTPTransferClient.swift`. Use the SFTPFile API confirmed in Step 1. Skeleton:

```swift
import Foundation
import Citadel
import NIOCore

/// Async wrapper over Citadel's SFTPClient. Owns ONE SFTPClient instance,
/// lazily opened the first time a transfer runs. Provides streaming
/// upload/download in 32 KiB chunks and directory listing.
///
/// Concurrency: the underlying SFTPClient serializes requests internally
/// (single SSH channel), so multiple concurrent `upload` calls will
/// interleave but not corrupt state.
actor SFTPTransferClient {
    /// Returns the live Citadel SSHClient that we should open SFTP on.
    /// Provided as a closure so the manager doesn't depend on the
    /// concrete `SSHTransport` type.
    private let sshFactory: @Sendable () async throws -> Citadel.SSHClient

    private var client: Citadel.SFTPClient?

    static let chunkSize: Int = 32 * 1024

    init(sshFactory: @escaping @Sendable () async throws -> Citadel.SSHClient) {
        self.sshFactory = sshFactory
    }

    /// Open (or reuse) the SFTPClient.
    private func ensureClient() async throws -> Citadel.SFTPClient {
        if let client { return client }
        let ssh = try await sshFactory()
        let new = try await ssh.openSFTP()
        self.client = new
        return new
    }

    func close() async {
        if let c = client {
            try? await c.close()
            client = nil
        }
    }

    /// Upload `localURL` to `remotePath`, calling `progress` with cumulative
    /// bytes written after each chunk. Overwrites any existing file.
    func upload(
        localURL: URL,
        remotePath: String,
        progress: @Sendable (UInt64) -> Void
    ) async throws {
        let sftp = try await ensureClient()
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        // Use the verified Citadel API for openFile + write. The flags
        // should be write|create|truncate (Citadel exposes its own enum).
        // Example shape — adjust to actual API discovered in Step 1:
        let file = try await sftp.openFile(
            filePath: remotePath,
            flags: [.write, .create, .truncate]
        )
        defer { Task { try? await file.close() } }

        var offset: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = handle.readData(ofLength: Self.chunkSize)
            if chunk.isEmpty { break }
            var buf = ByteBufferAllocator().buffer(capacity: chunk.count)
            buf.writeBytes(chunk)
            try await file.write(buf, at: offset)
            offset += UInt64(chunk.count)
            progress(offset)
        }
    }

    /// Download `remotePath` into `localURL`, calling `progress` with
    /// cumulative bytes read. Truncates any existing local file.
    func download(
        remotePath: String,
        localURL: URL,
        progress: @Sendable (UInt64) -> Void
    ) async throws {
        let sftp = try await ensureClient()

        // getAttributes for total size.
        let attrs = try await sftp.getAttributes(atPath: remotePath)
        let total = attrs.size ?? 0    // UInt64 in Citadel

        let file = try await sftp.openFile(
            filePath: remotePath,
            flags: [.read]
        )
        defer { Task { try? await file.close() } }

        FileManager.default.createFile(atPath: localURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: localURL)
        defer { try? writer.close() }

        var offset: UInt64 = 0
        while offset < total || total == 0 {
            try Task.checkCancellation()
            let buf = try await file.read(from: offset, length: UInt32(Self.chunkSize))
            let bytes = buf.getBytes(at: buf.readerIndex, length: buf.readableBytes) ?? []
            if bytes.isEmpty { break }
            writer.write(Data(bytes))
            offset += UInt64(bytes.count)
            progress(offset)
        }
    }

    /// List the contents of `remotePath`. Returns names + isDirectory + size.
    struct Entry: Identifiable, Equatable {
        let id: String
        let name: String
        let isDirectory: Bool
        let size: UInt64
        var url: String { id }
    }

    func list(remotePath: String) async throws -> [Entry] {
        let sftp = try await ensureClient()
        let raw = try await sftp.listDirectory(atPath: remotePath)
        // Citadel returns an array of name records; flatten + filter dotfiles
        // is up to us. Map to Entry — exact field names depend on Citadel
        // (e.g. raw.flatMap { $0.components } each with .filename, .attributes).
        var out: [Entry] = []
        for batch in raw {
            for component in batch.components {
                let name = component.filename
                if name == "." || name == ".." { continue }
                let isDir = component.attributes.permissions.map { $0 & 0o040000 != 0 } ?? false
                let size = component.attributes.size ?? 0
                let joined = remotePath.hasSuffix("/")
                    ? "\(remotePath)\(name)"
                    : "\(remotePath)/\(name)"
                out.append(Entry(id: joined, name: name, isDirectory: isDir, size: size))
            }
        }
        out.sort {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return out
    }
}
```

**Adjustments expected**: the Citadel `flags`, `openFile` argument order, `attributes.size`, `attributes.permissions`, and the `listDirectory` return shape may differ slightly from this sketch. Read `SFTPFile.swift` (Step 1) and the relevant Message types in `Citadel/SFTP/SFTPMessage.swift` to pin down the exact symbols, then update the wrapper.

- [ ] **Step 4: Expose `openSFTP()` on `SSHTransport`**

Open `ios/TmuxMobile/Networking/SSHClient.swift`. After the `disconnect()` method, add:

```swift
    /// Underlying Citadel SSHClient if connected; nil otherwise. Used by
    /// SFTPTransferClient to open an SFTP channel on the live connection.
    func openSFTP() async throws -> Citadel.SFTPClient {
        guard let client = client else { throw SSHError.notConnected }
        return try await client.openSFTP()
    }

    /// Bare access to the underlying Citadel client (read-only). Lets
    /// callers — e.g. an `SFTPTransferClient` factory — observe the live
    /// connection without going through `openSFTP` (which opens a new
    /// channel every call). Returns nil if disconnected.
    var citadelClient: Citadel.SSHClient? {
        get async { client }
    }
```

(The first method opens a fresh SFTP channel; the second returns the existing SSHClient so a factory closure can call `openSFTP` lazily and reuse the result. Tasks 2 uses the factory variant.)

- [ ] **Step 5: Add `paneCurrentPath(forId:)` to `SSHTmuxClient`**

Open `ios/TmuxMobile/Networking/SSHTmuxClient.swift`. After `renameSession`, add:

```swift
    /// `tmux display -p -t $N '#{pane_current_path}'` — returns the cwd of
    /// the active pane of session `$id`. Throws on tmux error; returns the
    /// trimmed path on success. Caller handles nil / non-absolute response.
    func paneCurrentPath(forId id: Int) async throws -> String {
        let cmd = Self.pathPrefix
            + "tmux display -p -t \(shellSingleQuote("$\(id)")) '#{pane_current_path}'"
        let raw = try await transport.run(cmd)
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
```

- [ ] **Step 6: Build**

```bash
cd /Users/ant/apple/ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphoneos -destination 'generic/platform=iOS' -allowProvisioningUpdates -configuration Debug -quiet build 2>&1 | grep -E "(error:|BUILD)" | head -10; echo exit=$?
```

Expect `exit=0`. If Citadel's API names differ from the sketch in Step 3, the build will surface them — fix and re-build.

- [ ] **Step 7: xcodegen + commit**

The two new files (`FileTransfer.swift`, `SFTPTransferClient.swift`) need to be picked up by Xcode:

```bash
cd /Users/ant/apple/ios && xcodegen generate
cd /Users/ant/apple && git add ios/TmuxMobile/Models/FileTransfer.swift ios/TmuxMobile/Networking/SFTPTransferClient.swift ios/TmuxMobile/Networking/SSHClient.swift ios/TmuxMobile/Networking/SSHTmuxClient.swift ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
ios: SFTP transfer backbone — models, wrapper, transport hook, tmux cwd

TransferTask value type + lifecycle enums.
SFTPTransferClient: actor that lazily opens Citadel's SFTPClient and
streams upload/download in 32 KiB chunks plus listDirectory.
SSHTransport gains openSFTP() and exposes citadelClient for factory use.
SSHTmuxClient gains paneCurrentPath(forId:) via tmux display -p.

No UI / queue / progress publishing yet — those come in Task 2.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 2: `TransferManager` + `AppState` integration

**Files:**
- Create: `ios/TmuxMobile/Models/TransferManager.swift`
- Modify: `ios/TmuxMobile/Models/AppState.swift`

- [ ] **Step 1: Read AppState to understand the existing surface**

```bash
sed -n '1,80p' /Users/ant/apple/ios/TmuxMobile/Models/AppState.swift
```

Note the type — currently `@Observable final class AppState`. You'll add a `let transfers: TransferManager` and a `paneCurrentPath(forSession:)` async method that caches per-session for 30 s.

- [ ] **Step 2: Write `TransferManager.swift`**

Create `ios/TmuxMobile/Models/TransferManager.swift`:

```swift
import Foundation
import Observation

/// Queue + concurrency limit + progress publishing for SFTP transfers.
///
/// At most `maxConcurrent` tasks run at once; the rest sit in `.pending`.
/// All state mutations happen on the main actor so SwiftUI views can bind
/// directly to `tasks`.
@MainActor
@Observable
final class TransferManager {
    static let maxConcurrent = 2

    private(set) var tasks: [TransferTask] = []
    private var runningCount: Int = 0
    private var taskHandles: [UUID: Task<Void, Never>] = [:]
    private let sftp: SFTPTransferClient

    init(sftp: SFTPTransferClient) {
        self.sftp = sftp
    }

    var activeCount: Int {
        tasks.filter {
            if case .pending = $0.status { return true }
            if case .inProgress = $0.status { return true }
            return false
        }.count
    }

    /// Enqueue an upload. `bytesTotal` is read from the local file.
    func enqueueUpload(localURL: URL, remotePath: String) {
        let total = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        var task = TransferTask(direction: .up, localURL: localURL, remotePath: remotePath, bytesTotal: total)
        task.status = .pending
        tasks.append(task)
        pump()
    }

    /// Enqueue a download. `bytesTotal` will be filled in by the worker
    /// once the remote attributes are fetched.
    func enqueueDownload(remotePath: String, localURL: URL) {
        var task = TransferTask(direction: .down, localURL: localURL, remotePath: remotePath, bytesTotal: 0)
        task.status = .pending
        tasks.append(task)
        pump()
    }

    func cancel(_ id: UUID) {
        taskHandles[id]?.cancel()
    }

    /// Remove a finished / failed / cancelled task from the visible list.
    func dismiss(_ id: UUID) {
        tasks.removeAll { $0.id == id }
    }

    /// Look for pending tasks to start, up to `maxConcurrent`.
    private func pump() {
        while runningCount < Self.maxConcurrent,
              let idx = tasks.firstIndex(where: { if case .pending = $0.status { return true } else { return false } }) {
            startTask(at: idx)
        }
    }

    private func startTask(at index: Int) {
        let id = tasks[index].id
        let direction = tasks[index].direction
        let localURL = tasks[index].localURL
        let remotePath = tasks[index].remotePath
        tasks[index].status = .inProgress
        runningCount += 1
        let handle = Task { [weak self] in
            await self?.run(id: id, direction: direction, localURL: localURL, remotePath: remotePath)
        }
        taskHandles[id] = handle
    }

    private func run(id: UUID, direction: TransferDirection, localURL: URL, remotePath: String) async {
        do {
            switch direction {
            case .up:
                // Security-scoped resource access for files picked via fileImporter.
                let didStart = localURL.startAccessingSecurityScopedResource()
                defer { if didStart { localURL.stopAccessingSecurityScopedResource() } }
                try await sftp.upload(localURL: localURL, remotePath: remotePath) { sent in
                    Task { @MainActor [weak self] in self?.updateBytes(id: id, sent: sent) }
                }
            case .down:
                try await sftp.download(remotePath: remotePath, localURL: localURL) { sent in
                    Task { @MainActor [weak self] in self?.updateBytes(id: id, sent: sent) }
                }
            }
            finish(id: id, status: .done)
            // Auto-fade success rows after 1.5 s.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                self?.dismiss(id)
            }
        } catch is CancellationError {
            finish(id: id, status: .cancelled)
        } catch {
            finish(id: id, status: .failed(error.localizedDescription))
        }
    }

    private func updateBytes(id: UUID, sent: UInt64) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].bytesSent = sent
        if tasks[idx].bytesTotal == 0 {
            // For downloads where total wasn't known up front, treat
            // bytesSent as the rolling total (progress bar will lerp).
            tasks[idx].bytesTotal = sent
        }
    }

    private func finish(id: UUID, status: TransferStatus) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].status = status
        runningCount = max(0, runningCount - 1)
        taskHandles[id] = nil
        pump()
    }
}
```

- [ ] **Step 3: Wire `TransferManager` into `AppState`**

Add to `AppState`:

```swift
    let transfers: TransferManager

    /// Per-session cwd cache: id → (path, fetchedAt). 30 s TTL.
    private var cwdCache: [Int: (path: String, fetchedAt: Date)] = [:]
    private static let cwdCacheTTL: TimeInterval = 30

    func paneCurrentPath(forSessionId id: Int) async -> String? {
        if let cached = cwdCache[id],
           Date().timeIntervalSince(cached.fetchedAt) < Self.cwdCacheTTL {
            return cached.path
        }
        do {
            let p = try await sshTmux.paneCurrentPath(forId: id)
            guard p.hasPrefix("/") else { return nil }
            cwdCache[id] = (p, Date())
            return p
        } catch {
            return nil
        }
    }
```

…and at init time, build the `transfers` instance with an SFTP factory bound to the live transport:

```swift
let sftpClient = SFTPTransferClient { [weak transport] in
    guard let t = transport, let c = await t.citadelClient else {
        throw SSHError.notConnected
    }
    return c
}
self.transfers = TransferManager(sftp: sftpClient)
```

Adjust the closure's capture to whatever `AppState` actually holds (it might already own an `SSHTmuxClient` whose `transport` is private — in that case add a `func makeSFTPFactory() -> ...` helper on the client and call it).

- [ ] **Step 4: Build**

```bash
cd /Users/ant/apple/ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphoneos -destination 'generic/platform=iOS' -allowProvisioningUpdates -configuration Debug -quiet build 2>&1 | grep -E "(error:|BUILD)" | head -10; echo exit=$?
```

Expect `exit=0`.

- [ ] **Step 5: xcodegen + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
cd /Users/ant/apple && git add ios/TmuxMobile/Models/TransferManager.swift ios/TmuxMobile/Models/AppState.swift ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
ios: TransferManager + AppState wiring

@MainActor @Observable manager owns the transfer queue (max 2
concurrent), runs upload/download via SFTPTransferClient, updates
TransferTask state on the main actor for direct SwiftUI binding.
AppState gains transfers, paneCurrentPath(forSessionId:) with a 30 s
per-session cwd cache, and bootstraps SFTPTransferClient with a
factory closure bound to the live SSH transport.

No UI yet — Task 3 wires the InputBar button.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: `InputBar` trailing button refactor

Replace the existing `SendButton` with a single `TrailingActionButton` whose icon and behavior depend on `inputText.isEmpty`. Upload + browser flows are wired to placeholders in this commit; real implementations come in Tasks 4 and 5.

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

- [ ] **Step 1: Read the current `SendButton` site + `canSend`**

```bash
grep -n "SendButton\|canSend\|paperplane\|fileImporter" /Users/ant/apple/ios/TmuxMobile/Views/InputBar.swift
```

Locate the call site (in the body's bottom `HStack`) and the existing `private struct SendButton`. The refactor preserves the same slot and same disabled-when-no-terminal behavior.

- [ ] **Step 2: Replace `SendButton` with `TrailingActionButton`**

In `InputBar.swift`, replace the `private struct SendButton: View { ... }` declaration with:

```swift
/// Trailing action button. Two visual modes driven by whether the
/// input field has any text:
/// - Empty: paperclip icon. Tap → file picker (upload). Long-press →
///   menu with upload + server-browse options.
/// - Non-empty: paperplane.fill icon. Tap → send the typed text.
private struct TrailingActionButton: View {
    let mode: Mode
    let enabled: Bool
    let onSend: () -> Void
    let onUploadTap: () -> Void
    let onShowMenu: () -> Void

    enum Mode { case send, file }

    var body: some View {
        Button {
            switch mode {
            case .send: onSend()
            case .file: onUploadTap()
            }
        } label: {
            Image(systemName: mode == .send ? "paperplane.fill" : "paperclip")
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(enabled ? Color.accentColor : Color.gray.opacity(0.35)))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(mode == .send ? "Send" : "Attach file")
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    if mode == .file, enabled { onShowMenu() }
                }
        )
    }
}
```

- [ ] **Step 3: Update the call site in `InputBar.body`**

Find the line where `SendButton(enabled: canSend, action: send)` is rendered (in the bottom `HStack`). Replace with:

```swift
                TrailingActionButton(
                    mode: appState.inputText.isEmpty ? .file : .send,
                    enabled: appState.activeTerminal != nil
                        && (appState.inputText.isEmpty || !appState.inputText.isEmpty),
                    onSend: send,
                    onUploadTap: { showFileImporter = true },
                    onShowMenu: { showTransferMenu = true }
                )
```

…and update the `canSend` computed property to be unused (just remove it — `TrailingActionButton.enabled` directly inspects `activeTerminal` and treats empty-text as "still enabled in file mode").

- [ ] **Step 4: Add the two `@State` flags + placeholder handlers**

In `InputBar`'s state vars:

```swift
    @State private var showFileImporter: Bool = false
    @State private var showTransferMenu: Bool = false
    @State private var showServerBrowser: Bool = false
```

At the end of `InputBar.body`, after the closing `}` of the bottom `HStack` (but inside the outer `VStack(spacing: 0) { ... }`), chain on:

```swift
        .confirmationDialog("File transfer", isPresented: $showTransferMenu, titleVisibility: .hidden) {
            Button("Upload from device") { showFileImporter = true }
            Button("Browse server") { showServerBrowser = true }
            Button("Cancel", role: .cancel) { }
        }
```

The `.fileImporter` modifier is added in Task 4. `.sheet(isPresented: $showServerBrowser)` is added in Task 5.

- [ ] **Step 5: Build**

```bash
cd /Users/ant/apple/ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphoneos -destination 'generic/platform=iOS' -allowProvisioningUpdates -configuration Debug -quiet build 2>&1 | grep -E "(error:|BUILD)" | head -10; echo exit=$?
```

Expect `exit=0`.

- [ ] **Step 6: Commit**

```bash
cd /Users/ant/apple && git add ios/TmuxMobile/Views/InputBar.swift
git commit -m "$(cat <<'EOF'
ios: context-sensitive InputBar trailing button (📎 ↔ ✈️)

Replace SendButton with TrailingActionButton. Empty inputText →
paperclip icon (still enabled — fires file importer on tap, menu on
long-press). Non-empty inputText → paperplane.fill (sends text). Both
modes share the same circular slot and disabled-when-no-active-terminal
gate. Tap-to-upload and long-press menu are wired to @State flags;
the actual fileImporter + browser sheet come in Tasks 4 and 5.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 4: Upload flow — `.fileImporter` + enqueue + cwd resolution

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

- [ ] **Step 1: Add the `.fileImporter` modifier**

After the `.confirmationDialog(...)` added in Task 3 Step 4, chain on:

```swift
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFilePick(result)
        }
```

- [ ] **Step 2: Implement `handleFilePick`**

Add this method to `InputBar`:

```swift
    private func handleFilePick(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        guard let sessionId = appState.activeTerminalId else { return }
        Task {
            guard let cwd = await appState.paneCurrentPath(forSessionId: sessionId) else {
                return  // silently bail; future enhancement: surface as toast
            }
            for url in urls {
                let remotePath = cwd.hasSuffix("/")
                    ? "\(cwd)\(url.lastPathComponent)"
                    : "\(cwd)/\(url.lastPathComponent)"
                appState.transfers.enqueueUpload(localURL: url, remotePath: remotePath)
            }
        }
    }
```

(`appState.activeTerminalId` is `Int?` — the same `$N` integer suffix that `Session.id` uses. `SSHTmuxClient.paneCurrentPath(forId:)` quotes it as `$N` when running `tmux display -p`.)

- [ ] **Step 3: Build**

```bash
cd /Users/ant/apple/ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphoneos -destination 'generic/platform=iOS' -allowProvisioningUpdates -configuration Debug -quiet build 2>&1 | grep -E "(error:|BUILD)" | head -10; echo exit=$?
```

Expect `exit=0`.

- [ ] **Step 4: Commit**

```bash
cd /Users/ant/apple && git add ios/TmuxMobile/Views/InputBar.swift
git commit -m "$(cat <<'EOF'
ios: upload flow — fileImporter wired to TransferManager

Tap paperclip → SwiftUI .fileImporter (allowsMultipleSelection: true).
On confirm: resolve the active session's pane cwd via AppState's
cached query, then enqueue one upload per picked URL with remote
path = cwd/filename. Progress UI lands in Task 6.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: Server browser sheet + download flow

**Files:**
- Create: `ios/TmuxMobile/Views/ServerFileBrowser.swift`
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

- [ ] **Step 1: Write `ServerFileBrowser.swift`**

Create `ios/TmuxMobile/Views/ServerFileBrowser.swift`:

```swift
import SwiftUI

/// Browse remote directories via SFTP and pick a file to download.
/// Downloads stream into a temp URL; on completion the sheet dismisses
/// and the caller shows a ShareLink so the user picks where to save.
struct ServerFileBrowser: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// Initial directory — resolved by caller from pane_current_path.
    let initialPath: String

    /// Invoked once a download finishes; caller presents a share sheet
    /// for the returned local file URL.
    let onDownloaded: (URL) -> Void

    @State private var currentPath: String
    @State private var entries: [SFTPTransferClient.Entry] = []
    @State private var loading: Bool = true
    @State private var error: String? = nil

    init(initialPath: String, onDownloaded: @escaping (URL) -> Void) {
        self.initialPath = initialPath
        self.onDownloaded = onDownloaded
        self._currentPath = State(initialValue: initialPath)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(currentPath)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await load() } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
                .task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            ProgressView().controlSize(.large)
        } else if let error {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(error).multilineTextAlignment(.center).padding(.horizontal)
                Button("Retry") { Task { await load() } }
            }
        } else {
            List {
                if currentPath != "/" {
                    Button {
                        currentPath = parentPath(of: currentPath)
                        Task { await load() }
                    } label: {
                        Label("..", systemImage: "arrow.turn.left.up")
                    }
                }
                ForEach(entries) { entry in
                    Button { tap(entry) } label: {
                        HStack {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                            Text(entry.name)
                            Spacer()
                            if !entry.isDirectory {
                                Text(formatSize(entry.size))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private func tap(_ entry: SFTPTransferClient.Entry) {
        if entry.isDirectory {
            currentPath = entry.id
            Task { await load() }
        } else {
            // Stream to a temp file, then surface to the caller.
            let tmpDir = FileManager.default.temporaryDirectory
            let tmpURL = tmpDir.appendingPathComponent(UUID().uuidString + "-" + entry.name)
            appState.transfers.enqueueDownload(remotePath: entry.id, localURL: tmpURL)
            // Watch the transfer; when done, dismiss and hand the URL up.
            Task { @MainActor in
                while let task = appState.transfers.tasks.first(where: { $0.localURL == tmpURL }) {
                    if case .done = task.status {
                        onDownloaded(tmpURL)
                        dismiss()
                        return
                    }
                    if case .failed = task.status { return }
                    if case .cancelled = task.status { return }
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            // Reach the SFTP client through AppState's transfers manager.
            // For listing we want a direct (non-enqueued) call — add a
            // pass-through if AppState doesn't already expose one.
            entries = try await appState.transfers.list(remotePath: currentPath)
            loading = false
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func parentPath(of path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let nsParent = (trimmed as NSString).deletingLastPathComponent
        return nsParent.isEmpty ? "/" : nsParent
    }

    private func formatSize(_ bytes: UInt64) -> String {
        let bcf = ByteCountFormatter()
        bcf.allowedUnits = [.useKB, .useMB, .useGB]
        bcf.countStyle = .file
        return bcf.string(fromByteCount: Int64(bytes))
    }
}
```

- [ ] **Step 2: Expose `list(remotePath:)` on `TransferManager`**

Add this passthrough to `TransferManager`:

```swift
    func list(remotePath: String) async throws -> [SFTPTransferClient.Entry] {
        try await sftp.list(remotePath: remotePath)
    }
```

(Yes, this creates a coupling between view and the SFTP client through the manager, but it's the cleanest layering: the view never needs to know how SFTP is connected.)

- [ ] **Step 3: Wire the browser sheet + share sheet into `InputBar`**

Add to `InputBar`'s state:

```swift
    @State private var downloadedFileURL: URL? = nil
    @State private var initialBrowserPath: String? = nil
```

After the `.fileImporter` modifier added in Task 4, add:

```swift
        .sheet(isPresented: $showServerBrowser, onDismiss: { initialBrowserPath = nil }) {
            if let path = initialBrowserPath {
                ServerFileBrowser(initialPath: path) { url in
                    downloadedFileURL = url
                }
            } else {
                ProgressView()
                    .task { initialBrowserPath = await resolveInitialBrowserPath() }
            }
        }
        .sheet(item: Binding(
            get: { downloadedFileURL.map(IdentifiedURL.init) },
            set: { downloadedFileURL = $0?.url }
        )) { idURL in
            ShareLink(item: idURL.url) {
                Label("Save \(idURL.url.lastPathComponent)", systemImage: "square.and.arrow.up")
                    .padding()
            }
        }
```

Add the helper struct + method:

```swift
    private struct IdentifiedURL: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    private func resolveInitialBrowserPath() async -> String {
        guard let sessionId = appState.activeTerminalId,
              let cwd = await appState.paneCurrentPath(forSessionId: sessionId)
        else {
            return "/"
        }
        return cwd
    }
```

- [ ] **Step 4: Build**

```bash
cd /Users/ant/apple/ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphoneos -destination 'generic/platform=iOS' -allowProvisioningUpdates -configuration Debug -quiet build 2>&1 | grep -E "(error:|BUILD)" | head -10; echo exit=$?
```

Expect `exit=0`.

- [ ] **Step 5: xcodegen + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
cd /Users/ant/apple && git add ios/TmuxMobile/Views/ServerFileBrowser.swift ios/TmuxMobile/Views/InputBar.swift ios/TmuxMobile/Models/TransferManager.swift ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
ios: server browser sheet + download flow

ServerFileBrowser is a SwiftUI sheet that lists a remote directory
via SFTP, lets the user walk into subdirs, and starts a download
when a file is tapped. The download streams to a temp URL through
TransferManager; on success the browser dismisses and InputBar
presents a ShareLink so the user picks where to save.

Long-press on the paperclip → menu → "Browse server" → sheet
opens at the active session's pane cwd (falls back to "/").

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 6: `TransferProgressOverlay` + drawer integration + device install

**Files:**
- Create: `ios/TmuxMobile/Views/TransferProgressOverlay.swift`
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift`

- [ ] **Step 1: Write `TransferProgressOverlay.swift`**

```swift
import SwiftUI

/// Stack of per-transfer rows. Shown by DrawerListView only when there
/// are transfers in flight. Auto-dismisses successful rows after 1.5s
/// (handled by TransferManager).
struct TransferProgressOverlay: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 4) {
            ForEach(appState.transfers.tasks) { task in
                row(task)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
    }

    @ViewBuilder
    private func row(_ task: TransferTask) -> some View {
        HStack(spacing: 8) {
            Image(systemName: task.direction == .up ? "arrow.up" : "arrow.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(task.displayName)
                .font(.footnote)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            statusOrPercent(task)
            ProgressView(value: task.fraction)
                .progressViewStyle(.linear)
                .frame(width: 80)
            Button {
                switch task.status {
                case .pending, .inProgress: appState.transfers.cancel(task.id)
                default: appState.transfers.dismiss(task.id)
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss transfer")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(rowBackground(task))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder
    private func statusOrPercent(_ task: TransferTask) -> some View {
        switch task.status {
        case .pending:
            Text("Queued").font(.caption2).foregroundStyle(.secondary)
        case .inProgress:
            Text("\(Int(task.fraction * 100))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        case .done:
            Image(systemName: "checkmark").foregroundStyle(.green)
        case .failed(let msg):
            Text(msg).font(.caption2).foregroundStyle(.red).lineLimit(1).truncationMode(.middle)
        case .cancelled:
            Text("Cancelled").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func rowBackground(_ task: TransferTask) -> Color {
        switch task.status {
        case .failed: return Color.red.opacity(0.08)
        case .done:   return Color.green.opacity(0.08)
        default:      return Color(.tertiarySystemBackground)
        }
    }
}
```

- [ ] **Step 2: Insert into `DrawerListView.drawerBody`**

Open `ios/TmuxMobile/Views/DrawerListView.swift`. In the `drawerBody` `VStack`, after the `drawerTitleBar(session: activeSession)` call and before `Divider()`, add:

```swift
                if appState.transfers.activeCount > 0 {
                    TransferProgressOverlay()
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
```

(Keep the existing `Divider()` line right after this — it now sits between the overlay and the terminal area, as the spec requires.)

- [ ] **Step 3: Build**

```bash
cd /Users/ant/apple/ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphoneos -destination 'generic/platform=iOS' -allowProvisioningUpdates -configuration Debug -quiet build 2>&1 | grep -E "(error:|BUILD)" | head -10; echo exit=$?
```

Expect `exit=0`.

- [ ] **Step 4: xcodegen + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
cd /Users/ant/apple && git add ios/TmuxMobile/Views/TransferProgressOverlay.swift ios/TmuxMobile/Views/DrawerListView.swift ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
ios: transfer progress overlay + drawer integration

TransferProgressOverlay renders one row per active TransferTask with
direction arrow, filename, status/percent, linear ProgressView, and
a cancel/dismiss button. Background tints green on success and red
on failure. Inserted into DrawerListView's drawerBody between the
pinned title bar and the terminal area Divider; only mounted when
TransferManager.activeCount > 0.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

- [ ] **Step 5: Install on iPad + iPhone**

```bash
cd /Users/ant/apple/ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphoneos -destination 'generic/platform=iOS' -allowProvisioningUpdates -configuration Debug -quiet build
APP=/Users/ant/Library/Developer/Xcode/DerivedData/TmuxMobile-blxjsbqcmkqaochipcxboumgrhxf/Build/Products/Debug-iphoneos/TmuxMobile.app
xcrun devicectl device install app --device 38A98258-C7AF-55BD-A792-090111FBB6D1 "$APP" 2>&1 | grep -E "(App installed|Error)" | head -2
xcrun devicectl device install app --device 3555815E-3EB9-5E99-A6B7-7702FBF0777E "$APP" 2>&1 | grep -E "(App installed|Error)" | head -2
```

Both should print `App installed:`. If the iPhone is asleep / disconnected, report it — the human will wake it and rerun the install.

---

## Done

When all six tasks check, the user can:

- Tap the paperclip in InputBar with empty text → pick files → upload appears in the progress strip above the terminal → file lands at the active pane's cwd (verify in tmux via `ls`).
- Long-press the paperclip → choose "Browse server" → walk dirs → tap a file → download → share sheet appears to save it locally.
- Type any character → paperclip morphs to paperplane → tap sends text exactly as before.
