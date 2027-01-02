import SwiftUI

struct ActivityPresentation {
    let state: NavigationReadout
    let stale: Bool
    private var poseExpired: Bool { state.motionValidUntil.map { Date() >= $0 } ?? false }

    var unavailable: Bool { stale || poseExpired || state.phase == .interrupted || state.phase == .starting || state.phase == .uncertain || state.phase == .searching }
    var leg: NavigationReadout.Leg? { unavailable ? nil : state.leg }
    var tint: Color {
        if !stale && state.phase == .storage { return .red }
        return stale || state.phase.warning ? Color.rayWarm : Color.rayAccent
    }
    var status: String {
        if stale || (poseExpired && state.phase != .starting && state.phase != .ended && state.phase != .storage) { return L("数据已过期") }
        if state.phase.warning { return L(state.phase.label) }
        if leg != nil { return L("原路回溯") }
        return L(state.phase.label)
    }
    var source: String {
        if stale { return L("等待采样") }
        if let feed = state.cameraFeed, feed == .interrupted || feed == .paused || feed == .receivedLocalPair { return L(feed.titleKey) }
        if state.phase == .searching { return L("环扫原场景") }
        if state.phase == .matching { return L("保持稳定") }
        if state.phase == .coasting || state.phase == .uncertain { return "INS" }
        return state.source
    }
    var direction: String {
        if unavailable || state.heading == nil { return "—" }
        return state.cardinal + " " + state.degrees
    }
    var range: String { NavigationReadout.range(state.distance) }
    var speed: String { state.speedText(at:Date(),stale:stale) }
    var height: String {
        guard !unavailable,let digits = NavigationReadout.decimal(leg?.climb ?? state.height,signed:true) else { return "—" }
        return (state.heightUncertain == true ? "≈" : "") + digits + " m"
    }

    @ViewBuilder var symbol: some View {
        if stale || state.phase == .interrupted {
            Image(systemName:"clock.fill")
        } else if state.phase == .storage {
            Image(systemName:"exclamationmark.triangle.fill")
        } else if let leg {
            if let turn = leg.turn { Image(systemName:"arrow.up").rotationEffect(.degrees(turn)) }
            else { Image(systemName:"arrow.up.and.down") }
        } else if state.phase == .searching || state.phase == .matching {
            Image(systemName:"viewfinder")
        } else if state.phase == .riding || state.phase == .coasting || state.phase == .uncertain {
            Image(systemName:"car.fill")
        } else if state.phase == .still {
            Image(systemName:"pause.circle.fill")
        } else if state.phase == .shaking {
            Image(systemName:"waveform")
        } else if state.phase == .starting {
            Image(systemName:"scope")
        } else {
            Image(systemName:"location.north.fill").rotationEffect(.degrees(state.heading ?? 0))
        }
    }

    var badge: some View {
        HStack(spacing:6) {
            symbol.frame(width:18).foregroundStyle(tint)
            Text(status).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }.foregroundStyle(.white)
    }

    var timer: some View {
        Text(state.started,style:.timer).font(.subheadline.monospacedDigit())
            .multilineTextAlignment(.trailing).frame(width:85)
    }

    var compactLeading: some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:3) {
                symbol
                Text(compactLabel).font(.caption2.weight(.semibold)).foregroundStyle(.white)
            }.fixedSize()
            symbol
        }.foregroundStyle(tint)
            .accessibilityLabel(status+" "+direction)
    }

    private var compactLabel: String {
        if state.phase == .searching { return L("重扫") }
        if unavailable { return L("等待") }
        if let turn = leg?.turn { return "\(Int(abs(turn).rounded()))°" }
        if leg != nil { return leg?.instruction ?? "" }
        return state.cardinal
    }

    var compactTrailing: some View {
        let d = leg?.distance ?? state.distance
        return ViewThatFits(in:.horizontal) {
            Text(NavigationReadout.range(d,compact:true)).fixedSize()
            Text(NavigationReadout.smallDistance(d))
                .lineLimit(1).minimumScaleFactor(0.6)
        }.font(.caption.monospacedDigit().bold()).foregroundStyle(.white)
            .accessibilityLabel(L(leg != nil ? "下一点" : "累计距离")+" "+NavigationReadout.range(d))
    }
}

