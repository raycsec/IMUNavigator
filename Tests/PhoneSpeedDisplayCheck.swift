import Foundation

@main struct PhoneSpeedDisplayCheck {
    // Independent of the navigation filter, step model, Apple sensors and any
    // real trip. Both signs of a normalized attitude describe the same frame.
    static func shortVelocityChange() {
        let identity=SIMD4<Double>(0,0,0,1)
        var d=PhoneSpeedDisplay()
        func feed(_ start:Int,_ end:Int,_ acceleration:Double,_ calibrated:Bool = true) {
            for i in start...end {
                d.observeDelta(time:Double(i)/100,acceleration:SIMD2(acceleration,0),
                    attitude:i%2==0 ? identity : -identity,gravityNorm:1,gyro:0.1,calibrated:calibrated)
            }
        }
        feed(0,170,1.5,false)
        precondition(d.deltaState == .uncalibrated && d.displayed(at:1.7).speed==nil)
        feed(200,299,1.5)
        precondition(d.displayed(at:2.99).speed==nil)
        feed(300,300,1.5)
        let reading=d.displayed(at:3)
        precondition(reading.source == .delta && abs(reading.speed!-1.5)<1e-8)
        precondition(d.reading(at:3).speed==nil && d.measuredAt(at:3)==3 && d.validUntil(at:3)==4.1)
        feed(300,300,1.5)
        precondition(d.displayed(at:4.101).speed==nil) // no renewal from a replay
        feed(301,400,1.5)
        precondition(abs(d.displayed(at:4).speed!-1.5)<1e-8) // NOT 3 m/s since launch
        d.observeRelative(speed:0.7,measured:3.9,now:4,riding:true)
        precondition(d.displayed(at:4).source == .rideRelative)
        d.observeLocation(speed:14.2,accuracy:0.15,time:4,now:4)
        precondition(d.displayed(at:4).source == .location)
        d.forgetLocation();d.forgetVisual()
        d.observeDelta(time:4.01,acceleration:SIMD2(1.5,0),attitude:SIMD4(0,0,1,0),gravityNorm:1,gyro:0,calibrated:true)
        precondition(d.displayed(at:4.01).speed==nil && d.deltaState == .invalid)
        feed(500,611,0.09) // rest and constant cruise can share the same small bias
        precondition(d.displayed(at:6.11).speed==nil && d.deltaState == .weak)
        feed(620,670,1.5) // gap: no partial window/old speed
        precondition(d.displayed(at:6.7).speed==nil)
        d.forgetLocal();feed(671,700,1.5)
        precondition(d.displayed(at:7).speed==nil)
        d.observeDelta(time:7.01,acceleration:SIMD2(1.5,0),attitude:identity,gravityNorm:0.9,gyro:0,calibrated:true)
        precondition(d.deltaState == .invalid && d.displayed(at:7.01).speed==nil)
        print("PASS bounded handset |Δv| vs absolute speed: moving start, calibration, continuous attitude, low excitation, replay, gap, reset, priority and hard expiry")
    }

    // Same keys the dashboard renders in the speed column and the full-width
    // explanation. A secondary sensor reason must never replace waiting/stale.
    static func dashboardMessages() {
        var display = PhoneSpeedDisplay()
        let wait = display.displayed(at:12)
        let context = PhoneSpeedDisplay.DeltaState.uncalibrated.rawValue
        let denied = wait.missingMessage(locationEnabled:true,locationPermitted:false,sensorDetail:context)
        precondition(denied == .init(state:"待测速",reasons:["未获定位权限",context]))
        precondition(wait.missingMessage(locationEnabled:false,locationPermitted:true,sensorDetail:nil)
                     == .init(state:"待测速",reasons:["定位记录已关闭"]))
        precondition(wait.missingMessage(locationEnabled:true,locationPermitted:true,sensorDetail:"无可靠地速")
                     == .init(state:"待测速",reasons:["无可靠地速"]))

        // A still cabin is valid relative motion evidence, not ground speed.
        display.observeRelative(speed:0,measured:12,now:12,riding:true)
        let cabin = display.displayed(at:12)
        precondition(cabin == .init(speed:0,source:.rideRelative) && display.reading(at:12).speed == nil)
        precondition(cabin.missingMessage(locationEnabled:true,locationPermitted:false,sensorDetail:context) == nil)
        display.observeLocation(speed:14.2,accuracy:0.2,time:12.25,now:12.25)
        let ground = display.displayed(at:12.25)
        precondition(ground == .init(speed:14.2,source:.location))
        precondition(ground.missingMessage(locationEnabled:true,locationPermitted:true,sensorDetail:context) == nil)
        let expired = display.displayed(at:14.25)
        precondition(expired.speed == nil && expired.missingMessage(locationEnabled:true,locationPermitted:true,
                     sensorDetail:context) == .init(state:"等待更新",reasons:["读数已过期",context]))
        print("PASS dashboard status + independent reasons: denied, disabled, unanchored, cabin-relative, trusted ground, exact expiry")
    }

