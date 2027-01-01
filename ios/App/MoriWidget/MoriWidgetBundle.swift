import SwiftUI
import WidgetKit
import ActivityKit

@main
struct MoriWidgetBundle: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivity()
    }
}

struct DownloadLiveActivity: Widget {
    private let accent = Color(red: 229 / 255, green: 169 / 255, blue: 60 / 255)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            DownloadLockScreenView(state: context.state)
                .activityBackgroundTint(Color(red: 26 / 255, green: 25 / 255, blue: 23 / 255))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundColor(accent)
                        Text(context.state.title)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    DownloadTrailingView(state: context.state, accent: accent)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    DownloadProgressBar(state: context.state, accent: accent)
                        .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundColor(accent)
            } compactTrailing: {
                if context.state.state == "completed" {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                } else if context.state.progress >= 0 {
                    Text("\(Int(min(max(context.state.progress, 0), 1) * 100))%")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(accent)
                }
            } minimal: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundColor(accent)
            }
        }
    }
}

private struct DownloadTrailingView: View {
    let state: DownloadActivityAttributes.ContentState
    let accent: Color

    var body: some View {
        if state.state == "completed" {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
        } else if state.state == "failed" {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(.red)
        } else if state.progress >= 0 {
            Text("\(Int(min(max(state.progress, 0), 1) * 100))%")
                .font(.headline)
                .monospacedDigit()
        } else {
            ProgressView()
                .controlSize(.mini)
                .tint(accent)
        }
    }
}

private struct DownloadProgressBar: View {
    let state: DownloadActivityAttributes.ContentState
    let accent: Color

    var body: some View {
        if state.progress >= 0 {
            ProgressView(value: min(max(state.progress, 0), 1))
                .progressViewStyle(.linear)
                .tint(accent)
        } else {
            ProgressView()
                .progressViewStyle(.linear)
                .tint(accent)
        }
    }
}

private struct DownloadLockScreenView: View {
    let state: DownloadActivityAttributes.ContentState
    private let accent = Color(red: 229 / 255, green: 169 / 255, blue: 60 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: state.state == "completed" ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundColor(state.state == "completed" ? .green : accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(state.statusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if state.state == "completed" {
                    Text("100%")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                } else if state.progress >= 0 {
                    Text("\(Int(min(max(state.progress, 0), 1) * 100))%")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(accent)
                }
            }
            DownloadProgressBar(state: state, accent: accent)
        }
        .padding(16)
    }
}
