import SwiftUI

/// Two-option chooser shown when the user taps the bottom "+ 新建" button.
/// Used as a `confirmationDialog` from the host view — this file just
/// declares the enum so the caller has a typed switch target.
enum NewSessionType {
    case tmux
    case directShell
}
