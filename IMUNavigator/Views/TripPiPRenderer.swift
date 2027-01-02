import Foundation
import CoreMedia
import CoreVideo
import CoreGraphics
import CoreText

/// Only render values the app has already published for display. No sensor,
/// timer, file, network, or audio access. All coordinates are session-local.
nonisolated struct TripPiPFrame: Equatable, Sendable {
    struct Point: Equatable, Sendable { let p:SIMD3<Double>; let gap:Bool }
    let path:[Point]
    let cloud:[SIMD3<Double>]
    let caption:String
    let clock:String
    var canvasWidth:Int = 640
    var fusionReadout:String = ""
    var hasContent:Bool { !path.isEmpty || !cloud.isEmpty }

    /// Includes both endpoints, bounds work without copying an entire high-density cloud.
    static func sampledIndices(_ count:Int, limit:Int) -> [Int] {
        guard count>0,limit>0 else { return [] }
        let n = min(count,limit)
        if n==1 { return [count-1] }
        return (0..<n).map { $0*(count-1)/(n-1) }
    }
    static func finite(_ p:SIMD3<Double>)->Bool {
        p.x.isFinite && p.y.isFinite && p.z.isFinite && max(abs(p.x),max(abs(p.y),abs(p.z))) < 100_000_000
    }
}

