import Foundation
import Citadel
import NIOCore

/// Async wrapper over Citadel's SFTPClient. Owns ONE SFTPClient instance,
/// lazily opened the first time a transfer runs. Provides streaming
/// upload/download in 32 KiB chunks and directory listing.
///
/// Concurrency: the underlying SFTPClient serialises requests internally
/// (single SSH channel), so multiple concurrent calls will interleave
/// but not corrupt state.
actor SFTPTransferClient {
    /// Returns the live Citadel SSHClient that we should open SFTP on.
    /// Provided as a closure so the manager doesn't depend on the
    /// concrete `SSHTransport` type.
    private let sshFactory: @Sendable () async throws -> Citadel.SSHClient

    private var client: Citadel.SFTPClient?

    /// 32 KiB — matches the chunk size Citadel itself uses internally (32 000 B).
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

        // SFTPOpenFileFlags is an OptionSet with .write, .create, .truncate members.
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
            // SFTPFile.write(_ data: ByteBuffer, at offset: UInt64) — confirmed in SFTPFile.swift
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

        // getAttributes(at:) — label is `at:`, not `atPath:` (verified in SFTPClient.swift line 155).
        let attrs = try await sftp.getAttributes(at: remotePath)
        let total = attrs.size ?? 0    // UInt64? in SFTPFileAttributes

        // SFTPOpenFileFlags.read — confirmed in SFTPFileFlags.swift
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
            // SFTPFile.read(from: UInt64, length: UInt32) — confirmed in SFTPFile.swift line 73
            let buf = try await file.read(from: offset, length: UInt32(Self.chunkSize))
            let bytes = buf.getBytes(at: buf.readerIndex, length: buf.readableBytes) ?? []
            if bytes.isEmpty { break }
            writer.write(Data(bytes))
            offset += UInt64(bytes.count)
            progress(offset)
        }
    }

    /// List the contents of `remotePath`. Returns names + isDirectory + size.
    struct Entry: Identifiable, Equatable, Sendable {
        /// The full remote path — used as the stable ID and as the argument to
        /// further SFTP calls (open / listDirectory).
        let id: String
        let name: String
        let isDirectory: Bool
        let size: UInt64
    }

    func list(remotePath: String) async throws -> [Entry] {
        let sftp = try await ensureClient()
        // listDirectory returns [SFTPMessage.Name]; each Name has
        // `components: [SFTPPathComponent]` where each component has
        // `.filename`, `.longname`, and `.attributes: SFTPFileAttributes`.
        let raw = try await sftp.listDirectory(atPath: remotePath)
        var out: [Entry] = []
        for batch in raw {
            for component in batch.components {
                let name = component.filename
                if name == "." || name == ".." { continue }
                // SFTPFileAttributes.permissions is UInt32? (Unix mode bits).
                // 0o040000 is the directory bit.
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
