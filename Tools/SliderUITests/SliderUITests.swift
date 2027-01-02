import XCTest
import UIKit
import Foundation
import CoreGraphics

final class SliderUITests: XCTestCase {
    /// A control in the app's AX tree need not own the foreground. Only the
    /// known system Motion & Fitness sheet is resolved on this English test
    /// simulator. Don't dismiss app alerts (including motion unavailable).
    @MainActor
    func requireInteractiveForeground(_ app: XCUIApplication) {
        let spring = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        let alert = spring.alerts.firstMatch
        if alert.waitForExistence(timeout:2) {
            let known = spring.alerts.matching(NSPredicate(format:
                "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "IMUNavigator","Motion & Fitness")).firstMatch
            guard known.exists, known.buttons["Allow"].isHittable else {
                XCTFail("Unexpected system interruption: "+spring.debugDescription); return
            }
            known.buttons["Allow"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout:8),spring.debugDescription)
        }
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:8),
                      "Not foreground: app state=\(app.state.rawValue); "+spring.debugDescription)
        XCTAssertFalse(alert.exists,spring.debugDescription)
    }

    @MainActor
    private func departureScreen(_ app: XCUIApplication) -> XCUIElement {
        let start = app.buttons["navigation.depart"]
        XCTAssertTrue(start.waitForExistence(timeout:15),app.debugDescription)
        requireInteractiveForeground(app)
        // coreNavMode establishes a read-only scenario; the moving-calibration
        // setting itself has no launch override and remains writable in the UI.
        XCTAssertEqual(start.label,"Start camera-free recording now",app.debugDescription)
        XCTAssertTrue(start.isHittable,app.debugDescription)
        return start
    }

    /// Only geometry comes from the app. Deliver one physical tap, then the
    /// independent visible-state assertions must prove the intended transition.
    @MainActor func tapNativeTarget(_ control: XCUIElement, in app: XCUIApplication, measuredPoint: Bool = false) {
        func read() -> NativeHitTarget? {
            guard let s = control.value as? String else { return nil }
            return NativeHitTarget(record:s)
        }
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in read() != nil },object:control)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:8),.completed,
                       "The control must own a visible 44pt hit region in the foreground key window")
        guard app.state == .runningForeground, control.exists, let target = read() else {
            XCTFail("Missing foreground measured target: "+control.debugDescription); return
        }
        let ax = control.frame
        let report = XCTAttachment(string:"UIKit window/control="+target.record+"; AX="+control.debugDescription)
        report.name = "Native hit before " + control.label
        report.lifetime = .keepAlways
        add(report)
        if !measuredPoint && abs(ax.midX-target.center.x) < 1 && abs(ax.midY-target.center.y) < 1 && control.isHittable {
            control.tap()
        } else {
            // Use actual window/screen points. Never assume a scale factor,
            // activate a selector, retry the tap, or transform app state.
            let root = app.coordinate(withNormalizedOffset:.zero)
            let base = root.screenPoint
            root.withOffset(CGVector(dx:target.center.x-base.x,dy:target.center.y-base.y)).tap()
        }
    }

    /// Real departure, settings switch and skip button. A simulator without
    /// factory motion sensors must refuse to fabricate a recording. The
    /// portable replay exercises the numerical acquisition path separately.
    @MainActor
    func testCameraFreeStartCalibrationChoices() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments=["--audit-display-hit-target","-coreNavMode","Blind Mode","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch(); defer { app.terminate() }
        _ = departureScreen(app)
        let staticOption = app.buttons["departure.static"]
        XCTAssertTrue(staticOption.exists && staticOption.isHittable,app.debugDescription)
        XCTAssertEqual(staticOption.label,"Calibrate while stationary first")
        tapNativeTarget(staticOption,in:app)
        let skip = app.buttons["calibration.skipStatic"]
        let toggle = app.switches["calibration.online"]
        XCTAssertTrue(skip.waitForExistence(timeout:10),app.debugDescription)
        XCTAssertTrue(toggle.exists && toggle.isHittable)
        XCTAssertEqual(toggle.label,"Calibrate while moving")
        XCTAssertTrue(app.buttons["calibration.static"].exists)
        let initial = toggle.value as? String
        XCTAssertTrue(initial=="0" || initial=="1")
        // Skip must be exercised with calibration off. Restore an initially
        // enabled preference through the real departure switch after this run.
        defer {
            if initial=="1" {
                app.terminate(); app.launch()
                _ = departureScreen(app)
                let on = app.switches["departure.online"]
                XCTAssertTrue(on.exists && on.isHittable,app.debugDescription)
                if on.value as? String == "0" { on.tap() }
                XCTAssertEqual(on.value as? String,"1",app.debugDescription)
            }
        }
        toggle.tap()
        XCTAssertEqual(toggle.value as? String,initial=="0" ? "1" : "0")
        if toggle.value as? String == "1" { toggle.tap() }
        XCTAssertEqual(toggle.value as? String,"0")
        requireInteractiveForeground(app)
        XCTAssertTrue(skip.isHittable,app.debugDescription)
        skip.tap()
        let unavailable=app.staticTexts["Motion data is unavailable on this device. Recording has not started."]
        let status=app.descendants(matching:.any)["calibration.movingStatus"].firstMatch
        if unavailable.waitForExistence(timeout:4) {
            XCTAssertTrue(app.alerts.firstMatch.exists)
            XCTAssertFalse(status.exists)
            return
        }
        XCTAssertTrue(status.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertTrue(status.label.contains("Moving calibration off"),status.label)
    }

    @MainActor
    func testCameraFreeImmediateDeparture() {
        continueAfterFailure = false
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments=["-coreNavMode","Blind Mode","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch(); defer { app.terminate() }
        let start=departureScreen(app)
        start.tap()
        XCTAssertFalse(app.buttons["calibration.skipStatic"].exists)
        let unsupported=app.staticTexts["Motion data is unavailable on this device. Recording has not started."]
        let status=app.descendants(matching:.any)["calibration.movingStatus"].firstMatch
        if unsupported.waitForExistence(timeout:4) {
            XCTAssertTrue(app.alerts.firstMatch.exists)
            XCTAssertFalse(status.exists)
            return
        }
        XCTAssertTrue(status.waitForExistence(timeout:8),
                      "Neither unavailable-motion alert nor moving status after Start: "+app.debugDescription)
    }
    @MainActor
    func testCameraFocusControlWithoutHardware() {
        continueAfterFailure=false
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        // Show the real camera Surface alongside the simulator point-cloud fixture.
        // No camera/session/hardware focus success is simulated.
        app.launchArguments=["--preview-route","--preview-depth","--preview-camera-controls",
                             "-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch(); defer { app.terminate() }
        let control=app.buttons["camera.focusControl"]
        XCTAssertTrue(app.buttons["navigation.readings"].waitForExistence(timeout:15),
                      "Seeded trip did not enter the navigation dashboard: "+app.debugDescription)
        let camera=app.buttons["Camera Fusion"]
        XCTAssertTrue(camera.waitForExistence(timeout:5) && camera.isSelected,"Camera mode is not selected")
        guard control.waitForExistence(timeout:15) else {
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Camera surface without focus control"
            shot.lifetime = .keepAlways;add(shot)
            XCTFail("Focus control missing from selected camera surface: "+app.debugDescription)
            return
        }
        XCTAssertTrue(control.isHittable,"Focus control exists but does not accept input")
        let status=app.staticTexts["Cannot set a focus area right now"]
        let point=control.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).withOffset(CGVector(dx:8,dy:59))
        point.tap(); XCTAssertFalse(status.exists,"Ordinary preview touches must not request focus.")
        control.tap()
        XCTAssertEqual(control.label,"Restore Original Focus Area")
        point.tap(); XCTAssertTrue(status.waitForExistence(timeout:6))
        XCTAssertFalse(app.staticTexts["Autofocus requested here"].exists)
        let proof=XCTAttachment(screenshot:app.screenshot())
        proof.name="Visible camera focus control and unavailable-hardware notice"
        proof.lifetime = .keepAlways;add(proof)
        control.tap(); XCTAssertEqual(control.label,"Choose Camera Focus Point"); XCTAssertFalse(status.exists)
    }

    @MainActor
    private func openInspector(_ app: XCUIApplication) -> XCUIElement {
        let open = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@", "settings.alignment", "空间对齐")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout:20), "Settings did not open")
        open.tap()
        let slider = app.sliders.matching(NSPredicate(format:"identifier == %@ OR label == %@", "alignment.yaw", "附加偏航角")).firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout:10), "Missing yaw slider")
        if !slider.isHittable { app.swipeUp() }
        XCTAssertTrue(slider.isHittable)
        return slider
    }

    @MainActor
    private func fraction(_ slider: XCUIElement) throws -> Double {
        let raw = try XCTUnwrap(slider.value as? String,"Missing accessibility value")
        let text = raw.replacingOccurrences(of:"−",with:"-")
            .replacingOccurrences(of:",",with:".")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        let number = try XCTUnwrap(Double(text.trimmingCharacters(in:CharacterSet(charactersIn:"°% "))),"Unexpected value \(raw)")
        let f = text.hasSuffix("%") ? number/100 : (number+180)/360
        XCTAssertTrue((0...1).contains(f))
        return f
    }

    @MainActor
    private func drag(_ slider: XCUIElement, app:XCUIApplication, from: Double, to: Double) throws -> Double {
        // Apple's adjust(toNormalizedSliderPosition:) is a best-effort convenience.
        // Drag the real thumb with a finger, to a screen position derived from UIKit's
        // min/max thumb centers. Do not guess banner bounds, track insets or RTL.
        let geometry=slider.label.split(separator:"|").map(String.init)
        guard geometry.count==7,geometry.first=="thumb",let lo=Double(geometry[1]),let hi=Double(geometry[2]),
              let start=Double(geometry[3]),let y=Double(geometry[4]),[lo,hi,start,y].allSatisfy({ $0.isFinite }) else {
            let tree=XCTAttachment(string:"Slider geometry: "+slider.label+"\n"+app.debugDescription)
            tree.name="Missing native thumb geometry";tree.lifetime = .keepAlways;add(tree)
            let shot=XCTAttachment(screenshot:app.screenshot());shot.lifetime = .keepAlways;add(shot)
            XCTFail("Native thumb geometry unavailable");return .nan
        }
        XCTAssertGreaterThan(abs(hi-lo),100)
        let end=lo+(hi-lo)*to
        let base=app.coordinate(withNormalizedOffset:.zero), frame=app.frame
        func at(_ x:Double)->XCUICoordinate {
            base.withOffset(CGVector(dx:CGFloat(x)-frame.minX,dy:CGFloat(y)-frame.minY))
        }
        let before="native normalized=\(slider.normalizedSliderPosition), "+slider.debugDescription
        at(start).press(forDuration:0.15,thenDragTo:at(end))
        // A separate, visible angle readout comes from the view's draft / saved
        // angle, NOT the diagnostic thumb rectangles or the finger destination.
        let angle=app.staticTexts["alignment.yaw.readout"]
        let text=angle.label.replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:",",with:".")
        let degrees=Double(text.trimmingCharacters(in:CharacterSet(charactersIn:"° ")))
        let after="native normalized=\(slider.normalizedSliderPosition), "+slider.debugDescription
        let report=XCTAttachment(string:"from=\(from) target=\(to) lo=\(lo) hi=\(hi) start=(\(start),\(y)) end=(\(end),\(y)) display=\(text)\n"+before+"\n"+after+"\n"+app.debugDescription)
        report.name="Yaw finger drag and native state"; report.lifetime = .keepAlways; add(report)
        let shot=XCTAttachment(screenshot:app.screenshot())
        shot.name="Yaw after finger drag";shot.lifetime = .keepAlways;add(shot)
        let value = try fraction(slider)
        let rendered=(try XCTUnwrap(degrees,"Missing visible degree readout: "+text)+180)/360
        XCTAssertEqual(rendered,value,accuracy:0.001,"Visible angle disagrees with native slider")
        XCTAssertEqual(slider.label.split(separator:"|").last,"ended","Physical drag did not end normally")
        XCTAssertEqual(value,to,accuracy:0.10,"Thumb failed to follow the drag")
        XCTAssertGreaterThan(abs(value-from),0.15,"Slider snapped back")
        return value
    }

    // Exercise precisely the real control's target wiring. Synthetic cancellation
    // is a separate check from the two XCUITest finger drags on the user's screen.
    @MainActor
    private func checkNativeCancelAndRetry() {
        var committed=0.0, draft:Double?, commits=0, cancellations=0
        let bridge=TrackingInspectorSlider(value:committed,range:-180...180,step:0.1,digits:1,unit:"°",
                    label:"Yaw",identifier:"yaw.cancellation",began:{},changed:{ draft=$0 },
                    ended:{ committed=$0; commits+=1;draft=nil },cancelled:{ draft=nil;cancellations+=1 })
        let core=bridge.makeCoordinator(), control=bridge.control(coordinator:core)
        control.sendActions(for:.touchDown);control.setValue(-22.7,animated:false);control.sendActions(for:.valueChanged)
        XCTAssertEqual(draft ?? .nan,-22.7,accuracy:0.001)
        XCTAssertEqual(committed,0)
        control.sendActions(for:.touchCancel)
        XCTAssertEqual(commits,0);XCTAssertEqual(cancellations,1);XCTAssertNil(draft)
        XCTAssertEqual(Double(control.value),0,accuracy:0.001)
        control.sendActions(for:.touchDown);control.setValue(108,animated:false);control.sendActions(for:.valueChanged)
        control.sendActions(for:.touchUpInside)
        XCTAssertEqual(commits,1);XCTAssertEqual(committed,108,accuracy:0.001);XCTAssertNil(draft)
        withExtendedLifetime(core) {}
    }

    @MainActor
    func testYawUnderEngineUpdates() throws {
        continueAfterFailure = false
        // Captured iPhone 17 Pro track geometry. The old intermediate native
        // thumb x (186.5) cannot substitute for the finger-up coordinate (110.7).
        let dragMap = try XCTUnwrap(InspectorThumbProjection(minimumX:50.5, maximumX:351.5,
                                                            thumbX:201.5, fingerX:201.5, thumbWidth:37))
        XCTAssertEqual(try XCTUnwrap(dragMap.fraction(at:110.7)), 0.2, accuracy:0.001)
        let reverse = try XCTUnwrap(InspectorThumbProjection(minimumX:351.5, maximumX:50.5,
                                                            thumbX:201.5, fingerX:207.5, thumbWidth:37))
        XCTAssertEqual(try XCTUnwrap(reverse.fraction(at:116.7)), 0.8, accuracy:0.001)
        let trackPress = try XCTUnwrap(InspectorThumbProjection(minimumX:50.5, maximumX:351.5,
                                                                thumbX:201.5, fingerX:115, thumbWidth:37))
        XCTAssertEqual(try XCTUnwrap(trackPress.fraction(at:110.7)), 0.2, accuracy:0.001)
        XCTAssertEqual(reverse.fraction(at:-100), 1)
        XCTAssertEqual(reverse.fraction(at:1000), 0)
        XCTAssertNil(dragMap.fraction(at:.nan))
        XCTAssertNil(InspectorThumbProjection(minimumX:0, maximumX:0, thumbX:0, fingerX:0, thumbWidth:37))
        checkNativeCancelAndRetry()
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-settings","--stress-ui","--audit-yaw-touch"]
        app.launch()
        let slider = openInspector(app)
        let start = try fraction(slider)
        let target = start<0.5 ? 0.80 : 0.20
        let first = try drag(slider,app:app,from:start,to:target)
        let second = try drag(slider,app:app,from:first,to:1-target)
        XCTAssertGreaterThan(abs(first-second),0.40)
        let done = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@", "alignment.done", "完成")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout:5))
        done.tap()
        XCTAssertTrue(slider.waitForNonExistence(timeout:5))
        let reopened = try fraction(openInspector(app))
        XCTAssertEqual(reopened,second,accuracy:0.001,"Dismissal lost the selected value")
        app.terminate()
        app.launchArguments = ["--preview-settings"]
        app.launch()
        let persisted = try fraction(openInspector(app))
        XCTAssertEqual(persisted,second,accuracy:0.001,"App relaunch lost the selected value")
        let screenshot = XCTAttachment(screenshot:app.screenshot())
        screenshot.name = "Yaw after two drags and relaunch"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        print("PASS slider",start,first,second,reopened,persisted)
    }

    @MainActor
    func testPairedAlignmentPresentation() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-settings","--stress-ui","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons.matching(NSPredicate(format:"identifier == %@", "settings.alignment")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout:12),app.debugDescription)
        open.tap()
        // Capture the real graph nodes and visible mode explanation, not just the control's value.
        // An accessibility handle retained across a sensor tick is not proof of what is on screen.
        func plot(_ id:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:"alignment.plot."+id).firstMatch
        }
        func caption(_ expected:String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format:"identifier == %@ AND label == %@",
                "alignment.comparison.modeCaption",expected)).firstMatch
        }
        func evidence(_ name:String) {
            let shot = XCTAttachment(screenshot:app.screenshot())
            shot.name = name; shot.lifetime = .keepAlways; add(shot)
            let tree = XCTAttachment(string:app.debugDescription)
            tree.name = name+" · accessibility tree"; tree.lifetime = .keepAlways; add(tree)
        }
        func require(_ condition:Bool,_ message:String,file:StaticString = #filePath,line:UInt = #line) {
            if !condition { evidence("Failure: "+message) }
            XCTAssertTrue(condition,message,file:file,line:line)
        }
        func checkSeparate() -> CGFloat {
            require(caption("Independent scales").waitForExistence(timeout:5),"Independent scale caption")
            let visual = plot("visual"), inertial = plot("inertial")
            require(visual.waitForExistence(timeout:5) && inertial.waitForExistence(timeout:5),"Two populated plots")
            require(!plot("shared").exists,"Shared plot remained in separate mode")
            let l = visual.frame, r = inertial.frame
            require(l.width>20 && r.width>20 && l.height>20 && r.height>20 && l.maxX<=r.minX+2,
                    "Separate plots must occupy distinct columns")
            return max(l.width,r.width)
        }
        let width = checkSeparate()
        for cycle in 1...2 {
            let shared = app.buttons["alignment.mode.shared"]
            require(shared.isHittable,"Same scale is hittable")
            shared.tap()
            require(caption("Shared origin and scale").waitForExistence(timeout:5),"Shared scale caption")
            let combined = plot("shared")
            require(combined.waitForExistence(timeout:5),"One populated overlay plot")
            require(!plot("visual").exists && !plot("inertial").exists,"Separate plots remained in overlay")
            require(combined.frame.width > width*1.6 && combined.frame.height>20,"Overlay fills both columns")
            if cycle == 1 { evidence("Two traces on one shared scale") }
            let separate = app.buttons["alignment.mode.separate"]
            require(separate.isHittable,"Separate views is hittable")
            separate.tap()
            _ = checkSeparate()
        }
        evidence("Two independent scales after both round trips")
    }

    @MainActor
    func testNoTripCameraReceiptDoesNotInventRGBDepthOrPose() {
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments=["--preview-settings","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch();defer{app.terminate()}
        let privacy=app.buttons["settings.privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout:12),app.debugDescription);privacy.tap()
        let id="privacy.camera.rgbd"
        let receipt=app.staticTexts.matching(identifier:id).firstMatch
        for _ in 0..<6 where !receipt.exists {app.swipeUp()}
        XCTAssertTrue(receipt.waitForExistence(timeout:5),app.debugDescription)
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1,
                       "A decorative icon must not be another capture receipt")
        XCTAssertEqual(receipt.label,"Not recording",receipt.debugDescription)
        XCTAssertFalse(app.buttons["trip.overview.close"].exists)
    }

    @MainActor
    func testSingleAutomaticPiPSettingAndNoForegroundMini() {
        continueAfterFailure=false
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        // A -tripAutoSystemPiP override would reside in NSArgumentDomain
        // ahead of the app's writable defaults for this entire process.
        app.launchArguments=["--preview-settings","--audit-system-pip","--audit-pip-switch-touch",
                             "-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch();defer{app.terminate()}
        func openDisplay() {
            let display=app.buttons["Display & Live Activities"]
            XCTAssertTrue(display.waitForExistence(timeout:15),app.debugDescription);display.tap()
        }
        openDisplay()
        // Resolve fresh elements against the current process after every launch.
        var switches: XCUIElementQuery { app.switches.matching(identifier:"settings.tripAutoPiP") }
        var control: XCUIElement { switches.firstMatch }
        var note: XCUIElement { app.staticTexts["settings.tripAutoPiP.note"] }
        func waitForValue(_ desired:String,file:StaticString = #filePath,line:UInt = #line) {
            let e=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@",desired),object:control)
            XCTAssertEqual(XCTWaiter.wait(for:[e],timeout:6),.completed,
                           "Expected native switch value "+desired+": "+app.debugDescription,file:file,line:line)
        }
        typealias Measurement = (point: CGPoint, count: Int, pid: Int, raw: String)
        func measurement() -> Measurement? {
            guard let raw = note.value as? String else { return nil }
            let fields = Self.piPReceipt(raw)
            guard let x = Double(fields["hitX"] ?? ""), x.isFinite,
                  let y = Double(fields["hitY"] ?? ""), y.isFinite,
                  let events = Int(fields["valueChanges"] ?? ""), events >= 0,
                  let pid = Int(fields["pid"] ?? ""), pid > 0 else { return nil }
            return (CGPoint(x:CGFloat(x),y:CGFloat(y)), events, pid, raw)
        }
        func measuredTap(to desired: String, file: StaticString = #filePath, line: UInt = #line) {
            guard app.state == .runningForeground, control.isHittable else {
                XCTFail("Switch does not own an interactive screen: "+app.debugDescription,file:file,line:line); return
            }
            let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in measurement() != nil },object:note)
            guard XCTWaiter.wait(for:[ready],timeout:6) == .completed, let before = measurement() else {
                XCTFail("Switch center did not hit this UISwitch in the active key window: "+note.debugDescription,
                        file:file,line:line); return
            }
            XCTAssertEqual(control.value as? String,desired == "1" ? "0" : "1",file:file,line:line)
            let face = control.frame
            let evidence = XCTAttachment(string:"Switch before tap to "+desired+"; AX=\(face); "+before.raw)
            evidence.name="Physical PiP switch target"; evidence.lifetime = .keepAlways; add(evidence)
            let root = app.coordinate(withNormalizedOffset:.zero), origin = root.screenPoint
            // Even if the cached AX ancestors are empty or the framework
            // chooses another activation point, deliver exactly one real tap.
            root.withOffset(CGVector(dx:before.point.x-origin.x,dy:before.point.y-origin.y)).tap()
            waitForValue(desired,file:file,line:line)
            let changed = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
                guard let after = measurement() else { return false }
                return after.pid == before.pid && after.count == before.count + 1
            },object:note)
            XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:6),.completed,
                           "Expected exactly one native valueChanged. Before: "+before.raw+"; after: "+(note.value as? String ?? "none"),
                           file:file,line:line)
        }
        // Establish the starting position through the same public control,
        // not a launch argument, a debug reset, or a write to simulator files.
        XCTAssertTrue(control.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertEqual(switches.count,1);XCTAssertTrue(control.isHittable)
        XCTAssertEqual(control.label,"Automatic PiP in Background")
        XCTAssertEqual(control.descendants(matching:.switch).count,0,
                       "The identified target must be the switch itself, not a row around another switch")
        let old=control.value as? String;XCTAssertTrue(old=="0" || old=="1")
        if old=="0" {measuredTap(to:"1")}
        waitForValue("1")
        let cameraOptIn=app.switches["settings.tripPiPCameraPreview"]
        XCTAssertTrue(cameraOptIn.waitForExistence(timeout:6),"The camera preview needs its own explicit choice.")
        measuredTap(to:"0")
        XCTAssertFalse(cameraOptIn.exists,"Disabling PiP must not leave an active camera-preview control.")
        XCTAssertTrue(note.label.contains("off"),note.label)
        XCTAssertFalse(app.buttons["trip.pip.open"].exists)
        XCTAssertFalse(app.buttons["trip.overview.close"].exists)
        XCTAssertFalse(app.switches["settings.tripOverview"].exists)
        // A separate real process must still show the setting (and copy) off.
        app.terminate();XCTAssertEqual(app.state,.notRunning);app.launch();openDisplay()
        XCTAssertTrue(control.waitForExistence(timeout:8));waitForValue("0")
        XCTAssertTrue(note.label.contains("off"),note.label)
        let restored=XCTAttachment(screenshot:app.screenshot())
        restored.name="Native PiP switch and off explanation after relaunch"
        restored.lifetime = .keepAlways;add(restored)
        measuredTap(to:"1")
        XCTAssertFalse(note.label.contains("off"),note.label)
        // Prove that enabling, not only disabling, survives process death.
        app.terminate();XCTAssertEqual(app.state,.notRunning);app.launch();openDisplay()
        XCTAssertTrue(control.waitForExistence(timeout:8));waitForValue("1")
        XCTAssertFalse(note.label.contains("off"),note.label)
        if old=="0" {measuredTap(to:"0")}
    }

    @MainActor
    func testAutomaticPiPHomeAndRestoreNoForegroundMini() {
        continueAfterFailure=false
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments=["--preview-route","--preview-resume-cloud","--audit-system-pip",
                             "-tripAutoSystemPiP","YES","-enableBackgroundRecording","YES",
                             "-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch();defer{app.terminate()}
        XCTAssertTrue(app.buttons["orbit.statistics"].waitForExistence(timeout:20),app.debugDescription)
        XCTAssertFalse(app.buttons["trip.overview.close"].exists);XCTAssertFalse(app.buttons["trip.pip.close"].exists)
        let nav=app.buttons["navigation.controls"]
        XCTAssertTrue(nav.waitForExistence(timeout:8))
        let spring=XCUIApplication(bundleIdentifier:"com.apple.springboard")
        // A system privacy prompt can own the foreground while the route
        // underneath is already in the AX tree. A Home press there doesn't
        // establish an app background transition. Touch only this known
        // Motion & Fitness prompt when present; fail on other interruptions.
        let alert=spring.alerts.firstMatch
        if alert.waitForExistence(timeout:3) {
            let motion=spring.alerts.matching(NSPredicate(format:
                "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "IMUNavigator","Motion & Fitness")).firstMatch
            XCTAssertTrue(motion.exists,spring.debugDescription)
            let allow=motion.buttons["Allow"]
            XCTAssertTrue(allow.exists && allow.isHittable,motion.debugDescription);allow.tap()
            let gone=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:alert)
            XCTAssertEqual(XCTWaiter.wait(for:[gone],timeout:8),.completed,spring.debugDescription)
        }
        XCTAssertEqual(app.state,.runningForeground)
        XCTAssertFalse(alert.exists,spring.debugDescription)
        let first=nav.value as? String ?? ""
        let before=Self.piPReceipt(first)
        XCTAssertEqual(before["backgrounds"],"0",first)
        XCTAssertTrue(before["supported"]=="true" || before["supported"]=="false",first)
        guard let scene=before["scene"],UUID(uuidString:scene) != nil else {
            XCTFail("No observed scene identity: "+first);return
        }
        if first.contains("supported=true") {
            let ready=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS %@", "originalInset=true"),object:nav)
            XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:18),.completed,
                "A real frame must be rendered by the original inset graph before leaving: "+(nav.value as? String ?? ""))
        }
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for:.runningBackground,timeout:10) || app.state == .runningBackgroundSuspended,
                      "Home did not background the application: "+spring.debugDescription)
        app.activate()
        XCTAssertTrue(app.buttons["orbit.statistics"].waitForExistence(timeout:15))
        XCTAssertFalse(app.buttons["trip.overview.close"].exists);XCTAssertFalse(app.buttons["trip.pip.close"].exists)
        app.tabBars.buttons.element(boundBy:2).tap()
        let display=app.buttons["Display & Live Activities"];XCTAssertTrue(display.waitForExistence(timeout:10));display.tap()
        let note=app.staticTexts["settings.tripAutoPiP.note"];XCTAssertTrue(note.waitForExistence(timeout:8))
        let receipt=note.value as? String ?? ""
        let after=Self.piPReceipt(receipt)
        XCTAssertEqual(after["scene"],scene,receipt) // A cold relaunch cannot pass.
        XCTAssertEqual(after["supported"],before["supported"],receipt)
        XCTAssertEqual(after["backgrounds"],"1",receipt)
        if after["supported"]=="false" {
            XCTAssertEqual(after["nativeStarts"],"0",receipt)
        } else {
            XCTAssertEqual(after["primary"],"true","Expected real full-size video on supported device: "+receipt)
        }
        let a=XCTAttachment(string:receipt);a.name="System PiP actual device/foreground/home receipt";a.lifetime = .keepAlways;add(a)
    }

    /// Parse complete fields: e.g. backgrounds=10 is not backgrounds=1.
    private static func piPReceipt(_ text:String)->[String:String] {
        var result=[String:String]()
        for field in text.components(separatedBy:"; ") {
            let pair=field.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            guard pair.count==2, result[String(pair[0])]==nil else {return [:]}
            result[String(pair[0])]=String(pair[1])
        }
        return result
    }

    @MainActor
    func testFiniteHistoryMovieAtSystemPlayerEntry() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-archive","--preview-route","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }
        let manage = app.buttons["history.manage"]
        XCTAssertTrue(manage.waitForExistence(timeout:15),app.debugDescription); manage.tap()
        let movie = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@", "history.movie.open","Trip Replay")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout:5),app.debugDescription); movie.tap()
        let play = app.buttons["history.movie.play"]
        XCTAssertTrue(play.waitForExistence(timeout:35),app.debugDescription)
        XCTAssertTrue(app.staticTexts["history.movie.duration"].exists)
        XCTAssertTrue(app.buttons["history.movie.export"].exists)
        play.tap()
        let stop = app.buttons["End playback"]
        XCTAssertTrue(stop.waitForExistence(timeout:5),app.debugDescription)
        // Natural end, not an automatic loop; the same verified file remains exportable.
        XCTAssertTrue(play.waitForExistence(timeout:25),app.debugDescription)
        XCTAssertFalse(stop.exists)
        app.buttons["history.movie.close"].tap()
        XCTAssertTrue(manage.waitForExistence(timeout:5))
    }

    @MainActor
    func testHistoryAlignment() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-archive","--preview-route","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }
        let action = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@",
                                                        "history.retrace","Align Manually & Retrace")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout:20),app.debugDescription)
        action.tap()
        let dialog = app.alerts.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout:10),app.debugDescription)
        XCTAssertTrue(dialog.buttons["Aligned, Start"].exists,dialog.debugDescription)
        dialog.buttons["Cancel"].tap()
        XCTAssertTrue(dialog.waitForNonExistence(timeout:8))
        XCTAssertTrue(action.exists)
        print("PASS history retrace requires explicit alignment without a matching map")
        app.terminate()
        app.launchArguments += ["--linked-history"]
        app.launch()
        let auto = app.buttons.matching(NSPredicate(format:"label CONTAINS %@","Locate & Retrace")).firstMatch
        XCTAssertTrue(auto.waitForExistence(timeout:15),app.debugDescription)
        auto.tap()
        XCTAssertTrue(dialog.waitForExistence(timeout:10))
        XCTAssertFalse(dialog.buttons["Aligned, Start"].exists)
        print("PASS linked history selects automatic SLAM and fails closed without AR hardware")
        app.terminate()
        app.launchArguments += ["--linked-waypoint"]
        app.launch()
        let waypoint = app.buttons["history.retrace.waypoint"]
        XCTAssertTrue(waypoint.waitForExistence(timeout:15),app.debugDescription)
        waypoint.tap()
        XCTAssertTrue(dialog.waitForExistence(timeout:10),app.debugDescription)
        XCTAssertFalse(dialog.buttons["Aligned, Start"].exists)
        print("PASS saved waypoint entry fails closed without real AR matching")
    }

    @MainActor
    func testHistoryDestinationNoFixAndPerMapRemoval() {
        continueAfterFailure=false
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments=["--preview-archive","--preview-route","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }
        let pick=app.buttons["history.goal.pick"]
        XCTAssertTrue(pick.waitForExistence(timeout:20),app.debugDescription)
        pick.tap()
        app.buttons["history.goal.next"].tap()
        let keep=app.buttons["history.goal.set"]
        XCTAssertTrue(NSPredicate(format:"enabled == true").evaluate(with:keep) ||
            XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:keep)],timeout:5) == .completed)
        keep.tap()
        XCTAssertTrue(pick.waitForExistence(timeout:8)); XCTAssertTrue(pick.label.contains("#2"),pick.label)
        app.buttons["history.retrace"].tap()
        let dialog=app.alerts.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout:6),app.debugDescription)
        XCTAssertTrue(dialog.staticTexts["No location match. Guidance to this destination cannot start."].exists)
        XCTAssertFalse(dialog.buttons["Aligned, Start"].exists)
        app.terminate()
        app.launchArguments += ["--linked-history","--linked-waypoint","--linked-pair"]
        app.launch()
        XCTAssertTrue(app.buttons["history.retrace.waypoints"].waitForExistence(timeout:18),app.debugDescription)
        app.buttons["history.manage"].tap()
        app.buttons["Remove waypoint 2"].tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.buttons["history.retrace.waypoint"].waitForExistence(timeout:8),app.debugDescription)
        XCTAssertTrue(app.buttons["history.retrace"].exists)
        let evidence=XCTAttachment(screenshot:app.screenshot())
        evidence.name="Personal record · endpoint and first waypoint retained"; evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    func testMemoryAndStatistics() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        let lang = ["-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launchArguments = ["--audit-memory-touch"] + lang
        app.launch()
        defer { app.terminate() }
        let scan = app.sliders["settings.slamMemory"]
        let cloud = app.sliders["settings.cloudMemory"]
        func reveal(_ control: XCUIElement) {
            for _ in 0..<4 {
                if control.exists && control.isHittable && app.frame.contains(control.frame) { break }
                app.swipeUp()
            }
            XCTAssertTrue(control.exists && control.isHittable && app.frame.contains(control.frame),app.debugDescription)
        }
        func openMemory() {
            requireInteractiveForeground(app)
            let settings = app.tabBars.buttons.element(boundBy:2)
            XCTAssertTrue(settings.waitForExistence(timeout:15),app.debugDescription); settings.tap()
            XCTAssertTrue(app.buttons["settings.privacy"].waitForExistence(timeout:12),app.debugDescription)
            let link = app.buttons["Display & Live Activities"]
            reveal(link); link.tap()
            XCTAssertTrue(app.navigationBars["Display & Live Activities"].waitForExistence(timeout:10),app.debugDescription)
            reveal(scan)
            XCTAssertTrue(scan.waitForExistence(timeout:18),app.debugDescription)
            XCTAssertTrue(cloud.waitForExistence(timeout:5),app.debugDescription)
        }
        // Keep real writable defaults across launch. A previous run can leave
        // *either* setting anywhere on the 10...120 s track. Pick a target far
        // from both starting values so an unchanged value cannot pass.
        func seconds(_ value: String) throws -> Double {
            XCTAssertTrue(value.hasSuffix(" s"),value)
            let n = try XCTUnwrap(Double(value.dropLast(2)),value)
            XCTAssertTrue((10...120).contains(n),value)
            return n
        }
        func adjust(_ control: XCUIElement, avoiding a: String, _ b: String) throws -> String {
            reveal(control)
            let old = try XCTUnwrap(control.value as? String)
            let x = try seconds(a), y = try seconds(b)
            let targets: [Double] = [0.12,0.50,0.88]
            func separation(_ t: Double) -> Double { min(abs(10+110*t-x),abs(10+110*t-y)) }
            let target = try XCTUnwrap(targets.max { separation($0) < separation($1) })
            // One physical drag, from the rendered thumb to the selected part of its
            // travel. The debug label reports geometry/events only; it never sets a value.
            let beforeGeometry = control.label
            let g = beforeGeometry.split(separator:"|").map(String.init)
            guard g.count == 7, g[0] == "thumb", let lo = Double(g[1]), let hi = Double(g[2]),
                  let start = Double(g[3]), let thumbY = Double(g[4]),
                  [lo,hi,start,thumbY].allSatisfy({ $0.isFinite }), abs(hi-lo) > 100 else {
                XCTFail("Missing usable native thumb geometry for \(control.identifier): \(beforeGeometry)")
                return old
            }
            let base = app.coordinate(withNormalizedOffset:.zero), frame = app.frame
            func point(_ x: Double) -> XCUICoordinate {
                base.withOffset(CGVector(dx:CGFloat(x)-frame.minX,dy:CGFloat(thumbY)-frame.minY))
            }
            let end = lo + target * (hi-lo)
            point(start).press(forDuration:0.15,thenDragTo:point(end))
            let afterGeometry = control.label
            let receipt = XCTAttachment(string:"\(control.identifier) start=\(old) target=\(target) endX=\(end)\nbefore=\(beforeGeometry)\nafter=\(afterGeometry)\nvalue=\(String(describing:control.value))")
            receipt.name = "Memory slider finger drag: "+control.identifier
            receipt.lifetime = .keepAlways; add(receipt)
            XCTAssertEqual(afterGeometry.split(separator:"|").last,"ended","Physical memory adjustment did not end normally")
            let changed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value != %@",old),object:control)
            XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:5),.completed,
                           "No change after user adjustment from "+old+": "+app.debugDescription)
            let result = try XCTUnwrap(control.value as? String)
            XCTAssertEqual(try seconds(result),10+110*target,accuracy:15,"Slider did not reach the selected region")
            let readout = app.staticTexts[control.identifier+".readout"]
            XCTAssertEqual(readout.label,result,"Visible duration disagrees with the slider")
            return result
        }
        openMemory()
        let initialScan = try XCTUnwrap(scan.value as? String)
        let before = try XCTUnwrap(cloud.value as? String)
        let a = try adjust(scan,avoiding:initialScan,before)
        XCTAssertNotEqual(a,initialScan)
        XCTAssertNotEqual(a,before)
        XCTAssertEqual(cloud.value as? String,before)
        let b = try adjust(cloud,avoiding:a,before)
        XCTAssertNotEqual(a,b)
        XCTAssertNotEqual(b,before)
        XCTAssertEqual(scan.value as? String,a)
        app.terminate()
        XCTAssertEqual(app.state,.notRunning)
        app.launch()
        openMemory()
        XCTAssertTrue(scan.waitForExistence(timeout:15))
        XCTAssertEqual(scan.value as? String,a)
        XCTAssertEqual(cloud.value as? String,b)
        print("PASS independent memory slider persistence",a,b)
        app.terminate()
        app.launchArguments = ["--preview-route","--preview-hud"]+lang
        app.launch()
        let bar = app.buttons["orbit.statistics"]
        XCTAssertTrue(bar.waitForExistence(timeout:15),app.debugDescription)
        XCTAssertTrue(bar.isHittable)
        XCTAssertTrue(app.frame.contains(bar.frame))
        XCTAssertGreaterThanOrEqual(bar.frame.height,34)
        let orbit = app.descendants(matching:.any).matching(identifier:"orbit.viewport").firstMatch
        let follow = app.buttons["orbit.follow"], fit = app.buttons["orbit.fit"]
        XCTAssertTrue(orbit.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertTrue(follow.isHittable && fit.isHittable,app.debugDescription)
        follow.tap()
        let on = NSPredicate(format:"value == %@", "Following")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:on,object:follow)],timeout:4),.completed)
        let start = orbit.coordinate(withNormalizedOffset:.init(dx:0.42,dy:0.60))
        let end = orbit.coordinate(withNormalizedOffset:.init(dx:0.69,dy:0.52))
        start.press(forDuration:0.12,thenDragTo:end)
        let off = NSPredicate(format:"value == %@", "Free View")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:off,object:follow)],timeout:4),.completed)
        follow.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:on,object:follow)],timeout:4),.completed)
        fit.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:off,object:follow)],timeout:4),.completed)
        print("PASS orbit pan exits follow, recenter restores, full view fits")
        bar.tap()
        XCTAssertTrue(app.staticTexts["Render Rate"].waitForExistence(timeout:8),app.debugDescription)
        print("PASS orbit statistics visible and expandable while retracing")
    }

    /// No tile download, external location or private journey is required for these
    /// assertions. The app decodes an actual test archive and builds the same Map.
    @MainActor
    func testGeographicOverlayAndFocus() {
        continueAfterFailure=false
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        defer { app.terminate() }
        func element(_ id:String)->XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        func open(_ fixture:String, archive:Bool) {
            app.launchArguments=["--preview-route","--map-fixture-"+fixture,"-recordGNSS","YES",
                                 "-AppleLanguages","(en)","-AppleLocale","en_US"]
            if archive { app.launchArguments.append("--preview-archive") }
            app.launch()
            let tab=app.buttons[archive ? "Map" : "Map View"].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout:18),app.debugDescription)
            tab.tap()
            XCTAssertTrue(element("map.legend.system").waitForExistence(timeout:8),app.debugDescription)
        }
        open("dual",archive:true)
        XCTAssertTrue((element("map.legend.system").value as? String)?.contains("±2.0 m")==true,app.debugDescription)
        XCTAssertTrue((element("map.legend.fused").value as? String)?.contains("Fit 4.0 m")==true,app.debugDescription)
        let focus=element("map.focus")
        focus.tap(); app.buttons["Center last fused estimate"].firstMatch.tap()
        XCTAssertEqual(focus.value as? String,"Center last fused estimate")
        focus.tap(); app.buttons["Center last location fix"].firstMatch.tap()
        XCTAssertEqual(focus.value as? String,"Center last location fix")
        focus.tap(); app.buttons["Fit Track"].firstMatch.tap()
        XCTAssertEqual(focus.value as? String,"Fit Track")
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Trip map · both recorded layers";shot.lifetime = .keepAlways;add(shot)
        app.terminate()
        open("system",archive:false) // completed trip dashboard; not a fake live sensor session
        XCTAssertTrue((element("map.legend.fused").value as? String)?.contains("No georeferenced estimate")==true)
        XCTAssertTrue((element("map.legend.system").value as? String)?.contains("±2.0 m")==true)
        app.terminate()
        open("fused",archive:true)
        XCTAssertTrue((element("map.legend.system").value as? String)?.contains("No usable fix")==true)
        XCTAssertTrue((element("map.legend.fused").value as? String)?.contains("Fit 4.0 m")==true)
        app.terminate()
        open("empty",archive:true)
        XCTAssertTrue(app.staticTexts["Waiting for a valid track"].exists,app.debugDescription)
        XCTAssertFalse(focus.exists)
    }

    @MainActor
    func testPersonalReturnReadouts() {
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-return","--preview-route","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }
        let direct = app.staticTexts["navigation.directDistance"]
        let along = app.staticTexts["navigation.remaining"]
        XCTAssertTrue(direct.waitForExistence(timeout:12),app.debugDescription)
        XCTAssertTrue(along.exists,app.debugDescription)
        XCTAssertTrue(direct.label.contains("28.2 m"),direct.label)
        XCTAssertFalse(along.label == direct.label)
    }

    @MainActor
    func testModeSwitchPreservesRetrace() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-return","--preview-route","--test-controls","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }

        func button(_ id: String, _ label: String) -> XCUIElement {
            let query = NSPredicate(format:"identifier == %@ OR label == %@",id,label)
            let target = app.buttons.matching(query).firstMatch
            XCTAssertTrue(target.waitForExistence(timeout:12),"Missing \(id)\n\(app.debugDescription)")
            return target
        }

        func checked(_ id: String, _ label: String, selected: Bool) {
            let state = id+(selected ? ".selected" : ".option")
            let match = button(state,label)
            XCTAssertTrue(match.identifier == state || match.isSelected == selected,
                          "Expected \(state)\n\(app.debugDescription)")
        }

        let remaining = app.staticTexts.matching(NSPredicate(format:"identifier == %@ OR label ENDSWITH %@ OR label BEGINSWITH %@","navigation.remaining"," m left","剩余 ")).firstMatch
        let controls = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@","navigation.controls","Navigation Settings")).firstMatch
        if !controls.waitForExistence(timeout:6) {
            app.activate()
            app.tabBars.buttons.element(boundBy:1).tap()
            app.tabBars.buttons.element(boundBy:0).tap()
        }
        let leg = remaining.waitForExistence(timeout:3) ? remaining.label : nil
        if controls.waitForExistence(timeout:3) {
            controls.tap()
        } else {
            app.coordinate(withNormalizedOffset:CGVector(dx:0.18,dy:0.104)).tap()
        }
        let background = app.descendants(matching:.any).matching(
            NSPredicate(format:"identifier == %@ OR label == %@","navigation.background","Background Recording")).firstMatch
        XCTAssertTrue(background.waitForExistence(timeout:10),"Missing background recording control\n\(app.debugDescription)")
        button("navigation.inertial.option","No Camera").tap()
        checked("navigation.inertial","No Camera",selected:true)
        checked("navigation.fusion","Visual Fusion",selected:false)
        button("navigation.fusion.option","Visual Fusion").tap()
        checked("navigation.fusion","Visual Fusion",selected:true)
        checked("navigation.inertial","No Camera",selected:false)
        let done = button("navigation.done","Done")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout:8),"Controls remained open")
        if let leg {
            XCTAssertTrue(remaining.waitForExistence(timeout:10))
            XCTAssertEqual(remaining.label,leg,"Return leg changed during source switch")
        }

        let screenshot = XCTAttachment(screenshot:app.screenshot())
        screenshot.name = "Retracing after switching to inertial and back to fusion"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        print("PASS navigation mode buttons · inertial → fusion")
    }
    @MainActor
    func testPhonePassengerSpeedStates() {
        continueAfterFailure = false
        let identifier = "com.raysec.IMUNavigator"
        let locale = ["-AppleLanguages","(en)","-AppleLocale","en_US","-recordGNSS","YES"]
        func launch(_ arguments:[String]) -> XCUIApplication {
            let app = XCUIApplication(bundleIdentifier:identifier)
            app.launchArguments = arguments + locale
            app.launch()
            return app
        }
        func close(_ app: XCUIApplication) {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:10))
        }
        let baseline = XCUIApplication(bundleIdentifier:identifier)
        baseline.resetAuthorizationStatus(for:.location)
        defer {
            let final = XCUIApplication(bundleIdentifier:identifier)
            final.terminate()
            final.resetAuthorizationStatus(for:.location)
        }
        // The production delegate is privacy-gated. Establish the actual system
        // permission, never fake authorization or feed a side-channel into the UI.
        let unapproved = launch(["--preview-phone-speed-moving"])
        let blocked = unapproved.buttons["navigation.readings"]
        XCTAssertTrue(blocked.waitForExistence(timeout:20),unapproved.debugDescription)
        let q = NSPredicate(format:"label CONTAINS %@ AND label CONTAINS %@", "Awaiting speed","Location access not granted")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:q,object:blocked)],timeout:8),.completed,
                       "Permission-gated speed card: "+blocked.label)
        XCTAssertFalse(blocked.label.contains("14.2"),"A fixture must not override the real location permission")
        XCTAssertFalse(blocked.label.contains("Stationary"),"Missing permission is not evidence of a stop")
        close(unapproved)
        let settings = launch(["--preview-settings"])
        let privacy = settings.buttons["settings.privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout:12),settings.debugDescription)
        privacy.tap()
        let request = settings.buttons["privacy.location.request"]
        XCTAssertTrue(request.waitForExistence(timeout:8),settings.debugDescription)
        request.tap()
        let spring = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        let allow = spring.buttons.matching(NSPredicate(format:"label IN %@",
            ["Allow While Using App","While Using the App","使用 App 时允许"])).firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout:10),spring.debugDescription)
        allow.tap()
        let granted = settings.descendants(matching:.any).matching(NSPredicate(
            format:"identifier == %@ AND label == %@","privacy.location.status","While using the app")).firstMatch
        XCTAssertTrue(granted.waitForExistence(timeout:8),"System permission not established: "+settings.debugDescription)
        close(settings)
        // Scope assertions to the actual dashboard control. Values in the diagnostics
        // view, Apple log output, or an artificial test label cannot satisfy this gate.
        let cases = [("moving",["14.2","Location"]),("stop",["0.0","Stationary"]),
                     ("wait",["Awaiting speed","No reliable ground speed"]),("stale",["Awaiting update","Reading expired"])]
        for (fixture, tokens) in cases {
            let app = launch(["--preview-phone-speed-"+fixture])
            let header = app.buttons["navigation.readings"]
            XCTAssertTrue(header.waitForExistence(timeout:20),"Dashboard unavailable: "+app.debugDescription)
            let matches = NSPredicate { _,_ in
                let child = app.descendants(matching:.any).matching(identifier:"navigation.currentSpeed").firstMatch
                let label = header.label+" "+(child.exists ? child.label : "")
                return tokens.allSatisfy(label.contains)
            }
            let presented = XCTNSPredicateExpectation(predicate:matches,object:header)
            XCTAssertEqual(XCTWaiter.wait(for:[presented],timeout:12),.completed,
                           "Incorrect speed presentation for "+fixture+": "+header.label)
            let screen = XCTAttachment(screenshot:app.screenshot())
            screen.name = "Passenger speed • "+fixture; screen.lifetime = .keepAlways; add(screen)
            close(app)
        }
        // Stop the actual navigation session. A synthetic path provides a known
        // final stored sample (1.4 m/s), independent of the live 14.2 m/s fixture.
        let app = launch(["--preview-route","--preview-return","--preview-phone-speed-moving"])
        let stop = app.buttons["Stop"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout:12))
        stop.tap()
        let card = app.buttons["navigation.readings"]
        let archived = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            let child = app.descendants(matching:.any).matching(identifier:"navigation.finalSpeed").firstMatch
            let label = card.label+" "+(child.exists ? child.label : "")
            return label.contains("Final recorded speed") && label.contains("1.4")
        },object:card)
        XCTAssertEqual(XCTWaiter.wait(for:[archived],timeout:8),.completed,
                       "Ending recording must not present a fabricated stationary observation")
        app.terminate()
    }

    @MainActor
    func testRealLocationPrivacyDecisionAndReturn() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        let spring = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        app.launchArguments = ["--preview-settings","-AppleLanguages","(en)","-AppleLocale","en_US"]
        defer { app.terminate(); app.resetAuthorizationStatus(for:.location) }
        func status(_ value:String) -> XCUIElement {
            app.descendants(matching:.any).matching(NSPredicate(format:"identifier == %@ AND label == %@",
                "privacy.location.status",value)).firstMatch
        }
        for allow in [false,true] {
            app.terminate(); app.resetAuthorizationStatus(for:.location); app.launch()
            let link = app.buttons["settings.privacy"]
            XCTAssertTrue(link.waitForExistence(timeout:15),app.debugDescription); link.tap()
            let request = app.buttons["privacy.location.request"]
            XCTAssertTrue(status("Not requested").waitForExistence(timeout:8),app.debugDescription)
            XCTAssertTrue(request.exists)
            XCTAssertFalse(spring.alerts.firstMatch.exists,"Opening settings must not prompt")
            request.tap()
            let labels = allow ? ["Allow While Using App","While Using the App","使用 App 时允许"] :
                                 ["Don’t Allow","Don't Allow","不允许"]
            let button = spring.alerts.buttons.matching(NSPredicate(format:"label IN %@",labels)).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout:10),spring.debugDescription); button.tap()
            let decided = allow ? "While using the app" : "Denied"
            XCTAssertTrue(status(decided).waitForExistence(timeout:10),app.debugDescription)
            XCTAssertFalse(request.exists,"A determined status must not prompt again")
            if !allow {
                let manage = app.buttons["privacy.location.settings"]
                XCTAssertTrue(manage.isHittable); manage.tap()
                let settings = XCUIApplication(bundleIdentifier:"com.apple.Preferences")
                XCTAssertTrue(settings.wait(for:.runningForeground,timeout:10))
                app.activate()
                XCTAssertTrue(status(decided).waitForExistence(timeout:8),app.debugDescription)
                XCTAssertFalse(request.exists)
            }
            let shot=XCTAttachment(screenshot:app.screenshot())
            shot.name = "System location decision: "+decided; shot.lifetime = .keepAlways; add(shot)
        }
    }

}