    static func main() {
        dashboardMessages(); shortVelocityChange()
        let wait = PhoneSpeedDisplay.Reading.waiting
        precondition(wait.sourceLabel(locationEnabled:false,locationPermitted:true) == "定位记录已关闭")
        precondition(wait.sourceLabel(locationEnabled:true,locationPermitted:false) == "未获定位权限")
        precondition(wait.sourceLabel(locationEnabled:true,locationPermitted:true) == "无可靠地速")
        precondition(PhoneSpeedDisplay.Reading.stale.sourceLabel(locationEnabled:true,locationPermitted:true) == "读数已过期")
        let visual = PhoneSpeedDisplay.Reading(speed:1.2,source:.visual)
        precondition(visual.sourceLabel(locationEnabled:false,locationPermitted:false) == visual.source.rawValue)
        var display = PhoneSpeedDisplay()
        // Starting a phone recording midway through a car journey has no zero-speed prior.
        display.observeLocal(speed:0,time:10,riding:true,anchoredCoast:false,stopped:true,visual:true,steps:false,model:false)
        precondition(display.reading(at:10) == .waiting)
        // Valid ground speed is independent of map localization and visual heading.
        display.observeLocation(speed:14.2,accuracy:0.2,time:10.1,now:10.2)
        precondition(display.reading(at:10.2) == .init(speed:14.2,source:.location))
        display.observeLocation(speed:0,accuracy:-1,time:10.4,now:10.4)
        display.observeLocation(speed:0,accuracy:0.8,time:10.5,now:10.5)
        display.observeLocation(speed:95,accuracy:0.2,time:10.0,now:10.5)
        display.observeLocation(speed:15,accuracy:0.1,time:12,now:10.5)
        precondition(display.reading(at:10.5).speed == 14.2)
        display.observeLocal(speed:14,time:12.05,riding:true,anchoredCoast:true,stopped:false,visual:false,steps:false,model:false)
        precondition(display.reading(at:12.05).source == .location)
        precondition(display.reading(at:12.15) == .init(speed:14,source:.coast))
        precondition(display.reading(at:13.06) == .stale)
        // Stop is immediate with reliable evidence, never a zero inferred from an old sample.
        display.observeLocation(speed:0.18,accuracy:0.2,time:13.1,now:13.3)
        precondition(display.reading(at:13.3) == .init(speed:0,source:.stationary))
        display.observeLocation(speed:0.18,accuracy:0.2,time:13.1,now:15.2)
        precondition(display.reading(at:15.3) == .stale)
        display.forgetLocation()
        for (kind,source) in [(0,PhoneSpeedDisplay.Source.visual),(1,.steps),(2,.model)] {
            let t = Double(kind)+20
            display.observeLocal(speed:1.2,time:t,riding:false,anchoredCoast:false,stopped:kind==3,
                                 visual:kind==0,steps:kind==1,model:kind==2)
            precondition(display.reading(at:t).source == source)
            precondition(display.reading(at:t).speed == (kind==3 ? 0 : 1.2))
        }
        // Filter ZUPT is an available drift constraint, not ground truth.
        display.observeLocal(speed:0,time:23,riding:false,anchoredCoast:false,stopped:true,
                             visual:false,steps:false,model:false,pedestrian:true)
        precondition(display.reading(at:23).speed==nil)
        display.forgetLocal()
        precondition(display.reading(at:24) == .waiting)
        display.observeLocal(speed:.nan,time:25,riding:false,anchoredCoast:false,stopped:false,visual:true,steps:false,model:false)
        precondition(display.reading(at:25) == .waiting)
        print("PASS phone speed: moving start, honest unknown, independent ground speed, no stale stop, bounded coasting, pedestrian sources")
    }
}
