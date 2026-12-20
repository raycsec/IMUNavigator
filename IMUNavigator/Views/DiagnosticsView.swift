import SwiftUI
import CoreMotion

struct DiagnosticsView: View {
    @AppStorage("diagnosticDays") private var days = 7
    @AppStorage("diagnosticMB") private var megabytes = 24
    @AppStorage("diagnosticDetail") private var detailed = true
    @State private var summary = ""
    @State private var preparing = false
    @State private var share: LogBundle?
    @State private var confirm = false
    @State private var message = ""
    private let log = Diagnostics.shared
    var body: some View {
        Form {
            Section {
                LabeledContent { Text(summary) } label: { Label("已使用",systemImage:"internaldrive") }
                Picker(selection:$days) {
                    ForEach([1,3,7,14,30],id:\.self) { Text("\($0) 天").tag($0) }
                } label: { Label("自动清理",systemImage:"calendar") }
                Picker(selection:$megabytes) {
                    ForEach([8,24,64],id:\.self) { Text("\($0) MiB").tag($0) }
                } label: { Label("容量上限",systemImage:"externaldrive") }
                Toggle(isOn:$detailed) { Label("详细传感器与模型诊断",systemImage:"waveform.path.ecg") }
            } footer: {
                Text("按时间和总容量清理最旧的日志分片。详细模式每秒记录两次，切换时提高采样频率。轨迹文件单独管理。")
            }
            Section {
                Button { export(false) } label: { Label("导出最近一次记录的日志",systemImage:"square.and.arrow.up") }
                Button { export(true) } label: { Label("导出全部保留日志",systemImage:"archivebox") }
                if preparing { ProgressView("打包中…") }
                if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            } header: { Text("ZIP · JSON Lines") } footer: {
                Text("包含时间、运动状态、速度、方向、精度估计与异常事件。排除经纬度、蓝牙标识、相机画面和世界地图。")
            }.disabled(preparing)
            Button(role:.destructive) { confirm = true } label: { Label("清除诊断日志",systemImage:"trash") }
        }
        .navigationTitle("诊断日志")
        .task(id:"\(days)-\(megabytes)") { summary = await log.summary() }
        .confirmationDialog("清除保留的诊断日志？轨迹不受影响。",isPresented:$confirm) {
            Button("清除",role:.destructive) { Task { summary = await log.summary(clear:true) } }
        }
        .sheet(item:$share) { item in LogShare(url:item.url) }
    }

    private func export(_ all: Bool) {
        preparing = true
        message = ""
        Task {
            defer { preparing = false }
            do {
                let url = try await log.export(all:all)
                share = LogBundle(url:url)
                summary = await log.summary()
            } catch { message = "没有可导出的记录或导出失败 · "+error.localizedDescription }
        }
    }
}

private struct LogBundle: Identifiable {
    let id = UUID()
    let url: URL
}

private struct LogShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context:Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems:[url],applicationActivities:nil)
        controller.completionWithItemsHandler = { _,_,_,_ in try? FileManager.default.removeItem(at:url) }
        return controller
    }
    func updateUIViewController(_ uiViewController:UIActivityViewController,context:Context) {}
}
