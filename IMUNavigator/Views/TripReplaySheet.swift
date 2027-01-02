import Combine
import AVKit
import SwiftUI

@MainActor private final class ReplaySession: ObservableObject {
    @Published private(set) var file:URL?
    @Published private(set) var duration = 0.0
    @Published private(set) var player:AVPlayer?
    @Published private(set) var problem:String?
    @Published private(set) var settingUp = false
    private var generation = UUID()
    private var export:Task<Void,Never>?
    private static var directory:URL { FileManager.default.temporaryDirectory.appendingPathComponent("TripReplayMedia",isDirectory:true) }

    func prepare(_ samples:[TripReplayPlan.Sample]) {
        guard !settingUp,file==nil else { return }
        let id = UUID()
        generation = id; problem = nil
        guard let plan = TripReplayPlan(samples) else { problem = L("此记录没有连续可回放的路线"); return }
        let folder = Self.directory
        let url = folder.appendingPathComponent(id.uuidString+".mp4")
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let keys:Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey]
            for child in (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys))) ?? [] {
                guard child.pathExtension=="mp4", UUID(uuidString:child.deletingPathExtension().lastPathComponent) != nil,
                      let values = try? child.resourceValues(forKeys:keys),values.isRegularFile == true,values.isSymbolicLink != true,
                      let time = values.contentModificationDate,Date().timeIntervalSince(time)>86400 else { continue }
                try? FileManager.default.removeItem(at:child)
            }
        } catch { problem = error.localizedDescription; return }
        settingUp = true
        export = Task { [weak self] in
            let worker = Task.detached(priority:.userInitiated) { try await TripMovieWriter.create(plan,at:url) }
            do {
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self,self.generation==id,!Task.isCancelled else {
                    try? FileManager.default.removeItem(at:url); return
                }
                self.file = url; self.duration = plan.seconds
            } catch {
                guard let self,self.generation==id else { return }
                self.problem = L("无法生成路线回放")+" · "+error.localizedDescription
            }
            guard self?.generation == id else { return }
            self?.settingUp = false; self?.export = nil
        }
    }

    func cancelPreparation() {
        guard settingUp else { return }
        generation = UUID(); export?.cancel(); export = nil; settingUp = false
        problem = L("回放准备已暂停，返回后可重试")
    }
    func play() {
        guard let file else {return}
        endPlayback()
        let next=AVPlayer(url:file)
        next.actionAtItemEnd = .pause
        next.allowsExternalPlayback = false
        player=next;next.play()
    }
    func endPlayback() {
        player?.pause(); player?.replaceCurrentItem(with:nil); player=nil
    }
    func close() {
        cancelPreparation(); endPlayback()
        if let file { try? FileManager.default.removeItem(at:file) }
        file = nil
    }
}

private struct HistoryMoviePlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context:Context)->AVPlayerViewController {
        let view = AVPlayerViewController()
        view.allowsPictureInPicturePlayback = false
        view.canStartPictureInPictureAutomaticallyFromInline = false
        view.entersFullScreenWhenPlaybackBegins = false
        view.updatesNowPlayingInfoCenter = false
        view.player = player
        return view
    }
    func updateUIViewController(_ view:AVPlayerViewController,context:Context) {
        view.allowsPictureInPicturePlayback = false
        if view.player !== player { view.player = player }
    }
    static func dismantleUIViewController(_ view:AVPlayerViewController,coordinator:Void) {
        view.delegate = nil; view.player = nil
    }
}

struct TripReplaySheet: View {
    let samples:[TripReplayPlan.Sample]
    @StateObject private var playback = ReplaySession()
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            VStack(spacing:15) {
                if let player = playback.player {
                    HistoryMoviePlayer(player:player)
                        .aspectRatio(16/9,contentMode:.fit).accessibilityIdentifier("history.movie.player")
                    Button("结束播放",systemImage:"stop.fill") { playback.endPlayback() }
                } else if playback.settingUp {
                    ProgressView("正在生成本地回放")
                } else if let problem = playback.problem {
                    Text(verbatim:problem)
                    Button("重试",systemImage:"arrow.clockwise") { playback.prepare(samples) }
                } else if playback.file != nil {
                    Text(verbatim:LF("视频时长 %.1f 秒",playback.duration))
                        .monospacedDigit().accessibilityIdentifier("history.movie.duration")
                    Button("播放历史回放",systemImage:"play.fill") { playback.play() }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("history.movie.play")
                }
                if let file = playback.file {
                    ShareLink(item:file) { Label("导出回放视频",systemImage:"square.and.arrow.up") }
                        .accessibilityIdentifier("history.movie.export")
                }
                Text("按记录顺序压缩播放。不含原始坐标、音频或相机画面；并非实时导航。")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength:0)
            }.padding().navigationTitle("历史回放").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) {
                Button("完成") { playback.close(); dismiss() }.accessibilityIdentifier("history.movie.close")
            }}
        }
        .onAppear { playback.prepare(samples) }
        .onChange(of:phase) { _,new in
            if new == .background {
                playback.cancelPreparation()
                playback.endPlayback()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)) { event in
            guard let item = event.object as? AVPlayerItem, item === playback.player?.currentItem else { return }
            playback.endPlayback()
        }
        .onDisappear { playback.close() }
    }
}
