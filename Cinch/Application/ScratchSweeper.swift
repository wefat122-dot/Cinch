import Foundation

/// Removes intermediates a previous run couldn't clean up (crash, force quit, power
/// loss): `cinch-*` encoder output / x265 stats in the temp folder and subtitle
/// copies in Caches/Cinch/subs. Only call when no job is running.
enum ScratchSweeper {
    @discardableResult
    static func sweep(
        tempDirectory: URL = FileManager.default.temporaryDirectory,
        cachesDirectory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    ) -> Int {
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
}
