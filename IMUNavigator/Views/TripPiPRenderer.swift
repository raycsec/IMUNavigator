import Foundation
import CoreMedia
import CoreVideo
import CoreGraphics
import CoreText

nonisolated enum TripPiPRenderer {
    static let width = 640, height = 360
    enum Failure: Error { case empty, pixel, context, format, sample }
    static func makeSample(_ frame:TripPiPFrame,presentation:CMTime,packet:TripInsetPacket?=nil,plate:TripScenePlate?=nil) throws -> CMSampleBuffer {
        guard frame.hasContent,presentation.isNumeric else { throw Failure.empty }
        let actual=packet ?? TripInsetPacket(frame)
        guard !actual.path.isEmpty || !actual.points.isEmpty else {throw Failure.empty}
        // Default main actor isolation is deliberately excluded: this pure
        // renderer only creates an owned immutable video frame.
        let imageWidth=TripPiPPixels.width(for:frame.canvasWidth)
        let imageHeight=TripPiPPixels.height(imageWidth)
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
            // The genuine SceneKit inset plate is preferred. For new geometry
            // delivered while suspended/backgrounded, never submit Metal work:
            // use the same mesh coordinates and camera for a lightweight view.
            let body=CGRect(x:82,y:25,width:476,height:280)
            // Never stretch a stale or thumbnail plate into a high-resolution frame.
            if let plate,plate.width==actual.width,plate.height==actual.height,let image=plate.image {
                ctx.draw(image,in:body)
            } else {
                actual.draw(in:ctx,body:body)
            }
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
