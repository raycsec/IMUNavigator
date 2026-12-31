import Foundation
import AVFoundation

@main struct TripMovieAppleCheck {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        var samples = [TripReplayPlan.Sample]()
        for i in 0..<120 {
            let x = Double(i)
            let point = SIMD3<Double>(x,cos(x*0.07)*18.0,x*0.02)
            samples.append(.init(p:point,breakBefore:i==70))
        }
        let plan = TripReplayPlan(samples)!
        let url = dir.appendingPathComponent("test.mp4")
        try await TripMovieWriter.create(plan,at:url)
        let asset = AVURLAsset(url:url)
        let video = try await asset.loadTracks(withMediaType:.video)
        let audio = try await asset.loadTracks(withMediaType:.audio)
        let duration = try await asset.load(.duration).seconds
        precondition(video.count==1 && audio.isEmpty && abs(duration-plan.seconds)<0.1)
        let reader = try AVAssetReader(asset:asset)
        let out = AVAssetReaderTrackOutput(track:video[0],outputSettings:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        reader.add(out); precondition(reader.startReading())
        var n = 0, markerCenters = [Double]()
        while let sample = out.copyNextSampleBuffer() {
            if n == 0 || n == plan.frames-1 {
                guard let image = CMSampleBufferGetImageBuffer(sample) else { fatalError("Missing video pixels") }
                CVPixelBufferLockBaseAddress(image,.readOnly)
                defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
                guard let base = CVPixelBufferGetBaseAddress(image) else { fatalError("No decoded frame") }
                let row = CVPixelBufferGetBytesPerRow(image)
                var xSum = 0, matches = 0
                for y in 0..<CVPixelBufferGetHeight(image) {
                    for x in 0..<CVPixelBufferGetWidth(image) {
                        let p = base.advanced(by:y*row+x*4).assumingMemoryBound(to:UInt8.self)
                        if p[2]>200 && Int(p[2])-Int(p[0])>55 { xSum += x; matches += 1 }
                    }
                }
                precondition(matches>15,"Route progress marker missing")
                markerCenters.append(Double(xSum)/Double(matches))
            }
            n += 1
        }
        precondition(n == plan.frames && reader.status == .completed)
        precondition(markerCenters.count==2 && abs(markerCenters[1]-markerCenters[0]) > 30,"No travel in the encoded movie")
        print("PASS real H.264 MP4 decoded",n,"frames",duration,"seconds; zero audio; route marker advanced",markerCenters)
    }
}
