import XCTest
import UIKit

extension SliderUITests {
    /// A real SceneKit viewport and the production HUD; only the sensor source is
    /// synthetic. Read the applied point-of-view matrix, never gesture counters.
    @MainActor func testOrbitActualCameraMotion() throws {
        let device=XCUIDevice.shared, old=device.orientation
        device.orientation = .portrait
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments=["--preview-route","--preview-orbit-cloud","--stress-ui","--audit-orbit-camera",
                             "-sceneHUD","YES","-MetalForceHudEnabled","YES",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        defer { app.terminate(); device.orientation = old == .unknown ? .portrait : old }
        let surface=app.descendants(matching:.any)["orbit.viewport"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout:18),app.debugDescription)
        try checkOrbitHUD(app,surface:surface,withFPS:true)
        let fit=app.buttons["orbit.fit"], follow=app.buttons["orbit.follow"], mode=app.buttons["orbit.dragMode"]
        let baseline=try camera(surface)
        follow.tap()
        XCTAssertEqual(follow.value as? String,"跟随中")
        let followed=try camera(surface)
        func drag() {
            surface.coordinate(withNormalizedOffset:.init(dx:0.28,dy:0.62))
                .press(forDuration:0.12,thenDragTo:surface.coordinate(withNormalizedOffset:.init(dx:0.71,dy:0.43)))
        }
        drag()
        let panned=try camera(surface)
        XCTAssertEqual(follow.value as? String,"自由视角")
        XCTAssertGreaterThan(shift(followed,panned,from:0),0.03,"The real camera did not translate")
        XCTAssertLessThan(shift(followed,panned,from:3),0.002,"Translation changed aim unexpectedly")
        surface.pinch(withScale:1.7,velocity:1)
        let zoomed=try camera(surface)
        let dz=(0..<3).reduce(0.0) { $0+(zoomed[$1]-panned[$1])*panned[3+$1] }
        XCTAssertLessThan(dz,-0.02,"Camera did not dolly towards the scene")
        surface.rotate(.pi/5,withVelocity:1)
        let twisted=try camera(surface)
        XCTAssertGreaterThan(shift(zoomed,twisted,from:6),0.05,"Two-finger twist did not move the actual camera axes")
        mode.tap(); XCTAssertEqual(mode.value as? String,"单指旋转")
        drag()
        let orbited=try camera(surface)
        XCTAssertGreaterThan(shift(twisted,orbited,from:3),0.06,"Drag-to-orbit did not change the rendered direction")
        fit.tap()
        let restored=try camera(surface)
        for offset in [0,3,6] { XCTAssertLessThan(shift(baseline,restored,from:offset),0.002,"Fit did not restore the full view") }
        let picture=XCTAttachment(screenshot:app.screenshot()); picture.name="Orbit heading + HUD on, actual post-gesture fitted view, Chinese portrait"
        picture.lifetime = .keepAlways;add(picture)
    }

    @MainActor func testOrbitHUDCanCoexistWithHeadingInLandscape() throws {
        let device=XCUIDevice.shared, old=device.orientation
        device.orientation = .landscapeLeft
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        defer { app.terminate();device.orientation = old == .unknown ? .portrait : old }
        for enabled in [false,true] {
            app.terminate()
            app.launchArguments=["--preview-route","--preview-orbit-cloud",
                                 "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                                 "-sceneHUD",enabled ? "YES" : "NO","-MetalForceHudEnabled",enabled ? "YES" : "NO"]
            app.launch()
            let surface=app.descendants(matching:.any)["orbit.viewport"].firstMatch
            XCTAssertTrue(surface.waitForExistence(timeout:15),app.debugDescription)
            try checkOrbitHUD(app,surface:surface,withFPS:enabled)
            let picture=XCTAttachment(screenshot:app.screenshot())
            picture.name="Orbit heading + HUD "+(enabled ? "on" : "off")+", Chinese landscape"
            picture.lifetime = .keepAlways;add(picture)
        }
    }

    @MainActor private func checkOrbitHUD(_ app:XCUIApplication,surface:XCUIElement,withFPS:Bool) throws {
        continueAfterFailure=false
        let heading=app.descendants(matching:.any)["orbit.heading"].firstMatch
        let distance=app.descendants(matching:.any)["orbit.distance"].firstMatch
        let points=app.staticTexts["orbit.count.points"],triangles=app.staticTexts["orbit.count.triangles"]
        let positive=NSPredicate(format:"value MATCHES %@",".*[1-9].*")
        for e in [points,triangles] {
            XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:positive,object:e)],timeout:12),.completed,e.debugDescription)
        }
        XCTAssertTrue(heading.label.contains("航向") && heading.label.contains("°"),heading.debugDescription)
        let bar=app.buttons["orbit.statistics"]
        var bands=[heading,distance,app.buttons["orbit.follow"],app.buttons["orbit.fit"],app.buttons["orbit.dragMode"],points,triangles,bar,surface]
        let fps=app.staticTexts["orbit.count.fps"]
        if withFPS {bands.append(fps)} else {XCTAssertFalse(fps.exists)}
        for (i,e) in bands.enumerated() {
            XCTAssertTrue(e.exists && e.isHittable && !e.frame.isEmpty && app.frame.contains(e.frame),e.debugDescription)
            for other in bands.prefix(i) {
                let overlap=e.frame.intersection(other.frame)
                XCTAssertTrue(overlap.isNull || overlap.width<0.5 || overlap.height<0.5,e.debugDescription+" overlaps "+other.debugDescription)
            }
        }
        XCTAssertGreaterThan(surface.frame.height,55)
        // AX can expose an invisible heading. Sample the *rendered screenshot*
        // of its numeric side, away from the direction icon and other bands.
        // The production readout is white against an opaque, dark card.
        let pixels=try XCTUnwrap(heading.screenshot().image.cgImage)
        let w=128,h=32
        var luma=[UInt8](repeating:0,count:w*h)
        let drawn=luma.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx=CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,
                bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else {return false}
            ctx.interpolationQuality = .high
            ctx.draw(pixels,in:CGRect(x:0,y:0,width:w,height:h))
            return true
        }
        XCTAssertTrue(drawn)
        var light=0,dark=0
        for y in 0..<h {
            for x in (w*3/5)..<w {
                let v=luma[y*w+x]
                if v>155 { light+=1 }
                if v<100 { dark+=1 }
            }
        }
        XCTAssertGreaterThan(light,12,"Heading has AX text but its numeric area has no visible lettering")
        XCTAssertGreaterThan(dark,80,"Heading crop has no dark card behind the reading")
        let shot=XCTAttachment(screenshot:heading.screenshot());shot.name="Orbit heading numeric pixels, HUD "+(withFPS ? "on" : "off")
        shot.lifetime = .keepAlways;add(shot)
    }

    @MainActor private func camera(_ scene:XCUIElement) throws -> [Double] {
        let raw=try XCTUnwrap(scene.value as? String,
                              "No point of view is installed on the active renderer: "+scene.debugDescription)
        let fields=raw.components(separatedBy:";")
        let v=fields.compactMap { Double($0) }
        guard fields.count==9, v.count==9, v.allSatisfy({ $0.isFinite }) else {
            throw NSError(domain:"Orbit camera evidence",code:1,userInfo:[
                NSLocalizedDescriptionKey:"Invalid renderer transform \(raw.debugDescription); "+scene.debugDescription])
        }
        return v
    }
    private func shift(_ a:[Double],_ b:[Double],from i:Int)->Double {
        sqrt((i..<i+3).map { let d=a[$0]-b[$0];return d*d }.reduce(0,+))
    }
}
