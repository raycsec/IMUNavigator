import Foundation

@main enum TripRGBDPairsCheck {
    static func main() {
        // Test original clock values, not a newly generated callback/arrival timestamp.
        var p=TripRGBDPairs(began:100)
        precondition(!p.accept(color:99.99,depth:100.01,now:100.02))
        precondition(p.accept(color:100.01,depth:100.012,now:100.02))
        precondition(!p.accept(color:100.04,depth:100.012,now:100.05)) // cached old depth
        precondition(!p.accept(color:100.06,depth:100.11,now:100.115))  // timing mismatch
        precondition(!p.accept(color:100.02,depth:100.02,now:100.28))  // backlogged delivery
        precondition(!p.accept(color:.nan,depth:100.2,now:100.205))
        precondition(!p.accept(color:101.01,depth:101.015,now:101.0)) // cannot be from the future
        precondition(p.accept(color:101.01,depth:101.015,now:101.02))
        // Padding is poison. A tightly-packed assumption would invent values or sample the wrong rows.
        let w=8,h=6,stride=44
        var raw=[UInt8](repeating:255,count:stride*h)
        raw.withUnsafeMutableBytes { b in
            for y in 0..<h {for x in 0..<w {
                b.storeBytes(of:y==0 ? Float.nan : Float(2),toByteOffset:y*stride+4*x,as:Float.self)
            }}
        }
        raw.withUnsafeBytes { b in
            let r=TripRGBDMetrics.read(b,width:w,height:h,rowBytes:stride)!
            precondition(r.0==40 && r.1==2)
            precondition(TripRGBDMetrics.read(b,width:w,height:h,rowBytes:stride-16)==nil)
            precondition(TripRGBDMetrics.read(b,width:w,height:h+1,rowBytes:stride)==nil)
        }
        let black=[Float](repeating:0,count:4)
        black.withUnsafeBytes { raw in
            let r=TripRGBDMetrics.read(raw,width:2,height:2,rowBytes:8)!
            precondition(r.0==0 && r.1==nil)
        }
        let early=TripRGBDStartPermit();precondition(early.enteredBackground() && !early.takeStart())
        early.setPreviewEnabled(true);precondition(!early.permitsPreview)
        let gated=TripRGBDStartPermit();precondition(!gated.permitsPreview)
        gated.setPreviewEnabled(true);precondition(!gated.permitsPreview)
        precondition(gated.takeStart() && gated.permitsPreview)
        gated.setPreviewEnabled(false);precondition(!gated.permitsPreview && gated.valid)
        gated.setPreviewEnabled(true);gated.cancel();gated.setPreviewEnabled(true)
        precondition(!gated.permitsPreview)
        let active=TripRGBDStartPermit();precondition(active.takeStart() && !active.takeStart())
        precondition(!active.enteredBackground() && active.valid);active.cancel();precondition(!active.valid)
        let stopFirst=TripRGBDStartPermit();stopFirst.cancel();precondition(!stopFirst.canConfigure && !stopFirst.takeStart())
        let mailbox=TripRGBDMailbox()
        for i in 0..<10000 {
            let frame=TripRGBDObservation(colorTime:Double(i),depthTime:Double(i),validDepthSamples:1,medianRange:1)
            precondition(mailbox.offer(frame) == (i==0))
        }
        precondition(mailbox.take()?.colorTime==9999 && mailbox.take()==nil)
        print("PASS real RGB/depth pair timestamp, duplicate/drop/future/skew/stale, row stride/holes, single-use launch, cancellation and no background bootstrap")
    }
}
