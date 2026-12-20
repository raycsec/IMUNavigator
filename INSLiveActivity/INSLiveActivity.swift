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
    var engine: String {
        if stale { return "等待更新" }
        switch state.activeEngine {
        case "Pure_IMU", "INS": return "惯导"
        case "VIO": return "视觉融合"
        case "PDR": return "计步"
        default: return state.activeEngine
        }
    }
    var color: Color { stale ? .orange : state.isZUPT ? .cyan : .mint }
    var range: String {
        state.distance < 1000 ? String(format:"%.0f m",state.distance) : String(format:"%.2f km",state.distance/1000)
    }
    var speed: String {
        stale ? "—" : state.motionState == "Transit"
            ? String(format:"%.1f km/h",state.speed*3.6) : String(format:"%.1f m/s",state.speed)
    }
    var heading: String {
        if stale || !state.heading.isFinite { return "—" }
        let compass = ["北","东北","东","东南","南","西南","西","西北"]
        let h = (state.heading.truncatingRemainder(dividingBy:360)+360).truncatingRemainder(dividingBy:360)
        return compass[Int((h+22.5)/45)%8] + " " + String(Int(h.rounded())%360) + "°"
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
        Image(systemName:stale ? "clock.fill" : state.isZUPT ? "pause.circle.fill" : "location.north.fill")
            .rotationEffect(.degrees(stale || state.isZUPT ? 0 : state.heading))
            .foregroundStyle(color)
    }
}

private struct ActivityLine: View {
    let title: String
    let value: String
    var color = Color.white
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.caption2).foregroundStyle(.white.opacity(0.72))
            Text(value).font(.system(.headline,design:.rounded,weight:.semibold))
                .foregroundStyle(color).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.64)
            .frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.combine)
    }
}

private struct ActivityReadings: View {
    let data: Readout
    var body: some View {
        HStack(spacing:10) {
            ActivityLine(title:"累计距离",value:data.range,color:data.color)
            ActivityLine(title:"速度",value:data.speed)
            ActivityLine(title:"航向",value:data.heading)
        }
    }
}

struct INSLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:INSActivityAttributes.self) { context in
            let data = Readout(context:context)
            VStack(spacing:13) {
                HStack(spacing:8) {
                    data.icon.frame(width:22,height:22)
                    Text(data.status).font(.subheadline.weight(.semibold))
                    if !data.stale {
                        Text(data.engine).font(.caption.weight(.medium)).foregroundStyle(data.color)
                    }
                    Spacer(minLength:0)
                    if data.state.statusText != "Completed" {
                        Text(data.state.started,style:.timer).font(.callout.monospacedDigit())
                            .multilineTextAlignment(.trailing).frame(width:82)
                    }
                }.lineLimit(1).minimumScaleFactor(0.75)
                Divider().overlay(.white.opacity(0.12))
                ActivityReadings(data:data)
            }.padding(.horizontal,18).padding(.vertical,15)
                .activityBackgroundTint(Color(red:0.028,green:0.105,blue:0.13).opacity(0.92))
                .activitySystemActionForegroundColor(.mint).foregroundStyle(.white)
        } dynamicIsland: { context in
            let data = Readout(context:context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing:6) {
                        data.icon
                        Text(data.status).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.75)
                    }.padding(.leading,4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(data.state.started,style:.timer).font(.subheadline.monospacedDigit())
                        .multilineTextAlignment(.trailing).frame(width:84).padding(.trailing,4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityReadings(data:data).padding(.horizontal,5).padding(.vertical,6)
                }
            } compactLeading: {
                data.icon
            } compactTrailing: {
                Text(data.range).font(.caption2.monospacedDigit().bold())
                    .lineLimit(1).minimumScaleFactor(0.6)
            } minimal: {
                data.icon
            }.keylineTint(data.color)
        }
    }
}
