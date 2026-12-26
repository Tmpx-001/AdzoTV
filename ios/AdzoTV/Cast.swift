import AVFoundation
import Foundation
import Network
import UIKit

/// Télé (ou box) DLNA : elle va chercher la vidéo elle-même à l'adresse qu'on lui donne.
struct DLNADevice: Identifiable, Hashable {
    let name: String, control: URL
    var id: URL { control }
    private static let service = "urn:schemas-upnp-org:service:AVTransport:1"

    /// Envoie la vidéo et vérifie qu'elle démarre vraiment. Si la télé reste bloquée, on essaie autrement :
    /// en passant par l'iPhone, puis pour le direct dans l'autre format.
    func play(_ item: Item, proxy: CastProxy?) async throws {
        var last: Error?
        for u in [item.url, item.hls].compactMap({ $0 }) {
            for address in [u.absoluteString, proxy?.address(for: u)].compactMap({ $0 }) {
                do {
                    try await load(address, ext: u.pathExtension.lowercased(), item)
                    if try await starts() { return }
                } catch is CancellationError { throw CancellationError() } catch { last = error }
                try Task.checkCancellation()
            }
        }
        throw last ?? Self.refused(name)
    }

    private func load(_ address: String, ext: String, _ item: Item) async throws {
        let mime = ["mkv": "video/x-matroska", "avi": "video/x-msvideo", "ts": "video/mpeg", "m3u8": "application/vnd.apple.mpegurl"][ext] ?? "video/mp4"
        let info = "http-get:*:\(mime):DLNA.ORG_OP=\(item.isLive ? "00" : "01");DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"
        let didl = """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="0" parentID="-1" restricted="1"><dc:title>\(Self.escape(item.name))</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="\(info)">\(Self.escape(address))</res></item></DIDL-Lite>
        """
        try? await send("Stop")   // certaines télés refusent une nouvelle vidéo sans arrêt préalable
        try await send("SetAVTransportURI", "<CurrentURI>\(Self.escape(address))</CurrentURI><CurrentURIMetaData>\(Self.escape(didl))</CurrentURIMetaData>")
        try await send("Play", "<Speed>1</Speed>")
    }

    private func starts() async throws -> Bool {
        for second in 1...15 {
            try await Task.sleep(for: .seconds(1))
            // Une télé qui ne sait pas donner son état : on lui fait confiance
            guard let r = try? await send("GetTransportInfo"), r.contains("CurrentTransportState") else { return true }
            if r.contains(">PLAYING<") { return true }
            if second >= 5, r.contains(">STOPPED<") || r.contains(">NO_MEDIA_PRESENT<") { return false }
        }
        return false
    }

