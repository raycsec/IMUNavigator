import Foundation
import CoreMedia
import CoreVideo
import CryptoKit

@main enum TripPiPAppleCheck {
    static func main() throws {
        let indices=TripPiPFrame.sampledIndices(180_000,limit:1200)
        precondition(indices.count==1200 && Set(indices).count==1200 && indices.first==0 && indices.last==179_999)
        let path=[TripPiPFrame.Point(p:SIMD3(0,0,0),gap:true),.init(p:SIMD3(5,2,1),gap:false)]
        let cloud=(0..<128).map { i in SIMD3(Double(i%16)-5,Double(i/16),2.0) }
        let first=TripPiPFrame(path:path,cloud:cloud,caption:"Current trip",clock:"12:00:01")
        var moved=path;moved.append(.init(p:SIMD3(18,5,9),gap:false))
        let second=TripPiPFrame(path:moved,cloud:cloud,caption:"Current trip",clock:"12:00:03")
        let stopped=TripPiPFrame(path:moved,cloud:cloud,caption:"Point cloud paused",clock:"12:00:03")
        func read(_ frame:TripPiPFrame,_ n:Int)->(SHA256.Digest,Int,Int) {
            let pts=CMTime(value:Int64(n),timescale:2)
            let sample=try! TripPiPRenderer.makeSample(frame,presentation:pts)
            precondition(CMSampleBufferDataIsReady(sample) && CMSampleBufferGetPresentationTimeStamp(sample)==pts)
            let image=CMSampleBufferGetImageBuffer(sample)!
            precondition(CVPixelBufferGetWidth(image)==640 && CVPixelBufferGetHeight(image)==360)
            CVPixelBufferLockBaseAddress(image,.readOnly);defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
            let ptr=CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to:UInt8.self)
            let row=CVPixelBufferGetBytesPerRow(image)
            var countRoute=0,countBlue=0
            for y in 0..<360 {
                for x in 0..<640 {
                    let j=y*row+x*4
                    if (58..<300).contains(y),ptr[j+2]>200 && ptr[j+1]>210 && ptr[j]>220 { countRoute+=1 }
                    if ptr[j]>100 && Int(ptr[j])>Int(ptr[j+2])+50 { countBlue+=1 }
                }
            }
            return (SHA256.hash(data:Data(bytes:ptr,count:row*360)),countRoute,countBlue)
        }
        let a=read(first,0),b=read(second,1),c=read(stopped,2)
        precondition(a.0 != b.0 && b.0 != c.0 && a.1>35 && a.2>64 && b.1>35 && b.2>64)
        var mini=second;mini.canvasWidth=270
        let reduced=try TripPiPRenderer.makeSample(mini,presentation:.zero)
        let compact=CMSampleBufferGetImageBuffer(reduced)!
        precondition(CVPixelBufferGetWidth(compact)==320 && CVPixelBufferGetHeight(compact)==180)
        do {
            _=try TripPiPRenderer.makeSample(.init(path:[],cloud:[],caption:"",clock:""),presentation:.zero)
            fatalError("empty source yielded media")
        } catch TripPiPRenderer.Failure.empty { }
        print("PASS 3 distinct real 640x360 native sample buffers; route + cloud pixels, paused timestamp/status and empty source rejection",a.1,a.2)
    }
}
