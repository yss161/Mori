import UIKit
import UserNotifications
import ActivityKit

// MARK: - Live Activity (Dynamic Island / Lock Screen download progress)

@available(iOS 16.2, *)
final class DownloadActivityController {
    static let shared = DownloadActivityController()

    private var activity: Activity<DownloadActivityAttributes>?
    private var lastState: DownloadActivityAttributes.ContentState?
    private var isStarting = false

    func update(title: String, percent: Int, detail: String) {
        let clamped = max(-1, min(100, percent))
        let progress: Double = clamped < 0 ? -1 : Double(clamped) / 100.0
        let state = DownloadActivityAttributes.ContentState(
            title: title.isEmpty ? "Mori" : title,
            progress: progress,
            statusText: detail.isEmpty ? "下载中…" : detail,
            state: clamped >= 100 ? "completed" : "running"
        )
        lastState = state

        if let activity = activity {
            Task {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
            return
        }

        guard !isStarting else { return }
        isStarting = true
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            isStarting = false
            return
        }

        let attributes = DownloadActivityAttributes(startedAt: Date())
        Task { [weak self] in
            do {
                let requested = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
                self?.activity = requested
            } catch {
                print("[MoriLiveActivity] request failed: \(error.localizedDescription)")
            }
            self?.isStarting = false
        }
    }

    func finish() {
        guard let activity = activity else { return }
        let base = lastState ?? DownloadActivityAttributes.ContentState(
            title: "Mori",
            progress: 1,
            statusText: "已完成",
            state: "completed"
        )
        let finalState: DownloadActivityAttributes.ContentState
        if base.state == "failed" {
            finalState = base
        } else {
            finalState = DownloadActivityAttributes.ContentState(
                title: base.title,
                progress: 1,
                statusText: base.statusText,
                state: base.state == "running" ? "completed" : base.state
            )
        }
        self.activity = nil
        Task {
            await activity.end(
                ActivityContent(state: finalState, staleDate: nil),
                dismissalPolicy: .after(Date().addingTimeInterval(3))
            )
        }
    }

    func fail(message: String) {
        guard let activity = activity else { return }
        let title = lastState?.title ?? "Mori"
        let failedState = DownloadActivityAttributes.ContentState(
            title: title,
            progress: lastState?.progress ?? -1,
            statusText: message.isEmpty ? "下载失败" : message,
            state: "failed"
        )
        self.activity = nil
        Task {
            await activity.update(ActivityContent(state: failedState, staleDate: nil))
            await activity.end(
                ActivityContent(state: failedState, staleDate: nil),
                dismissalPolicy: .after(Date().addingTimeInterval(4))
            )
        }
    }
}

// MARK: - Local notifications

final class MoriNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MoriNotificationManager()
    private var didSetup = false

    func setup() {
        guard !didSetup else { return }
        didSetup = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notifyDownloadComplete(title: String, path: String) {
        let body = path.isEmpty ? title : "\(title)\n已保存到 \(path)"
        schedule(
            id: "mori.download.complete.\(UUID().uuidString)",
            title: "下载完成",
            body: body,
            userInfo: ["kind": "download"]
        )
    }

    func notifyDownloadFailed(title: String, message: String) {
        schedule(
            id: "mori.download.failed.\(UUID().uuidString)",
            title: "下载失败",
            body: message.isEmpty ? title : "\(title)\n\(message)",
            userInfo: ["kind": "download"]
        )
    }

    func notifyParseComplete(title: String, url: String) {
        schedule(
            id: "mori.parse.complete.\(UUID().uuidString)",
            title: "解析完成",
            body: title.isEmpty ? "点击返回 Mori 查看结果" : title,
            userInfo: ["kind": "parse", "parseUrl": url]
        )
    }

    private func schedule(id: String, title: String, body: String, userInfo: [String: Any]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let parseUrl = userInfo["parseUrl"] as? String, !parseUrl.isEmpty {
            MoriBridgeManager.shared.setPendingParseUrl(parseUrl)
        }
        completionHandler()
    }
}
