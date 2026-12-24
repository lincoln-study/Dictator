import Foundation
import PlatformServices

public enum LocalAgentScreenLock {
    public static var isCurrentSessionLocked: Bool {
        return Platform.current.workspace.isScreenLocked ?? false
    }

    public static func whenUnlocked(attempts: Int = 30, interval: TimeInterval = 1, queue: DispatchQueue = .main, isLocked: @escaping () -> Bool = { isCurrentSessionLocked }, unlocked: @escaping () -> Void) {
        guard isLocked() else {
            unlocked()
            return
        }
        guard attempts > 1 else {
            return
        }
        queue.asyncAfter(deadline: .now() + interval) {
            whenUnlocked(attempts: attempts - 1, interval: interval, queue: queue, isLocked: isLocked, unlocked: unlocked)
        }
    }
}
