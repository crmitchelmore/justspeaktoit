/// Count timer ticks rather than extending a sleep: a local trigger can always
/// restore the base cadence without cancelling or replacing a running pass.
package struct DesktopSyncCadence {
    private var unchanged = 0
    private var skipped = 0
    private(set) var generation: UInt64 = 0

    package init() {}

    package mutating func reset() {
        unchanged = 0
        skipped = 0
        generation &+= 1
    }

    package mutating func activate() -> Bool {
        let catchUp = unchanged >= 3
        reset()
        return catchUp
    }

    package mutating func tick() -> UInt64? {
        if unchanged >= 3 && skipped < 2 {
            skipped += 1
            return nil
        }
        skipped = 0
        return generation
    }

    package mutating func finish(_ token: UInt64, unchanged idle: Bool) {
        guard generation == token else { return }
        unchanged = idle ? min(3, unchanged + 1) : 0
    }
}
