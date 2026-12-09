import AppKit

/// Removes intermediates a previous run couldn't clean up (crash, force quit, power
/// loss): `cinch-*` encoder output / x265 stats in the temp folder and subtitle
/// copies in Caches/Cinch/subs. Only call when no job is running.
///
/// Every Cinch process shares the same temp folder, so nothing is removed while another
/// one is running (a second copy of the app, or the test host): those files may belong to
/// its job. Leftovers then wait for the next launch with no other Cinch around.
enum ScratchSweeper {
    @discardableResult
    static func sweep(
        tempDirectory: URL = FileManager.default.temporaryDirectory,
        cachesDirectory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
        anotherInstanceRunning: Bool = ScratchSweeper.anotherInstanceIsRunning()
    ) -> Int {
        guard !anotherInstanceRunning else { return 0 }
        let fm = FileManager.default
        var removed = 0
        let temps = (try? fm.contentsOfDirectory(atPath: tempDirectory.path)) ?? []
        for name in temps where name.hasPrefix("cinch-") {
            if (try? fm.removeItem(at: tempDirectory.appendingPathComponent(name))) != nil { removed += 1 }
        }
        if let subs = cachesDirectory?.appendingPathComponent("Cinch/subs", isDirectory: true),
           let names = try? fm.contentsOfDirectory(atPath: subs.path) {
            for name in names where (try? fm.removeItem(at: subs.appendingPathComponent(name))) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// Whether a Cinch process other than this one is running.
    static func anotherInstanceIsRunning(
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.wefat122.Cinch"
    ) -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains { $0.processIdentifier != me }
    }
}
