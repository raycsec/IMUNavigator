import SwiftUI

struct DiagnosticsView: View {
    @AppStorage("diagnosticDays") private var days = 7
    @AppStorage("diagnosticMB") private var megabytes = 24
    @AppStorage("diagnosticDetail") private var detailed = true
    @State private var summary = L("统计中…")
    @State private var preparing = false
    @State private var share: LogBundle?
    @State private var confirm = false
    @State private var message = ""
    private let log = Diagnostics.shared
    @State private var clearing = false

    var body: some View {
        Form {
            Section {
                Label(summary,systemImage:"internaldrive")
                    .font(.headline).monospacedDigit().padding(.vertical,4)
                Button { export(false) } label: {
                    Label("导出最近一次 · ZIP",systemImage:"square.and.arrow.up")
                        .frame(maxWidth:.infinity).foregroundStyle(Color.rayInk)
                }.rayPrimary()
                Button { export(true) } label: {
                    Label("导出全部 · ZIP",systemImage:"archivebox")
                        .frame(maxWidth:.infinity)
                }.raySecondary()
                if preparing { ProgressView("正在打包…") }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Color.rayWarm) }
            } footer: {
                Text("不含经纬度、蓝牙标识、相机画面或空间地图。")
            }.listRowBackground(Color.rayCard)
            Section {
                Toggle(isOn:$detailed) { Label("详细诊断",systemImage:"waveform.path") }
                Picker(selection:$days) {
                    ForEach([1,3,7,14,30],id:\.self) { Text($0 == 1 ? L("1 天") : LF("%lld 天",Int64($0))).tag($0) }
                } label: { Label("保留时间",systemImage:"calendar") }
                Picker(selection:$megabytes) {
                    ForEach([8,24,64],id:\.self) { Text("\($0) MiB").tag($0) }
                } label: { Label("容量上限",systemImage:"externaldrive") }
            }.listRowBackground(Color.rayCard)
            Section {
                Button(role:.destructive) { confirm = true } label: {
                    Label("清除诊断日志",systemImage:"trash")
                }.accessibilityIdentifier("diagnostics.clear.open")
            }.listRowBackground(Color.rayCard)
        }
        .inspectorStyle().disabled(preparing || clearing)
        .navigationTitle("诊断日志").navigationBarTitleDisplayMode(.inline)
        .task(id:"\(days)-\(megabytes)") { await updateSummary() }
        .refreshable { await updateSummary() }
        .alert("清除全部日志？",isPresented:$confirm) {
            Button("清除",role:.destructive) {
                guard !preparing, !clearing else { return }
                clearing = true
                Task {
                    summary = await log.summary(clear:true)
                    message = ""
                    clearing = false
                }
            }.accessibilityIdentifier("diagnostics.clear.confirm")
            Button("取消",role:.cancel) {}.accessibilityIdentifier("diagnostics.clear.cancel")
        } message: { Text("清除日志不影响轨迹。") }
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
            } catch { message = LF("导出失败 · %@",error.localizedDescription) }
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
