import Foundation
import UIKit
import CoreMedia
import CoreVideo
import simd
@preconcurrency import AVFoundation

/// Called by a real navigation + PiP handoff. Not a call or a mechanism to acquire
/// camera permission. Starting is denied unless AR has relinquished the camera.
@MainActor final class TripSynchronizedCamera {
    typealias StateHandler = @MainActor (TripRGBDCaptureState) -> Void
    typealias FrameHandler = @MainActor (TripRGBDObservation) -> Void
    private let worker = TripRGBDWorker()
    private var lease:TripRGBDStartPermit?
    private var backgroundObserver:NSObjectProtocol?
    private var stopped:StateHandler?
    private var previewMailbox:TripPreviewMailbox?
    private var delivered=false
    private(set) var lastDiagnostic = ""

    func setPreviewEnabled(_ value:Bool) {
        lease?.setPreviewEnabled(value)
        if !value {_=previewMailbox?.take()}
    }
    func startIfEligible(arKitPaused:Bool,previewRequested:Bool,
                         onPreview:@escaping @MainActor (TripCameraPreviewSample,Double)->Void,onState:@escaping StateHandler,onObservation:@escaping FrameHandler) {
        guard lease == nil else {return}
        guard arKitPaused,UIApplication.shared.applicationState != .background else {
            lastDiagnostic="requires outgoing foreground PiP and released AR camera";onState(.unprepared);return
        }
        guard AVCaptureDevice.authorizationStatus(for:.video) == .authorized else {
            lastDiagnostic="camera permission is not granted";onState(.unauthorized);return
        }
        let permit=TripRGBDStartPermit(), mailbox=TripRGBDMailbox(), previewBox=TripPreviewMailbox()
        lease=permit;previewMailbox=previewBox;stopped=onState;lastDiagnostic=""
        backgroundObserver=NotificationCenter.default.addObserver(forName:UIApplication.didEnterBackgroundNotification,
            object:nil,queue:nil) { [worker] _ in
                if permit.enteredBackground() { worker.abandonPending(permit) }
            }
        onState(.starting)
        // Perform a second actual application-state check *after* the blocking
        // session configuration, not merely when the user first leaves.
        worker.start(permit:permit,previewRequested:previewRequested,preview:{ [weak self] sample,time in
            guard permit.permitsPreview,previewBox.offer(sample,time:time,permit:permit) else {return}
            DispatchQueue.main.async {
                guard let (latest,t)=previewBox.take(),let self,self.lease === permit,permit.permitsPreview,
                      UIApplication.shared.isProtectedDataAvailable,AVCaptureDevice.authorizationStatus(for:.video) == .authorized,
                      (0...0.35).contains(CMClockGetTime(CMClockGetHostTimeClock()).seconds-t) else {return}
                onPreview(latest,t)
            }
        },authorize:{ [weak self] resume in
            Task { @MainActor in
                let ok=self?.lease === permit && UIApplication.shared.applicationState != .background
                if !ok {permit.enteredBackground()}
                resume(ok)
            }
        },event:{ [weak self] state,reason in
            DispatchQueue.main.async {
                guard let self,self.lease === permit else {return}
                self.lastDiagnostic=reason
                switch state {
                case .unsupported,.unauthorized,.unprepared,.interrupted,.cameraInUse,.backgroundUnavailable,.noCompatibleFormat,.failed,.stopped:
                    self.clear()
                default:break
                }
                onState(state)
            }
        },receive:{ [weak self] sample in
            guard mailbox.offer(sample) else {return}
            DispatchQueue.main.async {
                guard let frame=mailbox.take(),let self,self.lease === permit,permit.valid else {return}
                // A callback delivered after suspension is not a new sample.
                let age=CMClockGetTime(CMClockGetHostTimeClock()).seconds-min(frame.colorTime,frame.depthTime)
                guard (0...0.35).contains(age) else {return}
                let first = !self.delivered;self.delivered=true
                if first {self.lastDiagnostic="fresh synchronized RGB-D; camera-local only"}
                onObservation(frame)
                if first,self.lease === permit,permit.valid {onState(.receiving)}
            }
        })
    }
    private func clear() {
        if let backgroundObserver {NotificationCenter.default.removeObserver(backgroundObserver)}
        backgroundObserver=nil;lease?.cancel();lease=nil;_=previewMailbox?.take();previewMailbox=nil;stopped=nil;delivered=false
    }
    /// Once the completion runs, all earlier capture operations have relinquished
    /// their device inputs. Call this even for interrupted/failed handoffs.
    func stop(completion:@escaping @MainActor ()->Void = {}) {
        let old=stopped
        clear();worker.stop { [weak self] in
            DispatchQueue.main.async { if self?.lease == nil {old?(.stopped)};completion() }
        }
    }
    deinit {
        // The explicit stop barrier is required for restoring AR. Cleanup here
        // is a last resort when the entire owning navigation scene is gone.
        lease?.cancel()
        if let backgroundObserver {NotificationCenter.default.removeObserver(backgroundObserver)}
        worker.stop {}
    }
}

