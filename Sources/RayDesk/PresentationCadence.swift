import Foundation

struct PresentationCadence {
    struct Interval {
        var presented = 0
        var dropped = 0
        var lateSubmissions = 0
        var longGaps = 0
        var maximumGap = 0.0
        var turns = 0
        var turnDrops = 0
        var turnLongGaps = 0
        var maximumTurnResidual = 0.0
        var maximumTurnAngle = 0.0
    }

    private var interval = Interval()
    private var lastPresentation: Double?
    private var lastWasTurning = false

    mutating func observe(presented: Double, target: Double, period: Double, angularSpeed: Double, submittedLate: Bool) {
        let turning = angularSpeed >= 0.15
        if submittedLate { interval.lateSubmissions += 1 }
        if turning { interval.turns += 1 }
        guard presented.isFinite, presented > 0 else {
            interval.dropped += 1
            if turning { interval.turnDrops += 1 }
            return
        }
        interval.presented += 1
        if turning, target.isFinite, target > 0 {
            let residual = abs(presented - target)
            interval.maximumTurnResidual = max(interval.maximumTurnResidual, residual)
            interval.maximumTurnAngle = max(interval.maximumTurnAngle, residual * angularSpeed)
        }
        if let lastPresentation {
            let gap = presented - lastPresentation
            guard gap > 0 else { return }
            interval.maximumGap = max(interval.maximumGap, gap)
            if gap > 1.5 * period {
                interval.longGaps += 1
                if turning || lastWasTurning { interval.turnLongGaps += 1 }
            }
        }
        lastPresentation = presented
        lastWasTurning = turning
    }

    mutating func takeInterval() -> Interval {
        defer { interval = Interval() }
        return interval
    }
}
