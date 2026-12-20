import Foundation
import simd

@main struct WorldBindingCheck {
    static let epoch = 1_700_000_000.0

    static func fix(_ t: Double, east: Double, north: Double = 0, lat: Double = 0,
                    lon: Double = 0, accuracy: Double = 1) -> SatelliteFix {
        let phi = lat * .pi/180
        let w = sqrt(1-0.00669437999014*pow(sin(phi),2))
        let longitude = lon+east*w/(6378137*cos(phi))*180 / .pi
        let latitude = lat+north*w*w*w/6335439.327*180 / .pi
        return SatelliteFix(time:epoch+t,latitude:latitude,
                            longitude:(longitude+540).truncatingRemainder(dividingBy:360)-180,
                            accuracy:accuracy)
    }

    static func error(_ reference: GeoReference, _ p: Vector, _ expected: SatelliteFix) -> Double {
        guard let c = reference.coordinate(p) else { return .infinity }
        let lat = (c.latitude-expected.latitude) * .pi/180
        let lon = (c.longitude-expected.longitude) * .pi/180
        return 6378137*hypot(lat,atan2(sin(lon),cos(lon))*cos(expected.latitude * .pi/180))
    }

    static func main() throws {
        verifyTranslationRecovery()
        var stationary = WorldBinding()
        for _ in 0..<12 { stationary.observe(fix(0,east:0),point:.zero,now:epoch) }
        stationary.observe(fix(1,east:0),point:.zero,now:epoch+3)
        stationary.observe(fix(2,east:0,accuracy:20),point:.zero,now:epoch+2)
        for i in [3.0,4.0] { stationary.observe(fix(i,east:0),point:.zero,now:epoch+i) }
        precondition(stationary.reference==nil)
        stationary.observe(fix(5,east:0),point:.zero,now:epoch+5)
        guard let initial = stationary.reference else { fatalError("stationary anchor") }
        precondition(!initial.aligned && initial.accuracy>=1)
        stationary.observe(fix(6,east:50),point:.zero,now:epoch+6)
        precondition(stationary.reference==initial)
        stationary.observe(fix(7,east:0),point:Vector(0,100,0),now:epoch+7)
        precondition(stationary.reference==initial)
        precondition(initial.coordinate(Vector(.nan,0,0))==nil)

        let lon = 179.99995
        var route = WorldBinding()
        for i in 0...8 {
            let t = Double(i)
            let update = fix(t,east:t*6,lon:lon)
            route.observe(update,point:Vector(0,-6*t,2*t),now:update.time)
        }
        guard let ref = route.reference, ref.aligned else { fatalError("90 degree rotation") }
        let p = Vector(10,-50,100)
        let expected = fix(9,east:50,north:10,lon:lon)
        precondition(expected.longitude<0 && error(ref,p,expected)<0.03)
        let encoded = try JSONEncoder().encode(ref)
        let saved = try JSONDecoder().decode(GeoReference.self,from:encoded)
        precondition(ref==saved)
        let shift = Vector(1000,500,2)
        route.restore(saved.translated(by:shift))
        guard let shifted = route.reference else { fatalError("map restore") }
        precondition(error(shifted,p+shift,expected)<0.03)
        for i in 10...120 {
            let bad = fix(Double(i),east:500,lon:lon,accuracy:80)
            route.observe(bad,point:p+shift,now:bad.time)
        }
        precondition(route.reference==shifted)
        for i in 121...125 {
            let reflected = fix(Double(i),east:1000,lon:lon)
            route.observe(reflected,point:p+shift,now:reflected.time)
        }
        precondition(route.reference==shifted)
        for i in 126...129 {
            let reacquired = fix(Double(i),east:53,north:10,lon:lon)
            route.observe(reacquired,point:p+shift,now:reacquired.time)
        }
        guard let recovered = route.reference else { fatalError("tunnel exit") }
        let change = error(recovered,p+shift,expected)
        precondition(change>0.01 && change<=0.51)
        route.restore(nil)
        precondition(route.reference==nil)

        for lat in [-85.0,85.0] {
            var high = WorldBinding()
            for i in 0...8 {
                let t = Double(i)
                let sample = fix(t,east:6*t,lat:lat,lon:-170)
                high.observe(sample,point:Vector(6*t,0,0),now:sample.time)
            }
            guard let polar = high.reference, polar.aligned else { fatalError("high latitude") }
            precondition(error(polar,Vector(42,5,0),fix(9,east:42,north:5,lat:lat,lon:-170))<0.06)
        }
        print("PASS ENU binding · freshness, multipath, yaw, dateline, high latitude, tunnel and translated map")
    }

    static func verifyTranslationRecovery() {
        var binding = WorldBinding()
        func feed(_ t: Int, drift: Double, outlier: Double = 0) {
            let x = 6*Double(t)
            let observation = fix(Double(t),east:x+outlier,lon:179.99995)
            let local = Vector(0,-x+drift,0)
            binding.observe(observation,point:local,now:observation.time)
        }
        for t in 0...8 { feed(t,drift:0) }
        guard let initial = binding.reference, initial.aligned else { fatalError("initial alignment") }
        feed(30,drift:26,outlier:120)
        for t in 31...34 { feed(t,drift:26) }
        precondition(binding.reference==initial)
        var previous = initial
        for t in 35...52 {
            let jump = t==38
            feed(t,drift:26,outlier:jump ? 80 : 0)
            guard let current = binding.reference else { fatalError("lost reference") }
            let p = Vector(0,-6*Double(t)+26,0)
            let expected = fix(Double(t),east:6*Double(t),lon:179.99995)
            let change = error(previous,p,expected)-error(current,p,expected)
            precondition(change>=(-0.01) && change<2.02)
            if jump { precondition(current==previous) }
            precondition(abs(current.sessionYaw-initial.sessionYaw)<0.001)
            previous = current
        }
        precondition(error(previous,Vector(0,-286,0),fix(52,east:312,lon:179.99995))<0.1)
        binding.restore(initial)
        for t in 60...72 {
            let stationary = fix(Double(t),east:90,lon:179.99995)
            binding.observe(stationary,point:.zero,now:stationary.time)
        }
        precondition(binding.reference==initial)
        print("PASS bounded translation recovery after tunnel and isolated multipath rejection")
    }
}