extension SliderUITests {
    @MainActor func testOrbitGeometryWithoutFPS() { verifyOrbit(language:"zh",large:false,compact:false) }
    @MainActor func testOrbitHeaderLargerText() { verifyOrbit(language:"en",large:true,compact:false) }
    @MainActor func testOrbitCompactHeightAndAccessibilityText() { verifyOrbit(language:"en",large:true,compact:true) }

    @MainActor private func verifyOrbit(language:String, large:Bool, compact:Bool) {
        continueAfterFailure = false
        let device = XCUIDevice.shared, old = device.orientation
        device.orientation = compact ? .landscapeLeft : .portrait
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        let zh = language == "zh"
        app.launchArguments = ["--preview-route","--preview-return","--preview-orbit-cloud","-sceneHUD","NO",
                               "-AppleLanguages",zh ? "(zh-Hans)" : "(en)","-AppleLocale",zh ? "zh_CN" : "en_US"]
        if large {
            app.launchArguments += ["--audit-orbit-text","-UIPreferredContentSizeCategoryName",
                compact ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryXXXL"]
        }
        if large && !compact { app.launchArguments += ["--audit-display-hit-target"] }
        app.launch()
        defer { app.terminate(); device.orientation = old == .unknown ? .portrait : old }
        let track = app.buttons[zh ? "三维轨迹" : "3D Track"]
        let plane = app.buttons[zh ? "平面轨迹" : "2D Track"]
        XCTAssertTrue(track.waitForExistence(timeout:15),app.debugDescription)
        if large && !compact { requireInteractiveForeground(app) }
        XCTAssertTrue(plane.isSelected && !track.isSelected,"Expected the measured 2D starting mode")
        if large && !compact {
            tapNativeTarget(track,in:app)
        } else {
            XCTAssertTrue(track.isHittable,track.debugDescription)
            track.tap()
        }
        let selected = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            track.isSelected && !plane.isSelected
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[selected],timeout:8),.completed,
                       "Tapping the 3D mode button did not select 3D and deselect 2D: "+app.debugDescription)
        let bar = app.buttons["orbit.statistics"]
        XCTAssertTrue(bar.waitForExistence(timeout:15),app.debugDescription)
        let sample = bar.value as? String ?? ""
        if large { XCTAssertTrue(sample.contains("large=true;"),sample) }
        if compact { XCTAssertTrue(sample.contains("ax=true;compact=true;"),sample) }
        let h=app.descendants(matching:.any)["orbit.heading"].firstMatch
        let d=app.descendants(matching:.any)["orbit.distance"].firstMatch
        let viewport=app.frame
        for el in [h,d] { XCTAssertTrue(el.exists && !el.frame.isEmpty && viewport.contains(el.frame),el.debugDescription) }
        XCTAssertFalse(h.frame.intersects(d.frame))
        for id in ["orbit.follow","orbit.fit"] {
            let b=app.buttons[id]; XCTAssertTrue(b.isHittable,b.debugDescription)
            XCTAssertFalse(h.frame.intersects(b.frame)); XCTAssertFalse(d.frame.intersects(b.frame))
        }
        let t=app.staticTexts["orbit.count.triangles"],p=app.staticTexts["orbit.count.points"]
        let positive=NSPredicate(format:"value MATCHES %@",".*[1-9].*")
        for el in [t,p] {
            XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:positive,object:el)],timeout:12),.completed,el.debugDescription)
            XCTAssertTrue(el.isHittable && !el.frame.isEmpty && viewport.contains(el.frame),el.debugDescription)
            XCTAssertFalse(el.frame.intersects(bar.frame))
        }
        XCTAssertFalse(t.frame.intersects(p.frame)); XCTAssertFalse(app.staticTexts["orbit.count.fps"].exists)
        XCTAssertTrue(bar.isHittable && viewport.contains(bar.frame))
        let evidence=XCTAttachment(screenshot:app.screenshot())
        evidence.name="Orbit heading, independent geometry, and controls - "+language+(compact ? " landscape AX" : "")
        evidence.lifetime = .keepAlways; add(evidence)
        bar.tap()
        XCTAssertTrue(app.staticTexts[zh ? "轨迹三角面" : "Route Triangles"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts[zh ? "点云点数" : "Cloud Points"].exists)
    }
}
