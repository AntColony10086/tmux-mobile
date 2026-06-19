import Foundation
import Observation
import UIKit
import Citadel
import NIOCore
import NIOSSH

enum SendResult: Equatable, Sendable {
    case success
    case notReady(String)
    case failed(String)

    var shouldClearComposedText: Bool {
        if case .success = self { return true }
        return false
    }

    var message: String? {
        switch self {
        case .success: return nil
        case .notReady(let message), .failed(let message): return message
        }
    }
}

/// Owns a live SSH PTY for a direct shell connection.
///
/// Lifecycle:
///   1. `start(cols:rows:)` — opens its own SSH connection, requests a PTY
///      of the given size, optionally runs `cd <cwd>; clear`, and begins
///      streaming stdout/stderr bytes through subscribers.
///   2. Caller drives the session via `write(_:)` and `resize(cols:rows:)`.
///   3. `close()` cancels the streaming task and tears down the connection.
///      `onClose(error)` is invoked exactly once.
@MainActor
@Observable
final class TerminalSession {
    let mode: TerminalMode

    /// Fired once when the session ends. `error` is nil on a clean close.
    var onClose: ((Error?) -> Void)?

    /// Reference to the underlying SwiftTerm UIView so scrolling/focus
    /// can drive it programmatically. Set by TerminalHostView.makeUIView.
    weak var terminalViewRef: UIView?

    /// Rolling tail of recent terminal output. Used for new-subscriber
    /// replay. Capped at ~64 KB.
    private(set) var previewText: String = ""
    private static let previewTextCap: Int = 65_536

    /// Multicast PTY byte stream.
    private var byteSubscribers: [UUID: (Data) -> Void] = [:]

    func subscribeBytes(_ closure: @escaping (Data) -> Void) -> UUID {
        let id = UUID()
        byteSubscribers[id] = closure
        if !previewText.isEmpty {
            closure(Data(previewText.utf8))
        }
        return id
    }

    func unsubscribeBytes(_ id: UUID) {
        byteSubscribers.removeValue(forKey: id)
    }

    private let host: String
    private let port: Int
    private let username: String
    private let password: String

    private var client: Citadel.SSHClient?
    private var outbound: TTYStdinWriter?
    private var task: Task<Void, Never>?
    private var closeContinuation: AsyncStream<Void>.Continuation?
    private var hasFiredOnClose = false
    private var pendingResumeSize: (cols: Int, rows: Int)?

    var isReady: Bool {
        if outbound != nil { return true }
        #if DEBUG
        if writeForTesting != nil { return true }
        #endif
        return false
    }

    #if DEBUG
    var writeForTesting: ((ArraySlice<UInt8>) async throws -> Void)?
    var startForTesting: ((Int, Int) -> Void)?
    #endif

