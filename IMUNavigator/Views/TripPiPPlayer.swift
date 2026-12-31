import AVKit
import AVFoundation
import Combine
import CoreMedia
import SwiftUI
import UIKit

/// A completed immutable sample: only the render task creates it and only the
/// main actor subsequently enqueues it. No object mutates the image after handoff.
private nonisolated struct TripPreparedVideoSample: @unchecked Sendable {
    let value: CMSampleBuffer
}

/// A user-initiated, silent-by-nature, visible route movie. This owns only the
/// media surface; it never starts or extends any camera, motion or trip session.
@MainActor
final class TripPiPPlayer: NSObject, ObservableObject,
                           AVPictureInPictureControllerDelegate,
                           AVPictureInPictureSampleBufferPlaybackDelegate {
    enum Phase: String { case idle, ready, starting, active, stopping, failed }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false
    @Published private(set) var isPaused = true
    @Published private(set) var isSuspended = false
    @Published private(set) var lastError: String?
    @Published private(set) var renderSize = CMVideoDimensions(width: 0, height: 0)
    @Published private(set) var framesEnqueued = 0
    private(set) var framesDropped = 0
    var acceptsNewSourceFrames: Bool { !userPaused && phase != .stopping }
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    private weak var surface: TripPiPSurface?
    private var display: AVSampleBufferDisplayLayer?
    private var pip: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var suspensionObservation: NSKeyValueObservation?
    private var pending: TripPiPFrame?
    private var retryFrame: TripPiPFrame?
    private var mayRetryPressure = true
    private var rendering: TripPiPFrame?
    private var displayed: TripPiPFrame?
    private var drainTask: Task<Void, Never>?
    private var startTimeout: Task<Void, Never>?
    private var freshnessTask: Task<Void, Never>?
    private var mediaGeneration = 0
    private var userPaused = false
    private var sourcePaused = false
    private var requestedStart = false
    private var acceptsInitialFrame = true
    private var lastEnqueueTime = -Double.infinity
    private var audioRestore: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    private var previewVisible: Bool {
        guard let surface, surface.window?.windowScene?.activationState == .foregroundActive
        else { return false }
        return !surface.isHidden && surface.alpha > 0 && !surface.bounds.isEmpty
    }

    private var canRender: Bool { previewVisible || (isActive && !isSuspended) || phase == .starting }

    fileprivate func attach(_ view: TripPiPSurface) {
        if surface !== view {
            display?.removeFromSuperlayer()
            surface = view
            acceptsInitialFrame = true
        }
        if let display, display.superlayer !== view.layer { view.layer.addSublayer(display) }
        view.setNeedsLayout()
    }

    fileprivate func detach(_ view: TripPiPSurface) {
        guard surface === view else { return }
        surface = nil
        display?.removeFromSuperlayer()
        // SwiftUI may remove an inline view while real system PiP is active.
        if !isActive && phase != .starting { reset() }
    }

    fileprivate func resize(_ view: TripPiPSurface) {
        guard view === surface, let display else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.frame = view.bounds
        CATransaction.commit()
    }

    /// Coalesce updates to a one-slot mailbox; never render a timer-generated frame.
    func receive(_ frame: TripPiPFrame) {
        guard acceptsNewSourceFrames else { return }
        if phase == .failed { retryFrame = frame; return }
        guard canRender else {
            // A newly-mounted SwiftUI view may receive its first event before
            // layout. Keep only the most recent event; do not render it offscreen.
            if isActive || ((surface != nil || acceptsInitialFrame) && UIApplication.shared.applicationState == .active) { pending = frame }
            return
        }
        if pending == frame { return }
        mayRetryPressure = true
        retryFrame = nil
        if rendering == frame || (rendering == nil && displayed == frame) {
            // Latest input returned to the in-flight/displayed revision.
            pending = nil
            return
        }
        if pending != nil { framesDropped += 1 }
        pending = frame
        kick()
    }

    fileprivate func inlineBecameVisible() { if previewVisible { kick() } }

    /// The caller can freeze sensor-dependent presentation on actual interruption.
    /// A final, visibly labelled interruption frame is still accepted if supplied.
    func setSourcePaused(_ paused: Bool) {
        guard sourcePaused != paused else { return }
        sourcePaused = paused
        updatePlaybackState()
    }

    private func installDisplayIfNeeded() {
        guard display == nil, let surface else { return }
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        display = layer
        surface.layer.addSublayer(layer)
        resize(surface)
        guard Self.isSupported else { return }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.requiresLinearPlayback = true
        controller.delegate = self
        pip = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) {
            [weak self, weak controller] _, _ in
            Task { @MainActor in
                guard let self, let controller, self.pip === controller else { return }
                self.isPossible = controller.isPictureInPicturePossible
                self.beginIfReady()
            }
        }
        suspensionObservation = controller.observe(\.isPictureInPictureSuspended, options: [.initial, .new]) {
            [weak self, weak controller] _, _ in
            Task { @MainActor in
                guard let self, let controller, self.pip === controller else { return }
                self.isSuspended = controller.isPictureInPictureSuspended
                self.updatePlaybackState()
                if !self.isSuspended { self.kick() }
            }
        }
    }

    private func kick() {
        guard drainTask == nil, pending != nil, !userPaused, phase != .stopping,
              canRender else { return }
        installDisplayIfNeeded()
        guard let display else { return }
        let generation = mediaGeneration
        drainTask = Task { @MainActor [weak self, weak display] in
            guard let self, let display else { return }
            // At most eight distinct upstream revisions/second. There is no
            // polling task: a single update can cause at most one rendered frame.
            let delay = self.lastEnqueueTime + 0.125 - CACurrentMediaTime()
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, generation == self.mediaGeneration else { return }
            guard let frame = self.pending, !self.userPaused,
                  self.canRender else {
                self.drainTask = nil; return
            }
            self.pending = nil
            let renderer = display.sampleBufferRenderer
            if renderer.requiresFlushToResumeDecoding { renderer.flush() }
            guard renderer.isReadyForMoreMediaData else {
                self.drainTask = nil; self.retryWhenBusy(frame, generation: generation); return
            }
            self.rendering = frame
            let pts = CMClockGetTime(CMClockGetHostTimeClock())
            let work = Task.detached(priority: .userInitiated) {
                TripPreparedVideoSample(value: try TripPiPRenderer.makeSample(frame, presentation: pts))
            }
            let result = await withTaskCancellationHandler {
                await work.result
            } onCancel: { work.cancel() }
            guard !Task.isCancelled, generation == self.mediaGeneration,
                  self.display === display else { return }
            self.rendering = nil
            self.drainTask = nil
            guard !self.userPaused, self.canRender
            else { return }
            switch result {
            case let .success(sample):
                if renderer.isReadyForMoreMediaData {
                    renderer.enqueue(sample.value)
                    self.displayed = frame
                    self.lastEnqueueTime = CACurrentMediaTime()
                    self.framesEnqueued += 1
                    if self.phase == .idle { self.phase = .ready }
                    self.updatePlaybackState()
                    self.scheduleFreshnessCheck()
                    self.beginIfReady()
                } else { self.retryWhenBusy(frame, generation: generation); return }
            case let .failure(error):
                self.retryFrame = self.pending ?? frame
                self.fail(error.localizedDescription); return
            }
            self.kick()
        }
    }

    /// Retry exactly one *existing* frame under transient decoder pressure.
    /// A newer input replaces it. No preview/player clock manufactures frames.
    private func retryWhenBusy(_ frame: TripPiPFrame, generation: Int) {
        guard mayRetryPressure else { framesDropped += 1; retryFrame = pending ?? frame; pending = nil; return }
        mayRetryPressure = false
        if pending == nil { pending = frame }
        drainTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self, self.mediaGeneration == generation else { return }
            self.drainTask = nil
            self.kick()
        }
    }

    /// Read back system availability; if the playback session briefly changes it,
    /// wait at most three seconds for AVKit, never "retry" in the background.
    func start() {
        guard !isActive, phase != .starting, phase != .stopping else { return }
        guard previewVisible, displayed != nil else {
            lastError = L("系统未允许画中画，请在应用内播放"); return
        }
        guard Self.isSupported, let pip else {
            lastError = L("此设备不支持系统画中画"); return
        }
        lastError = nil
        do { try acquirePlaybackSession() }
        catch { fail(error.localizedDescription); return }
        phase = .starting
        requestedStart = false
        let generation = mediaGeneration
        startTimeout?.cancel()
        startTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.mediaGeneration == generation,
                  self.phase == .starting else { return }
            // Do not dismiss a real system window if delegate delivery happened
            // to lag behind the watchdog.
            if let controller = self.pip, controller.isPictureInPictureActive {
                self.pictureInPictureControllerDidStartPictureInPicture(controller)
            } else {
                self.fail(L("系统未允许画中画，请在应用内播放"))
            }
        }
        isPossible = pip.isPictureInPicturePossible
        beginIfReady()
    }

    private func beginIfReady() {
        guard phase == .starting, !requestedStart, previewVisible, let pip,
              pip.isPictureInPicturePossible else { return }
        requestedStart = true
        pip.startPictureInPicture()
    }

    private func acquirePlaybackSession() throws {
        // Standard AVKit media configuration, only for the user's explicit
        // visible playback. No silent track, audio engine or VoIP session.
        guard audioRestore == nil else { return }
        let audio = AVAudioSession.sharedInstance()
        audioRestore = (audio.category, audio.mode, audio.categoryOptions)
        do {
            try audio.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try audio.setActive(true)
        } catch {
            releasePlaybackSession()
            throw error
        }
    }

    private func releasePlaybackSession() {
        guard let previous = audioRestore else { return }
        audioRestore = nil
        let audio = AVAudioSession.sharedInstance()
        guard audio.category == .playback, audio.mode == .moviePlayback,
              audio.categoryOptions.contains(.mixWithOthers) else { return }
        try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
        try? audio.setCategory(previous.0, mode: previous.1, options: previous.2)
    }

    /// Explicitly retry the inline preview after a prior error; opening it does not start PiP.
    func prepare() {
        let held = retryFrame
        if phase == .failed { reset() }
        acceptsInitialFrame = true
        mayRetryPressure = true
        if let held { retryFrame = nil; receive(held) }
        else { kick() }
    }

    func stop() {
        guard phase != .stopping else { return }
        guard let pip, isActive else { reset(); return }
        phase = .stopping; pip.stopPictureInPicture()
    }

    func reset() {
        // Detach before calling stop: late callbacks from this controller cannot
        // mutate a new visible preview or revive a cancelled start request.
        let old = pip
        let stopping = requestedStart || isActive || old?.isPictureInPictureActive == true
        old?.delegate = nil
        mediaGeneration &+= 1
        possibleObservation?.invalidate(); possibleObservation = nil
        suspensionObservation?.invalidate(); suspensionObservation = nil
        startTimeout?.cancel(); startTimeout = nil
        freshnessTask?.cancel(); freshnessTask = nil
        drainTask?.cancel(); drainTask = nil
        requestedStart = false
        acceptsInitialFrame = false
        pip = nil
        if stopping { old?.stopPictureInPicture() }
        old?.contentSource = nil
        display?.sampleBufferRenderer.flush()
        display?.removeFromSuperlayer(); display = nil
        releasePlaybackSession()
        pending = nil; retryFrame = nil; rendering = nil; displayed = nil; mayRetryPressure = true
        userPaused = false; sourcePaused = false; lastError = nil
        lastEnqueueTime = -.infinity
        framesEnqueued = 0; framesDropped = 0
        isActive = false; isPossible = false; isPaused = true; isSuspended = false; phase = .idle
        renderSize = CMVideoDimensions(width: 0, height: 0)
    }

    private func fail(_ reason: String) {
        // Keep at most one genuine route snapshot for an *explicit* retry, not a
        // timer/callback retry. All decoder buffers and AVKit state are released.
        let held = pending ?? rendering ?? retryFrame ?? displayed
        reset(); retryFrame = held; lastError = reason; phase = .failed
    }

    private func updatePlaybackState() {
        let value = userPaused || sourcePaused || isSuspended || displayed == nil || CACurrentMediaTime() - lastEnqueueTime >= 8
        guard value != isPaused else { return }
        isPaused = value
        if isActive {
            if value { releasePlaybackSession() }
            else if audioRestore == nil {
                // Resume media configuration only for an already-visible, user-
                // initiated system player after fresh real content is available.
                do { try acquirePlaybackSession() }
                catch { fail(error.localizedDescription); return }
            }
        }
        pip?.invalidatePlaybackState()
    }

    private func scheduleFreshnessCheck() {
        guard isActive, freshnessTask == nil else { return }
        freshnessTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // One idle watchdog per session. Never renders or marks a frame fresh.
                let left = 8 - (CACurrentMediaTime() - (self?.lastEnqueueTime ?? -.infinity))
                if left <= 0 { break }
                try? await Task.sleep(for: .seconds(left))
            }
            guard !Task.isCancelled, let self else { return }
            self.freshnessTask = nil; self.updatePlaybackState()
        }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard pip === controller else { return }
        startTimeout?.cancel(); startTimeout = nil
        isActive = controller.isPictureInPictureActive
        guard isActive else { fail(L("系统未允许画中画，请在应用内播放")); return }
        phase = .active; updatePlaybackState(); if isPaused { releasePlaybackSession() }; scheduleFreshnessCheck()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: any Error) {
        guard pip === controller else { return }
        fail(error.localizedDescription)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard pip === controller else { return }
        requestedStart = false; isActive = false
        reset()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping @Sendable (Bool) -> Void) {
        completionHandler(controller === pip && surface?.window != nil)
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        guard controller === pip else { return }
        userPaused = !playing
        if userPaused { retryFrame = pending ?? rendering ?? displayed; pending = nil }
        updatePlaybackState()
        if playing { prepare() }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        controller !== pip || isPaused
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        guard controller === pip else { return }
        renderSize = newRenderSize
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping @Sendable () -> Void) {
        completionHandler() // Nonseekable, live personal visualization.
    }
    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ controller: AVPictureInPictureController) -> Bool { true }
}

@MainActor final class TripPiPSurface: UIView {
    weak var player: TripPiPPlayer?
    override func layoutSubviews() {
        super.layoutSubviews()
        player?.resize(self)
        player?.inlineBecameVisible()
    }
    override func didMoveToWindow() { super.didMoveToWindow(); player?.inlineBecameVisible() }
}

struct TripPiPPreview: UIViewRepresentable {
    let player: TripPiPPlayer
    func makeUIView(context: Context) -> TripPiPSurface {
        let view = TripPiPSurface()
        view.backgroundColor = .black
        view.player = player
        player.attach(view)
        return view
    }
    func updateUIView(_ view: TripPiPSurface, context: Context) {
        if view.player !== player { view.player?.detach(view); view.player = player; player.attach(view) }
    }
    static func dismantleUIView(_ view: TripPiPSurface, coordinator: ()) {
        view.player?.detach(view); view.player = nil
    }
}
