@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// A single finite, local, silent-by-nature video track. No audio samples,
/// recorders, GPS, ARSession, networking or background assertion are used.
nonisolated enum TripMovieWriter {
    enum Failure: Error { case encoder,frame,stalled,invalidVideo }
    static func create(_ plan:TripReplayPlan,at url:URL) async throws {
        let writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:TripReplayPlan.width,
            AVVideoHeightKey:TripReplayPlan.height,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:550000,AVVideoMaxKeyFrameIntervalKey:30]
        ])
        input.expectsMediaDataInRealTime = false
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:TripReplayPlan.width,kCVPixelBufferHeightKey as String:TripReplayPlan.height
        ])
        guard writer.canAdd(input) else { throw Failure.encoder }
        writer.add(input)
        var finished = false
        defer {
            if !finished {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at:url)
            }
        }
        guard writer.startWriting() else { throw writer.error ?? Failure.encoder }
        writer.startSession(atSourceTime:.zero)
        guard let pool = adapter.pixelBufferPool else { throw Failure.encoder }
        let outline = CGMutablePath()
        for row in plan.path {
            let p = CGPoint(x:row.xy.x,y:row.xy.y)
            if row.breakBefore { outline.move(to:p) } else { outline.addLine(to:p) }
        }
        let progress = CGMutablePath()
        let space = CGColorSpaceCreateDeviceRGB()
        let timeBudget = ContinuousClock.now.advanced(by:.seconds(60))
        var previous = -1
        for i in 0..<plan.frames {
            try Task.checkCancellation()
            guard ContinuousClock.now < timeBudget else { throw Failure.stalled }
            let deadline = ContinuousClock.now.advanced(by:.seconds(6))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing,ContinuousClock.now < deadline else { throw writer.error ?? Failure.stalled }
                try await Task.sleep(for:.milliseconds(5))
            }
            try autoreleasepool {
                var bucket:CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&bucket)==kCVReturnSuccess,let pixel = bucket,
                      CVPixelBufferLockBaseAddress(pixel,[])==kCVReturnSuccess else { throw Failure.frame }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(pixel,[]) }
                    guard let base = CVPixelBufferGetBaseAddress(pixel),
                          let g = CGContext(data:base,width:TripReplayPlan.width,height:TripReplayPlan.height,
                                            bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(pixel),
                                            space:space,
                                            bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
                    else { throw Failure.frame }
                    let size = CGRect(x:0,y:0,width:TripReplayPlan.width,height:TripReplayPlan.height)
                    g.setFillColor(red:0.055,green:0.075,blue:0.11,alpha:1); g.fill(size)
                    g.setLineCap(.round);g.setLineJoin(.round)
                    g.setStrokeColor(red:0.25,green:0.30,blue:0.36,alpha:1);g.setLineWidth(4)
                    g.addPath(outline);g.strokePath()
                    let end = plan.lastIndex(frame:i)
                    if end>previous {
                        for j in (previous+1)...end {
                            let r = plan.path[j],p = CGPoint(x:r.xy.x,y:r.xy.y)
                            if r.breakBefore { progress.move(to:p) } else { progress.addLine(to:p) }
                        }
                        previous = end
                    }
                    g.setStrokeColor(red:0.58,green:0.82,blue:0.98,alpha:1);g.setLineWidth(4)
                    g.addPath(progress);g.strokePath()
                    let p = plan.path[end].xy
                    g.setFillColor(red:1,green:0.8,blue:0.5,alpha:1)
                    g.fillEllipse(in:CGRect(x:p.x-6,y:p.y-6,width:12,height:12))
                }
                guard adapter.append(pixel,withPresentationTime:CMTime(value:Int64(i),timescale:Int32(TripReplayPlan.fps))) else {
                    throw writer.error ?? Failure.frame
                }
            }
        }
        writer.endSession(atSourceTime:CMTime(value:Int64(plan.frames),timescale:Int32(TripReplayPlan.fps)))
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? Failure.encoder }
        let asset = AVURLAsset(url:url)
        let videos = try await asset.loadTracks(withMediaType:.video)
        let sounds = try await asset.loadTracks(withMediaType:.audio)
        let duration = try await asset.load(.duration).seconds
        guard videos.count == 1,sounds.isEmpty,duration.isFinite,abs(duration-plan.seconds)<0.1 else { throw Failure.invalidVideo }
        let bytes = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard (1...16*1024*1024).contains(bytes) else { throw Failure.invalidVideo }
        finished = true
    }
}
