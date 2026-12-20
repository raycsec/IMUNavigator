import ActivityKit
import SwiftUI
import WidgetKit

@main
struct INSLiveActivityBundle: WidgetBundle {
    var body: some Widget { INSLiveActivity() }
}

struct INSLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:INSActivityAttributes.self) { context in
            let data = ActivityPresentation(state:context.state,stale:context.isStale)
            LiveNavigationCard(data:data)
                .activityBackgroundTint(Color(red:0.028,green:0.105,blue:0.13).opacity(0.92))
                .activitySystemActionForegroundColor(data.tint)
        } dynamicIsland: { context in
            let data = ActivityPresentation(state:context.state,stale:context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { data.badge.padding(.leading,4) }
                DynamicIslandExpandedRegion(.trailing) { data.timer.padding(.trailing,4) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing:10) {
                        ActivityBearing(data:data)
                        ActivityMetrics(data:data)
                    }.padding(.horizontal,6).padding(.vertical,6)
                }
            } compactLeading: {
                data.compactLeading
            } compactTrailing: {
                data.compactTrailing
            } minimal: {
                data.symbol.foregroundStyle(data.tint).accessibilityLabel(data.status+" "+data.direction)
            }.keylineTint(data.tint)
        }
    }
}
