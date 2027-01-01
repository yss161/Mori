import Foundation
import ActivityKit

@available(iOS 16.2, *)
public struct DownloadActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var title: String
        /// 0...1 for determinate progress, a negative value for indeterminate progress.
        public var progress: Double
        public var statusText: String
        /// running, completed or failed
        public var state: String

        public init(title: String, progress: Double, statusText: String, state: String) {
            self.title = title
            self.progress = progress
            self.statusText = statusText
            self.state = state
        }
    }

    public var startedAt: Date

    public init(startedAt: Date = Date()) {
        self.startedAt = startedAt
    }
}
