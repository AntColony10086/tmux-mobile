import UIKit

/// App-wide haptic feedback. Wraps three long-lived `UIImpactFeedbackGenerator`s
/// so any tap site can fire one without owning its own generator. UIKit is
/// designed to keep these alive for the life of the process; reusing them
/// also avoids a small allocation per fire.
///
/// Style guide:
///  - `tap()` — light tick for normal button presses (toolbar, modifier keys,
///    chrome buttons). Frequent + cheap-feeling.
///  - `commit()` — medium thump for state-changing actions (send, switch
///    session, expand / collapse the drawer, start / stop recording).
///  - `soft()` — subtle for incidental events (backspace inside the input
///    text field, the mic "still listening" heartbeat).
@MainActor
enum Haptics {
    private static let lightGen = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGen = UIImpactFeedbackGenerator(style: .medium)
    private static let softGen = UIImpactFeedbackGenerator(style: .soft)

    static func tap() { lightGen.impactOccurred() }
    static func commit() { mediumGen.impactOccurred() }
    static func soft() { softGen.impactOccurred() }
}
