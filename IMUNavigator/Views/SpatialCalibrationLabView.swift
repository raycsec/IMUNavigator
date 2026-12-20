import SwiftUI

struct SpatialCalibrationLabView: View {
    @EnvironmentObject var engine: SensorFusionEngine

    var body: some View {
        SpatialLabContent(engine:engine).equatable()
    }
}

private struct SpatialLabContent: View, Equatable {
    let engine: SensorFusionEngine
    @Environment(\.dismiss) private var dismiss
    @AppStorage("enableAutoAlignment") private var automatic = true
    @AppStorage("imuYawOffset") private var yaw = 0.0
    @AppStorage("imuMirrorX") private var mirrorX = false
    @AppStorage("imuMirrorY") private var mirrorY = false
    @State private var draft = YawDraft()

    static func == (lhs:Self,rhs:Self) -> Bool { lhs.engine === rhs.engine }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:16) {
                    SpatialPreview(engine:engine,yaw:yaw,draft:draft,mirrorX:mirrorX,mirrorY:mirrorY)
                    InstrumentCard(title:"航向校正",icon:"location.north.line") {
                        Toggle(isOn:$automatic) {
                            Label("自动校正步行航向",systemImage:"scope")
                        }
                        TimelineView(.periodic(from:.now,by:0.25)) { _ in
                            LabeledContent("视觉坐标系对齐角",value:String(format:"%.1f°",engine.autoAlignValueDisplay))
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Divider()
                        InspectorSlider(title:"附加偏航角",symbol:"rotate.right",value:$yaw,
                                        range:-180...180,step:0.1,digits:1,unit:"°",identifier:"alignment.yaw",preview:{ draft.value = $0 })
                        Toggle(isOn:$mirrorX) { Label("镜像 X 轴",systemImage:"arrow.left.and.right") }
                        Toggle(isOn:$mirrorY) { Label("镜像 Y 轴",systemImage:"arrow.up.and.down") }
                    }
                    Button {
                        yaw = 0
                        mirrorX = false
                        mirrorY = false
                    } label: {
                        Label("复位偏航与镜像",systemImage:"arrow.counterclockwise")
                    }.buttonStyle(.glass)
                }.padding()
            }
            .background(InspectorBackground()).tint(.mint)
            .navigationTitle("空间对齐").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成",systemImage:"checkmark") { dismiss() }.accessibilityIdentifier("alignment.done")
                }
            }
        }
    }
}

@Observable private final class YawDraft {
    var value: Double?
}

private struct SpatialPreview: View {
    let engine: SensorFusionEngine
    let yaw: Double
    let draft: YawDraft
    let mirrorX: Bool
    let mirrorY: Bool

    @State private var pan = CGSize.zero
    @State private var zoom: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        VStack(spacing:10) {
            HStack(spacing:14) {
                Label("视觉轨迹",systemImage:"camera.viewfinder").foregroundStyle(.mint)
                Label("惯性预览",systemImage:"waveform.path").foregroundStyle(.orange)
                Spacer()
                Button {
                    pan = .zero
                    zoom = 1
                } label: {
                    Image(systemName:"viewfinder").frame(width:26,height:26)
                }.buttonStyle(.glass).accessibilityLabel("显示完整轨迹")
            }.font(.caption.weight(.medium))
            TimelineView(.periodic(from:.now,by:0.1)) { _ in
                let visual = engine.windowAR
                let inertial = engine.windowBlind
                if visual.isEmpty && inertial.isEmpty {
                    ContentUnavailableView("等待采集",systemImage:"rotate.3d",
                                           description:Text("开启视觉融合记录后可比较最近 5 秒的轨迹。"))
                } else {
                    let offset = CGSize(width:pan.width+drag.width,height:pan.height+drag.height)
                    let rotation = (draft.value ?? yaw)+engine.autoAlignValueDisplay
                    SpatialCanvasView(visual:visual,inertial:inertial,mirrorX:mirrorX,mirrorY:mirrorY,
                                      pan:offset,zoom:clamp(zoom*pinch),yaw:rotation)
                }
            }
            .frame(height:220).frame(maxWidth:.infinity)
            .background(.black.opacity(0.26),in:.rect(cornerRadius:18))
            .clipShape(.rect(cornerRadius:18)).contentShape(Rectangle())
            .gesture(manipulation)
        }.padding(14).background(.thinMaterial,in:.rect(cornerRadius:24))
    }

    private func clamp(_ value:CGFloat) -> CGFloat { min(30,max(0.1,value)) }

    private var manipulation: some Gesture {
        let move = DragGesture(minimumDistance:6)
            .updating($drag) { value,offset,_ in offset = value.translation }
            .onEnded { value in
                pan.width += value.translation.width
                pan.height += value.translation.height
            }
        let scale = MagnifyGesture()
            .updating($pinch) { value,current,_ in current = value.magnification }
            .onEnded { value in zoom = clamp(zoom*value.magnification) }
        return move.simultaneously(with:scale)
    }
}

private struct SpatialCanvasView: View {
    let visual: [(TimeInterval,Vector)]
    let inertial: [(TimeInterval,Vector)]
    let mirrorX: Bool
    let mirrorY: Bool
    let pan: CGSize
    let zoom: CGFloat
    let yaw: Double

    var body: some View {
        Canvas { context,size in
            guard size.width > 0, size.height > 0 else { return }
            let startTime = max(visual.first?.0 ?? -.infinity,inertial.first?.0 ?? -.infinity)
            let angle = yaw * .pi/180
            let c = cos(angle), s = sin(angle)
            let arPath = trace(visual,from:startTime) { p in CGPoint(x:p.x,y:-p.y) }
            let imuPath = trace(inertial,from:startTime) { p in
                let x = p.x*c-p.y*s
                let y = p.x*s+p.y*c
                return CGPoint(x:mirrorX ? -x : x,y:mirrorY ? y : -y)
            }
            let bounds = arPath.boundingRect.union(imuPath.boundingRect)
            guard !bounds.isNull else { return }
            let scale = min(size.width/max(bounds.width,1),size.height/max(bounds.height,1))*0.85*zoom
            context.translateBy(x:size.width/2+pan.width,y:size.height/2+pan.height)
            context.scaleBy(x:scale,y:scale)
            context.translateBy(x:-bounds.midX,y:-bounds.midY)
            context.stroke(arPath,with:.color(.mint),lineWidth:3/scale)
            context.stroke(imuPath,with:.color(.orange),lineWidth:2/scale)
        }
    }

    private func trace(_ samples:[(TimeInterval,Vector)],from start:TimeInterval,transform:(Vector) -> CGPoint) -> Path {
        var path = Path()
        guard let index = samples.firstIndex(where:{ $0.0 >= start }) else { return path }
        let origin = samples[index].1
        path.move(to:.zero)
        for sample in samples.dropFirst(index+1) { path.addLine(to:transform(sample.1-origin)) }
        return path
    }
}
