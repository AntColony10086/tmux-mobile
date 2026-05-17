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