    private static func refused(_ name: String) -> NSError {
        NSError(domain: "DLNA", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(name) n'arrive pas à lire cette vidéo. Essaie avec AirPlay."])
    }

    func resume() async throws { try await send("Play", "<Speed>1</Speed>") }
    func pause() async throws { try await send("Pause") }
    func stop() async throws { try await send("Stop") }

    @discardableResult private func send(_ action: String, _ args: String = "") async throws -> String {
        var r = URLRequest(url: control, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        r.setValue("\"\(Self.service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        r.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(Self.service)"><InstanceID>0</InstanceID>\(args)</u:\(action)></s:Body></s:Envelope>
        """.utf8)
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw Self.refused(name)
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Lit la fiche XML de l'appareil ; nil s'il ne sait pas lire de vidéo.
    init?(description xml: String, location: URL) {
        func tag(_ t: String, _ s: String) -> String? {
            guard let a = s.range(of: "<\(t)>"), let b = s.range(of: "</\(t)>", range: a.upperBound..<s.endIndex) else { return nil }
            return s[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "&amp;", with: "&")
        }
        guard let service = xml.components(separatedBy: "<service>").dropFirst().first(where: { $0.contains("service:AVTransport:") }),
              let path = tag("controlURL", service) else { return nil }
        let base = tag("URLBase", xml).flatMap(URL.init(string:)) ?? location
        guard let c = URL(string: path, relativeTo: base)?.absoluteURL else { return nil }
        name = tag("friendlyName", xml) ?? location.host ?? "Télé"
        control = c
    }
}

enum DLNA {
    /// iOS réserve la recherche « multicast » aux applis autorisées par Apple :
    /// on interroge donc une par une les adresses du réseau Wi-Fi.
    static func scan() async -> [DLNADevice] {
        let locations = await Task.detached(priority: .userInitiated) { probe() }.value
        return await withTaskGroup(of: DLNADevice?.self) { g in
            for l in locations {
                g.addTask {
                    guard let (d, _) = try? await URLSession.shared.data(for: URLRequest(url: l, timeoutInterval: 5)) else { return nil }
                    return DLNADevice(description: String(decoding: d, as: UTF8.self), location: l)
                }
            }
            var r = Set<DLNADevice>()
            for await d in g { if let d { r.insert(d) } }
            return r.sorted { $0.name < $1.name }
        }
    }

    private static func probe() -> Set<URL> {
        guard let me = wifiAddress() else { return [] }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let message = Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:service:AVTransport:1\r\n\r\n".utf8)
        var found = Set<URL>()
        for _ in 0..<2 {   // deux passages : le premier peut se perdre pendant la demande d'autorisation
            for host in UInt32(1)...254 {
                var a = sockaddr_in()
                a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
                a.sin_port = UInt16(1900).bigEndian
                a.sin_addr.s_addr = ((me & 0xFFFF_FF00) | host).bigEndian
                withUnsafePointer(to: &a) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                if host % 32 == 0 { usleep(5_000) }
            }
            let end = Date().addingTimeInterval(2.5)
            var buf = [UInt8](repeating: 0, count: 2048)
            while Date() < end {
                let n = recv(fd, &buf, buf.count, 0)
                if n > 0, let u = location(in: String(decoding: buf[0..<n], as: UTF8.self)) { found.insert(u) }
            }
        }
        return found
    }

    static func location(in reply: String) -> URL? {
        for l in reply.components(separatedBy: "\r\n") where l.lowercased().hasPrefix("location:") {
            return URL(string: l.dropFirst(9).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    static func wifiAddressText() -> String? {
        wifiAddress().map { a in [24, 16, 8, 0].map { String((a >> UInt32($0)) & 255) }.joined(separator: ".") }
    }

    /// Adresse IPv4 du Wi-Fi (en0), octets dans l'ordre de la machine
    private static func wifiAddress() -> UInt32? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var p = list
        while let i = p {
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), String(cString: i.pointee.ifa_name) == "en0" {
                return a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            p = i.pointee.ifa_next
        }
        return nil
    }
}

// MARK: - Chromecast (box et télés Android TV / Google TV)

struct CastDevice: Identifiable, Hashable {
    let name: String, endpoint: NWEndpoint
    var id: NWEndpoint { endpoint }

    /// « Freebox-Player-POP-0504c4bd… » -> « Freebox Player POP » quand la box ne donne pas son vrai nom
    static func readable(_ service: String) -> String {
        guard let r = service.range(of: "-[0-9a-fA-F]{20,}$", options: .regularExpression) else { return service }
        let n = service[..<r.lowerBound].replacingOccurrences(of: "-", with: " ")
        return n.isEmpty ? service : n
    }
}

/// iOS endort une appli en arrière-plan, ce qui coupe la télécommande et le relais du direct.
/// Un son vide pendant la diffusion la garde éveillée, même iPhone verrouillé.
@MainActor final class KeepAwake {
    /// Appelé au retour dans l'appli si iOS l'a quand même endormie, avec la durée en secondes
    var onSleep: ((Int) -> Void)?
    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var lastBeat = Date(), slept = 0
    private var background = UIBackgroundTaskIdentifier.invalid

    func start() {
        guard player == nil else { return }
        player = try? AVAudioPlayer(data: Self.silence)
        player?.numberOfLoops = -1
        lastBeat = Date(); slept = 0
        play()
        // VLC, en s'arrêtant avec un peu de retard, coupe le son de toute l'appli : on vérifie en continu
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.beat() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        observe(UIApplication.didEnterBackgroundNotification) { me in
            // Quelques secondes de marge garanties par iOS, le temps de relancer le son si besoin
            me.endTask()
            me.background = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { me.endTask() } }
            me.play()
        }
        observe(UIApplication.willEnterForegroundNotification) { me in
            me.beat(); me.endTask()
            if me.slept > 0 { me.onSleep?(me.slept); me.slept = 0 }
        }
        observe(AVAudioSession.interruptionNotification) { me in me.beat() }
        observe(AVAudioSession.mediaServicesWereResetNotification) { me in
            me.player = try? AVAudioPlayer(data: Self.silence); me.player?.numberOfLoops = -1; me.play()
        }
    }

    func stop() {
        guard timer != nil else { return }
        timer?.invalidate(); timer = nil
        player?.stop(); player = nil
        observers.forEach(NotificationCenter.default.removeObserver); observers = []
        endTask()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    private func observe(_ n: Notification.Name, _ run: @escaping @MainActor (KeepAwake) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { run(self) } }
        })
    }

    private func beat() {
        let gap = Date().timeIntervalSince(lastBeat)
        lastBeat = Date()
        if gap > 5 { slept += Int(gap); Self.log("endormie \(Int(gap)) s") }
        if player?.isPlaying != true { Self.log("son relancé"); play() }
    }

    private func play() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try? s.setActive(true)
        if player?.play() != true { Self.log("son refusé") }
    }

    private func endTask() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background); background = .invalid
    }

    /// Essais automatiques seulement
    private static func log(_ t: String) {
        #if DEBUG
        guard UserDefaults.standard.string(forKey: "castTest") != nil else { return }
        let u = URL(fileURLWithPath: "/tmp/captures-ios/veille.txt")
        let old = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
        try? (old + "\(Date().formatted(date: .omitted, time: .standard)) \(t)\n").write(to: u, atomically: true, encoding: .utf8)
        #endif
    }

    /// Une seconde de silence au format WAV
    static let silence: Data = {
        let rate: UInt32 = 8_000, bytes: UInt32 = 16_000
        var d = Data()
        func text(_ t: String) { d.append(contentsOf: Array(t.utf8)) }
        func u32(_ v: UInt32) { for i: UInt32 in 0..<4 { d.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
        func u16(_ v: UInt16) { d.append(UInt8(truncatingIfNeeded: v)); d.append(UInt8(truncatingIfNeeded: v >> 8)) }
        text("RIFF"); u32(36 + bytes); text("WAVEfmt "); u32(16); u16(1); u16(1)
        u32(rate); u32(rate * 2); u16(2); u16(16); text("data"); u32(bytes)
        d.append(Data(count: Int(bytes)))
        return d
    }()
}

/// Cherche les Chromecast annoncés sur le Wi-Fi. Peut être relancé autant de fois que nécessaire.
final class CastBrowser {
    private var browser: NWBrowser?

    func start(_ found: @escaping ([CastDevice]) -> Void) {
        browser?.cancel()
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            found(results.compactMap { r in
                guard case .service(let service, _, _, _) = r.endpoint else { return nil }
                var name = CastDevice.readable(service)
                if case .bonjour(let txt) = r.metadata, let fn = txt["fn"], !fn.isEmpty { name = fn }
                return CastDevice(name: name, endpoint: r.endpoint)
            }.sorted { $0.name < $1.name })
        }
        b.start(queue: .main)
        browser = b
    }
    func stop() { browser?.cancel(); browser = nil }
}

/// Message du protocole Cast v2 (protobuf minimal : que des champs texte et deux entiers).
struct CastMessage: Equatable {
    var source = "sender-0", destination = "receiver-0", namespace = "", payload = ""

    func encoded() -> Data {
        var d = Data([0x08, 0x00])   // version du protocole
        func text(_ field: UInt8, _ s: String) {
            let b = Data(s.utf8)
            d.append(field << 3 | 2)
            var n = b.count
            while n > 127 { d.append(UInt8(n & 127) | 128); n >>= 7 }
            d.append(UInt8(n)); d.append(b)
        }
        text(2, source); text(3, destination); text(4, namespace)
        d.append(contentsOf: [0x28, 0x00])   // contenu de type texte
        text(6, payload)
        return d
    }

    init(destination: String = "receiver-0", namespace: String, payload: String) {
        self.destination = destination; self.namespace = namespace; self.payload = payload
    }

    init?(_ data: Data) {
        let b = [UInt8](data); var i = 0
        func varint() -> Int? {
            var r = 0, shift = 0
            while i < b.count, shift < 56 {
                let c = b[i]; i += 1; r |= Int(c & 127) << shift; shift += 7
                if c < 128 { return r }
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { return nil }
            switch key & 7 {
            case 0: guard varint() != nil else { return nil }
            case 2:
                guard let n = varint(), n >= 0, n <= b.count - i else { return nil }
                let s = String(decoding: b[i..<(i + n)], as: UTF8.self); i += n
                switch key >> 3 { case 2: source = s; case 3: destination = s; case 4: namespace = s; case 6: payload = s; default: break }
            default: return nil
            }
        }
    }
}

/// Une diffusion en cours : la box va chercher la vidéo elle-même, l'iPhone sert de télécommande.
/// Tout se passe sur la file principale.
final class CastSession {
    struct Attempt: Equatable { let url: String, mime: String }
    enum Event { case loading, playing(Bool), failed(String), note(String) }

    let device: CastDevice
    private let item: Item, attempts: [Attempt], proxy: CastProxy?
    private let onEvent: (Event) -> Void
    private var connection: NWConnection?
    private var timer: Timer?
    private var request = 1, loadRequest = 0, index = -1
    private var transport: String?, session: String?, mediaSession: Int?
    private var time = 0.0, started = false, attemptedAt = Date.distantPast, lastPong = Date(), closed = false
    private var errors = 0, errorCode = "", playingSince: Date?
    private var awaitingMedia = false, recovering = false, ready = false, resuming = false, retries = 0, connectedAt = Date()

    private static let app = "CC1AD845"   // lecteur vidéo standard de Google
    private static let ns = "urn:x-cast:com.google.cast."

    init(device: CastDevice, item: Item, onEvent: @escaping (Event) -> Void) {
        self.device = device; self.item = item; self.onEvent = onEvent
        proxy = CastProxy()
        attempts = Self.attempts(item, proxy: proxy)
    }

    /// Façons d'envoyer la vidéo, de la plus sûre à la moins sûre ; on passe à la suivante si la box refuse.
    static func attempts(_ item: Item, proxy: CastProxy?) -> [Attempt] {
        let hls = "application/x-mpegURL"
        var l: [Attempt] = []
        if let u = item.hls {
            // Le lecteur de Google exige des en-têtes que les serveurs IPTV n'envoient pas : l'iPhone relaie
            if let p = proxy?.address(for: u) { l.append(.init(url: p, mime: hls)) }
            l.append(.init(url: u.absoluteString, mime: hls))
        } else if let u = item.url {
            if u.pathExtension.lowercased() == "mkv" { l.append(.init(url: u.absoluteString, mime: "video/x-matroska")) }
            l.append(.init(url: u.absoluteString, mime: "video/mp4"))
            if let p = proxy?.address(for: u) { l.append(.init(url: p, mime: "video/mp4")) }
        }
        return l
    }

    func start() {
        connect()
        attemptedAt = Date()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func connect() {
        guard !closed else { return }
        onEvent(.loading)
        let tls = NWProtocolTLS.Options()
        // Les Chromecast ont tous un certificat « maison » : il n'y a pas d'autorité à vérifier
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, .main)
        let c = NWConnection(to: device.endpoint, using: NWParameters(tls: tls))
        connection = c
        ready = false; lastPong = Date(); connectedAt = Date()
        c.stateUpdateHandler = { [weak self, weak c] st in
            guard let self, let c, !self.closed, self.connection === c else { return }
            switch st {
            case .ready:
                self.ready = true; self.lastPong = Date(); self.connectedAt = Date()
                self.send("tp.connection", ["type": "CONNECT", "origin": [String: String]()])
                self.resuming = self.transport != nil
                if self.resuming { self.send("receiver", ["type": "GET_STATUS", "requestId": self.next()]) } else { self.launch() }
                self.receive(c)
            case .failed(let e): self.lost(e)
            default: break
            }
        }
        c.start(queue: .main)
    }

    private func launch() { send("receiver", ["type": "LAUNCH", "appId": Self.app, "requestId": next()]) }

    /// Liaison coupée (iPhone endormi, Wi-Fi, box…) : la vidéo continue souvent sur la télé, on se reconnecte et on reprend la main.
    private func lost(_ error: NWError?) {
        guard !closed, connection != nil else { return }
        let step = transport == nil ? "ouverture du lecteur" : started ? "lecture" : "chargement, essai \(index + 1) sur \(attempts.count)"
        let seconds = Int(Date().timeIntervalSince(connectedAt))
        onEvent(.note("liaison coupée après \(seconds) s\(error.map { " (\($0))" } ?? "")"))
        if ready, seconds > 60 { retries = 0 }
        connection?.stateUpdateHandler = nil
        connection?.cancel(); connection = nil; ready = false
        guard retries < 5 else {
            fail("\(device.name) coupe la connexion à chaque fois.\nDétail : \(step), \(seconds) s\(error.map { ", \($0)" } ?? "")")
            return
        }
        retries += 1
        onEvent(.loading)
        DispatchQueue.main.asyncAfter(deadline: .now() + min(Double(retries), 3)) { [weak self] in self?.connect() }
    }

    func setPlaying(_ on: Bool) { media(on ? "PLAY" : "PAUSE") }
    func jump(_ s: Double) { media("SEEK", ["currentTime": max(0, time + s)]) }

    func close() {
        guard !closed else { return }
        closed = true
        timer?.invalidate(); timer = nil
        proxy?.stop()
        guard let c = connection else { return }
        if let session { send("receiver", ["type": "STOP", "sessionId": session, "requestId": next()]) }
        c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }

    /// Retour dans l'appli : on reprend la main tout de suite, sans compter les échecs précédents
    func wake() {
        guard !closed else { return }
        retries = 0
        if connection != nil, Date().timeIntervalSince(lastPong) > 12 { lost(nil) }
    }

    private func next() -> Int { request += 1; return request }

    private func tick() {
        if connection != nil, Date().timeIntervalSince(lastPong) > 20 { lost(nil); return }
        guard ready else { return }
        send("tp.heartbeat", ["type": "PING"])
        if let transport, mediaSession != nil { send("media", ["type": "GET_STATUS", "requestId": next()], to: transport) }
        // Bloqué sur le logo : la box n'arrive pas à lire, on essaie autrement
        if !started, !recovering, Date().timeIntervalSince(attemptedAt) > 25 { advance("délai dépassé") }
    }

    private func media(_ type: String, _ extra: [String: Any] = [:]) {
        guard let transport, let mediaSession else { return }
        send("media", ["type": type, "mediaSessionId": mediaSession, "requestId": next()].merging(extra) { $1 }, to: transport)
    }

    private func advance(_ reason: String) {
        index += 1; attemptedAt = Date()
        guard let transport, let session else { fail("\(device.name) n'a pas ouvert son lecteur vidéo."); return }
        guard index < attempts.count else {
            fail("\(device.name) n'arrive pas à lire cette vidéo (\(reason)). Le format ou le son n'est sans doute pas pris en charge.")
            return
        }
        let a = attempts[index]
        let relay = a.url.contains("/v.") && a.url != item.url?.absoluteString && a.url != item.hls?.absoluteString
        onEvent(.note("essai \(index + 1)/\(attempts.count) \(relay ? "par l'iPhone" : "direct"), \(a.mime.split(separator: "/").last ?? "")\(time > 1 ? ", reprise à \(Int(time)) s" : "")"))
        var m: [String: Any] = ["contentId": a.url, "contentUrl": a.url, "contentType": a.mime, "streamType": item.isLive ? "LIVE" : "BUFFERED",
                                "metadata": ["metadataType": 0, "title": item.name]]
        if a.mime.contains("mpegURL") { m["hlsSegmentFormat"] = "ts"; m["hlsVideoSegmentFormat"] = "mpeg2_ts" }
        loadRequest = next(); mediaSession = nil
        var load: [String: Any] = ["type": "LOAD", "requestId": loadRequest, "sessionId": session, "media": m, "autoplay": true]
        if !item.isLive, time > 1 { load["currentTime"] = time }   // reprise après une coupure
        send("media", load, to: transport)
    }

    /// La box a planté en pleine lecture (flux coupé par le serveur, le plus souvent) : on relance au même endroit,
    /// une fois sous la même forme, puis sous les autres.
    private func recover() {
        let seconds = playingSince.map { Int(Date().timeIntervalSince($0)) } ?? 0
        onEvent(.note("erreur de la box après \(seconds) s\(errorCode.isEmpty ? "" : ", code \(errorCode)")"))
        if seconds > 60 { errors = 0 }
        errors += 1
        guard errors <= 6 else { fail("La lecture s'arrête sans cesse sur \(device.name)\(errorCode.isEmpty ? "" : " (code \(errorCode))")."); return }
        started = false; playingSince = nil; mediaSession = nil; attemptedAt = Date(); errorCode = ""
        index = errors % 2 == 1 ? max(-1, index - 1) : -1
        onEvent(.loading)
        // Beaucoup d'abonnements n'autorisent qu'une connexion : on laisse l'ancienne se fermer
        recovering = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.closed else { return }
            self.recovering = false
            if self.ready { self.advance("erreur de lecture") }
        }
    }

    /// La box n'a plus la vidéo après une reconnexion : on la renvoie, sous la même forme.
    private func reload() { started = false; index = max(-1, index - 1); advance("connexion coupée") }

    private func fail(_ message: String) {
        guard !closed else { return }
        close(); onEvent(.failed(message))
    }

    private func send(_ ns: String, _ json: [String: Any], to destination: String = "receiver-0") {
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { return }
        let m = CastMessage(destination: destination, namespace: Self.ns + ns, payload: String(decoding: body, as: UTF8.self)).encoded()
        var size = UInt32(m.count).bigEndian
        connection?.send(content: Data(bytes: &size, count: 4) + m, completion: .idempotent)
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] d, _, _, e in
            guard let self, !self.closed, self.connection === c else { return }
            guard let d, d.count == 4 else { self.lost(e); return }
            let n = d.reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n <= 1_000_000 else { self.fail("Réponse illisible de \(self.device.name)."); return }
            c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] d, _, _, _ in
                guard let self, !self.closed, self.connection === c else { return }
                if let d, let m = CastMessage(d) { self.handle(m) }
                if !self.closed { self.receive(c) }
            }
        }
    }

    private func handle(_ m: CastMessage) {
        lastPong = Date()
        guard let j = (try? JSONSerialization.jsonObject(with: Data(m.payload.utf8))) as? [String: Any], let type = j["type"] as? String else { return }
        switch type {
        case "PING": send("tp.heartbeat", ["type": "PONG"])
        case "CLOSE": if m.source == transport { fail("La lecture a été arrêtée sur \(device.name).") }
        case "LAUNCH_ERROR": fail("\(device.name) refuse d'ouvrir le lecteur vidéo.")
        case "RECEIVER_STATUS":
            let apps = (j["status"] as? [String: Any])?["applications"] as? [[String: Any]] ?? []
            if let a = apps.first(where: { $0["appId"] as? String == Self.app }), let t = a["transportId"] as? String, let s = a["sessionId"] as? String {
                if resuming {
                    resuming = false
                    if t == transport {
                        send("tp.connection", ["type": "CONNECT", "origin": [String: String]()], to: t)
                        mediaSession = nil; attemptedAt = Date(); awaitingMedia = true
                        send("media", ["type": "GET_STATUS", "requestId": next()], to: t)
                        return
                    }
                    transport = nil
                }
                guard transport == nil else { return }
                transport = t; session = s
                send("tp.connection", ["type": "CONNECT", "origin": [String: String]()], to: t)
                if index < 0 { advance("") } else { reload() }
            } else if resuming {
                resuming = false; transport = nil; session = nil; mediaSession = nil
                launch()
            } else if transport != nil { fail("La lecture a été arrêtée sur \(device.name).") }
        case "ERROR": if let c = j["detailedErrorCode"] as? Int { errorCode = String(c) }
        case "LOAD_FAILED", "LOAD_CANCELLED", "INVALID_REQUEST":
            if j["requestId"] as? Int == loadRequest, !started { advance("lecture refusée") }
        case "MEDIA_STATUS":
            guard let s = (j["status"] as? [[String: Any]])?.first else {
                if awaitingMedia { awaitingMedia = false; reload() }
                return
            }
            awaitingMedia = false
            if let id = s["mediaSessionId"] as? Int { mediaSession = id }
            if let t = s["currentTime"] as? Double, s["playerState"] as? String != "IDLE", t > 0 { time = t }   // remis à zéro en cas d'erreur
            switch s["playerState"] as? String {
            case "PLAYING":
                if playingSince == nil { playingSince = Date(); onEvent(.note("lecture")) }
                started = true; onEvent(.playing(true))
            case "PAUSED": started = true; onEvent(.playing(false))
            case "IDLE" where s["idleReason"] as? String == "ERROR":
                if recovering { break }
                if started { recover() }
                else if Date().timeIntervalSince(attemptedAt) > 1 { advance("erreur de lecture") }
            case "IDLE" where s["idleReason"] as? String == "FINISHED": if started { fail("Lecture terminée.") }
            default: break
            }
        default: break
        }
    }
}

/// Petit serveur sur l'iPhone : il va chercher la vidéo et la redonne à la box avec les en-têtes que Google exige.
/// Protégé par une clé au hasard dans l'adresse, et arrêté avec la diffusion.
final class CastProxy {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "adzo.proxy")
    private let key = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private let host: String
    private var port: UInt16 = 0

    init?() {
        guard let h = DLNA.wifiAddressText(), let l = try? NWListener(using: .tcp) else { return nil }
        host = h; listener = l
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { st in
            switch st { case .ready, .failed, .cancelled: ready.signal(); default: break }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { c.cancel(); return }
            c.start(queue: self.queue)
            self.read(c, Data())
        }
        l.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
        guard let p = l.port?.rawValue, p != 0 else { l.cancel(); return nil }
        port = p
    }
    func stop() { listener.cancel() }

    func address(for u: URL) -> String {
        let b = Data(u.absoluteString.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let ext = u.pathExtension.filter { $0.isLetter || $0.isNumber }
        return "http://\(host):\(port)/\(key)/\(b)/v.\(ext.isEmpty ? "ts" : ext)"
    }

    func target(path: String) -> URL? {
        let p = path.split(separator: "/")
        guard p.count == 3, p[0] == key else { return nil }
        var b = p[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b).flatMap { URL(string: String(decoding: $0, as: UTF8.self)) }
    }

    /// Réécrit une playlist HLS pour que chaque morceau repasse par l'iPhone.
    func rewrite(_ list: String, base: URL) -> String {
        func through(_ s: String) -> String { URL(string: s, relativeTo: base).map { address(for: $0.absoluteURL) } ?? s }
        return list.components(separatedBy: .newlines).map { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { return l }
            if !l.hasPrefix("#") { return through(l) }
            guard let a = l.range(of: "URI=\""), let b = l.range(of: "\"", range: a.upperBound..<l.endIndex) else { return l }
            return l.replacingCharacters(in: a.upperBound..<b.lowerBound, with: through(String(l[a.upperBound..<b.lowerBound])))
        }.joined(separator: "\n")
    }

    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] d, _, done, err in
            guard let self else { c.cancel(); return }
            let all = sofar + (d ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) { self.answer(c, String(decoding: all[..<end.lowerBound], as: UTF8.self)) }
            else if done || err != nil || all.count > 32_768 { c.cancel() }
            else { self.read(c, all) }
        }
    }

    private func answer(_ c: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
        guard first.count >= 2 else { c.cancel(); return }
        if first[0] == "OPTIONS" { Self.reply(c, 204, []); return }
        guard first[0] == "GET" || first[0] == "HEAD", let url = target(path: String(first[1])) else { Self.reply(c, 404, []); return }
        let range = lines.first { $0.lowercased().hasPrefix("range:") }.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        ProxyTransfer(c, url: url, method: String(first[0]), range: range, proxy: self).start()
    }

    static func head(_ status: Int, _ headers: [(String, String)]) -> Data {
        let all = headers + [("Access-Control-Allow-Origin", "*"), ("Access-Control-Allow-Headers", "*"),
                             ("Access-Control-Expose-Headers", "Content-Length, Content-Range"), ("Connection", "close"), ("transferMode.dlna.org", "Streaming")]
        return Data(("HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n" + all.map { "\($0.0): \($0.1)\r\n" }.joined() + "\r\n").utf8)
    }
    static func reply(_ c: NWConnection, _ status: Int, _ headers: [(String, String)], body: Data = Data()) {
        c.send(content: head(status, headers + [("Content-Length", String(body.count))]) + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}

/// Un téléchargement relayé. La session réseau garde l'objet en vie jusqu'à la fin.
private final class ProxyTransfer: NSObject, URLSessionDataDelegate {
    private let c: NWConnection, url: URL, method: String, range: String?, proxy: CastProxy
    private let queue = OperationQueue()
    private var task: URLSessionDataTask?, list: Data?, pending = 0, paused = false, answered = false

    init(_ c: NWConnection, url: URL, method: String, range: String?, proxy: CastProxy) {
        self.c = c; self.url = url; self.method = method; self.range = range; self.proxy = proxy
        queue.maxConcurrentOperationCount = 1
    }

    func start() {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = method
        r.setValue(Network.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range { r.setValue(range, forHTTPHeaderField: "Range") }
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: queue)
        let t = s.dataTask(with: r)
        task = t
        c.stateUpdateHandler = { st in
            switch st { case .failed, .cancelled: t.cancel(); default: break }
        }
        t.resume()
        s.finishTasksAndInvalidate()
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let h = r as? HTTPURLResponse, mime = (r.mimeType ?? "").lowercased(), ext = url.pathExtension.lowercased()
        if method == "GET", h?.statusCode == 200, mime.contains("mpegurl") || (ext == "m3u8" && !mime.hasPrefix("video/")) {
            list = Data()
        } else {
            var out = [("Content-Type", ext == "ts" ? "video/mp2t" : mime.isEmpty ? "video/mp4" : mime)]
            for k in ["Content-Length", "Content-Range", "Accept-Ranges"] { if let v = h?.value(forHTTPHeaderField: k) { out.append((k, v)) } }
            answered = true
            write(CastProxy.head(h?.statusCode ?? 502, out))
        }
        completionHandler(.allow)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
        if list != nil { list!.append(d); if list!.count > 5_000_000 { dataTask.cancel() } } else { write(d) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let list, error == nil {
            let text = proxy.rewrite(String(decoding: list, as: UTF8.self), base: task.response?.url ?? url)
            CastProxy.reply(c, 200, [("Content-Type", "application/x-mpegURL"), ("Cache-Control", "no-cache")], body: Data(text.utf8))
        } else if !answered { CastProxy.reply(c, 502, []) }
        else { c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [c] _ in c.cancel() }) }
    }

    /// Si la box lit moins vite que le serveur n'envoie, on met le téléchargement en pause.
    private func write(_ d: Data) {
        pending += d.count
        if pending > 8_000_000, !paused { paused = true; task?.suspend() }
        c.send(content: d, completion: .contentProcessed { [weak self] _ in
            self?.queue.addOperation {
                guard let self else { return }
                self.pending -= d.count
                if self.paused, self.pending < 2_000_000 { self.paused = false; self.task?.resume() }
            }
        })
    }
}
