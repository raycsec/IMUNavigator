import AVKit
import AVFoundation
import Combine
import CoreMedia
import SwiftUI
import UIKit
import SceneKit
import QuartzCore

private struct TripPiPSourceKey: EnvironmentKey {
    static let defaultValue: TripPiPPlayer? = nil
}
extension EnvironmentValues {
    var tripPiPSource: TripPiPPlayer? {
        get { self[TripPiPSourceKey.self] }
        set { self[TripPiPSourceKey.self] = newValue }
    }
}

@MainActor protocol TripPrimaryPresentationOwner:AnyObject {
    func tripMediaWasRemoved()
}

/// One controller per navigation scene; the *actual* full-size camera/orbit
/// output is the inline media. No second foreground player, offscreen player,
/// video-call source, fake call, silent soundtrack or background start loop.
@MainActor final class TripPiPPlayer: NSObject, ObservableObject,
    AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    enum Status: String { case idle, unsupported, needsSource, waitingForSystem, ready, active, fallback, closed, failed }
    @Published private(set) var status: Status = .idle
    @Published private(set) var lastOutcomeReason: String?
    @Published private(set) var renderWidth = TripPiPPixels.initialWidth
    private(set) var acceptsOverview = false
    private var latestOverview: CMSampleBuffer?
    private var previewVisible=false
    private var previewExpiry:Task<Void,Never>?
    private var previewGeneration:UInt64=0
    private var summaryEpoch:UInt64=0, lastShownEpoch:UInt64?
    var requestOverview: (() -> Void)?
    var restoreNavigation: (() -> Void)?
    enum CaptureEvent { case willStart, didStart, ended }
    var captureEvent:((CaptureEvent)->Void)?
    private var captureHandoffOpen=false
    private var suspensionObservation:NSKeyValueObservation?
    private func closeCaptureHandoff() {
        guard captureHandoffOpen else {return}
        captureHandoffOpen=false;clearCameraPreview();captureEvent?(.ended)
    }
    private var lifecycle = TripPiPLifecycle()
    private var enabled = false, navigation = false, background = false
    private var started = false, starting = false, restoring = false, manualPause = false
    private var hasPrimary = false
    private weak var view: UIView?
    private var layer: AVSampleBufferDisplayLayer?
    private var pip: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?
    private var timeout: Task<Void,Never>?
    private var freshness: Task<Void,Never>?
    private var lastFresh = -Double.infinity
    private var priorAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var audioFailed = false
    #if DEBUG
    // Scene-lifetime diagnostics are updated only from real callbacks. Publish
    // rare transitions (not every frame) so an unchanged status cannot leave
    // the accessibility receipt reporting an earlier scene phase.
    let auditSceneID=UUID()
    @Published private(set) var actualStarts=0
    @Published private(set) var actualBackgrounds=0
    @Published private(set) var everPlayedPrimary=false
    @Published private(set) var stagedOriginalInset=false
    #endif
    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    var wantsSource: Bool { Self.supported && lifecycle.wantsInline(enabled:enabled,navigation:navigation) }
    var mayRenderNativeOverview:Bool {
        wantsSource && hasPrimary && !background && !starting && !isShowing && !manualPause && !isSuspended &&
            view?.window?.windowScene?.activationState == .foregroundActive
    }
    var mayPrepareOverview:Bool {wantsSource && !manualPause && !isSuspended && (acceptsOverview || (!background && hasPrimary && view?.window?.windowScene?.activationState == .foregroundActive))}
    var isShowing: Bool { pip?.isPictureInPictureActive == true }
    var isSuspended: Bool { pip?.isPictureInPictureSuspended == true }

    func configure(enabled next:Bool,recording:Bool,navigation nav:Bool) {
        let changed = next != enabled || recording != lifecycle.recording || nav != navigation
        guard changed else { return }
        if next && !enabled { lifecycle.userRearmed() }
        if recording != lifecycle.recording || !next || !nav {latestOverview=nil}
        lifecycle.recordingChanged(recording); enabled=next; navigation=nav
        audioFailed=false
        guard recording && enabled && navigation else { tearDown(); status = .idle; return }
        status = Self.supported ? .needsSource : .unsupported
    }

    private func setStatus(_ value:Status) { if status != value {status=value} }
    /// Install the display layer as the normal canvas, below native controls.
    /// It is not a hidden or 1px playback anchor; if a renderer cannot provide
    /// its complete visible scene it stays on its existing native path instead.
    func presentPrimary(_ sample:CMSampleBuffer, on source:UIView) -> Bool {
        guard wantsSource,!background,!starting,!isShowing,!manualPause,
              source.window?.windowScene?.activationState == .foregroundActive,
              !source.bounds.isEmpty,!source.isHidden,source.alpha>0 else { return false }
        if view !== source {
            tearDown()
            view=source
            let display=AVSampleBufferDisplayLayer()
            display.videoGravity = .resize
            // The live sample timestamps and this timebase use the same host
            // clock; neither generates samples or performs background work.
            var tb:CMTimebase?
            if CMTimebaseCreateWithSourceClock(allocator:kCFAllocatorDefault,sourceClock:CMClockGetHostTimeClock(),timebaseOut:&tb)==noErr,let tb {
                CMTimebaseSetTime(tb,time:CMClockGetTime(CMClockGetHostTimeClock()))
                CMTimebaseSetRate(tb,rate:1)
                display.controlTimebase=tb
            }
            if source is SCNView {source.layer.addSublayer(display)} else {source.layer.insertSublayer(display,at:0)}
            layer=display
            let content=AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:display,playbackDelegate:self)
            let controller=AVPictureInPictureController(contentSource:content)
            controller.delegate=self; controller.requiresLinearPlayback=true
            controller.canStartPictureInPictureAutomaticallyFromInline=false
            pip=controller
            suspensionObservation=controller.observe(\.isPictureInPictureSuspended,options:[.new]) { [weak self,weak controller] _,_ in
                Task { @MainActor in
                    guard let self,let controller,self.pip===controller,controller.isPictureInPictureSuspended else {return}
                    self.closeCaptureHandoff()
                }
            }
            observation=controller.observe(\.isPictureInPicturePossible,options:[.initial,.new]) { [weak self,weak controller] _,_ in
                Task { @MainActor in
                    guard let self, let controller,self.pip === controller else {return}
                    self.eligibilityChanged()
                }
            }
        }
        guard let layer,let pip else {return false}
        layoutPrimary(on:source)
        if layer.sampleBufferRenderer.requiresFlushToResumeDecoding {layer.sampleBufferRenderer.flush()}
        guard layer.sampleBufferRenderer.isReadyForMoreMediaData else {return hasPrimary}
        layer.sampleBufferRenderer.enqueue(sample)
        #if DEBUG
        if !everPlayedPrimary {everPlayedPrimary=true}
        #endif
        let first = !hasPrimary || CACurrentMediaTime()-lastFresh>=8;hasPrimary=true;lastFresh=CACurrentMediaTime()
        if first {pip.invalidatePlaybackState();requestOverview?()}
        updateAutoArming()
        watchFreshness()
        return true
    }
    private func updateAutoArming() {
        guard !background,!starting,!isShowing,wantsSource,hasPrimary,let pip,
              view?.window?.windowScene?.activationState == .foregroundActive else {return}
        guard latestOverview != nil,!manualPause,CACurrentMediaTime()-lastFresh<8 else {
            pip.canStartPictureInPictureAutomaticallyFromInline=false
            releaseAudio();setStatus(.waitingForSystem)
            return
        }
        acquireMediaAudio()
        // AVKit consults actual inline visibility, readiness and the system's
        // automatic-PiP preference. Never infer the value of the system switch.
        pip.canStartPictureInPictureAutomaticallyFromInline = !audioFailed
        eligibilityChanged()
    }
    private func acquireMediaAudio() {
        if priorAudio == nil && !audioFailed {
            let a=AVAudioSession.sharedInstance(), old=(a.category,a.mode,a.categoryOptions)
            do {
                try a.setCategory(.playback,mode:.moviePlayback,options:[.mixWithOthers])
                try a.setActive(true);priorAudio=old
            } catch {
                try? a.setCategory(old.0,mode:old.1,options:old.2)
                audioFailed=true;status = .failed;lastOutcomeReason=error.localizedDescription
            }
        }
    }
    private func watchFreshness() {
        guard freshness == nil else {return}
        freshness=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else {return}
                let left=self.lastFresh+8-CACurrentMediaTime()
                if left<=0 {break}
                try? await Task.sleep(for:.seconds(left))
            }
            guard !Task.isCancelled,let self else {return}
            self.freshness=nil
            self.pip?.invalidatePlaybackState()
            self.releaseAudio()
            if !self.background && !self.starting && !self.isShowing {
                self.pip?.canStartPictureInPictureAutomaticallyFromInline=false
                if self.hasPrimary {self.status = .waitingForSystem}
            }
        }
    }
    private func eligibilityChanged() {
        guard !background,!started,!starting,hasPrimary,!audioFailed,let pip else {return}
        setStatus(pip.canStartPictureInPictureAutomaticallyFromInline && pip.isPictureInPicturePossible ? .ready : .waitingForSystem)
    }
    func layoutPrimary(on source:UIView) {
        guard view===source else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.frame=source.bounds; CATransaction.commit()
    }
    func detached(_ source:UIView) {
        guard view===source else {return}
        // SwiftUI can unmount on entering inactive; do not release an active
        // AVKit handoff just because the old scene leaves its window.
        if starting || isShowing || background || UIApplication.shared.applicationState != .active {return}
        tearDown();status = wantsSource ? .needsSource : .idle
    }
    func reachedBackground() {
        guard !background else {return}
        background=true
        #if DEBUG
        actualBackgrounds += 1
        #endif
        let eligible=wantsSource && hasPrimary && pip?.canStartPictureInPictureAutomaticallyFromInline == true
        lifecycle.leftForeground(eligible:eligible,windowActive:isShowing)
        guard eligible || isShowing || starting else {
            releaseAudio()
            if enabled && lifecycle.recording && navigation {
                lastOutcomeReason=L("未就绪或此界面无可播放的导航视频，已使用常规后台导航")
            }
            return
        }
        acceptsOverview=true;presentStagedOverview();requestOverview?()
        timeout?.cancel()
        timeout=Task { @MainActor [weak self] in
            try? await Task.sleep(for:.seconds(3))
            guard !Task.isCancelled,let self,self.background,!self.isShowing else {return}
            self.lifecycle.declined();self.tearDown();self.status = .fallback;self.lastOutcomeReason=L("系统未开启画中画，已返回常规后台导航")
        }
    }
    func reachedForeground() {
        let wasAway=background
        lifecycle.returned(windowActive:isShowing);background=false;timeout?.cancel();timeout=nil
        guard wasAway else {return}
        if isShowing {
            if !restoring {restoring=true; pip?.stopPictureInPicture()}
        } else if !starting {
            let previous = lifecycle.outcome
            tearDown()
            if previous == .notStarted {status = .fallback;lastOutcomeReason=L("系统未开启画中画，已返回常规后台导航")}
            else if previous == .closed {status = .closed}
            else {status = wantsSource ? .needsSource : .idle}
        }
    }

    /// A single bounded, real outgoing trip image is prepared ahead of the
    /// transition, never shown as a second view and never used as a hidden
    /// inline source. In camera mode this lets the handoff immediately replace
    /// the foreground camera video with the actual stored trip, not raw capture.
    func stageOverview(_ sample:CMSampleBuffer,nativeInset:Bool) {
        #if DEBUG
        if nativeInset && !stagedOriginalInset { stagedOriginalInset=true }
        #endif
        latestOverview=sample;summaryEpoch &+= 1
        if acceptsOverview {presentStagedOverview()} else {updateAutoArming()}
    }
    func clearOverview() {
        latestOverview=nil
        if !starting && !isShowing {pip?.canStartPictureInPictureAutomaticallyFromInline=false;releaseAudio()}
    }
    private func presentStagedOverview() {
        guard let sample=latestOverview,lastShownEpoch != summaryEpoch else {return}
        guard acceptsOverview, !previewVisible, !manualPause, !isSuspended, let layer,
              starting || isShowing || (background && lifecycle.outcome == .waiting) else {return}
        if layer.sampleBufferRenderer.requiresFlushToResumeDecoding {layer.sampleBufferRenderer.flush()}
        guard layer.sampleBufferRenderer.isReadyForMoreMediaData else {return}
        lastFresh=CACurrentMediaTime();lastShownEpoch=summaryEpoch
        layer.videoGravity = .resizeAspect
        layer.sampleBufferRenderer.enqueue(sample)
        acquireMediaAudio();watchFreshness();pip?.invalidatePlaybackState()
    }
    /// Not a new content source: the existing AVKit live player consumes a
    /// genuine local camera buffer only after the actual system window opens.
    func presentCameraPreview(_ sample:TripCameraPreviewSample,exposure:Double) {
        let now=CMClockGetTime(CMClockGetHostTimeClock()).seconds
        guard started,isShowing,!isSuspended,!restoring,!manualPause,captureHandoffOpen,
              lifecycle.recording,enabled,navigation,UIApplication.shared.isProtectedDataAvailable,
              AVCaptureDevice.authorizationStatus(for:.video) == .authorized,
              UserDefaults.standard.bool(forKey:"tripPiPCameraPreview"),
              TripCameraReceipt.fresh(exposure,now:now,limit:0.35),let layer else {return}
        let renderer=layer.sampleBufferRenderer
        if renderer.requiresFlushToResumeDecoding {renderer.flush()}
        guard renderer.isReadyForMoreMediaData else {return}
        layer.videoGravity = .resizeAspect
        renderer.enqueue(sample.value)
        if !previewVisible,let desc=CMSampleBufferGetFormatDescription(sample.value) {
            let size=CMVideoFormatDescriptionGetDimensions(desc)
            Diagnostics.shared.event("pip.camera.preview_enqueued",["width":String(size.width),"height":String(size.height),
                "exposure_age_ms":String(Int((now-exposure)*1000))])
        }
        previewVisible=true;lastFresh=CACurrentMediaTime()
        previewGeneration &+= 1;let token=previewGeneration
        previewExpiry?.cancel()
        previewExpiry=Task { @MainActor [weak self] in
            try? await Task.sleep(for:.seconds(max(0,1-(now-exposure))))
            guard !Task.isCancelled,let self,self.previewGeneration==token else {return}
            self.clearCameraPreview()
        }
    }
    func clearCameraPreview() {
        guard previewVisible else {return}
        previewGeneration &+= 1;previewExpiry?.cancel();previewExpiry=nil
        previewVisible=false;lastShownEpoch=nil
        guard let layer else {return}
        let token=previewGeneration
        layer.sampleBufferRenderer.flush(removingDisplayedImage:true) { [weak self] in
            Task { @MainActor in
                guard let self,self.previewGeneration==token,self.isShowing,!self.isSuspended,!self.restoring else {return}
                // A single safe trip frame replaces revoked camera pixels,
                // even if the user paused the live feed. Do not restart it.
                if self.manualPause,let safe=self.latestOverview,let layer=self.layer {
                    layer.videoGravity = .resizeAspect;layer.sampleBufferRenderer.enqueue(safe)
                } else {self.presentStagedOverview()}
            }
        }
    }
    private func releaseAudio() {
        guard let old=priorAudio else {return}
        priorAudio=nil
        let a=AVAudioSession.sharedInstance()
        guard a.category == .playback,a.mode == .moviePlayback,a.categoryOptions.contains(.mixWithOthers) else {return}
        try? a.setActive(false,options:[.notifyOthersOnDeactivation])
        try? a.setCategory(old.0,mode:old.1,options:old.2)
    }
    func tearDown() {
        clearCameraPreview()
        closeCaptureHandoff();suspensionObservation?.invalidate();suspensionObservation=nil
        timeout?.cancel();timeout=nil
        freshness?.cancel();freshness=nil;lastFresh = -.infinity
        observation?.invalidate();observation=nil
        let old=pip; old?.delegate=nil
        if starting || old?.isPictureInPictureActive == true {old?.stopPictureInPicture()}
        old?.contentSource=nil;pip=nil
        let oldView=view;view=nil
        layer?.sampleBufferRenderer.flush();layer?.removeFromSuperlayer();layer=nil
        (oldView as? TripPrimaryPresentationOwner)?.tripMediaWasRemoved()
        hasPrimary=false;lastShownEpoch=nil;started=false;starting=false;restoring=false;manualPause=false
        if renderWidth != TripPiPPixels.initialWidth {renderWidth=TripPiPPixels.initialWidth}
        acceptsOverview=false;releaseAudio()
    }
    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        guard pip===c else {return}
        if !captureHandoffOpen {captureHandoffOpen=true;captureEvent?(.willStart)}
        starting=true;acceptsOverview=true;presentStagedOverview();requestOverview?()
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        guard pip===c else {return}
        starting=false;started=c.isPictureInPictureActive
        guard started else {lifecycle.declined();tearDown();status = .fallback;return}
        #if DEBUG
        actualStarts += 1
        #endif
        if captureHandoffOpen {captureEvent?(.didStart)}
        lifecycle.didStart();status = .active;lastOutcomeReason=nil;acceptsOverview=true;presentStagedOverview();requestOverview?()
        if !background && UIApplication.shared.applicationState == .active {restoring=true;c.stopPictureInPicture()}
    }
    func pictureInPictureController(_ c: AVPictureInPictureController,failedToStartPictureInPictureWithError error:any Error) {
        guard pip===c else {return}
        lifecycle.declined();tearDown();status = .failed;lastOutcomeReason=error.localizedDescription
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c:AVPictureInPictureController) {
        guard pip===c else {return}
        let wasRestored=restoring;lifecycle.didStop(restored:wasRestored)
        if !wasRestored {lastOutcomeReason=L("画中画已关闭，导航继续")}
        tearDown();status = wasRestored ? .needsSource : .closed
    }
    func pictureInPictureController(_ c:AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:@escaping @Sendable (Bool)->Void) {
        guard pip===c, lifecycle.recording else {completionHandler(false);return}
        restoring=true;restoreNavigation?()
        Task { @MainActor [weak self,weak c] in
            for _ in 0..<12 {
                guard let self,let c,self.pip===c else {completionHandler(false);return}
                if self.navigation,self.view?.window?.windowScene?.activationState == .foregroundActive {
                    completionHandler(true);return
                }
                try? await Task.sleep(for:.milliseconds(75))
            }
            completionHandler(false)
        }
    }
    func pictureInPictureController(_ c: AVPictureInPictureController,setPlaying playing:Bool) {
        guard pip===c else {return};manualPause = !playing
        if !playing {closeCaptureHandoff()}
        c.invalidatePlaybackState();if playing {requestOverview?()}
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ c:AVPictureInPictureController)->CMTimeRange {
        CMTimeRange(start:.zero,duration:.positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ c:AVPictureInPictureController)->Bool {
        c !== pip || manualPause || !hasPrimary || CACurrentMediaTime()-lastFresh>=8
    }
    func pictureInPictureController(_ c:AVPictureInPictureController,didTransitionToRenderSize size:CMVideoDimensions) {
        guard pip===c,size.width>0 else {return}
        // didTransitionToRenderSize is already in physical pixels.
        let w=TripPiPPixels.width(for:Int(size.width))
        if renderWidth != w {renderWidth=w;requestOverview?()}
    }
    func pictureInPictureController(_ c:AVPictureInPictureController,skipByInterval interval:CMTime,
                                    completion completionHandler:@escaping @Sendable ()->Void) {completionHandler()}
    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ c:AVPictureInPictureController)->Bool {true}
}
