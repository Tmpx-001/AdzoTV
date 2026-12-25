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

    func testGuide() {
        let t = Data("Journal télévisé".utf8).base64EncodedString()
        let l = Programme.decode(Data(#"{"epg_listings":[{"title":"Film à suivre","description":null,"start_timestamp":7200,"stop_timestamp":"9000"},{"title":"\#(t)","description":"","start_timestamp":"3600","stop_timestamp":"7200"},{"title":"x"}]}"#.utf8))
        XCTAssertEqual(l.map(\.title), ["Journal télévisé", "Film à suivre"])
        XCTAssertEqual(l[0].progress(at: Date(timeIntervalSince1970: 5400)), 0.5)
        XCTAssertEqual(Programme.decode(Data("[]".utf8)), [])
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
