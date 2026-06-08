import CoreGraphics

enum TmuxScrollbackCommand: Equatable {
    case enter
    case lineUp
    case lineDown
    case exit
}

struct TmuxScrollbackPlan: Equatable {
    let commands: [TmuxScrollbackCommand]
    let finalInScrollback: Bool
    let finalScrollbackLines: Int
}

enum TmuxScrollbackPlanner {
    static let maxScrollback = 2_000
    static let enterSeedLines = 12

    static func plan(
        lines: CGFloat,
        inScrollback: Bool,
        scrollbackLines: Int
    ) -> TmuxScrollbackPlan {
        let absLines = Int(round(abs(lines)))
        let currentLines = max(0, min(maxScrollback, scrollbackLines))
        guard absLines > 0 else {
            return TmuxScrollbackPlan(
                commands: [],
                finalInScrollback: inScrollback && currentLines > 0,
                finalScrollbackLines: inScrollback ? currentLines : 0
            )
        }

        if !inScrollback {
            guard lines < 0 else {
                return TmuxScrollbackPlan(
                    commands: [],
                    finalInScrollback: false,
                    finalScrollbackLines: 0
                )
            }
            return TmuxScrollbackPlan(
                commands: [.enter],
                finalInScrollback: true,
                finalScrollbackLines: enterSeedLines
            )
        }

        if lines < 0 {
            let commands = Array(repeating: TmuxScrollbackCommand.lineUp, count: absLines)
            return TmuxScrollbackPlan(
                commands: commands,
                finalInScrollback: true,
                finalScrollbackLines: min(maxScrollback, currentLines + absLines)
            )
        }

        let downCount = min(absLines, currentLines)
        var commands = Array(repeating: TmuxScrollbackCommand.lineDown, count: downCount)
        let finalLines = currentLines - downCount
        if finalLines == 0 {
            commands.append(.exit)
        }
        return TmuxScrollbackPlan(
            commands: commands,
            finalInScrollback: finalLines > 0,
            finalScrollbackLines: finalLines
        )
    }
}

enum TerminalDirectScrollPolicy {
    static let minimumVerticalDistance: CGFloat = 12
    static let horizontalDominanceSlack: CGFloat = 4

    static func shouldEngage(translation: CGSize) -> Bool {
        abs(translation.height) >= minimumVerticalDistance &&
        abs(translation.height) > abs(translation.width) + horizontalDominanceSlack
    }

    static func lines(forFingerDelta delta: CGFloat, velocity: CGFloat) -> CGFloat {
        ScrollWheelMath.lines(forFingerDelta: delta, velocity: velocity)
    }

    static func tmuxLines(forFingerDelta delta: CGFloat, velocity: CGFloat) -> CGFloat {
        -lines(forFingerDelta: delta, velocity: velocity)
    }
}
