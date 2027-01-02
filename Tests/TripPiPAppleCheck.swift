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
        func read(_ input:TripPiPFrame,_ n:Int,plate:TripScenePlate?=nil) -> Data {
            var frame=input;frame.canvasWidth=640
            let pts=CMTime(value:Int64(n),timescale:2)
            let sample=try! TripPiPRenderer.makeSample(frame,presentation:pts,plate:plate)
            precondition(CMSampleBufferDataIsReady(sample) && CMSampleBufferGetPresentationTimeStamp(sample)==pts)
            let image=CMSampleBufferGetImageBuffer(sample)!
            precondition(CVPixelBufferGetWidth(image)==640 && CVPixelBufferGetHeight(image)==360)
            CVPixelBufferLockBaseAddress(image,.readOnly);defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
            let ptr=CVPixelBufferGetBaseAddress(image)!,row=CVPixelBufferGetBytesPerRow(image)
            var out=Data();out.reserveCapacity(640*360*4)
            for y in 0..<360 {out.append(Data(bytes:ptr.advanced(by:y*row),count:640*4))}
            return out
        }
        func bodyChanged(_ a:Data,_ b:Data)->Int {
            var changes=0
            for y in 58..<300 {for x in 8..<632 {
                let j=(640*y+x)*4
                if a[j] != b[j] || a[j+1] != b[j+1] || a[j+2] != b[j+2] {changes+=1}
            }}
            return changes
        }
        let a=read(first,0), b=read(second,1), c=read(stopped,2)
        let noCloud=read(.init(path:path,cloud:[],caption:first.caption,clock:first.clock),0)
        let gap=read(.init(path:[path[0],.init(p:path[1].p,gap:true)],cloud:cloud,caption:first.caption,clock:first.clock),0)
        precondition(bodyChanged(a,b)>50 && b != c && bodyChanged(b,c)==0)
        // Eliminate false positives from counting the blue grid instead of the point cloud.
        let cloudChanged=bodyChanged(a,noCloud),routeChanged=bodyChanged(a,gap)
        precondition(cloudChanged>60 && routeChanged>40)
        // Verify placement of the supplied native raster and preservation of captions:
        // only the 3D viewport accepts its pixels, never a simulated sensor receipt.
        let red=TripScenePlate(width:476,height:280,stride:476*4,bytes:Data(Array(repeating:[UInt8(0),0,235,255],count:476*280).joined()))
        let stale=TripScenePlate(width:1,height:1,stride:4,bytes:Data([0,0,235,255]))
        precondition(read(first,0,plate:stale)==a)
        let native=read(first,0,plate:red), j=(180*640+320)*4
        precondition(native[j+2]>200 && native[j+1]<30 && native[j]<30)
        precondition(bodyChanged(a,native)>100_000 && native.prefix(8*640*4)==a.prefix(8*640*4))
        var mini=second;mini.canvasWidth=270
        let reduced=try TripPiPRenderer.makeSample(mini,presentation:.zero)
        let compact=CMSampleBufferGetImageBuffer(reduced)!
        precondition(CVPixelBufferGetWidth(compact)==640 && CVPixelBufferGetHeight(compact)==360)
        for request in [641,1000,1599,4096] {
            var resizing=second;resizing.canvasWidth=request
            let media=try TripPiPRenderer.makeSample(resizing,presentation:.zero)
            let pixels=CMSampleBufferGetImageBuffer(media)!, width=TripPiPPixels.width(for:request)
            precondition(CVPixelBufferGetWidth(pixels)==width && CVPixelBufferGetHeight(pixels)==width*9/16)
        }
        // Alternate physical columns inside a genuine 952 × 560 plate. A
        // 476px thumbnail stretched to this 720p viewport cannot reproduce them.
        var stripes=Data(repeating:255,count:952*560*4)
        stripes.withUnsafeMutableBytes { (buf:UnsafeMutableRawBufferPointer) in
            for y in 0..<560 {for x in stride(from:0,to:952,by:2) {
                let i=(y*952+x)*4;buf[i]=0;buf[i+1]=0;buf[i+2]=0
            }}
        }
        let stripePlate=TripScenePlate(width:952,height:560,stride:952*4,bytes:stripes)
        let hd=try TripPiPRenderer.makeSample(first,presentation:.zero,plate:stripePlate)
        let pixels=CMSampleBufferGetImageBuffer(hd)!
        precondition(CVPixelBufferGetWidth(pixels)==1280 && CVPixelBufferGetHeight(pixels)==720)
        CVPixelBufferLockBaseAddress(pixels,.readOnly)
        let middle=CVPixelBufferGetBaseAddress(pixels)!.advanced(by:360*CVPixelBufferGetBytesPerRow(pixels))
        for x in 500..<600 {
            let a=Int(middle.load(fromByteOffset:x*4,as:UInt8.self))
            let b=Int(middle.load(fromByteOffset:(x+1)*4,as:UInt8.self))
            precondition(abs(a-b)>180)
        }
        CVPixelBufferUnlockBaseAddress(pixels,.readOnly)
        do {
            _=try TripPiPRenderer.makeSample(.init(path:[],cloud:[],caption:"",clock:""),presentation:.zero)
            fatalError("empty source yielded media")
        } catch TripPiPRenderer.Failure.empty { }
        print("PASS real sample buffers; exact geometry-only pixel differences for route, cloud, native plate; caption-only changes; empty rejection",routeChanged,cloudChanged)
    }
}
