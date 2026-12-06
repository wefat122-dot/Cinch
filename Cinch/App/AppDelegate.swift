import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by the main window once it exists; files opened before that are queued.
    var openFiles: (([URL]) -> Void)? {
        didSet {
            guard let openFiles, !pendingURLs.isEmpty else { return }
            openFiles(pendingURLs)
            pendingURLs.removeAll()
        }
    }
    private var pendingURLs: [URL] = []

    /// Finder "Open With › Cinch", dropping onto the Dock icon, `open -a Cinch file.mkv`.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let openFiles { openFiles(urls) } else { pendingURLs.append(contentsOf: urls) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Nothing is running yet, so every leftover belongs to an earlier session.
        // Synchronous: unlinking is quick, and a job must not start mid-sweep.
        ScratchSweeper.sweep()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ProcessRegistry.shared.hasRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "正在转码，确定退出吗？"
        alert.informativeText = "退出会停止当前任务，未完成的文件不会保留。"
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "继续转码")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRegistry.shared.killAll()
    }
}
