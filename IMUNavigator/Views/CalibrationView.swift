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
    @State private var motionUnavailable = false
    @AppStorage("cameraFreeMovingCalibration") private var moving = true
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
                    if let onDone {
                        VStack(alignment:.leading,spacing:12) {
                            Toggle(isOn:$moving) {
                                Label("行进中校准",systemImage:"figure.walk")
                            }.accessibilityIdentifier("calibration.online")
                            Text("仅在运动传感器和可靠地速观测吻合时校准；没有参考时仍可记录。")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button {
                                // Skipping is not a successful static measurement.
                                // Never persist a fabricated bias or completion flag.
                                guard engine.hasMotion else { motionUnavailable=true; return }
                                engine.cancelCalibration()
                                dismiss()
                                onDone()
                            } label: {
                                Label("跳过静止校准并开始记录",systemImage:"location.fill").frame(maxWidth:.infinity)
                            }.rayPrimary().accessibilityIdentifier("calibration.skipStatic")
                        }
                        Divider()
                    }
                    Image(systemName:"iphone.gen3.landscape")
                        .font(.system(size:46,weight:.light)).foregroundStyle(Color.rayAccent).padding(.top,12)
                    Text("平放手机，保持静止 5 秒").font(.headline).multilineTextAlignment(.center)
                    TimelineView(.periodic(from:.now,by:0.1)) { _ in
                        let sample = engine.liveEarthAcc
                        let progress = engine.calibrationProgress
                        InstrumentCard(title:"世界系加速度 · m/s²",icon:"waveform.path") {
                            CalibrationBar(axis:"东向 · X",value:sample.x)
                            CalibrationBar(axis:"北向 · Y",value:sample.y)
                            CalibrationBar(axis:"垂直 · Z",value:sample.z)
                            if calibrating {
                                ProgressView(value:progress) {
                                    Text(L(progress == 0 ? "等待静止" : "采集中"))
                                } currentValueLabel: {
                                    Text(progress,format:.percent.precision(.fractionLength(0)))
                                }.font(.subheadline.monospacedDigit())
                            }
                        }
                    }
                    if calibrating {
                        Button { engine.cancelCalibration() } label: {
                            Label("取消校准",systemImage:"stop.fill").frame(maxWidth:.infinity)
                        }.raySecondary()
                    } else {
                        Button {
                            guard engine.hasMotion else { motionUnavailable=true; return }
                            engine.triggerManualCalibration {
                                dismiss()
                                onDone?()
                            }
                        } label: {
                            Label("开始校准",systemImage:"timer").frame(maxWidth:.infinity).foregroundStyle(Color.rayInk)
                        }.rayPrimary().accessibilityIdentifier("calibration.static")
                    }
                }.padding().controlSize(.large)
            }
            .background(InspectorBackground()).tint(Color.rayAccent)
            .navigationTitle(L(onDone == nil ? "静态零偏校准" : "无相机导航校准")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭",systemImage:"xmark") { dismiss() }
                }
            }
        }
        .alert("无法开始记录",isPresented:$motionUnavailable) {
            Button("知道了",role:.cancel) {}
        } message: { Text("当前设备无法提供运动数据，记录尚未开始。") }
        .onAppear { engine.previewMotion(request,active:true) }
        .onDisappear { engine.previewMotion(request,active:false); engine.cancelCalibration() }
    }
}

private struct CalibrationBar: View {
    let axis: String
    let value: Double

    var body: some View {
        VStack(spacing:7) {
            LabeledContent(L(axis),value:String(format:"%+.3f",value)).font(.subheadline.monospacedDigit())
            GeometryReader { geo in
                let width = geo.size.width/2
                let delta = width*CGFloat(min(max(value/2,-1),1))
                ZStack(alignment:.leading) {
                    Capsule().fill(.secondary.opacity(0.18))
                    Capsule().fill(abs(value)<0.1 ? Color.rayAccent : Color.rayWarm)
                        .frame(width:abs(delta)).offset(x:width+min(0,delta))
                    Rectangle().fill(.secondary).frame(width:1).offset(x:width)
                }
            }.frame(height:8).accessibilityHidden(true)
        }
    }
}