nonisolated enum TripPiPRenderer {
    static let width = 640, height = 360
    enum Failure: Error { case empty, pixel, context, format, sample }
    static func makeSample(_ frame:TripPiPFrame,presentation:CMTime) throws -> CMSampleBuffer {
        guard frame.hasContent,presentation.isNumeric else { throw Failure.empty }
        // Default main actor isolation is deliberately excluded: this pure
        // renderer only creates an owned immutable video frame.
        let imageWidth=frame.canvasWidth<=320 ? 320 : frame.canvasWidth<=480 ? 480 : width
        let imageHeight=imageWidth*9/16
        var buffer:CVPixelBuffer?
        let attrs:[String:Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any],
            kCVPixelBufferCGImageCompatibilityKey as String:true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String:true
        ]
        guard CVPixelBufferCreate(nil,imageWidth,imageHeight,kCVPixelFormatType_32BGRA,attrs as CFDictionary,&buffer)==kCVReturnSuccess,
              let buffer else { throw Failure.pixel }
        guard CVPixelBufferLockBaseAddress(buffer,[])==kCVReturnSuccess else { throw Failure.pixel }
        do {
            defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
            guard let bytes = CVPixelBufferGetBaseAddress(buffer),let ctx = CGContext(data:bytes,width:imageWidth,height:imageHeight,
                bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(buffer),
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw Failure.context }
            ctx.scaleBy(x:CGFloat(imageWidth)/CGFloat(width),y:CGFloat(imageHeight)/CGFloat(height))
            ctx.setFillColor(red:0.035,green:0.055,blue:0.078,alpha:1)
            ctx.fill(CGRect(x:0,y:0,width:width,height:height))
            func project(_ p:SIMD3<Double>) -> SIMD2<Double> { SIMD2((p.x-p.y)*0.70710678,(p.x+p.y)*0.34+p.z*0.87) }
            let route = frame.path.prefix(640).filter { TripPiPFrame.finite($0.p) }
            let cloud = frame.cloud.prefix(1600).filter(TripPiPFrame.finite)
            let dots = cloud.map(project)
            let line = route.map { (project($0.p),$0.gap) }
            guard let seed = line.first?.0 ?? dots.first else { throw Failure.empty }
            var lx = seed.x,hx = seed.x,ly = seed.y,hy = seed.y
            func include(_ xy:SIMD2<Double>) { lx=min(lx,xy.x);hx=max(hx,xy.x);ly=min(ly,xy.y);hy=max(hy,xy.y) }
            for xy in dots { include(xy) };for (xy,_) in line { include(xy) }
            let k = min(606 / max(1,hx-lx),275 / max(1,hy-ly)),cx = (lx+hx)/2,cy = (ly+hy)/2
            func pixel(_ v:SIMD2<Double>)->CGPoint { CGPoint(x:320+(v.x-cx)*k,y:163+(v.y-cy)*k) }
            ctx.saveGState()
            ctx.clip(to:CGRect(x:8,y:12,width:624,height:297))
            // Same local-world anchors as the retired inset: a level grid,
            // retained points, route, start and current position. Never infer an
            // extra scan or new pose just because the video window resized.
            if let first = route.first?.p ?? cloud.first {
                var lo=first,hi=first
                func consider(_ p:SIMD3<Double>) {
                    lo=SIMD3(min(lo.x,p.x),min(lo.y,p.y),min(lo.z,p.z))
                    hi=SIMD3(max(hi.x,p.x),max(hi.y,p.y),max(hi.z,p.z))
                }
                for p in route {consider(p.p)};for p in cloud {consider(p)}
                let mid=(lo+hi)/2, span=max(1,hi.x-lo.x,hi.y-lo.y)*0.55, floor=lo.z
                ctx.setLineWidth(0.7)
                for j in -8...8 {
                    let v=Double(j)/8*span
                    ctx.setStrokeColor(red:0.52,green:0.66,blue:0.77,alpha:j%4==0 ? 0.42 : 0.20)
                    ctx.beginPath()
                    ctx.move(to:pixel(project(SIMD3(mid.x-span,mid.y+v,floor))))
                    ctx.addLine(to:pixel(project(SIMD3(mid.x+span,mid.y+v,floor))))
                    ctx.move(to:pixel(project(SIMD3(mid.x+v,mid.y-span,floor))))
                    ctx.addLine(to:pixel(project(SIMD3(mid.x+v,mid.y+span,floor))))
                    ctx.strokePath()
                }
            }
            ctx.setFillColor(red:0.31,green:0.70,blue:0.82,alpha:0.72)
            for xy in dots { let p = pixel(xy);ctx.fill(CGRect(x:p.x-1,y:p.y-1,width:2,height:2)) }
            // Use the original mini-scene's altitude palette (RouteMesh),
            // not the old manual player's gold line. Respect real segment gaps.
            let heights=route.map { $0.p.z },low=heights.min() ?? 0,high=heights.max() ?? 0
            ctx.setLineWidth(3.5);ctx.setLineJoin(.round);ctx.setLineCap(.round)
            if line.count>1 {
                for i in 1..<line.count where !line[i].1 {
                    let fraction=high-low<0.05 ? 0.33 : max(0,min(1,(heights[i]-low)/(high-low)))
                    ctx.setStrokeColor(red:0.43+0.47*fraction,green:0.61+0.34*fraction,blue:0.73+0.25*fraction,alpha:1)
                    ctx.beginPath();ctx.move(to:pixel(line[i-1].0));ctx.addLine(to:pixel(line[i].0));ctx.strokePath()
                }
            }
            if let first=line.first {
                let p=pixel(first.0)
                ctx.setFillColor(red:0.50,green:0.66,blue:0.75,alpha:1)
                ctx.fillEllipse(in:CGRect(x:p.x-4,y:p.y-4,width:8,height:8))
            }
            if let last=line.last {
                let p=pixel(last.0)
                ctx.setFillColor(red:1,green:1,blue:1,alpha:1)
                ctx.fillEllipse(in:CGRect(x:p.x-5,y:p.y-5,width:10,height:10))
            }
            ctx.restoreGState()
            func label(_ s:String,x:CGFloat,y:CGFloat,size:CGFloat,maxWidth:CGFloat) {
                let font=CTFontCreateUIFontForLanguage(.system,size,nil) ?? CTFontCreateWithName("Helvetica" as CFString,size,nil)
                let a:[NSAttributedString.Key:Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String):font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:0.97,alpha:1)
                ]
                let line=CTLineCreateWithAttributedString(NSAttributedString(string:s,attributes:a))
                let tail=CTLineCreateWithAttributedString(NSAttributedString(string:"…",attributes:a))
                ctx.textMatrix = .identity;ctx.textPosition=CGPoint(x:x,y:y)
                CTLineDraw(CTLineCreateTruncatedLine(line,Double(maxWidth),.end,tail) ?? line,ctx)
            }
            label(frame.caption,x:16,y:327,size:21,maxWidth:455)
            label(frame.clock,x:491,y:327,size:18,maxWidth:140)
            if !frame.fusionReadout.isEmpty { label(frame.fusionReadout,x:16,y:5,size:14,maxWidth:602) }
        }
        var desc:CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:buffer,formatDescriptionOut:&desc)==noErr,let desc else { throw Failure.format }
        var timing=CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:presentation,decodeTimeStamp:.invalid)
        var result:CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:buffer,formatDescription:desc,sampleTiming:&timing,sampleBufferOut:&result)==noErr, let result else { throw Failure.sample }
        if let array=CMSampleBufferGetSampleAttachmentsArray(result,createIfNecessary:true),CFArrayGetCount(array)>0 {
            let dict=unsafeBitCast(CFArrayGetValueAtIndex(array,0),to:CFMutableDictionary.self)
            CFDictionarySetValue(dict,Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return result
    }
}
