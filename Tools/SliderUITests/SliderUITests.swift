import XCTest
import Foundation
import CoreGraphics

final class SliderUITests: XCTestCase {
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
    private func drag(_ slider: XCUIElement, from: Double, to: Double) throws -> Double {
        let w = slider.frame.width
        XCTAssertGreaterThan(w,100)
        let inset = min(0.15,15/w)
        func coordinate(_ fraction: Double) -> XCUICoordinate {
            slider.coordinate(withNormalizedOffset:CGVector(dx:inset+CGFloat(fraction)*(1-2*inset),dy:0.5))
        }
        coordinate(from).press(forDuration:0.12,thenDragTo:coordinate(to),
                               withVelocity:.slow,thenHoldForDuration:0.15)
        let value = try fraction(slider)
        XCTAssertEqual(value,to,accuracy:0.10,"Thumb failed to follow the drag")
        XCTAssertGreaterThan(abs(value-from),0.15,"Slider snapped back")
        return value
    }

    @MainActor
    func testYawUnderEngineUpdates() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-settings","--stress-ui"]
        app.launch()
        let slider = openInspector(app)
        let start = try fraction(slider)
        let target = start<0.5 ? 0.80 : 0.20
        let first = try drag(slider,from:start,to:target)
        let second = try drag(slider,from:first,to:1-target)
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
    func testModeSwitchPreservesRetrace() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-return","--preview-route","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }

        func tap(_ identifier:String) {
            let button = app.buttons.matching(identifier:identifier).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout:15),"Missing \(identifier)")
            XCTAssertTrue(button.wait(for:\.isHittable,toEqual:true,timeout:8),"Unavailable \(identifier)")
            button.tap()
        }

        func expect(_ identifier:String,_ value:String) {
            let state = NSPredicate(format:"identifier == %@ AND value == %@",identifier,value)
            XCTAssertTrue(app.buttons.matching(state).firstMatch.waitForExistence(timeout:10),
                          "Expected \(identifier) to be \(value)")
        }

        expect("navigation.retrace","on")
        tap("navigation.controls")
        let background = app.descendants(matching:.any).matching(identifier:"navigation.background").firstMatch
        XCTAssertTrue(background.waitForExistence(timeout:10),"Missing background recording control")
        tap("navigation.inertial")
        expect("navigation.inertial","on")
        expect("navigation.fusion","off")
        tap("navigation.fusion")
        expect("navigation.fusion","on")
        expect("navigation.inertial","off")
        tap("navigation.done")
        XCTAssertTrue(app.buttons["navigation.done"].waitForNonExistence(timeout:8),"Controls remained open")
        expect("navigation.retrace","on")

        let screenshot = XCTAttachment(screenshot:app.screenshot())
        screenshot.name = "Retracing after switching to inertial and back to fusion"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        print("PASS navigation mode switch · inertial → fusion · retrace still on")
    }
}
