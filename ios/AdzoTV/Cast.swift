import Foundation

/// Télé (ou box) DLNA : elle va chercher la vidéo elle-même à l'adresse qu'on lui donne.
struct DLNADevice: Identifiable, Hashable {
    let name: String, control: URL
    var id: URL { control }
    private static let service = "urn:schemas-upnp-org:service:AVTransport:1"

    func play(_ item: Item) async throws {
        guard let url = item.url else { return }
        let mime = ["mkv": "video/x-matroska", "avi": "video/x-msvideo", "ts": "video/mpeg", "m3u8": "application/vnd.apple.mpegurl"][url.pathExtension.lowercased()] ?? "video/mp4"
        let didl = """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="0" parentID="-1" restricted="1"><dc:title>\(Self.escape(item.name))</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="http-get:*:\(mime):*">\(Self.escape(url.absoluteString))</res></item></DIDL-Lite>
        """
        try? await send("Stop")   // certaines télés refusent une nouvelle vidéo sans arrêt préalable
        try await send("SetAVTransportURI", "<CurrentURI>\(Self.escape(url.absoluteString))</CurrentURI><CurrentURIMetaData>\(Self.escape(didl))</CurrentURIMetaData>")
        try await send("Play", "<Speed>1</Speed>")
    }
    func resume() async throws { try await send("Play", "<Speed>1</Speed>") }
    func pause() async throws { try await send("Pause") }
    func stop() async throws { try await send("Stop") }

    private func send(_ action: String, _ args: String = "") async throws {
        var r = URLRequest(url: control, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        r.setValue("\"\(Self.service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        r.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(Self.service)"><InstanceID>0</InstanceID>\(args)</u:\(action)></s:Body></s:Envelope>
        """.utf8)
        let (_, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "DLNA", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(name) a refusé cette vidéo (format non pris en charge ?)"])
        }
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
