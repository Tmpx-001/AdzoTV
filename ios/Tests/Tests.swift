import AVFoundation
import XCTest
@testable import AdzoTV

final class Tests: XCTestCase {
    func cat(_ n: String, _ l: [Universe] = Universe.vod) -> [String] { l.filter { $0.matches(category: n) }.map(\.name) }
    func title(_ n: String) -> [String] { let t = Universe.normalize(n); return Universe.vod.filter { $0.matches(title: t) }.map(\.name) }

    func testUnivers() {
        XCTAssertEqual(cat("FR| NETFLIX SÉRIES"), ["Netflix"])
        XCTAssertEqual(cat("DISNEY / MARVEL"), ["Disney+", "Marvel"])
        XCTAssertEqual(cat("ANIMES VOSTFR"), ["Animés"])
        XCTAssertEqual(cat("Dessins animés"), ["Enfants"])
        XCTAssertEqual(cat("CINEMAX"), [])
        XCTAssertEqual(title("FR - Spider-Man : No Way Home (2021)"), ["Marvel"])
        XCTAssertEqual(title("Marvel's Agents of S.H.I.E.L.D."), ["Marvel"])
        XCTAssertEqual(title("Hulk Hogan : la légende"), [])
        XCTAssertEqual(title("Pandora"), [])
        XCTAssertEqual(cat("FR| SPORT", Universe.live), ["France", "Sport"])
    }

    func testRecherche() {
        let i = { (id: String, n: String) in Item(id: id, name: n, category: "", isLive: false) }
        let c = CatalogIndex([i("1", "|FR| Les Évadés 1994 FHD"), i("2", "|FR| Spider-Man 2 2004"), i("2", "|FR| Spider-Man 2 2004"), i("3", "|FR| Afterlife"), i("4", "|FR| After Life 2019 FHD MULTI"), i("5", "الرسالة")])
        let ids = { (q: String) in c.find(q).map(\.id) }
        XCTAssertEqual(ids("evades"), ["1"]); XCTAssertEqual(ids("spiderman"), ["2"]); XCTAssertEqual(ids("2004 spider"), ["2"])
        XCTAssertEqual(ids("after life"), ["4", "3"]); XCTAssertEqual(ids("الرس"), ["5"]); XCTAssertEqual(ids("zzz"), [])
    }

    func testCompte() {
        let a = Account(playlist: "http://srv:8080/get.php?username=u&password=p%2B1&type=m3u_plus")
        XCTAssertEqual(a?.base, "http://srv:8080"); XCTAssertEqual(a?.pass, "p+1")
        XCTAssertTrue(a!.api("x").absoluteString.contains("password=p%2B1"))
        XCTAssertEqual(a?.stream("movie", "5", "mkv")?.absoluteString, "http://srv:8080/movie/u/p+1/5.mkv")
        XCTAssertNil(Account(playlist: "http://srv/liste.m3u"))
    }

    func testM3U() {
        let l = M3U.parse("#EXTM3U\r\n#EXTINF:-1 tvg-logo=\"http://l/1.png\" group-title=\"FR, TNT\",TF1, HD\r\nhttp://s/1.ts\r\n#EXTINF:-1,Film\nhttp://s/movie/u/p/2.mp4\n")
        XCTAssertEqual(l.count, 1); XCTAssertEqual(l[0].category, "FR, TNT"); XCTAssertEqual(l[0].image, "http://l/1.png")
    }

    func testFiches() {
        let d = Xtream.decodeMovie(Data(#"{"info":{"plot":"","description":"Résumé","genre":"Action","releasedate":"30/04/2008","duration":"02:06:00","rating":7.94,"actors":"A, B","director":null}}"#.utf8))
        XCTAssertEqual(d.summary, "Résumé"); XCTAssertEqual(d.line, "2008 · 2 h 06 · Action")
        XCTAssertEqual(d.rating, "7.9"); XCTAssertEqual(d.cast, "A, B"); XCTAssertNil(d.director)
        XCTAssertEqual(Xtream.decodeMovie(Data(#"{"info":[]}"#.utf8)), Details())
    }

    func testNomChromecast() {
        XCTAssertEqual(CastDevice.readable("Freebox-Player-POP-0504c4bd42299c92ed57f25d2ce05ed7"), "Freebox Player POP")
        XCTAssertEqual(CastDevice.readable("Salon"), "Salon")
    }

    @MainActor func testSilence() throws { XCTAssertEqual(try AVAudioPlayer(data: KeepAwake.silence).duration, 1, accuracy: 0.01) }

    func testMessageCast() {
        let long = String(repeating: "é", count: 300)
        let m = CastMessage(destination: "web-1", namespace: "urn:x", payload: long)
        XCTAssertEqual(CastMessage(m.encoded()), m)
        XCTAssertNil(CastMessage(Data([0x12, 0x50, 0x41])))   // tronqué
    }

    func testRelais() throws {
        let p = try XCTUnwrap(CastProxy()); defer { p.stop() }
        let u = URL(string: "http://srv:80/live/u/p/1.m3u8?t=a/b+c")!
        let path = try XCTUnwrap(URL(string: p.address(for: u))).path
        XCTAssertEqual(p.target(path: path), u)
        XCTAssertNil(p.target(path: "/mauvaise-cle/" + path.split(separator: "/")[1] + "/v.ts"))
        let l = p.rewrite("#EXTM3U\r\n#EXT-X-KEY:METHOD=AES-128,URI=\"k.bin\",IV=0x1\r\n/hls/a.ts\r\n", base: u).components(separatedBy: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(l.count, 3)
        XCTAssertEqual(p.target(path: URL(string: l[2])!.path)?.absoluteString, "http://srv:80/hls/a.ts")
        XCTAssertTrue(l[1].hasSuffix("/v.bin\",IV=0x1"))
    }

    func testDLNA() {
        let u = URL(string: "http://192.168.1.9:49152/d/desc.xml")!
        let xml = "<friendlyName>TV &amp; co</friendlyName><service><serviceType>urn:x:service:AVTransport:1</serviceType><controlURL>/avt</controlURL></service>"
        XCTAssertEqual(DLNADevice(description: xml, location: u)?.control.absoluteString, "http://192.168.1.9:49152/avt")
        XCTAssertEqual(DLNADevice(description: xml, location: u)?.name, "TV & co")
        XCTAssertNil(DLNADevice(description: "<root/>", location: u))
        XCTAssertEqual(DLNA.location(in: "HTTP/1.1 200 OK\r\nLocation: http://a/b.xml\r\n\r\n")?.absoluteString, "http://a/b.xml")
    }
}
