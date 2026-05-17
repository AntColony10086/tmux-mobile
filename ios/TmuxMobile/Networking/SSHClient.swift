import Foundation
import Citadel
import NIOCore

/// Thin wrapper around `Citadel.SSHClient` that owns a persistent connection and
/// serialises `executeCommand` calls.
///
/// The Citadel `SSHClient` itself is safe to share across tasks, but we want
/// strict serialisation of our commands so they don't interleave on the same channel.
actor SSHTransport {
    private var client: Citadel.SSHClient?
    private var connectInfo: (host: String, port: Int, username: String, password: String)?

    /// Connect (or reconnect) using password auth.
    ///
    /// If we're already connected with the same credentials we keep the existing client;
    /// otherwise we tear down the old one and open a fresh connection.
    func connect(host: String, port: Int, username: String, password: String) async throws {
        if let existing = client,
           existing.isConnected,
           let info = connectInfo,
           info.host == host, info.port == port, info.username == username, info.password == password {
            return
        }
        await disconnect()
        // Use Citadel's `.all` algorithm set (RSA + DH-group14 + AES128CTR added on top
        // of NIOSSH defaults) so we work against more permissive sshd configurations.
        do {
            let newClient = try await Citadel.SSHClient.connect(
                host: host,
                port: port,
                authenticationMethod: .passwordBased(username: username, password: password),
                hostKeyValidator: .acceptAnything(),
                reconnect: .never,
                algorithms: .all
            )
            client = newClient
            connectInfo = (host, port, username, password)
        } catch {
            // Surface the full Swift error description (not just localizedDescription)
            // so the user can see the underlying NIOSSHError / channel error in the UI.
            let detailed = "\(type(of: error)): \(String(reflecting: error))"
            throw SSHError.connectFailed(detailed)
        }
    }

    func disconnect() async {
        if let client {
            try? await client.close()
        }
        client = nil
        connectInfo = nil
    }

    /// Open a fresh SFTP channel on the live connection. Throws `SSHError.notConnected`
    /// if the transport has no active Citadel client. Each call opens a new SSH
    /// sub-channel; callers should reuse the returned `SFTPClient` rather than
    /// calling this repeatedly.
    func openSFTP() async throws -> Citadel.SFTPClient {
        guard let client else { throw SSHError.notConnected }
        return try await client.openSFTP()
    }

    /// Bare access to the underlying Citadel client. Returns `nil` when
    /// disconnected. Used by `SFTPTransferClient`'s factory closure so it can
    /// lazily call `openSFTP()` on the live connection without opening a channel
    /// prematurely.
    var citadelClient: Citadel.SSHClient? {
        get async { client }
    }

    var isConnected: Bool {
        client?.isConnected ?? false
    }

    /// Run a single shell command and return its complete stdout as a UTF-8 string.
    func run(_ command: String) async throws -> String {
        guard let client else { throw SSHError.notConnected }
        let buffer: ByteBuffer
        do {
            buffer = try await client.executeCommand(command)
        } catch {
            let detailed = "\(type(of: error)): \(String(reflecting: error))"
            throw SSHError.executionFailed(detailed)
        }
        let bytes = buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes) ?? []
        return String(decoding: bytes, as: UTF8.self)
    }
}

enum SSHError: LocalizedError {
    case notConnected
    case connectFailed(String)
    case executionFailed(String)
    case malformedJSON(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to SSH host"
        case .connectFailed(let detail):
            return "Connect failed: \(detail)"
        case .executionFailed(let detail):
            return "Command failed: \(detail)"
        case .malformedJSON(let detail):
            return "Malformed JSON response: \(detail)"
        }
    }
}

/// Shell-quote a single argument using single quotes so it can be safely interpolated
/// into a remote shell command. Embedded single quotes are escaped with the
/// classic `'\''` pattern.
///
///   shellSingleQuote("yes")        -> "'yes'"
///   shellSingleQuote("don't")      -> "'don'\\''t'"
///   shellSingleQuote("hello'world") -> "'hello'\\''world'"
func shellSingleQuote(_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
    return "'\(escaped)'"
}