    init(mode: TerminalMode, host: String, port: Int, username: String, password: String) {
        self.mode = mode
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    nonisolated static func bootstrapInput(for mode: TerminalMode) -> [UInt8] {
        guard case .directShell(let cwd) = mode, let cwd, !cwd.isEmpty else { return [] }
        return Array("cd \(shellSingleQuote(cwd)); clear\n".utf8)
    }

    /// Open the connection, request the PTY, and optionally bootstrap with
    /// a cd command. Idempotent — second calls are no-ops.
    func start(cols: Int, rows: Int) {
        guard task == nil else { return }
        #if DEBUG
        if let startForTesting {
            startForTesting(cols, rows)
            return
        }
        #endif
        let modeCopy = mode
        let h = host
        let p = port
        let u = username
        let pw = password
        let initialCols = max(cols, 20)
        let initialRows = max(rows, 5)

        task = Task { [weak self] in
            do {
                let client = try await Citadel.SSHClient.connect(
                    host: h,
                    port: p,
                    authenticationMethod: .passwordBased(username: u, password: pw),
                    hostKeyValidator: .acceptAnything(),
                    reconnect: .never,
                    algorithms: .all
                )
                await MainActor.run { self?.client = client }

                let (closeStream, closeCont) = AsyncStream<Void>.makeStream()
                await MainActor.run { self?.closeContinuation = closeCont }

                let req = SSHChannelRequestEvent.PseudoTerminalRequest(
                    wantReply: true,
                    term: "xterm-256color",
                    terminalCharacterWidth: initialCols,
                    terminalRowHeight: initialRows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    terminalModes: SSHTerminalModes([:])
                )

                try await client.withPTY(req) { inbound, outbound in
                    await MainActor.run { self?.outbound = outbound }

                    let boot = Self.bootstrapInput(for: modeCopy)
                    if !boot.isEmpty {
                        var buf = ByteBuffer()
                        buf.writeBytes(boot)
                        try await outbound.write(buf)
                    }

                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            do {
                                for try await chunk in inbound {
                                    let bytes: [UInt8]
                                    switch chunk {
                                    case .stdout(var buf):
                                        bytes = buf.readBytes(length: buf.readableBytes) ?? []
                                    case .stderr(var buf):
                                        bytes = buf.readBytes(length: buf.readableBytes) ?? []
                                    }
                                    if !bytes.isEmpty {
                                        let data = Data(bytes)
                                        await MainActor.run {
                                            guard let self else { return }
                                            self.appendPreview(data)
                                            self.notifyByteSubscribers(data)
                                        }
                                    }
                                }
                            } catch { }
                        }
                        group.addTask {
                            for await _ in closeStream { break }
                        }
                        _ = await group.next()
                        group.cancelAll()
                    }
                }

                try? await client.close()
                await MainActor.run { self?.fireClose(error: nil) }
            } catch {
                await MainActor.run { self?.fireClose(error: error) }
            }
        }
    }

    @discardableResult
    func write(_ data: ArraySlice<UInt8>) async -> SendResult {
        #if DEBUG
        if let writeForTesting {
            do {
                try await writeForTesting(data)
                return .success
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        #endif
        guard let outbound else { return .notReady("Terminal is not ready") }
        var buf = ByteBuffer()
        buf.writeBytes(data)
        do {
            try await outbound.write(buf)
            return .success
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Forward user-originated bytes (shortcut keys, text editor sends).
    @discardableResult
    func writeUserInput(_ data: ArraySlice<UInt8>) async -> SendResult {
        await write(data)
    }

    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        guard let outbound else { return }
        Task {
            try? await outbound.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
        }
    }

    func close() {
        closeContinuation?.yield()
        closeContinuation?.finish()
        closeContinuation = nil
        task?.cancel()
    }

    private func fireClose(error: Error?) {
        guard !hasFiredOnClose else { return }
        hasFiredOnClose = true
        client = nil
        outbound = nil
        closeContinuation = nil
        task = nil
        if isPausingNetwork {
            let pendingResume = pendingResumeSize
            pendingResumeSize = nil
            isPausingNetwork = false
            hasFiredOnClose = false
            if let pendingResume {
                start(cols: pendingResume.cols, rows: pendingResume.rows)
            }
        } else {
            onClose?(error)
        }
    }

    private var isPausingNetwork: Bool = false

    func pauseNetwork() {
        isPausingNetwork = true
        close()
    }

    func resumeNetwork(cols: Int, rows: Int) {
        if isPausingNetwork, task != nil {
            pendingResumeSize = (cols: cols, rows: rows)
            return
        }
        pendingResumeSize = nil
        isPausingNetwork = false
        hasFiredOnClose = false
        start(cols: cols, rows: rows)
    }

    #if DEBUG
    var hasFiredOnCloseForTesting: Bool { hasFiredOnClose }
    var hasPendingResumeForTesting: Bool { pendingResumeSize != nil }

    func fireCloseForTesting(pausing: Bool? = nil) {
        if let pausing { isPausingNetwork = pausing }
        fireClose(error: nil)
    }

    func beginPauseCloseForTesting() {
        isPausingNetwork = true
        hasFiredOnClose = false
        pendingResumeSize = nil
        task = Task {}
    }
    #endif

    private func notifyByteSubscribers(_ data: Data) {
        for sub in byteSubscribers.values { sub(data) }
    }

    private func appendPreview(_ data: Data) {
        guard let s = String(data: data, encoding: .utf8) else { return }
        previewText += s
        if previewText.utf8.count > Self.previewTextCap {
            previewText = String(previewText.suffix(Self.previewTextCap))
        }
    }
}
