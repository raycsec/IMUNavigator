import SwiftUI

struct DiagnosticsView: View {
    @AppStorage("diagnosticDays") private var days = 7
    @AppStorage("diagnosticMB") private var megabytes = 24
    @AppStorage("diagnosticDetail") private var detailed = true
    @State private var summary = "统计中…"
    @State private var preparing = false
    @State private var share: LogBundle?
    @State private var confirm = false
    @State private var message = ""
    private let log = Diagnostics.shared
    @State private var clearing = false

    var body: some View {
        Form {
            Section {
                VStack(alignment:.leading,spacing:10) {
                    Label("本机日志",systemImage:"internaldrive").foregroundStyle(.mint).font(.subheadline.weight(.medium))
                    Text(summary).font(.title3.weight(.semibold)).monospacedDigit()
                    HStack {
                        Text("JSON Lines").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Label("ZIP 归档",systemImage:"archivebox").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical,6)
                Button { export(false) } label: {
                    Label("导出最近一次记录",systemImage:"square.and.arrow.up")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(.glassProminent)
                Button { export(true) } label: {
                    Label("导出全部日志",systemImage:"archivebox")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(.glass)
                if preparing { ProgressView("正在打包…") }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.orange) }
            } footer: {
                Text("包含运动、速度、方向、精度与异常事件。排除经纬度、蓝牙标识、相机画面和世界地图。")
            }
            Section {
                Toggle(isOn:$detailed) { Label("详细诊断",systemImage:"waveform.path.ecg") }
                Picker(selection:$days) {
                    ForEach([1,3,7,14,30],id:\.self) { Text("\($0) 天").tag($0) }
                } label: { Label("保留时间",systemImage:"calendar") }
                Picker(selection:$megabytes) {
                    ForEach([8,24,64],id:\.self) { Text("\($0) MiB").tag($0) }
                } label: { Label("容量上限",systemImage:"externaldrive") }
            } header: { Text("采集与保留") } footer: {
                Text("详细模式每秒记录两次传感器与模型状态，前后台切换时增加采样。超过保留时间或容量上限时自动清理最旧分片。")
            }
            Section {
                Button(role:.destructive) { confirm = true } label: {
                    Label("清除诊断日志",systemImage:"trash")
                }
            } footer: { Text("清除日志不会删除已保存的轨迹。") }
        }
        .inspectorStyle().disabled(preparing || clearing)
        .navigationTitle("诊断日志").navigationBarTitleDisplayMode(.inline)
        .task(id:"\(days)-\(megabytes)") { await updateSummary() }
        .refreshable { await updateSummary() }
        .confirmationDialog("清除保留的诊断日志？",isPresented:$confirm,titleVisibility:.visible) {
            Button("清除",role:.destructive) {
                clearing = true
                Task {
                    summary = await log.summary(clear:true)
                    message = ""
                    clearing = false
                }
            }
            Button("取消",role:.cancel) {}
        }
        .sheet(item:$share) { item in LogShare(url:item.url) }
    }

    private func updateSummary() async {
        let result = await log.summary()
        if !Task.isCancelled { summary = result }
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
