import XCTest
import UIKit

extension SliderUITests {
    @MainActor private func archiveID(_ app: XCUIApplication, _ suffix: String) -> XCUIElement {
        app.buttons["history.archive.IMU430 Test "+suffix+".json"]
    }

    @MainActor private func deleteTestApp(_ language: String) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-history", "--audit-archive-hit-target", "-AppleLanguages", "("+language+")",
                               "-AppleLocale", language == "en" ? "en_US" : "zh_CN"]
        app.launch()
        return app
    }

    @MainActor private func libraryMetric(_ app: XCUIApplication, _ id:String = "history.library.count") throws -> (XCUIElement,Int) {
        let badge=app.descendants(matching:.any).matching(identifier:id).firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout:15), app.debugDescription)
        return (badge,try XCTUnwrap(Int(try XCTUnwrap(badge.value as? String))))
    }

    @MainActor private func awaitCount(_ badge:XCUIElement, _ expected:Int) {
        let pred=NSPredicate(format:"value == %@", String(expected))
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:pred,object:badge)],timeout:12),.completed)
    }

    // Use the live, URL-identified body button, including after the tray
    // changes its width. A row AX midpoint and an application frame taken
    // in another space yielded a drag on the count badge in b432. Never
    // apply a guessed scale, retry a destructive gesture or call the action.
    @discardableResult
    @MainActor private func swipeArchive(_ app:XCUIApplication, row:XCUIElement) throws -> CGFloat {
        func target() -> NativeHitTarget? {
            (row.value as? String).flatMap { NativeHitTarget(record:$0) }
        }
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in target() != nil },object:row)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:8),.completed,row.debugDescription)
        let native = try XCTUnwrap(target(),"No measured foreground hit for "+row.debugDescription)
        let points = try XCTUnwrap(native.archiveSwipe,"Body too narrow for an independent full swipe: "+native.record)
        XCTAssertEqual(app.state,.runningForeground)
        let root=app.coordinate(withNormalizedOffset:.zero), origin=root.screenPoint
        func at(_ p:CGPoint) -> XCUICoordinate {
            root.withOffset(CGVector(dx:p.x-origin.x,dy:p.y-origin.y))
        }
        let trace=XCTAttachment(string:"URL control: "+row.identifier+"; window/body: "+native.record +
            "; from: "+NSStringFromCGPoint(points.from)+"; to: "+NSStringFromCGPoint(points.to))
        trace.name="Measured archive swipe"; trace.lifetime = .keepAlways; add(trace)
        at(points.from).press(forDuration:0.08,thenDragTo:at(points.to))
        return points.from.y
    }

    // This compares the same real 32pt alignment tolerance in screen points
    // even when XCTest publishes its whole cell at another scale. Find both
    // siblings and the native measurement in a single, ID-bound snapshot.
    @MainActor private func trayAlignment(_ cell:XCUIElement, rowID:String, swipedY:CGFloat) throws -> CGFloat {
        func find(_ node:any XCUIElementSnapshot, _ id:String) -> (any XCUIElementSnapshot)? {
            if node.elementType == .button && node.identifier == id { return node }
            for child in node.children { if let value = find(child,id) { return value } }
            return nil
        }
        let tree = try cell.snapshot()
        let body = try XCTUnwrap(find(tree,rowID)), remove = try XCTUnwrap(find(tree,"history.row.delete"))
        let target = try XCTUnwrap((body.value as? String).flatMap { NativeHitTarget(record:$0) })
        XCTAssertGreaterThan(body.frame.height,0)
        let offset = (remove.frame.midY-body.frame.midY)*target.control.height/body.frame.height
        return max(abs(offset),abs(target.center.y+offset-swipedY))
    }

    @MainActor private func captureDeleteUI(_ app:XCUIApplication, _ name:String) {
        let picture=XCTAttachment(screenshot:app.screenshot())
        picture.name=name; picture.lifetime = .keepAlways;add(picture)
    }

    @MainActor private func assertNoDeleteModal(_ app:XCUIApplication) {
        XCTAssertEqual(app.alerts.count,0,app.debugDescription)
        XCTAssertEqual(app.sheets.count,0,app.debugDescription)
        XCTAssertEqual(app.popovers.count,0,app.debugDescription)
    }

    @MainActor func testHistoryInlineConfirmAndPersistence() throws {
        continueAfterFailure = false
        let app=deleteTestApp("zh-Hans")
        defer { app.terminate() }
        let victim=archiveID(app,"Tap"), control=archiveID(app,"Keep")
        XCTAssertTrue(victim.waitForExistence(timeout:15),app.debugDescription)
        let (badge,count)=try libraryMetric(app)
        let (size,bytes)=try libraryMetric(app,"history.library.bytes")
        let rowRect=victim.frame
        try swipeArchive(app,row:victim)
        let delete=app.buttons["history.row.delete"], export=app.buttons["history.row.export"]
        XCTAssertTrue(delete.waitForExistence(timeout:7) && delete.isHittable,app.debugDescription)
        XCTAssertTrue(export.isHittable,app.debugDescription)
        let priorWidth=delete.frame.width
        delete.tap()
        let confirm=app.buttons["history.row.confirmDelete"], cancel=app.buttons["history.row.cancelDelete"]
        XCTAssertTrue(confirm.waitForExistence(timeout:7) && confirm.isHittable,app.debugDescription)
        XCTAssertTrue(cancel.isHittable)
        XCTAssertTrue(confirm.label.contains("确认删除"),confirm.label)
        XCTAssertGreaterThan(confirm.frame.width,priorWidth+12,"Confirmation should expand inline, not replace the icon in place")
        XCTAssertLessThan(abs(confirm.frame.midY-rowRect.midY),max(30,rowRect.height*0.8))
        XCTAssertEqual(badge.value as? String,String(count));assertNoDeleteModal(app)
        captureDeleteUI(app,"Chinese history row extended inline confirmation")
        cancel.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout:6))
        XCTAssertTrue(victim.exists)
        XCTAssertEqual(badge.value as? String,String(count))
        try swipeArchive(app,row:victim)
        XCTAssertTrue(delete.waitForExistence(timeout:6));delete.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout:6));confirm.tap()
        awaitCount(badge,count-1); awaitCount(size,bytes-1024)
        XCTAssertTrue(victim.waitForNonExistence(timeout:8))
        XCTAssertTrue(control.exists,app.debugDescription)
        assertNoDeleteModal(app)
        app.terminate();app.launch()
        let (_,restored)=try libraryMetric(app)
        XCTAssertEqual(try libraryMetric(app,"history.library.bytes").1,bytes-1024)
        XCTAssertEqual(restored,count-1)
        XCTAssertFalse(victim.exists);XCTAssertTrue(control.exists)
    }

    @MainActor func testHistorySecondSwipeAndRowIsolation() throws {
        continueAfterFailure=false
        let app=deleteTestApp("en")
        defer {app.terminate()}
        let survivor=archiveID(app,"Keep"), victim=archiveID(app,"Swipe")
        XCTAssertTrue(survivor.waitForExistence(timeout:15) && victim.exists,app.debugDescription)
        let (badge,count)=try libraryMetric(app)
        let (size,bytes)=try libraryMetric(app,"history.library.bytes")
        requireInteractiveForeground(app)
        let keepID=survivor.identifier, swipeID=victim.identifier
        let keepCell=app.cells.containing(.button,identifier:keepID).firstMatch
        let swipeCell=app.cells.containing(.button,identifier:swipeID).firstMatch
        let keepY = try swipeArchive(app,row:survivor)
        let firstRemove=keepCell.buttons["history.row.delete"], confirm=app.buttons["history.row.confirmDelete"]
        XCTAssertTrue(firstRemove.waitForExistence(timeout:6),app.debugDescription)
        XCTAssertLessThan(try trayAlignment(keepCell,rowID:keepID,swipedY:keepY),32)
        firstRemove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout:6));assertNoDeleteModal(app)
        XCTAssertTrue(confirm.label.contains("IMU430 Test Keep") && confirm.label.contains("JSON"),confirm.label)
        XCTAssertEqual(badge.value as? String,String(count)); XCTAssertEqual(size.value as? String,String(bytes))
        let targetY = try swipeArchive(app,row:victim)
        XCTAssertTrue(confirm.waitForNonExistence(timeout:6),"Switching rows must disarm the previous identity")
        let remove=swipeCell.buttons["history.row.delete"]
        XCTAssertTrue(remove.waitForExistence(timeout:6) && remove.isHittable,app.debugDescription)
        XCTAssertLessThan(try trayAlignment(swipeCell,rowID:swipeID,swipedY:targetY),32)
        XCTAssertTrue(survivor.exists && victim.exists);XCTAssertEqual(badge.value as? String,String(count))
        assertNoDeleteModal(app)
        captureDeleteUI(app,"Second row revealed after disarming first")
        try swipeArchive(app,row:victim)
        awaitCount(badge,count-1); awaitCount(size,bytes-1024)
        XCTAssertTrue(victim.waitForNonExistence(timeout:8))
        XCTAssertTrue(survivor.exists)
        assertNoDeleteModal(app)
        app.terminate();app.launch()
        let (_,restored)=try libraryMetric(app)
        XCTAssertEqual(try libraryMetric(app,"history.library.bytes").1,bytes-1024)
        XCTAssertEqual(restored,count-1);XCTAssertTrue(survivor.exists);XCTAssertFalse(victim.exists)
        try exerciseEqualTitleRows(app)
    }

    // Both archives really have the displayed title "IMU430 Test Keep"; the URL
    // identifiers and formats, rather than a label or position, identify the pair.
    @MainActor private func exerciseEqualTitleRows(_ app:XCUIApplication) throws {
        let stem="IMU430 Test Keep"
        let a=app.buttons["history.archive."+stem+".json"], b=app.buttons["history.archive."+stem+".sqlite"]
        let showA=app.buttons["history.row.actions."+stem+".json"], showB=app.buttons["history.row.actions."+stem+".sqlite"]
        let confirm=app.buttons["history.row.confirmDelete"], remove=app.buttons["history.row.delete"]
        let (badge,count)=try libraryMetric(app)
        let (size,bytes)=try libraryMetric(app,"history.library.bytes")

        // Exercise actual vertical scrolling with an accessible text size so the
        // full, unfiltered library extends beyond the viewport. Scrolling the
        // selected row away must cancel, not act like a second horizontal swipe.
        let normalArguments=app.launchArguments
        app.terminate()
        app.launchArguments=normalArguments+["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXL"]
        app.launch()
        let list=app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout:15),app.debugDescription)
        for _ in 0..<4 where !showA.exists { list.swipeUp() }
        XCTAssertTrue(showA.exists,app.debugDescription)
        showA.tap(); XCTAssertTrue(remove.waitForExistence(timeout:6));remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout:6))
        list.swipeUp()
        if !confirm.waitForNonExistence(timeout:3) { list.swipeDown() }  // already at bottom
        XCTAssertTrue(confirm.waitForNonExistence(timeout:8))
        app.terminate()
        app.launchArguments=normalArguments
        app.launch()
        XCTAssertEqual(try libraryMetric(app).1,count)
        XCTAssertEqual(try libraryMetric(app,"history.library.bytes").1,bytes)

        // The large-title search drawer may be collapsed after the fresh launch.
        let search=app.searchFields.firstMatch
        for _ in 0..<3 {
            if search.exists && search.isHittable { break }
            app.collectionViews.firstMatch.swipeDown()
        }
        XCTAssertTrue(search.waitForExistence(timeout:8),app.debugDescription)
        search.tap(); search.typeText(stem+"\n")
        XCTAssertTrue(a.waitForExistence(timeout:8) && b.exists,app.debugDescription)
        XCTAssertTrue(a.label.hasPrefix(stem) && b.label.hasPrefix(stem))
        XCTAssertTrue(a.label.contains("JSON") && b.label.contains("SQLite"))

        // Activate ordinary keyboard/VoiceOver-accessible buttons, not a swipe.
        showA.tap(); XCTAssertTrue(remove.waitForExistence(timeout:6));remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout:6));XCTAssertTrue(confirm.label.contains("JSON"));assertNoDeleteModal(app)
        // Switch directly to the other equal-title row. Its first activation can
        // only reveal its own tray; it must not accept the old row's confirmation.
        showB.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout:6))
        XCTAssertTrue(remove.exists && a.exists && b.exists)
        XCTAssertEqual(badge.value as? String,String(count))
        // Arm A again, then change the actual search while its confirm button is up.
        showA.tap(); remove.tap();XCTAssertTrue(confirm.waitForExistence(timeout:6))
        search.tap()
        let clear=search.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Clear")).firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout:6),app.debugDescription)
        clear.tap(); search.typeText("SQLite\n")
        XCTAssertTrue(a.waitForNonExistence(timeout:6) && b.exists)
        XCTAssertTrue(confirm.waitForNonExistence(timeout:6))
        XCTAssertEqual(badge.value as? String,String(count))
        XCTAssertEqual(size.value as? String,String(bytes))
        showB.tap();XCTAssertTrue(remove.waitForExistence(timeout:6));XCTAssertFalse(confirm.exists)
        remove.tap();XCTAssertTrue(confirm.waitForExistence(timeout:6));assertNoDeleteModal(app)
        XCTAssertTrue(confirm.label.contains(stem) && confirm.label.contains("SQLite"))
        captureDeleteUI(app,"Equal-title SQLite confirmation after filtering out armed JSON")
        confirm.tap()
        awaitCount(badge,count-1); awaitCount(size,bytes-4096)
        XCTAssertTrue(b.waitForNonExistence(timeout:8))
        app.terminate();app.launch()
        XCTAssertEqual(try libraryMetric(app).1,count-1)
        XCTAssertEqual(try libraryMetric(app,"history.library.bytes").1,bytes-4096)
        XCTAssertTrue(a.exists);XCTAssertFalse(b.exists)
    }

    @MainActor func testHistoryDetailCenteredConfirmationAndCancel() throws {
        continueAfterFailure=false
        let app=deleteTestApp("en")
        defer {app.terminate()}
        let row=archiveID(app,"Detail")
        // At launch the AX tree briefly publishes window/row frames at 1/3
        // scale. Native tap retries its hit test (including scroll-to-visible);
        // a single isHittable read gave a false negative before tap even ran.
        XCTAssertTrue(row.waitForExistence(timeout:15),app.debugDescription)
        let (_,before)=try libraryMetric(app)
        row.tap()
        let detail=app.navigationBars["IMU430 Test Detail"]
        XCTAssertTrue(detail.waitForExistence(timeout:15),app.debugDescription)
        let menu=app.buttons["history.manage"];XCTAssertTrue(menu.waitForExistence(timeout:15))
        let ready=NSPredicate(format:"enabled == true AND hittable == true")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:menu)],timeout:12),.completed)
        menu.tap()
        let action=app.buttons["Delete"].firstMatch;XCTAssertTrue(action.waitForExistence(timeout:8));action.tap()
        let alert=app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout:8),app.debugDescription)
        let title=alert.staticTexts["Permanently delete this track?"],yes=alert.buttons["Delete"],no=alert.buttons["Cancel"]
        XCTAssertTrue(title.exists && yes.isHittable && no.isHittable,alert.debugDescription)
        XCTAssertEqual(app.popovers.count,0);XCTAssertEqual(app.sheets.count,0)
        // Use the *visible content*, not a potentially full-screen alert container.
        let content=title.frame.union(yes.frame).union(no.frame)
        XCTAssertLessThan(abs(content.midX-app.frame.midX),max(30,app.frame.width*0.10))
        XCTAssertLessThan(abs(content.midY-app.frame.midY),max(55,app.frame.height*0.11))
        captureDeleteUI(app,"Centered system history confirmation with cancel")
        no.tap();XCTAssertTrue(alert.waitForNonExistence(timeout:6));XCTAssertTrue(menu.exists)
        app.terminate();app.launch()
        let (_,restored)=try libraryMetric(app)
        XCTAssertEqual(before,restored)
        XCTAssertTrue(row.exists)
    }
}
