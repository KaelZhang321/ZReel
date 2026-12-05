import Darwin
import Foundation

public struct DLNADevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let friendlyName: String
    public let locationURL: URL
    public let controlURL: URL

    public init(id: String, friendlyName: String, locationURL: URL, controlURL: URL) {
        self.id = id
        self.friendlyName = friendlyName
        self.locationURL = locationURL
        self.controlURL = controlURL
    }
}

/// Discovers LAN DLNA/UPnP MediaRenderers via SSDP multicast (`239.255.255.250:1900`)
/// and casts local or `zreel-engine` HTTP streams using SOAP `AVTransport:1`.
public enum DLNACastService {
    public static let avTransportURN = "urn:schemas-upnp-org:service:AVTransport:1"

    /// Returns the Mac's primary non-loopback IPv4 LAN address for building TV-reachable stream URLs.
    public static func localLANIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String? = nil
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuf,
                socklen_t(hostBuf.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard rc == 0 else { continue }
            let ip = String(cString: hostBuf)
            let iface = String(cString: current.pointee.ifa_name)
            if iface == "en0" || iface == "en1" {
                return ip
            }
            if fallback == nil { fallback = ip }
        }
        return fallback
    }

    /// Sends an SSDP M-SEARCH multicast probe and collects unique UPnP AVTransport renderers on the LAN.
    public static func discoverDevices(timeoutSeconds: TimeInterval = 2.0) async -> [DLNADevice] {
        let locations = await Task.detached(priority: .userInitiated) {
            performSSDPSearch(timeoutSeconds: timeoutSeconds)
        }.value

        var devices: [DLNADevice] = []
        for loc in locations {
            if let dev = await fetchDeviceDescription(locationURL: loc) {
                devices.append(dev)
            }
        }
        return devices
    }

    public static func cast(streamURL: URL, title: String, to device: DLNADevice) async throws {
        let setBody = buildSetAVTransportURISoapBody(streamURL: streamURL.absoluteString, title: title)
        try await sendSOAPAction(
            controlURL: device.controlURL,
            action: "SetAVTransportURI",
            body: setBody
        )
        let playBody = buildPlaySoapBody()
        try await sendSOAPAction(
            controlURL: device.controlURL,
            action: "Play",
            body: playBody
        )
    }

    public static func stop(on device: DLNADevice) async throws {
        let stopBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:Stop xmlns:u="\(avTransportURN)"><InstanceID>0</InstanceID></u:Stop>
          </s:Body>
        </s:Envelope>
        """
        try await sendSOAPAction(controlURL: device.controlURL, action: "Stop", body: stopBody)
    }

    public static func buildSetAVTransportURISoapBody(streamURL: String, title: String) -> String {
        let escURL = xmlEscape(streamURL)
        let escTitle = xmlEscape(title)
        let didl = """
        &lt;DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"&gt;&lt;item id="0" parentID="-1" restricted="1"&gt;&lt;dc:title&gt;\(escTitle)&lt;/dc:title&gt;&lt;upnp:class&gt;object.item.videoItem&lt;/upnp:class&gt;&lt;res protocolInfo="http-get:*:video/*:*"&gt;\(escURL)&lt;/res&gt;&lt;/item&gt;&lt;/DIDL-Lite&gt;
        """
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:SetAVTransportURI xmlns:u="\(avTransportURN)">
              <InstanceID>0</InstanceID>
              <CurrentURI>\(escURL)</CurrentURI>
              <CurrentURIMetaData>\(didl)</CurrentURIMetaData>
            </u:SetAVTransportURI>
          </s:Body>
        </s:Envelope>
        """
    }

    public static func buildPlaySoapBody() -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:Play xmlns:u="\(avTransportURN)">
              <InstanceID>0</InstanceID>
              <Speed>1</Speed>
            </u:Play>
          </s:Body>
        </s:Envelope>
        """
    }

    public static func parseSSDPResponseLocation(_ responseText: String) -> URL? {
        for rawLine in responseText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("location:") {
                let value = line.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                return URL(string: value)
            }
        }
        return nil
    }

    public static func parseDeviceDescriptionXML(_ xmlData: Data, locationURL: URL) -> DLNADevice? {
        guard let xml = String(data: xmlData, encoding: .utf8) else { return nil }
        let friendlyName = extractXMLTag("friendlyName", from: xml) ?? locationURL.host ?? "DLNA 设备"

        guard let serviceRange = xml.range(of: avTransportURN) else { return nil }
        let afterService = String(xml[serviceRange.upperBound...])
        guard let controlPath = extractXMLTag("controlURL", from: afterService) else { return nil }

        let resolvedControl: URL?
        if controlPath.lowercased().hasPrefix("http://") || controlPath.lowercased().hasPrefix("https://") {
            resolvedControl = URL(string: controlPath)
        } else {
            var base = URLComponents(url: locationURL, resolvingAgainstBaseURL: false)
            base?.path = controlPath.hasPrefix("/") ? controlPath : "/\(controlPath)"
            base?.query = nil
            resolvedControl = base?.url
        }
        guard let controlURL = resolvedControl else { return nil }

        return DLNADevice(
            id: locationURL.absoluteString,
            friendlyName: friendlyName,
            locationURL: locationURL,
            controlURL: controlURL
        )
    }

    private static func fetchDeviceDescription(locationURL: URL) async -> DLNADevice? {
        var req = URLRequest(url: locationURL)
        req.timeoutInterval = 3.0
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        return parseDeviceDescriptionXML(data, locationURL: locationURL)
    }

    private static func sendSOAPAction(controlURL: URL, action: String, body: String) async throws {
        var req = URLRequest(url: controlURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 8.0
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(avTransportURN)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = body.data(using: .utf8)

        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("DLNA 设备拒绝指令 \(action)（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
    }

    private static func performSSDPSearch(timeoutSeconds: TimeInterval) -> [URL] {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { Darwin.close(fd) }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        let probe = [
            "M-SEARCH * HTTP/1.1",
            "HOST: 239.255.255.250:1900",
            "MAN: \"ssdp:discover\"",
            "MX: 2",
            "ST: \(avTransportURN)",
            "",
            ""
        ].joined(separator: "\r\n")

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = in_port_t(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &dest.sin_addr)

        let probeBytes = Array(probe.utf8)
        _ = withUnsafePointer(to: &dest) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                sendto(fd, probeBytes, probeBytes.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var seen = Set<URL>()
        var buf = [UInt8](repeating: 0, count: 4096)

        while Date() < deadline {
            let remainingMs = Int32(max(10, deadline.timeIntervalSinceNow * 1000))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, remainingMs)
            if ready <= 0 { break }
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0, let text = String(bytes: buf[..<n], encoding: .utf8),
               let loc = parseSSDPResponseLocation(text) {
                seen.insert(loc)
            }
        }
        return Array(seen)
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let open = xml.range(of: "<\(tag)>"),
              let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
