import ActivityKit
import WidgetKit
import SwiftUI

@main
struct INSLiveActivityBundle: WidgetBundle {
    var body: some Widget { INSLiveActivity() }
}

private struct Readout {
    let context: ActivityViewContext<INSActivityAttributes>
    var state: INSActivityAttributes.ContentState { context.state }
    var stale: Bool { context.isStale || state.gap }
    var color: Color { stale ? .orange : state.isZUPT ? .cyan : .mint }
    var range: String {
        state.distance < 1000 ? String(format:"%.0f m",state.distance) : String(format:"%.2f km",state.distance/1000)
    }
    var speed: String {
        stale ? "—" : String(format:"%.1f km/h",state.speed*3.6)
    }
    var heading: String {
        if stale { return "—" }
        let compass = ["北","东北","东","东南","南","西南","西","西北"]
        return compass[Int((state.heading+22.5)/45)%8] + " " + String(Int(state.heading.rounded())%360) + "°"
    }
    var status: String {
        if state.statusText == "Completed" { return "已结束" }
        if context.isStale { return "等待新数据" }
        if state.gap { return "采样中断后恢复" }
        if state.isZUPT { return "静止" }
        if state.motionState == "Transit" { return "乘车" }
        return state.statusText == "Background" ? "后台惯导" : "导航中"
    }
    var icon: some View {
        Image(systemName:stale ? "clock.badge.exclamationmark" : state.isZUPT ? "pause.circle.fill" : "location.north.fill")
            .rotationEffect(.degrees(stale || state.isZUPT ? 0 : state.heading))
            .foregroundStyle(color)
    }
}

struct INSLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:INSActivityAttributes.self) { context in
            let data = Readout(context:context)
            VStack(spacing:12) {
                HStack {
                    data.icon
                    Text(data.status).font(.headline)
                    Spacer()
                    Text(data.state.activeEngine).font(.caption).foregroundStyle(data.color)
                    if data.state.statusText != "Completed" {
                        Text(data.state.started,style:.timer).font(.caption.monospacedDigit()).multilineTextAlignment(.trailing).frame(width:78)
                    }
                }
                HStack {
                    Text(data.range).font(.title2.bold())
                    Spacer()
                    Text(data.speed)
                    Spacer()
                    Text(data.heading)
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }.padding().activityBackgroundTint(Color.black.opacity(0.74)).foregroundStyle(.white)
        } dynamicIsland: { context in
            let data = Readout(context:context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label(data.range,systemImage:"point.topleft.down.to.point.bottomright.curvepath").font(.headline).monospacedDigit() }
                DynamicIslandExpandedRegion(.trailing) { Text(data.speed).font(.headline.monospacedDigit()) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        data.icon
                        Text(data.heading)
                        Spacer()
                        Text(data.status).foregroundStyle(data.color)
                        Text(data.state.activeEngine).foregroundStyle(.secondary)
                    }.font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                }
            } compactLeading: {
                data.icon
            } compactTrailing: {
                Text(data.range).font(.caption2.monospacedDigit().bold()).minimumScaleFactor(0.65)
            } minimal: {
                data.icon
            }.keylineTint(data.color)
        }
    }
}
