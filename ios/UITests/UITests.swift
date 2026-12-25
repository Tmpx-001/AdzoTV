import XCTest

final class UITests: XCTestCase {
    let app = XCUIApplication()
    func shot(_ n: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/captures-ios/\(n).png")) }
    func see(_ t: String, _ line: UInt = #line) {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch
        if !e.waitForExistence(timeout: 20) { shot("echec-\(line)"); print(app.debugDescription); XCTFail("absent : \(t)", line: line) }
    }
    func tap(_ t: String, _ line: UInt = #line) {
        let e = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch
        if !e.waitForExistence(timeout: 20) { shot("echec-\(line)"); print(app.debugDescription); XCTFail("bouton absent : \(t)", line: line); return }
        e.tap()
    }

    func testParcours() throws {
        continueAfterFailure = false
        app.launchArguments = ["-url", "http://127.0.0.1:8080/get.php?username=u&password=p&type=m3u_plus"]
        app.launch()
        see("Chaine 0"); see("Journal"); shot("1-live")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Chaine 0'")).firstMatch.press(forDuration: 1.2)
        tap("Voir les programmes"); see("Magazine"); shot("1b-guide"); tap("Fermer")
        tap("Chaine 2"); see("Maintenant"); see("Ensuite"); sleep(6); shot("9-lecture-live"); tap("Fermer")
        tap("Sport"); see("Sport 3"); XCTAssertFalse(app.buttons["Chaine 0"].exists)
        app.tabBars.buttons["Films"].tap(); see("Film action 0"); shot("2-films")
        tap("Marvel"); see("Spider-Man"); see("Thor"); shot("3-films-marvel")
        // MKV : lu par VLC
        tap("Iron Man"); see("Reculer"); sleep(8); shot("4-lecture-vlc")
        // Envoi vers la fausse télé
        tap("Diffuser"); sleep(1)
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 1)
        if alert.waitForExistence(timeout: 4) { alert.tap() }
        see("Tele du salon"); shot("5-diffuser"); tap("Tele du salon"); see("Sur Tele du salon"); sleep(3); shot("6-sur-la-tele")
        let soap = try String(contentsOf: URL(string: "http://127.0.0.1:8080/soap")!, encoding: .utf8)
        XCTAssertTrue(soap.contains("SetAVTransportURI") && soap.contains(".mkv") && soap.contains("#Play"), soap)
        tap("Fermer")
        app.tabBars.buttons["Séries"].tap(); see("Serie Netflix 0"); tap("Marvel"); tap("Loki"); see("Episode"); shot("7-episodes")
        // MP4 : lu par le lecteur d'Apple
        tap("Episode"); sleep(6); shot("8-lecture-apple"); tap("Fermer")
        
    }
}
