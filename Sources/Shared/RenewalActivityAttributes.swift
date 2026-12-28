import ActivityKit
import Foundation

/// 批量续签实时活动（Live Activity）数据模型
struct RenewalActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var statusText: String
        var completedCount: Int
        var totalCount: Int
        var percentage: Int
        var isFinished: Bool
        var isSuccess: Bool
    }

    var title: String
}
