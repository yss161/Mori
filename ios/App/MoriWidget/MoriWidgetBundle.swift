import SwiftUI
import WidgetKit
import ActivityKit

@main
struct MoriWidgetBundle: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivity()
    }
}

private let moriPasteURL = URL(string: "mori://paste")!

private func stateIcon(_ state: String) -> String {
    switch state {
    case "idle": return "link.circle.fill"
    case "completed": return "checkmark.circle.fill"
    case "failed": return "exclamationmark.circle.fill"
    default: return "arrow.down.circle.fill"
    }
}

private func stateColor(_ state: String, accent: Color) -> Color {
    switch state {
    case "completed": return .green
    case "failed": return .red
    default: return accent
    }
}

struct DownloadLiveActivity: Widget {
    private let accent = Color(red: 229 / 255, green: 169 / 255, blue: 60 / 255)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            DownloadLockScreenView(state: context.state)
                .activityBackgroundTint(Color(red: 26 / 255, green: 25 / 255, blue: 23 / 255))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(moriPasteURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: stateIcon(context.state.state))
                            .foregroundColor(stateColor(context.state.state, accent: accent))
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
                    if context.state.state == "idle" {
                        HStack(spacing: 8) {
                            Link(destination: moriPasteURL) {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.clipboard")
                                    Text("粘贴解析")
                                }
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundColor(Color(red: 26 / 255, green: 25 / 255, blue: 23 / 255))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(accent))
                            }
                            Text(context.state.statusText)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.top, 2)
                    } else {
                        DownloadProgressBar(state: context.state, accent: accent)
                            .padding(.top, 2)
                    }
                }
            } compactLeading: {
                Image(systemName: stateIcon(context.state.state))
                    .foregroundColor(stateColor(context.state.state, accent: accent))
            } compactTrailing: {
                if context.state.state == "idle" {
                    Text("就绪")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(accent)
                } else if context.state.state == "completed" {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                } else if context.state.state == "failed" {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundColor(.red)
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
                Image(systemName: stateIcon(context.state.state))
                    .foregroundColor(stateColor(context.state.state, accent: accent))
            }
        }
    }
}

private struct DownloadTrailingView: View {
    let state: DownloadActivityAttributes.ContentState
    let accent: Color

    var body: some View {
        if state.state == "idle" {
            Text("就绪")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(accent)
        } else if state.state == "completed" {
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
        if state.state == "failed" {
            ProgressView(value: min(max(state.progress, 0), 1))
                .progressViewStyle(.linear)
                .tint(.red)
        } else if state.progress >= 0 {
            ProgressView(value: min(max(state.progress, 0), 1))
                .progressViewStyle(.linear)
                .tint(state.state == "completed" ? .green : accent)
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
                Image(systemName: stateIcon(state.state))
                    .font(.title2)
                    .foregroundColor(stateColor(state.state, accent: accent))
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(state.statusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if state.state == "idle" {
                    Text("就绪")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(accent)
                } else if state.state == "completed" {
                    Text("100%")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                } else if state.state == "failed" {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundColor(.red)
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
            if state.state == "idle" {
                Link(destination: moriPasteURL) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                        Text("粘贴解析")
                    }
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(Color(red: 26 / 255, green: 25 / 255, blue: 23 / 255))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent))
                }
            } else {
                DownloadProgressBar(state: state, accent: accent)
            }
        }
        .padding(16)
    }
}
