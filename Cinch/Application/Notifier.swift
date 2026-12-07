import Foundation
import UserNotifications

/// Posts macOS system notifications when a transcode completes or fails.
///
/// UNUserNotificationCenter needs a permission grant; we request lazily.
final class SystemNotifier: TranscodeNotifier, @unchecked Sendable {
    init() {
        Task {
            try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
        }
    }

    func didComplete(job: TranscodeJob) {
        post(
            title: "转码完成",
            body: "\(job.input.displayName) · \(job.outputURL.lastPathComponent)",
            identifier: "cinch.done.\(job.id.uuidString)"
        )
    }

    func didFail(job: TranscodeJob, error: TranscodeError) {
        post(
            title: "转码失败",
            body: "\(job.input.displayName)：\(Self.description(for: error))",
            identifier: "cinch.fail.\(job.id.uuidString)"
        )
    }

    private func post(title: String, body: String, identifier: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func description(for error: TranscodeError) -> String {
        switch error {
        case .probeFailed: "探测失败"
        case .ffmpegFailed(let code, _, _): "FFmpeg 失败（\(code)）"
        case .vtInitFailed: "VideoToolbox 初始化失败"
        case .unsupportedSource(let msg): "不支持：\(msg)"
        case .budgetTooSmall(let mb): "目标体积太小：至少需要约 \(mb) MB，或降低分辨率"
        case .cancelled: "已取消"
        case .unknown: "未知错误"
        }
    }
}
