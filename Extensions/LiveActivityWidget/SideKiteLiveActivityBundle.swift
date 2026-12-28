import ActivityKit
import SwiftUI
import WidgetKit

@main
struct SideKiteLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        RenewalLiveActivityWidget()
    }
}

struct RenewalLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RenewalActivityAttributes.self) { context in
            // 锁屏与顶部浮动横幅（含 iPad / 非灵动岛设备顶部半透明浮窗）
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: context.state.isFinished
                          ? (context.state.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                          : "clock.arrow.circlepath")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(context.state.isFinished
                                         ? (context.state.isSuccess ? Color.green : Color.red)
                                         : Color.blue)

                    Text(context.attributes.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)

                    Spacer()

                    Text("\(context.state.percentage)%")
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(context.state.isFinished
                                         ? (context.state.isSuccess ? Color.green : Color.red)
                                         : Color.blue)
                }

                Text(context.state.statusText)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)

                ProgressView(value: Double(min(max(context.state.percentage, 0), 100)), total: 100)
                    .progressViewStyle(.linear)
                    .tint(context.state.isFinished
                          ? (context.state.isSuccess ? Color.green : Color.red)
                          : Color.blue)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .activityBackgroundTint(Color.black.opacity(0.78))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: context.state.isFinished ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                            .foregroundStyle(context.state.isFinished ? .green : .blue)
                        Text(context.attributes.title)
                            .font(.subheadline.weight(.semibold))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.percentage)%")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(context.state.isFinished ? .green : .blue)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.state.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        ProgressView(value: Double(min(max(context.state.percentage, 0), 100)), total: 100)
                            .tint(context.state.isFinished ? .green : .blue)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isFinished ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                    .foregroundStyle(context.state.isFinished ? .green : .blue)
            } compactTrailing: {
                Text("\(context.state.percentage)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(context.state.isFinished ? .green : .blue)
            } minimal: {
                Text("\(context.state.percentage)%")
                    .font(.caption2.monospacedDigit())
            }
        }
    }
}
