import Foundation

/// Only count consecutive samples so short bursts and isolated stalls don't move the target.
struct FramePacing {
    private(set) var level = 0
    private var slow = 0
    private var fast = 0

    func fps(target: Int) -> Int {
        max(1, target * [100, 75, 50, 33][level] / 100)
    }

    var resolution: Double {
        [1, 1, 0.75, 0.5][level]
    }

    mutating func observe(seconds: Double, target: Int) -> Bool {
        let utilization = seconds * Double(fps(target: target))
        slow = utilization > 1.05 ? slow + 1 : 0
        fast = utilization < 0.48 ? fast + 1 : 0
        if slow >= 5, level < 3 {
            level += 1
        } else if fast >= 30, level > 0 {
            level -= 1
        } else {
            return false
        }
        slow = 0
        fast = 0
        return true
    }
}
