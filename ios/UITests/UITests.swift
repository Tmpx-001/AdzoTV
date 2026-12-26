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
        app.launchArguments = ["-url", "http://127.0.0.1:8080/get.php?username=u&password=p&type=m3u_plus", "-castTest", "127.0.0.1"]
        app.launch()
        see("Chaine 0"); shot("1-live")
        tap("Sport"); see("Sport 3"); XCTAssertFalse(app.buttons["Chaine 0"].exists)
        app.tabBars.buttons["Films"].tap(); see("Film action 0"); shot("2-films")
        tap("Marvel"); see("Spider-Man"); see("Thor"); shot("3-films-marvel")
        // MKV : lu par VLC
        tap("Iron Man"); see("Resume du film"); see("2 h 06"); shot("3b-fiche-film"); tap("Regarder"); see("Reculer"); sleep(8); shot("4-lecture-vlc")
        // Envoi vers la fausse télé
        tap("Diffuser"); sleep(1)
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 1)
        if alert.waitForExistence(timeout: 4) { alert.tap() }
        see("Tele du salon"); shot("5-diffuser"); tap("Tele du salon"); see("Sur Tele du salon"); see("Lecture sur la télé"); shot("6-sur-la-tele")
        let soap = try String(contentsOf: URL(string: "http://127.0.0.1:8080/soap")!, encoding: .utf8)
        XCTAssertTrue(soap.contains("SetAVTransportURI") && soap.contains(".mkv") && soap.contains("/v.mkv") && soap.contains("#Play"), soap)
        // Chromecast : le MKV est refusé une fois, puis accepté sous une autre forme
        tap("Diffuser"); tap("Cast d'essai"); see("Lecture sur la télé"); shot("10-chromecast-film"); tap("Avancer"); sleep(5); see("Lecture sur la télé"); tap("Pause"); see("En pause")
        // Appli en arrière-plan : la diffusion doit tenir
        XCUIDevice.shared.press(.home); sleep(60); app.activate(); see("En pause"); shot("14-retour")
        print("CAST VEILLE", (try? String(contentsOfFile: "/tmp/captures-ios/veille.txt", encoding: .utf8))?.replacingOccurrences(of: "\n", with: " | ") ?? "aucune relance")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'en veille'")).firstMatch.exists)
        let film = try String(contentsOf: URL(string: "http://127.0.0.1:8080/cast")!, encoding: .utf8)
        XCTAssertTrue(film.contains("REFUS") && film.contains("LOAD") && film.contains("SEEK") && film.contains("REPRISE"), film)
        print("CAST", film)
        // MKV et AirPlay : passage par le lecteur d'Apple
        tap("Revenir"); see("Reculer"); tap("Diffuser"); see("AirPlay"); tap("Préparer"); see("Choisir une télé AirPlay"); shot("11-airplay"); print("RECHERCHE", app.buttons.allElementsBoundByIndex.map(\.label)); app.buttons["Fermer"].firstMatch.tap(); sleep(2)
        tap("Fermer")
        app.tabBars.buttons["Séries"].tap(); see("Serie Netflix 0"); tap("Marvel"); tap("Loki"); see("Resume de la serie"); see("Episode"); shot("7-episodes")
        // MP4 : lu par le lecteur d'Apple
        tap("Episode"); sleep(6); shot("8-lecture-apple"); tap("Fermer")
        app.tabBars.buttons["Live"].tap(); app.buttons["Tout"].firstMatch.tap(); tap("Chaine 0"); sleep(6); shot("9-lecture-live")
        // Direct vers Chromecast, relayé par l'iPhone
        tap("Diffuser"); tap("Cast d'essai"); see("Lecture sur la télé"); shot("12-chromecast-live")
        let live = try String(contentsOf: URL(string: "http://127.0.0.1:8080/cast")!, encoding: .utf8)
        print("CAST", live)
        XCTAssertTrue(live.contains("\"seg\"") && live.contains("\"cors\": \"*\"") && live.contains("video/mp2t"), live)
        tap("Fermer")
    }

    func testRecherche() throws {
        continueAfterFailure = false
        app.launchArguments = ["-url", "http://127.0.0.1:8080/get.php?username=u&password=p&type=m3u_plus"]
        app.launch()
        app.tabBars.buttons["Films"].tap(); see("Film action 0")
        // Recherche : partout, même hors du dossier et de l'univers affichés
        tap("Netflix"); see("Film Netflix 0")
        let champ = app.searchFields.firstMatch; champ.tap(); champ.typeText("man")
        see("Iron Man"); see("Films ("); shot("13-recherche"); see("The Mandalorian")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Film Netflix'")).firstMatch.exists)
        champ.typeText("dalorian"); see("Séries (1)"); tap("The Mandalorian"); see("Resume de la serie"); app.navigationBars.buttons.firstMatch.tap()
        let fermer = app.buttons.matching(NSPredicate(format: "label IN {'Annuler', 'Cancel', 'Close', 'close', 'Fermer'}")).firstMatch
        XCTAssertTrue(fermer.waitForExistence(timeout: 10)); fermer.tap(); see("Film Netflix 0")
    }
}
