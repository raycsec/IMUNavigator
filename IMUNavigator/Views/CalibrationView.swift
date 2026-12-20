import SwiftUI

struct CalibrationView: View {
    @EnvironmentObject var engine: SensorFusionEngine
    var onCalibrationDone: (() -> Void)? = nil

    var body: some View {
        CalibrationSheet(engine:engine,calibrating:engine.isCalibrating,onDone:onCalibrationDone).equatable()
    }
}

private struct CalibrationSheet: View, Equatable {
    @State private var request = UUID()
    let engine: SensorFusionEngine
    let calibrating: Bool
    let onDone: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.engine === rhs.engine && lhs.calibrating == rhs.calibrating && (lhs.onDone != nil) == (rhs.onDone != nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:20) {
                    Image(systemName:"iphone.gen3.landscape")
                        .font(.system(size:46,weight:.light)).foregroundStyle(.mint).padding(.top,12)
                    VStack(spacing:6) {
                        Text("平放手机，保持静止 5 秒").font(.headline)
                        Text("检测到移动时会重新计时。").font(.subheadline).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center)
                    TimelineView(.periodic(from:.now,by:0.1)) { _ in
                        let sample = engine.liveEarthAcc
                        let progress = engine.calibrationProgress
                        InstrumentCard(title:"世界系加速度 · m/s²",icon:"waveform.path.ecg") {
                            CalibrationBar(axis:"东向 · X",value:sample.x)
                            CalibrationBar(axis:"北向 · Y",value:sample.y)
                            CalibrationBar(axis:"垂直 · Z",value:sample.z)
                            if calibrating {
                                ProgressView(value:progress) {
                                    Text(progress == 0 ? "等待静止" : "采集中")
                                } currentValueLabel: {
                                    Text(progress,format:.percent.precision(.fractionLength(0)))
                                }.font(.subheadline.monospacedDigit())
                            }
                        }
                    }
                    if calibrating {
                        Button { engine.cancelCalibration() } label: {
                            Label("取消校准",systemImage:"stop.fill").frame(maxWidth:.infinity)
                        }.buttonStyle(.glass)
                    } else {
                        Button {
                            engine.triggerManualCalibration {
                                dismiss()
                                onDone?()
                            }
                        } label: {
                            Label("开始校准",systemImage:"timer").frame(maxWidth:.infinity)
                        }.buttonStyle(.glassProminent)
                    }
                }.padding().controlSize(.large)
            }
            .background(InspectorBackground()).tint(.mint)
            .navigationTitle("静态零偏校准").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭",systemImage:"xmark") { dismiss() }
                }
            }
        }
        .onAppear { engine.previewMotion(request,active:true) }
        .onDisappear { engine.previewMotion(request,active:false); engine.cancelCalibration() }
    }
}

private struct CalibrationBar: View {
    let axis: String
    let value: Double

    var body: some View {
        VStack(spacing:7) {
            LabeledContent(axis,value:String(format:"%+.3f",value)).font(.subheadline.monospacedDigit())
            GeometryReader { geo in
                let width = geo.size.width/2
                let delta = width*CGFloat(min(max(value/2,-1),1))
                ZStack(alignment:.leading) {
                    Capsule().fill(.secondary.opacity(0.18))
                    Capsule().fill(abs(value)<0.1 ? Color.mint : .orange)
                        .frame(width:abs(delta)).offset(x:width+min(0,delta))
                    Rectangle().fill(.secondary).frame(width:1).offset(x:width)
                }
            }.frame(height:8).accessibilityHidden(true)
        }
    }
}
