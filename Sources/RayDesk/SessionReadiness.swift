import RayDeskCore

enum SessionReadiness: Equatable {
    case waiting, tracking, capturing, presenting, ready(GlassesDisplayFamily)

    init(display: GlassesDisplayFamily?, rayNeo: Bool, viture: Bool, external: Bool,
         presentationAge: Double, expected: Int, live: Int) {
        guard let display else { self = .waiting; return }
        let needsSDK = display == .viture
        guard needsSDK ? viture : rayNeo else { self = .tracking; return }
        guard expected > 0, live == expected else { self = .capturing; return }
        guard external == needsSDK, (0...1).contains(presentationAge) else { self = .presenting; return }
        self = .ready(display)
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    func canRemove(expected: Int, allocated: Int) -> Bool {
        (isReady || self == .capturing) && expected > 1 && expected == allocated
    }

    func canEdit(expected: Int, allocated: Int) -> Bool {
        isReady && expected > 0 && expected == allocated
    }
}

struct PanelRecovery {
    enum Action { case keep, yieldLast, suspend, restore }
    private var missingSince: Double?

    mutating func update(visible: Bool, rayNeo: Bool, count: Int, at now: Double) -> Action {
        if visible {
            missingSince = nil
            return count == 0 ? .restore : .keep
        }
        let start = missingSince ?? now
        missingSince = start
        guard count > 0, now - start >= 2 else { return .keep }
        guard rayNeo else { return .suspend }
        guard count >= 3 else { return .keep }
        missingSince = now
        return .yieldLast
    }
}