private struct ActivityDatum: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment:.leading,spacing:3) {
            Text(L(title)).foregroundStyle(.white.opacity(0.7)).font(.caption2)
            Text(value).font(.subheadline.weight(.semibold))
                .foregroundStyle(.white).monospacedDigit().contentTransition(.numericText())
        }.lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
    }
}

struct ActivityMetrics: View {
    let data: ActivityPresentation
    var body: some View {
        HStack(spacing:8) {
            ActivityDatum(title:"累计距离",value:data.range)
            VStack(alignment:.leading,spacing:2) {
                ActivityDatum(title:"上次测速",value:data.speed)
                if let frame = data.state.speedFrameLabel, data.state.carriesSpeed {
                    Text(L(frame)).font(.caption2).lineLimit(1).minimumScaleFactor(0.65)
                }
                // Absolute source time (including seconds), not payload delivery
                // time. Even a frozen/suspended widget is explicitly historical.
                if let stamp = data.state.speedMeasuredAt, data.state.carriesSpeed {
                    Text(stamp,format:.dateTime.hour().minute().second())
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
            ActivityDatum(title:data.leg == nil ? "相对高度" : "目标高差",value:data.height)
        }
    }
}

struct ActivityBearing: View {
    let data: ActivityPresentation
    var body: some View {
        HStack(spacing:7) {
            if let leg = data.leg {
                Text(leg.instruction).foregroundStyle(Color.rayAccent)
                Text(L("下一点")+" "+NavigationReadout.range(leg.distance))
                Spacer(minLength:0)
                Text(data.direction).foregroundStyle(.secondary)
            } else {
                if !data.unavailable, let heading = data.state.heading {
                    Image(systemName:"location.north.fill").rotationEffect(.degrees(heading))
                        .frame(width:20).foregroundStyle(Color.rayAccent)
                }
                Text(data.direction)
                Spacer(minLength:0)
                Text(data.source).foregroundStyle(.secondary)
                if data.state.background { Label("后台",systemImage:"moon.fill").foregroundStyle(.secondary) }
            }
        }.font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
    }
}

struct LiveNavigationCard: View {
    let data: ActivityPresentation
    var body: some View {
        VStack(spacing:11) {
            HStack(spacing:8) {
                data.badge
                if data.leg != nil && data.state.background {
                    Label("后台",systemImage:"moon.fill").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                data.timer
            }
            ActivityBearing(data:data)
            Divider().overlay(.white.opacity(0.16))
            ActivityMetrics(data:data)
        }.foregroundStyle(.white).padding(.horizontal,18).padding(.vertical,14)
    }
}

#if DEBUG && targetEnvironment(simulator)
struct ActivityGallery: View {
    private func example(_ mode: NavigationReadout.Phase,_ back: Bool = false) -> ActivityPresentation {
        let leg = NavigationReadout.Leg(delta:back ? SIMD3(9,4,1.6) : nil,localHeading:28)
        let state = NavigationReadout(phase:mode,started:Date()-1428,background:back,distance:1260,
            speed:1.3,height:6.8,heading:28,leg:leg,transit:false,source:back ? "PDR" : "VIO")
        return ActivityPresentation(state:state,stale:false)
    }
    var body: some View {
        let normal = example(.fusion), back = example(.inertial,true)
        VStack(alignment:.leading,spacing:16) {
            Text("实时活动").font(.title.bold())
            ForEach([false,true],id:\.self) { returning in
                let data = returning ? back : normal
                LiveNavigationCard(data:data).background(Color.rayCard.opacity(0.96),in:.rect(cornerRadius:28))
            }
            Text("灵动岛 · 紧凑布局").font(.headline)
            ForEach([false,true],id:\.self) { returning in
                let data = returning ? back : normal
                HStack { data.compactLeading; Spacer(); data.compactTrailing }
                    .padding(.horizontal,14).frame(width:236,height:38).background(.black,in:Capsule())
            }
            Text("模拟数据").font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color.rayBackground)
    }
}
#endif