/// Read-only storage for a synchronized image sample; never cached in the
/// engine, the geometry renderer, Live Activity, files or diagnostics.
nonisolated struct TripCameraPreviewSample: @unchecked Sendable {
    let value:CMSampleBuffer
    init(_ value:CMSampleBuffer) {self.value=value}
}

/// One latest immutable video sample at the output → main actor boundary.
private nonisolated final class TripPreviewMailbox: @unchecked Sendable {
    private let lock=NSLock()
    private var latest:(TripCameraPreviewSample,Double)?
    func offer(_ value:TripCameraPreviewSample,time:Double,permit:TripRGBDStartPermit)->Bool {
        lock.withLock {
            guard permit.permitsPreview else {return false}
            let schedule=latest==nil;latest=(value,time);return schedule
        }
    }
    func take()->(TripCameraPreviewSample,Double)? {lock.withLock {let result=latest;latest=nil;return result}}
}

private nonisolated final class TripRGBDWorker: @unchecked Sendable {
    typealias Event = @Sendable (TripRGBDCaptureState,String)->Void
    typealias Receive = @Sendable (TripRGBDObservation)->Void
    typealias Authorize = @Sendable (@escaping @Sendable (Bool)->Void)->Void
    private let q=DispatchQueue(label:"com.raysec.navigator.synchronized-camera",qos:.userInitiated)
    private let frames=DispatchQueue(label:"com.raysec.navigator.synchronized-camera.frames",qos:.utility)
    // Capture controls belong only to q; the entrance permit is the cross-queue revocation gate.
    private var owner:TripRGBDStartPermit?
    private var session:AVCaptureSession?, sync:AVCaptureDataOutputSynchronizer?, sink:TripRGBDSink?
    private var observers=[NSObjectProtocol](), observations=[NSKeyValueObservation]()
    private var timeout:DispatchSourceTimer?
    private var lastFrame = -Double.infinity
    private var event:Event?
    private static func now()->Double {CMClockGetTime(CMClockGetHostTimeClock()).seconds}

    func start(permit:TripRGBDStartPermit,previewRequested:Bool,
               preview:@escaping @Sendable (TripCameraPreviewSample,Double)->Void,authorize:@escaping Authorize,event:@escaping Event,receive:@escaping Receive) {
        q.async { [self] in
            guard owner == nil,permit.canConfigure else {
                event(.unprepared,"cancelled or already background before configuration");return
            }
            owner=permit;self.event=event
            let s=AVCaptureSession()
            // No input/device lock or capture activation on ineligible phones.
            guard s.isMultitaskingCameraAccessSupported else {
                finish(.unsupported,"iOS does not grant this capture session multitasking camera access");return
            }
            guard AVCaptureDevice.authorizationStatus(for:.video) == .authorized else {
                finish(.unauthorized,"camera permission missing");return
            }
            guard let device=AVCaptureDevice.default(.builtInLiDARDepthCamera,for:.video,position:.back),
                  let chosen=Self.formats(device) else {
                finish(.noCompatibleFormat,"no rear LiDAR device with a bounded synchronized video/depth format");return
            }
            session=s
            let video=AVCaptureVideoDataOutput(),depth=AVCaptureDepthDataOutput()
            do {try configure(session:s,device:device,choice:chosen,permit:permit,video:video,depth:depth)}
            catch { finish(.failed,error.localizedDescription);return }
            if previewRequested,let connection=video.connection(with:.video) {
                let coordinator=AVCaptureDevice.RotationCoordinator(device:device,previewLayer:nil)
                let angle=coordinator.videoRotationAngleForHorizonLevelCapture
                if connection.isVideoRotationAngleSupported(angle) {connection.videoRotationAngle=angle}
            }
            guard permit.canConfigure,s.isMultitaskingCameraAccessEnabled,Self.matches(device.activeFormat,chosen.video),
                  Self.matches(device.activeDepthDataFormat,chosen.depth),!depth.isFilteringEnabled else {
                finish(.unprepared,"not eligible after camera configuration");return
            }
            let synchronizer=AVCaptureDataOutputSynchronizer(dataOutputs:[depth,video])
            let mailbox=TripRGBDMailbox()
            let receiver=TripRGBDSink(session:s,video:video,depth:depth,lease:permit,start:Self.now(),preview:preview) { [weak self] sample in
                guard mailbox.offer(sample) else {return}
                // Numeric measurement mailbox never holds or forwards an image.
                self?.q.async { [weak self] in
                    guard let f=mailbox.take(),let self,self.owner === permit,permit.valid,self.session?.isRunning == true else {return}
                    guard self.readyForFrames() else {self.finish(.interrupted,"capture authorization, enablement or native session availability changed");return}
                    guard (0...0.35).contains(Self.now()-min(f.colorTime,f.depthTime)) else {return}
                    self.lastFrame=max(f.colorTime,f.depthTime)
                    receive(f)
                }
            }
            sink=receiver;sync=synchronizer;synchronizer.setDelegate(receiver,queue:frames)
            observe(s,permit:permit)
            authorize { [weak self] allowed in
                self?.q.async { [weak self] in
                    guard let self,self.owner === permit else {return}
                    guard allowed,permit.takeStart(),self.readyForFrames() else {
                        self.finish(.unprepared,"handoff no longer eligible; did not start camera");return
                    }
                    s.startRunning()
                    guard permit.valid else {self.finish(.stopped,"start cancelled");return}
                    guard s.isRunning,self.readyForFrames() else {
                        self.finish(.interrupted,"capture session failed to become active");return
                    }
                    self.lastFrame=Self.now();self.event?(.awaitingFrames,"waiting for timestamped calibrated pair")
                    let timer=DispatchSource.makeTimerSource(queue:self.q)
                    timer.schedule(deadline:.now()+2,repeating:.seconds(2),leeway:.milliseconds(300))
                    timer.setEventHandler { [weak self] in
                        guard let self,self.owner === permit else {return}
                        if !self.readyForFrames() {self.finish(.interrupted,"system no longer allows capture")}
                        else if Self.now()-self.lastFrame>4 {self.finish(.interrupted,"no new synchronized pair; camera released")}
                    }
                    self.timeout=timer;timer.activate()
                }
            }
        }
    }

    private struct Choice {
        let video:AVCaptureDevice.Format,depth:AVCaptureDevice.Format, rate:Int32, subtype:OSType
    }
    private static func matches(_ active:AVCaptureDevice.Format?,_ expected:AVCaptureDevice.Format)->Bool {
        guard let active else {return false}
        let a=active.formatDescription,b=expected.formatDescription
        let x=CMVideoFormatDescriptionGetDimensions(a),y=CMVideoFormatDescriptionGetDimensions(b)
        return x.width==y.width && x.height==y.height && CMFormatDescriptionGetMediaSubType(a)==CMFormatDescriptionGetMediaSubType(b)
    }
    private static func formats(_ d:AVCaptureDevice)->Choice? {
        var best:Choice?, score=Int.max
        let native=[kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        func accepts(_ f:AVCaptureDevice.Format,_ hz:Int32)->Bool {
            f.videoSupportedFrameRateRanges.contains { $0.minFrameRate<=Double(hz) && $0.maxFrameRate>=Double(hz) }
        }
        for v in d.formats {
            let desc=v.formatDescription, size=CMVideoFormatDescriptionGetDimensions(desc), kind=CMFormatDescriptionGetMediaSubType(desc)
            guard native.contains(kind),size.width>=320,size.height>=240,size.width<=1920,size.height<=1440 else {continue}
            for z in v.supportedDepthDataFormats {
                let zdesc=z.formatDescription,zd=CMVideoFormatDescriptionGetDimensions(zdesc),zk=CMFormatDescriptionGetMediaSubType(zdesc)
                guard zd.width>=8,zd.height>=6,zd.width<=640,zd.height<=480,
                      zk==kCVPixelFormatType_DepthFloat32 || zk==kCVPixelFormatType_DepthFloat16,
                      let rate=([15,24,30] as [Int32]).first(where:{accepts(v,$0) && accepts(z,$0)}) else {continue}
                let cost=Int(size.width)*Int(size.height)*Int(rate)+Int(zd.width)*Int(zd.height)*Int(rate)+(zk==kCVPixelFormatType_DepthFloat32 ? 0:1)
                if cost<score {score=cost;best=Choice(video:v,depth:z,rate:rate,subtype:kind)}
            }
        }
        return best
    }
    private enum Setup:LocalizedError {
        case changed,input,outputs,format,connections
        var errorDescription:String? {
            switch self {
            case .changed:"capture capability/phase no longer eligible"
            case .input:"capture session rejected LiDAR input"
            case .outputs:"capture session rejected synchronized outputs"
            case .format:"native video/depth output formats did not negotiate"
            case .connections:"native video/depth connections unavailable"
            }
        }
    }
    private func configure(session s:AVCaptureSession,device d:AVCaptureDevice,choice c:Choice,
                           permit:TripRGBDStartPermit,video:AVCaptureVideoDataOutput,depth:AVCaptureDepthDataOutput) throws {
        guard permit.canConfigure,s.isMultitaskingCameraAccessSupported else {throw Setup.changed}
        let input=try AVCaptureDeviceInput(device:d)
        s.beginConfiguration();defer{s.commitConfiguration()}
        guard s.canAddInput(input) else {throw Setup.input};s.addInput(input)
        if s.canSetSessionPreset(.inputPriority) {s.sessionPreset = .inputPriority}
        // The depth format must be taken from this exact candidate video format.
        try d.lockForConfiguration()
        do {
            defer{d.unlockForConfiguration()}
            d.activeFormat=c.video
            d.activeDepthDataFormat=c.depth
            let duration=CMTime(value:1,timescale:c.rate)
            d.activeVideoMinFrameDuration=duration;d.activeVideoMaxFrameDuration=duration
            d.activeDepthDataMinFrameDuration=duration
        }
        video.alwaysDiscardsLateVideoFrames=true;depth.alwaysDiscardsLateDepthData=true;depth.isFilteringEnabled=false
        guard s.canAddOutput(video) else {throw Setup.outputs};s.addOutput(video)
        guard s.canAddOutput(depth) else {throw Setup.outputs};s.addOutput(depth)
        guard video.availableVideoPixelFormatTypes.contains(c.subtype) else {throw Setup.format}
        video.videoSettings=[kCVPixelBufferPixelFormatTypeKey as String:c.subtype]
        guard video.connection(with:.video) != nil,depth.connection(with:.depthData) != nil else {throw Setup.connections}
        guard permit.canConfigure,s.isMultitaskingCameraAccessSupported else {throw Setup.changed}
        s.isMultitaskingCameraAccessEnabled=true
    }
    private func readyForFrames()->Bool {
        guard let s=session,owner?.valid == true else {return false}
        return AVCaptureDevice.authorizationStatus(for:.video) == .authorized &&
               s.isMultitaskingCameraAccessSupported && s.isMultitaskingCameraAccessEnabled && !s.isInterrupted
    }
    private func observe(_ s:AVCaptureSession,permit:TripRGBDStartPermit) {
        @Sendable func lost(_ state:TripRGBDCaptureState,_ reason:String) {
            self.q.async { [weak self] in
                guard let self,self.owner === permit else {return}
                self.finish(state,reason)
            }
        }
        let n=NotificationCenter.default
        observers.append(n.addObserver(forName:AVCaptureSession.wasInterruptedNotification,object:s,queue:nil){ note in
            let raw=(note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            let reason=raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            switch reason {
            case .videoDeviceInUseByAnotherClient: lost(.cameraInUse,"camera in use by another client")
            case .videoDeviceNotAvailableInBackground: lost(.backgroundUnavailable,"camera unavailable in background")
            default: lost(.interrupted,"native interruption \(raw.map(String.init) ?? "unknown")")
            }
        })
        observers.append(n.addObserver(forName:AVCaptureSession.runtimeErrorNotification,object:s,queue:nil){ note in
            let error=note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            lost(.failed,error?.localizedDescription ?? "capture runtime error")
        })
        observers.append(n.addObserver(forName:AVCaptureSession.didStopRunningNotification,object:s,queue:nil){ _ in
            lost(.interrupted,"system stopped capture session")
        })
        observations.append(s.observe(\.isMultitaskingCameraAccessEnabled,options:[.new]){session,_ in
            if !session.isMultitaskingCameraAccessEnabled {lost(.unsupported,"system disabled multitasking camera access")}
        })
        observations.append(s.observe(\.isMultitaskingCameraAccessSupported,options:[.new]){session,_ in
            if !session.isMultitaskingCameraAccessSupported {lost(.unsupported,"system revoked multitasking camera support")}
        })
    }
    func abandonPending(_ permit:TripRGBDStartPermit) {
        q.async { [weak self] in
            guard let self,self.owner === permit else {return}
            self.finish(.unprepared,"entered background before native start; released pending configuration")
        }
    }
    func stop(_ done:@escaping @Sendable ()->Void) {q.async { [self] in release();done() }}
    private func finish(_ state:TripRGBDCaptureState,_ reason:String) {
        let fn=event;owner?.cancel();fn?(state,reason);release()
    }
    private func release() {
        owner?.cancel();owner=nil
        observations.forEach{$0.invalidate()};observations.removeAll()
        observers.forEach{NotificationCenter.default.removeObserver($0)};observers.removeAll()
        timeout?.cancel();timeout=nil
        sync?.setDelegate(nil,queue:nil)
        if let s=session {
            if s.isRunning {s.stopRunning()}
            s.beginConfiguration()
            s.outputs.forEach{s.removeOutput($0)};s.inputs.forEach{s.removeInput($0)}
            s.commitConfiguration()
        }
        session=nil;sync=nil;sink=nil;event=nil;lastFrame = -.infinity
    }
}

/// Delegate state is confined to the one serial output queue. Objects vended by
/// AVFoundation are inspected synchronously. Numeric history never holds a
/// buffer; only opted-in, confirmed PiP may forward the current RGB sample.
private nonisolated final class TripRGBDSink:NSObject,AVCaptureDataOutputSynchronizerDelegate,@unchecked Sendable {
    private let session:AVCaptureSession, video:AVCaptureVideoDataOutput,depth:AVCaptureDepthDataOutput
    private let lease:TripRGBDStartPermit, receive:@Sendable (TripRGBDObservation)->Void
    private let preview:@Sendable (TripCameraPreviewSample,Double)->Void
    private var pairs:TripRGBDPairs
    private var lastInspection = -Double.infinity
    init(session:AVCaptureSession,video:AVCaptureVideoDataOutput,depth:AVCaptureDepthDataOutput,
         lease:TripRGBDStartPermit,start:Double,preview:@escaping @Sendable (TripCameraPreviewSample,Double)->Void,receive:@escaping @Sendable (TripRGBDObservation)->Void) {
        self.session=session;self.video=video;self.depth=depth;self.lease=lease
        pairs=TripRGBDPairs(began:start);self.receive=receive;self.preview=preview
        super.init()
    }
    func dataOutputSynchronizer(_ synchronizer:AVCaptureDataOutputSynchronizer,
                                didOutput data:AVCaptureSynchronizedDataCollection) {
        guard lease.valid,let clock=session.synchronizationClock else {return}
        let host=CMClockGetHostTimeClock(),now=CMClockGetTime(host).seconds
        // Cap full-map format conversion + inspection to 2 Hz; output always discards late buffers.
        guard now-lastInspection>=0.5,
              let vs=data.synchronizedData(for:video) as? AVCaptureSynchronizedSampleBufferData,
              let ds=data.synchronizedData(for:depth) as? AVCaptureSynchronizedDepthData,
              !vs.sampleBufferWasDropped,!ds.depthDataWasDropped,
              CMSampleBufferDataIsReady(vs.sampleBuffer),
              let image=CMSampleBufferGetImageBuffer(vs.sampleBuffer),
              CVPixelBufferGetWidth(image)>0,CVPixelBufferGetHeight(image)>0 else {return}
        let color=clock.convertTime(CMSampleBufferGetPresentationTimeStamp(vs.sampleBuffer),to:host).seconds
        let syncedColor=clock.convertTime(vs.timestamp,to:host).seconds
        let z=clock.convertTime(ds.timestamp,to:host).seconds
        guard syncedColor.isFinite,abs(color-syncedColor)<=0.005,pairs.accept(color:color,depth:z,now:now) else {return}
        lastInspection=now
        let sample=ds.depthData
        guard !sample.isDepthDataFiltered,sample.depthDataAccuracy == .absolute,
              let calibration=sample.cameraCalibrationData else {return}
        let reference=calibration.intrinsicMatrixReferenceDimensions, intrinsics=calibration.intrinsicMatrix
        guard reference.width.isFinite,reference.height.isFinite,reference.width>0,reference.height>0,
              intrinsics.columns.0.x.isFinite,intrinsics.columns.0.x>0,
              intrinsics.columns.1.y.isFinite,intrinsics.columns.1.y>0,
              intrinsics.columns.2.x.isFinite,intrinsics.columns.2.y.isFinite else {return}
        let buffer:CVPixelBuffer
        if sample.depthDataType==kCVPixelFormatType_DepthFloat32 {buffer=sample.depthDataMap}
        else {
            guard sample.availableDepthDataTypes.contains(kCVPixelFormatType_DepthFloat32) else {return}
            buffer=sample.converting(toDepthDataType:kCVPixelFormatType_DepthFloat32).depthDataMap
        }
        guard CVPixelBufferGetPixelFormatType(buffer)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPlaneCount(buffer)==0,CVPixelBufferLockBaseAddress(buffer,.readOnly)==kCVReturnSuccess else {return}
        defer{CVPixelBufferUnlockBaseAddress(buffer,.readOnly)}
        guard let addr=CVPixelBufferGetBaseAddress(buffer),
              let m=TripRGBDMetrics.read(UnsafeRawBufferPointer(start:addr,count:CVPixelBufferGetDataSize(buffer)),
                        width:CVPixelBufferGetWidth(buffer),height:CVPixelBufferGetHeight(buffer),rowBytes:CVPixelBufferGetBytesPerRow(buffer)),
              lease.valid else {return}
        receive(TripRGBDObservation(colorTime:color,depthTime:z,validDepthSamples:m.0,medianRange:m.1))
        // Never pass a camera image to the numeric/diagnostics/archive paths.
        // Reuse immutable pixels and preserve exposure time on the host clock.
        guard lease.permitsPreview,session.isRunning,!session.isInterrupted,
              session.isMultitaskingCameraAccessSupported,session.isMultitaskingCameraAccessEnabled,
              AVCaptureDevice.authorizationStatus(for:.video) == .authorized,
              let desc=CMSampleBufferGetFormatDescription(vs.sampleBuffer) else {return}
        var timing=CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:CMTime(seconds:color,preferredTimescale:1_000_000),decodeTimeStamp:.invalid)
        var copied:CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:image,formatDescription:desc,
                  sampleTiming:&timing,sampleBufferOut:&copied)==noErr,let copied,lease.permitsPreview else {return}
        preview(TripCameraPreviewSample(copied),color)
    }
}
