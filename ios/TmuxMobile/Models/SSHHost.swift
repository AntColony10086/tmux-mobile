import Foundation

/// A saved SSH host configuration. Persisted in `ConnectionConfig.savedHosts`.
/// Password is stored separately in the iOS Keychain with account key
/// `"<username>@<host>:<port>"`.
struct SSHHost: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var label: String
    var host: String
    var port: Int
    var username: String
    /// Optional initial working directory after login.
    var initialCwd: String?

    init(id: UUID = UUID(),
         label: String,
         host: String,
         port: Int = 22,
         username: String,
         initialCwd: String? = nil) {
        self.id = id
        self.label = label
        self.host = host
        self.port = port
        self.username = username
        self.initialCwd = initialCwd
    }

    var displayHost: String {
        if port == 22 { return host }
        return "\(host):\(port)"
    }

    /// Keychain account identifier for this host's password.
    var keychainAccount: String {
        "\(username)@\(host):\(port)"
    }

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.trimmingCharacters(in: .whitespaces).isEmpty &&
        port > 0 && port < 65536
    }
}
