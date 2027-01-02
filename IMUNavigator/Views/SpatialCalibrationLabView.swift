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
                            Label("步行航向自动校正",systemImage:"scope")
                        }
                        TimelineView(.periodic(from:.now,by:0.25)) { _ in
                            VStack(spacing:6) {
                                LabeledContent("当前融合来源",value:engine.activeEngine)
                                LabeledContent("视觉对齐角",value:String(format:"%.1f°",engine.autoAlignValueDisplay))
                                if let error = engine.debugState.alignmentResidual,error.isFinite {
                                    LabeledContent("航向残差",value:String(format:"%.1f°",error))
                                }
                                if engine.debugState.alignmentConfidence > 0 {
                                    LabeledContent("测量时间偏差",value:String(format:"%.0f ms",engine.debugState.alignmentOffset))
                                }
                            }.font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Divider()
                        InspectorSlider(title:"附加偏航角",symbol:"rotate.right",value:$yaw,
                                        range:-180...180,step:0.1,digits:1,unit:"°",identifier:"alignment.yaw",tracksFingerRelease:true,preview:{ draft.value = $0 })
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
            .background(InspectorBackground()).tint(Color.rayAccent)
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

private enum ComparisonMode: String, CaseIterable {
    case separate, shared
    var title: String { L(self == .separate ? "分图看形状" : "同尺度叠加") }
    var caption: String { L(self == .separate ? "各图独立缩放" : "同原点、同尺度") }
}

private struct SpatialPreview: View {
    let engine: SensorFusionEngine
    let yaw: Double
    let draft: YawDraft
    let mirrorX: Bool
    let mirrorY: Bool

    @State private var mode: ComparisonMode = .separate
    @State private var pan = CGSize.zero
    @State private var zoom: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        VStack(spacing:10) {
            HStack(spacing:14) {
                Label("视觉轨迹",systemImage:"camera").foregroundStyle(Color.rayAccent)
                Label("惯性预览",systemImage:"waveform.path").foregroundStyle(Color.rayWarm)
                Spacer()
                Button {
                    pan = .zero
                    zoom = 1
                } label: {
                    Image(systemName:"viewfinder").frame(width:26,height:26)
                }.buttonStyle(.glass).accessibilityLabel("显示完整轨迹")
            }.font(.caption.weight(.medium))
            // Keep controls and mode identity outside the sensor-driven timeline.
            HStack(spacing:8) {
                ForEach(ComparisonMode.allCases,id:\.self) { choice in
                    Button {
                        mode = choice
                    } label: {
                        Text(verbatim:choice.title).frame(maxWidth:.infinity,minHeight:32)
                    }
                    .buttonStyle(.bordered)
                    .tint(mode == choice ? Color.rayAccent : Color.secondary)
                    .accessibilityIdentifier("alignment.mode."+choice.rawValue)
                    .accessibilityAddTraits(mode == choice ? .isSelected : [])
                }
            }
            Text(verbatim:mode.caption)
                .font(.caption2).foregroundStyle(.secondary)
                .accessibilityIdentifier("alignment.comparison.modeCaption")
            chartPanel(mode:mode).id(mode)
                .frame(height:168).frame(maxWidth:.infinity)
                .background(Color.rayInset,in:.rect(cornerRadius:18))
                .clipShape(.rect(cornerRadius:18)).contentShape(Rectangle())
                .gesture(manipulation)
        }.padding(14).rayPanel(24)
    }

    // Capture a value, not a Binding inside TimelineView. Replacing the plot when
    // mode changes also invalidates any cached Canvas/AX from the previous layout.
    private func chartPanel(mode selected:ComparisonMode) -> some View {
        TimelineView(.periodic(from:.now,by:0.2)) { _ in
            let visual = engine.windowAR, inertial = engine.windowBlind
            let rotation = ((draft.value ?? yaw)+engine.autoAlignValueDisplay) * .pi/180
            if let comparison = PhoneAlignmentComparison(visual,inertial,yaw:rotation,mirrorX:mirrorX,mirrorY:mirrorY) {
                let offset = CGSize(width:pan.width+drag.width,height:pan.height+drag.height)
                VStack(spacing:4) {
                    if selected == .separate {
                        HStack(spacing:8) {
                            chart(comparison.visual,meters:comparison.visualTravel,visual:true,offset:offset)
                            Divider()
                            chart(comparison.inertial,meters:comparison.inertialTravel,visual:false,offset:offset)
                        }
                    } else {
                        ComparisonChart(lines:[(comparison.visual,Color.rayAccent),(comparison.inertial,Color.rayWarm)],
                                        pan:offset,zoom:clamp(zoom*pinch),axID:"alignment.plot.shared",
                                        axLabel:L("视觉轨迹")+" + "+L("惯性预览"))
                    }
                    Text(verbatim:LF("共同时间 %.1f 秒",comparison.duration))
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityIdentifier("alignment.comparison.interval")
                }.padding(8)
            } else {
                ContentUnavailableView {
                    Label("等待可比较的轨迹",systemImage:"waveform.path")
                } description: {
                    Text(L(visual.isEmpty ? "相机轨迹暂不可用" : inertial.isEmpty ? "惯性预览暂不可用" : "两路没有连续的共同时间段"))
                }
            }
        }
    }

    private func chart(_ points:[SIMD2<Double>],meters:Double,visual:Bool,offset:CGSize) -> some View {
        VStack(spacing:2) {
            Text(verbatim:L(visual ? "视觉轨迹" : "惯性预览")+" · "+String(format:"%.2f m",meters))
                .font(.caption2.monospacedDigit())
            ComparisonChart(lines:[(points,visual ? Color.rayAccent : Color.rayWarm)],pan:offset,zoom:clamp(zoom*pinch),
                            axID:visual ? "alignment.plot.visual" : "alignment.plot.inertial",
                            axLabel:L(visual ? "视觉轨迹" : "惯性预览"))
        }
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

private struct ComparisonChart: View {
    let lines: [([SIMD2<Double>],Color)]
    let pan: CGSize
    let zoom: CGFloat
    let axID: String
    let axLabel: String

    var body: some View {
        Canvas { context,size in
            guard size.width > 20,size.height > 20 else { return }
            var minX = 0.0,maxX = 0.0,minY = 0.0,maxY = 0.0
            for (points,_) in lines {
                for p in points {
                    minX = min(minX,p.x); maxX = max(maxX,p.x)
                    minY = min(minY,p.y); maxY = max(maxY,p.y)
                }
            }
            let scale = min((size.width-20)/max(maxX-minX,0.25),(size.height-20)/max(maxY-minY,0.25))*zoom
            func position(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x:size.width/2+pan.width+(p.x-(minX+maxX)/2)*scale,
                        y:size.height/2+pan.height-(p.y-(minY+maxY)/2)*scale)
            }
            for (index,entry) in lines.enumerated() {
                let (points,color) = entry
                guard let first = points.first,let end = points.last else { continue }
                var path = Path()
                path.move(to:position(first))
                for p in points.dropFirst() { path.addLine(to:position(p)) }
                context.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:2.5,lineCap:.round,
                    lineJoin:.round,dash:index == 1 ? [5,3] : []))
                let a = position(first),b = position(end)
                context.stroke(Path(ellipseIn:CGRect(x:a.x-4,y:a.y-4,width:8,height:8)),with:.color(color),lineWidth:1.5)
                context.fill(Path(ellipseIn:CGRect(x:b.x-3,y:b.y-3,width:6,height:6)),with:.color(color))
            }
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(verbatim:axLabel))
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier(axID)
    }
}
