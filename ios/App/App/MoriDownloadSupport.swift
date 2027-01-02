import UIKit
import ActivityKit

// MARK: - Live Activity (Dynamic Island / Lock Screen)

@available(iOS 16.2, *)
final class DownloadActivityController {
    static let shared = DownloadActivityController()

    private var activity: Activity<DownloadActivityAttributes>?
    private var lastState: DownloadActivityAttributes.ContentState?
    private var pendingState: DownloadActivityAttributes.ContentState?
    private var isStarting = false
    private var isTaskActive = false
    private var resetTask: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Idle (resident) state

    /// Shows the resident "ready" Live Activity when the app is open and no download is running.
    func ensureIdleActivity() {
        guard UIApplication.shared.applicationState == .active else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if isTaskActive { return }

        if let existing = activeActivity() {
            if lastState?.state == "idle" { return }
            let idle = makeIdleState()
            lastState = idle
            updateActivity(existing, with: idle)
            return
        }

        requestActivity(with: makeIdleState())
    }

    private func makeIdleState() -> DownloadActivityAttributes.ContentState {
        DownloadActivityAttributes.ContentState(
            title: "Mori",
            progress: 0,
            statusText: "点按打开 · 自动解析剪贴板链接",
            state: "idle"
        )
    }

    // MARK: - Download states

    func begin(title: String) {
        isTaskActive = true
        resetTask?.cancel()
        resetTask = nil
        if lastState?.state == "running" { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let state = DownloadActivityAttributes.ContentState(
            title: cleanTitle.isEmpty ? "Mori" : cleanTitle,
            progress: -1,
            statusText: "准备下载…",
            state: "running"
        )
        lastState = state
        if let existing = activeActivity() {
            updateActivity(existing, with: state)
        } else {
            requestActivity(with: state)
        }
    }

    func update(title: String, percent: Int, detail: String) {
        isTaskActive = true
        resetTask?.cancel()
        resetTask = nil
        let clamped = max(-1, min(100, percent))
        let progress: Double = clamped < 0 ? -1 : Double(clamped) / 100.0
        let state = DownloadActivityAttributes.ContentState(
            title: title.isEmpty ? "Mori" : title,
            progress: progress,
            statusText: detail.isEmpty ? "下载中…" : detail,
            state: clamped >= 100 ? "completed" : "running"
        )
        lastState = state

        if let existing = activeActivity() {
            updateActivity(existing, with: state)
        } else {
            requestActivity(with: state)
        }
    }

    /// Called when the last active download ends. Shows a short completion/failure
    /// state in the Dynamic Island and then returns to the resident idle state.
    func finish() {
        isTaskActive = false
        guard let existing = activeActivity() else {
            lastState = nil
            return
        }
        let base = lastState

        if base?.state == "failed" {
            scheduleIdleReset(after: 4.0)
            return
        }

        if base?.state == "completed" || (base?.progress ?? 0) >= 1.0 {
            let completed = DownloadActivityAttributes.ContentState(
                title: base?.title ?? "Mori",
                progress: 1,
                statusText: "下载完成 · 已保存",
                state: "completed"
            )
            lastState = completed
            updateActivity(existing, with: completed)
            scheduleIdleReset(after: 3.0)
            return
        }

        // Cancelled or stopped before completion: go straight back to idle.
        transitionToIdle()
    }

    func fail(title: String, message: String) {
        isTaskActive = false
        let displayTitle: String
        if let current = lastState, current.state != "idle" {
            displayTitle = current.title
        } else {
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            displayTitle = cleanTitle.isEmpty ? "Mori" : cleanTitle
        }
        let failed = DownloadActivityAttributes.ContentState(
            title: displayTitle,
            progress: lastState?.progress ?? -1,
            statusText: message.isEmpty ? "下载失败" : message,
            state: "failed"
        )
        lastState = failed
        guard let existing = activeActivity() else { return }
        updateActivity(existing, with: failed)
        scheduleIdleReset(after: 4.0)
    }

    // MARK: - Lifecycle

    /// Ends every Live Activity immediately when the app terminates.
    func endAllImmediately() {
        resetTask?.cancel()
        resetTask = nil
        isTaskActive = false
        activity = nil
        lastState = nil
        pendingState = nil

        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            for existing in Activity<DownloadActivityAttributes>.activities where existing.activityState == .active {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2.0)
    }

    @objc private func appDidBecomeActive() {
        ensureIdleActivity()
    }

    // MARK: - Activity helpers

    private func activeActivity() -> Activity<DownloadActivityAttributes>? {
        if let current = activity {
            if current.activityState == .active {
                return current
            }
            activity = nil
        }

        let existing = Activity<DownloadActivityAttributes>.activities.filter { $0.activityState == .active }
        if let first = existing.first {
            for extra in existing.dropFirst() {
                Task { await extra.end(nil, dismissalPolicy: .immediate) }
            }
            activity = first
            return first
        }
        return nil
    }

    private func updateActivity(
        _ existing: Activity<DownloadActivityAttributes>,
        with state: DownloadActivityAttributes.ContentState
    ) {
        Task {
            await existing.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    private func requestActivity(with state: DownloadActivityAttributes.ContentState) {
        guard UIApplication.shared.applicationState == .active else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if isStarting {
            pendingState = state
            return
        }
        isStarting = true
        pendingState = state

        let attributes = DownloadActivityAttributes(startedAt: Date())
        Task { @MainActor [weak self] in
            do {
                let requested = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
                guard let self = self else { return }
                self.activity = requested
                self.lastState = state

                if let pending = self.pendingState, pending != state {
                    await requested.update(ActivityContent(state: pending, staleDate: nil))
                    self.lastState = pending
                }
            } catch {
                print("[MoriLiveActivity] request failed: \(error.localizedDescription)")
            }
            self?.pendingState = nil
            self?.isStarting = false
        }
    }

    private func scheduleIdleReset(after seconds: Double) {
        resetTask?.cancel()
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.transitionToIdle()
        }
    }

    private func transitionToIdle() {
        resetTask?.cancel()
        resetTask = nil
        isTaskActive = false
        let idle = makeIdleState()
        lastState = idle
        if let existing = activeActivity() {
            updateActivity(existing, with: idle)
        }
    }
}
