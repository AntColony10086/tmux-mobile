import Foundation

/// High-level client for the `tmux-mobile` daemon CLI.
///
/// Each method invokes a single `tmux-mobile` subcommand over SSH and decodes
/// the JSON response. Underlying transport is a persistent SSH connection
/// (one `SSHTransport` instance) shared across calls; do NOT create a fresh
/// instance per request.
final class TmuxMobileClient: Sendable {
    private let transport = SSHTransport()

    /// Connect (or no-op if already connected with the same credentials).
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

    // MARK: - High-level operations

    /// `tmux-mobile get` — fetch all session states.
    func getSessions() async throws -> GetResponse {
        let output = try await transport.run("tmux-mobile get")
        return try decode(GetResponse.self, from: output)
    }

    /// `tmux-mobile history <id> --tail N` — initial history fetch.
    func history(sessionId: Int, tail: Int) async throws -> HistoryResponse {
        let cmd = "tmux-mobile history \(sessionId) --tail \(tail)"
        let output = try await transport.run(cmd)
        return try decode(HistoryResponse.self, from: output)
    }

    /// `tmux-mobile history <id> --since N` — incremental fetch.
    func history(sessionId: Int, since: Int) async throws -> HistoryResponse {
        let cmd = "tmux-mobile history \(sessionId) --since \(since)"
        let output = try await transport.run(cmd)
        return try decode(HistoryResponse.self, from: output)
    }

    /// `tmux-mobile send <id> <text> [--no-enter]` — send keystrokes to a session.
    func send(sessionId: Int, text: String, withEnter: Bool) async throws {
        let quoted = shellSingleQuote(text)
        var cmd = "tmux-mobile send \(sessionId) \(quoted)"
        if !withEnter {
            cmd += " --no-enter"
        }
        let output = try await transport.run(cmd)
        let resp = try decode(SendResponse.self, from: output)
        if !resp.ok {
            throw SSHError.executionFailed(resp.error ?? "send failed")
        }
    }

    /// `tmux-mobile create <name>` — create a new detached tmux session.
    /// Returns the session id assigned by tmux.
    @discardableResult
    func createSession(name: String) async throws -> Int? {
        let quoted = shellSingleQuote(name)
        let output = try await transport.run("tmux-mobile create \(quoted)")
        let resp = try decode(CreateResponse.self, from: output)
        if !resp.ok {
            throw SSHError.executionFailed(resp.error ?? "create failed")
        }
        return resp.id
    }

    /// `tmux-mobile kill <id>` — kill a tmux session.
    func killSession(id: Int) async throws {
        let output = try await transport.run("tmux-mobile kill \(id)")
        let resp = try decode(SendResponse.self, from: output)
        if !resp.ok {
            throw SSHError.executionFailed(resp.error ?? "kill failed")
        }
    }

    /// `tmux-mobile rename <id> <new-name>` — rename a tmux session.
    func renameSession(id: Int, newName: String) async throws {
        let quoted = shellSingleQuote(newName)
        let output = try await transport.run("tmux-mobile rename \(id) \(quoted)")
        let resp = try decode(SendResponse.self, from: output)
        if !resp.ok {
            throw SSHError.executionFailed(resp.error ?? "rename failed")
        }
    }

    // MARK: - JSON helpers

    private func decode<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        // The daemon may produce trailing whitespace / newlines. Locate the
        // first '{' or '[' and last '}' or ']' so we don't choke on
        // accidental shell banners.
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            throw SSHError.malformedJSON("empty output")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            // Try to recover by extracting the JSON body if the daemon prepended any banner.
            if let (start, end) = jsonRange(in: trimmed),
               let recovered = String(trimmed[start...end]).data(using: .utf8) {
                if let decoded = try? JSONDecoder().decode(T.self, from: recovered) {
                    return decoded
                }
            }
            throw SSHError.malformedJSON(error.localizedDescription)
        }
    }

    private func jsonRange(in s: String) -> (String.Index, String.Index)? {
        guard let start = s.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        let opener = s[start]
        let closer: Character = (opener == "{") ? "}" : "]"
        guard let end = s.lastIndex(of: closer) else { return nil }
        if start <= end { return (start, end) }
        return nil
    }
}
