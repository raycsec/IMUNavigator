import XCTest

extension SliderUITests {
    @MainActor
    func testOrbitRestoresCloudAfterHomeWithoutNewFrames() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-route","--preview-resume-cloud","--audit-system-pip","-sceneHUD","NO",
                               "-enableBackgroundRecording","YES","-coreNavMode","Blind Mode",
                               "-cloudMemorySeconds","120","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }
        let bar = app.buttons["orbit.statistics"]
        func waitForPoints(processPattern: String, full: Int, rendered countPattern: String) {
            let pattern = "process="+processPattern+";full="+String(full)+"; .*Cloud Points ("+countPattern+")"
            let rendered = NSPredicate(format:"value MATCHES %@",pattern)
            XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:rendered,object:bar)],timeout:15),.completed,
                           "Missing expected installed SceneKit point count: \(bar.debugDescription)")
        }
        waitForPoints(processPattern:"[0-9A-Fa-f-]{36}",full:384,
                      rendered:"3[3-9]|[4-9][0-9]|[12][0-9]{2}|3[0-7][0-9]|38[0-4]")
        guard let value = bar.value as? String, let prefix = value.split(separator:";").first,
              prefix.hasPrefix("process="), UUID(uuidString:String(prefix.dropFirst(8))) != nil else {
            XCTFail("Missing launch-specific UUID at the real orbit statistics control"); return
        }
        let sameProcess = NSRegularExpression.escapedPattern(for:String(prefix.dropFirst(8)))
        // A rendered tree can exist under system UI. Confirm the app actually
        // owns the foreground, and observe the scene that will receive Home.
        // The opt-in receipt only reads the scene; no PiP or sensor setting is changed.
        requireInteractiveForeground(app)
        let nav = app.buttons["navigation.controls"]
        XCTAssertTrue(nav.isHittable,app.debugDescription)
        let initial = nav.value as? String ?? ""
        let fields = initial.components(separatedBy:"; ")
        guard let scene = fields.first,scene.hasPrefix("scene="),
              UUID(uuidString:String(scene.dropFirst(6))) != nil, fields.contains("backgrounds=0") else {
            XCTFail("Expected a fresh foreground scene: "+initial);return
        }
        XCUIDevice.shared.press(.home)
        // Observe *either* actual OS background state as it happens; waiting
        // only for Running Background first can miss an immediately suspended app.
        let inBackground = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            let state = app.state
            return state == .runningBackground || state == .runningBackgroundSuspended
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[inBackground],timeout:8),.completed,
                       "Home did not background the app (state \(app.state.rawValue)): " +
                       XCUIApplication(bundleIdentifier:"com.apple.springboard").debugDescription)
        app.activate()
        requireInteractiveForeground(app)
        let resumed = XCTNSPredicateExpectation(predicate:NSPredicate(format:
            "value BEGINSWITH %@ AND value CONTAINS %@",scene+"; ","; backgrounds=1; "),object:nav)
        XCTAssertEqual(XCTWaiter.wait(for:[resumed],timeout:8),.completed,
                       "Expected the same scene after exactly one background: "+(nav.value as? String ?? ""))
        // Only the sealed (<=32) points can satisfy this. Relaunching would
        // inject the full fixture again; waiting for a sensor would give zero.
        waitForPoints(processPattern:sameProcess,full:0,rendered:"[1-9]|[12][0-9]|3[0-2]")
        let result = XCTAttachment(screenshot:app.screenshot())
        result.name = "Foreground restored observed cloud, without new frames"
        result.lifetime = .keepAlways
        add(result)
        // Tab removal/reattachment also needs no fresh camera/draw request.
        app.tabBars.buttons.element(boundBy:1).tap()
        app.tabBars.buttons.element(boundBy:0).tap()
        waitForPoints(processPattern:sameProcess,full:0,rendered:"[1-9]|[12][0-9]|3[0-2]")
    }

    @MainActor
    func testHistoryRejectsMissingOrUnreadableCloud() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-route","--preview-archive","--linked-history",
                               "-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        defer { app.terminate() }
        // Existing linked-history fixture is deliberately not an ARWorldMap.
        // Neither archive file presence nor the route itself supplies cloud points.
        let source = app.staticTexts["history.cloud.source"]
        XCTAssertTrue(source.waitForExistence(timeout:15),app.debugDescription)
        XCTAssertEqual(source.label,"Route only: no saved cloud available")
        XCTAssertEqual(app.staticTexts["history.cloud.axes"].label,"Local scene axes · no verified geographic orientation")
        let stats = app.buttons["orbit.statistics"]
        let empty = NSPredicate(format:"value ENDSWITH %@", "Cloud Points 0")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:empty,object:stats)],timeout:6),.completed)
    }
}

extension SliderUITests {
    @MainActor
    func testHistoryReadsCommittedTripAfterProcessTermination() {
        continueAfterFailure=false
        let app=XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        let id=UUID().uuidString
        let options=["--preview-history","-recordingMode","Time","-recordIntervalTime","0",
                     "-enableBackgroundRecording","YES","-AppleLanguages","(en)","-AppleLocale","en_US"]
        // Actual production pipeline and writer, deterministic motion, no normal stop or footer.
        app.launchArguments=options+["--verify-handoff","--interrupt-trip="+id]
        app.launch()
        defer { app.terminate() }
        let receipt=app.staticTexts["history.checkpoint.committed"]
        XCTAssertTrue(receipt.waitForExistence(timeout:20),app.debugDescription)
        let parts=receipt.label.components(separatedBy:":")
        guard parts.count==2,parts[0]==id,let count=Int(parts[1]),count>=90 else {
            XCTFail("Invalid source checkpoint: "+receipt.label);return
        }
        app.terminate()
        XCTAssertEqual(app.state,.notRunning)
        // Different process with no motion fixture and no test-only recovery call.
        app.launchArguments=options+["--audit-archive-hit-target"]
        app.launch()
        let row=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
            "history.archive.INS_","_"+id+".json")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout:20),app.debugDescription)
        requireInteractiveForeground(app)
        tapNativeTarget(row,in:app,measuredPoint:true)
        let summary=app.staticTexts["history.noEnd"]
        XCTAssertTrue(summary.waitForExistence(timeout:15),app.debugDescription)
        XCTAssertEqual(summary.label,"No end time · "+String(count)+" original samples")
        XCTAssertEqual(summary.value as? String,id,"History must decode this interrupted trip, not another row")
        XCTAssertTrue(app.staticTexts["1.0 m"].exists,app.debugDescription)
        let evidence=XCTAttachment(screenshot:app.screenshot())
        evidence.name="Recovered interrupted trip · second process"; evidence.lifetime = .keepAlways; add(evidence)
    }
}
