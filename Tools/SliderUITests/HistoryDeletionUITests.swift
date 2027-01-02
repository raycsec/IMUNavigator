import XCTest
import UIKit

extension SliderUITests {
    @MainActor private func archiveID(_ app: XCUIApplication, _ suffix: String) -> XCUIElement {
        app.buttons["history.archive.IMU430 Test "+suffix+".json"]
    }

    @MainActor private func deleteTestApp(_ language: String) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier:"com.raysec.IMUNavigator")
        app.launchArguments = ["--preview-history", "-AppleLanguages", "("+language+")",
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

    // Start from the exposed part of the row, not from the trailing trash button.
    // Anchor coordinates to the app so the previous gesture's offset cannot move the target.
    @MainActor private func swipeArchive(_ app:XCUIApplication, y:CGFloat, second:Bool=false) {
        let screen=app.frame
        XCTAssertTrue(screen.contains(CGPoint(x:screen.midX,y:y)), app.debugDescription)
        let norm=(y-screen.minY)/screen.height
        let from=app.coordinate(withNormalizedOffset:.init(dx:second ? 0.55 : 0.87,dy:norm))
        let to=app.coordinate(withNormalizedOffset:.init(dx:0.045,dy:norm))
        from.press(forDuration:0.08,thenDragTo:to)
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
        swipeArchive(app,y:rowRect.midY)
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
        swipeArchive(app,y:victim.frame.midY)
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
        swipeArchive(app,y:survivor.frame.midY)
        let remove=app.buttons["history.row.delete"], confirm=app.buttons["history.row.confirmDelete"]
        XCTAssertTrue(remove.waitForExistence(timeout:6));remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout:6));assertNoDeleteModal(app)
        let targetY=victim.frame.midY
        swipeArchive(app,y:targetY)
        XCTAssertTrue(confirm.waitForNonExistence(timeout:6),"Switching rows must disarm the previous identity")
        XCTAssertTrue(remove.waitForExistence(timeout:6) && remove.isHittable,app.debugDescription)
        XCTAssertLessThan(abs(remove.frame.midY-targetY),32)
        XCTAssertTrue(survivor.exists && victim.exists);XCTAssertEqual(badge.value as? String,String(count))
        assertNoDeleteModal(app)
        captureDeleteUI(app,"Second row revealed after disarming first")
        swipeArchive(app,y:targetY,second:true)
        awaitCount(badge,count-1); awaitCount(size,bytes-1024)
        XCTAssertTrue(victim.waitForNonExistence(timeout:8))
        XCTAssertTrue(survivor.exists)
        assertNoDeleteModal(app)
        app.terminate();app.launch()
        let (_,restored)=try libraryMetric(app)
        XCTAssertEqual(try libraryMetric(app,"history.library.bytes").1,bytes-1024)
        XCTAssertEqual(restored,count-1);XCTAssertTrue(survivor.exists);XCTAssertFalse(victim.exists)
    }

    @MainActor func testHistoryDetailCenteredConfirmationAndCancel() throws {
        continueAfterFailure=false
        let app=deleteTestApp("en")
        defer {app.terminate()}
        let row=archiveID(app,"Detail")
        XCTAssertTrue(row.waitForExistence(timeout:15) && row.isHittable,app.debugDescription)
        let (_,before)=try libraryMetric(app)
        row.tap()
        let menu=app.buttons["history.manage"];XCTAssertTrue(menu.waitForExistence(timeout:15))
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
