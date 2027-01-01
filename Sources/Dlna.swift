import Foundation
import AVFoundation
import Combine

final class CastEngine: NSObject, ObservableObject {
    @Published var title: String = ""
    @Published var urlText: String = ""
    @Published var playing: Bool = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var hasItem: Bool = false
    @Published var speed: Double = 1.0

    let player = AVPlayer()
    private var observer: Any?
    private var endObserver: NSObjectProtocol?

    var onLog: ((String) -> Void)?

    override init() {
        super.init()
        player.automaticallyWaitsToMinimizeStalling = true
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                  queue: .main) { [weak self] time in
            guard let self = self else { return }
            self.position = time.seconds.isFinite ? max(0, time.seconds) : 0
            if let item = self.player.currentItem {
                let seconds = item.duration.seconds
                if seconds.isFinite && seconds > 0 {
                    self.duration = seconds
                }
            }
            self.playing = self.player.rate > 0.01
        }
    }

    func open(_ urlString: String, title: String) {
        guard let url = URL(string: urlString) else {
            onLog?("投屏地址看不懂：" + urlString)
            return
        }
        self.title = title
        self.urlText = urlString
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        position = 0
        duration = 0
        hasItem = true
        onLog?("投屏开始：" + urlString)
        player.play()
        playing = true
    }

    func play() {
        player.rate = Float(speed)
        playing = true
    }

    func setSpeed(_ value: Double) {
        speed = value
        if player.rate > 0.01 {
            player.rate = Float(value)
        }
    }

    func pause() {
        player.pause()
        playing = false
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        hasItem = false
        playing = false
        position = 0
        duration = 0
        title = ""
        urlText = ""
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: target)
        position = max(0, seconds)
    }

    func setVolume(_ value: Double) {
        player.volume = Float(max(0, min(1, value)))
    }

    var volumeValue: Double { Double(player.volume) }

    var transportState: String {
        if !hasItem { return "STOPPED" }
        return player.rate > 0.01 ? "PLAYING" : "PAUSED_PLAYBACK"
    }
}

final class DlnaRenderer {
    static let deviceType = "urn:schemas-upnp-org:device:MediaRenderer:1"

    let uuid: String
    private let engine: CastEngine
    private let portProvider: () -> Int
    private let ipProvider: () -> String
    private let nameProvider: () -> String
    private let logHandler: (String) -> Void

    private var fd: Int32 = -1
    private var running = false
    private var subscribers: [(sid: String, callback: String, seq: Int)] = []

    init(uuid: String,
         engine: CastEngine,
         port: @escaping () -> Int,
         ip: @escaping () -> String,
         name: @escaping () -> String,
         log: @escaping (String) -> Void) {
        self.uuid = uuid
        self.engine = engine
        self.portProvider = port
        self.ipProvider = ip
        self.nameProvider = name
        self.logHandler = log
    }

    var friendlyName: String { nameProvider() + "投屏助手" }

    private var base: String {
        "http://" + ipProvider() + ":" + String(portProvider())
    }

    private var location: String { base + "/dlna/desc.xml" }

    // MARK: - SSDP

    func start() {
        guard !running else { return }
        let socketFD = socket(AF_INET, SOCK_DGRAM, 0)
        guard socketFD >= 0 else {
            logHandler("SSDP socket 建不起来")
            return
        }
        var yes: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(bigEndian: UInt16(1900))
        address.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            logHandler("SSDP 1900 端口绑定失败（errno \(errno)）")
            close(socketFD)
            return
        }

        var mreq = ip_mreq()
        mreq.imr_multiaddr.s_addr = inet_addr("239.255.255.250")
        let local = ipProvider()
        let localValue = inet_addr(local)
        mreq.imr_interface.s_addr = localValue == INADDR_NONE ? INADDR_ANY : localValue
        let joined = setsockopt(socketFD, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq,
                                socklen_t(MemoryLayout<ip_mreq>.size))
        if joined != 0 {
            logHandler("加入 SSDP 组播失败（errno \(errno)），可能收不到 M-SEARCH")
        }

        var ttl: Int32 = 4
        setsockopt(socketFD, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<Int32>.size))

        fd = socketFD
        running = true
        logHandler("DLNA 渲染器已发布：" + friendlyName)

        notifyAlive()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.receiveLoop()
        }
    }

    func stop() {
        guard running else { return }
        notifyBye()
        running = false
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        logHandler("DLNA 渲染器已停止")
    }

    private func receiveLoop() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while running {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 1000)
            if ready <= 0 { continue }
            if !running { break }

            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPointer in
                    recvfrom(fd, &buffer, buffer.count, 0, sockPointer, &length)
                }
            }
            if received <= 0 { continue }
            let text = String(decoding: buffer[0..<received], as: UTF8.self)
            guard text.uppercased().hasPrefix("M-SEARCH") else { continue }
            let st = headerValue(text, "ST")
            guard let searchTarget = st else { continue }

            var replies: [(String, String)] = []
            if searchTarget == "ssdp:all" {
                replies.append((uuid + "::upnp:rootdevice", "upnp:rootdevice"))
                replies.append((uuid + "::" + DlnaRenderer.deviceType, DlnaRenderer.deviceType))
                replies.append((uuid, uuid))
            } else if searchTarget.lowercased() == DlnaRenderer.deviceType.lowercased()
                        || searchTarget == "upnp:rootdevice"
                        || searchTarget.lowercased() == "urn:schemas-upnp-org:service:avtransport:1"
                        || searchTarget.lowercased() == "urn:schemas-upnp-org:service:renderingcontrol:1"
                        || searchTarget.lowercased() == "urn:schemas-upnp-org:service:connectionmanager:1"
                        || searchTarget.lowercased() == uuid.lowercased() {
                replies.append((uuid + "::" + searchTarget, searchTarget))
            }

            for reply in replies {
                let payload = "HTTP/1.1 200 OK\r\n"
                    + "CACHE-CONTROL: max-age=1800\r\n"
                    + "EXT:\r\n"
                    + "LOCATION: " + location + "\r\n"
                    + "SERVER: iOS/17 UPnP/1.0 TVAgent/2.1\r\n"
                    + "ST: " + reply.1 + "\r\n"
                    + "USN: " + reply.0 + "\r\n\r\n"
                sendTo(from, payload)
            }
            if !replies.isEmpty {
                logHandler("回复 M-SEARCH st=" + searchTarget)
            }
        }
    }

    private func sendTo(_ target: sockaddr_in, _ payload: String) {
        var destination = target
        let bytes = Array(payload.utf8)
        _ = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPointer in
                sendto(fd, bytes, bytes.count, 0, sockPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private func sendMulticast(_ payload: String) {
        guard fd >= 0 else { return }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(bigEndian: UInt16(1900))
        address.sin_addr.s_addr = inet_addr("239.255.255.250")
        sendTo(address, payload)
    }

    private func notifyAlive() {
        let targets: [String] = ["upnp:rootdevice", DlnaRenderer.deviceType, uuid,
                                 "urn:schemas-upnp-org:service:AVTransport:1"]
        for target in targets {
            let usn = target == uuid ? uuid : uuid + "::" + target
            let payload = "NOTIFY * HTTP/1.1\r\n"
                + "HOST: 239.255.255.250:1900\r\n"
                + "CACHE-CONTROL: max-age=1800\r\n"
                + "LOCATION: " + location + "\r\n"
                + "NT: " + target + "\r\n"
                + "NTS: ssdp:alive\r\n"
                + "SERVER: iOS/17 UPnP/1.0 TVAgent/2.1\r\n"
                + "USN: " + usn + "\r\n\r\n"
            sendMulticast(payload)
        }
    }

    private func notifyBye() {
        let targets: [String] = ["upnp:rootdevice", DlnaRenderer.deviceType, uuid]
        for target in targets {
            let usn = target == uuid ? uuid : uuid + "::" + target
            let payload = "NOTIFY * HTTP/1.1\r\n"
                + "HOST: 239.255.255.250:1900\r\n"
                + "NT: " + target + "\r\n"
                + "NTS: ssdp:byebye\r\n"
                + "USN: " + usn + "\r\n\r\n"
            sendMulticast(payload)
        }
    }

    private func headerValue(_ text: String, _ name: String) -> String? {
        for line in text.components(separatedBy: "\r\n") {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                if key.lowercased() == name.lowercased() {
                    return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    // MARK: - 设备描述

    func descXml() -> String {
        let name = friendlyName
        return "<?xml version=\"1.0\"?>\n"
            + "<root xmlns=\"urn:schemas-upnp-org:device-1-0\">\n"
            + "<specVersion><major>1</major><minor>0</minor></specVersion>\n"
            + "<device>\n"
            + "<deviceType>" + DlnaRenderer.deviceType + "</deviceType>\n"
            + "<friendlyName>" + xmlEscape(name) + "</friendlyName>\n"
            + "<manufacturer>TVAgent</manufacturer>\n"
            + "<modelName>iPhone</modelName>\n"
            + "<UDN>" + uuid + "</UDN>\n"
            + "<serviceList>\n"
            + serviceTag("AVTransport", "urn:schemas-upnp-org:service:AVTransport:1", "avt")
            + serviceTag("RenderingControl", "urn:schemas-upnp-org:service:RenderingControl:1", "rct")
            + serviceTag("ConnectionManager", "urn:schemas-upnp-org:service:ConnectionManager:1", "cm")
            + "</serviceList>\n</device>\n</root>\n"
    }

    private func serviceTag(_ name: String, _ type: String, _ path: String) -> String {
        return "<service><serviceType>" + type + "</serviceType>"
            + "<serviceId>urn:upnp-org:serviceId:" + name + "</serviceId>"
            + "<SCPDURL>" + base + "/dlna/" + path + "scpd.xml</SCPDURL>"
            + "<controlURL>" + base + "/dlna/" + path + "</controlURL>"
            + "<eventSubURL>" + base + "/dlna/" + path + "/event</eventSubURL>"
            + "</service>\n"
    }

    func scpdXml(_ service: String) -> String {
        var actions = ""
        var variables: [String] = ["A_ARG_TYPE_InstanceID"]

        if service == "avt" {
            actions += action("SetAVTransportURI", [("InstanceID", "A_ARG_TYPE_InstanceID"),
                                                    ("CurrentURI", "AVTransportURI"),
                                                    ("CurrentURIMetaData", "AVTransportURIMetaData")], [])
            actions += action("SetNextAVTransportURI", [("InstanceID", "A_ARG_TYPE_InstanceID"),
                                                        ("NextURI", "AVTransportURI"),
                                                        ("NextURIMetaData", "AVTransportURIMetaData")], [])
            actions += action("GetMediaInfo", [("InstanceID", "A_ARG_TYPE_InstanceID")],
                              [("NrTracks", "NumberOfTracks"), ("MediaDuration", "CurrentMediaDuration"),
                               ("CurrentURI", "AVTransportURI"), ("CurrentURIMetaData", "AVTransportURIMetaData"),
                               ("NextURI", "AVTransportURI"), ("NextURIMetaData", "AVTransportURIMetaData"),
                               ("PlayMedium", "PlaybackStorageMedium"),
                               ("RecordMedium", "RecordStorageMedium"),
                               ("WriteStatus", "RecordMediumWriteStatus")])
            actions += action("GetTransportInfo", [("InstanceID", "A_ARG_TYPE_InstanceID")],
                              [("CurrentTransportState", "TransportState"),
                               ("CurrentTransportStatus", "TransportStatus"),
                               ("CurrentSpeed", "TransportPlaySpeed")])
            actions += action("GetPositionInfo", [("InstanceID", "A_ARG_TYPE_InstanceID")],
                              [("Track", "CurrentTrack"), ("TrackDuration", "CurrentTrackDuration"),
                               ("TrackMetaData", "CurrentTrackMetaData"),
                               ("TrackURI", "CurrentTrackURI"), ("RelTime", "RelativeTimePosition"),
                               ("AbsTime", "AbsoluteTimePosition"), ("RelCount", "Integer"),
                               ("AbsCount", "Integer")])
            actions += action("GetDeviceCapabilities", [("InstanceID", "A_ARG_TYPE_InstanceID")],
                              [("PlayMedia", "PossiblePlaybackStorageMedia"),
                               ("RecMedia", "PossibleRecordStorageMedia"),
                               ("RecQualityModes", "PossibleRecordQualityModes")])
            actions += action("GetTransportSettings", [("InstanceID", "A_ARG_TYPE_InstanceID")],
                              [("PlayMode", "CurrentPlayMode"), ("RecQualityMode", "CurrentRecordQualityMode")])
            actions += action("Stop", [("InstanceID", "A_ARG_TYPE_InstanceID")], [])
            actions += action("Play", [("InstanceID", "A_ARG_TYPE_InstanceID"), ("Speed", "TransportPlaySpeed")], [])
            actions += action("Pause", [("InstanceID", "A_ARG_TYPE_InstanceID")], [])
            actions += action("Seek", [("InstanceID", "A_ARG_TYPE_InstanceID"), ("Unit", "A_ARG_TYPE_SeekMode"),
                                       ("Target", "A_ARG_TYPE_SeekTarget")], [])
            actions += action("Next", [("InstanceID", "A_ARG_TYPE_InstanceID")], [])
            actions += action("Previous", [("InstanceID", "A_ARG_TYPE_InstanceID")], [])
            actions += action("GetCurrentTransportActions", [("InstanceID", "A_ARG_TYPE_InstanceID")],
                              [("Actions", "CurrentTransportActions")])
            actions += action("SetPlayMode", [("InstanceID", "A_ARG_TYPE_InstanceID"),
                                              ("NewPlayMode", "CurrentPlayMode")], [])

            variables += ["TransportState", "TransportStatus", "TransportPlaySpeed", "AVTransportURI",
                          "AVTransportURIMetaData", "CurrentTransportActions", "CurrentPlayMode",
                          "CurrentRecordQualityMode", "RecordStorageMedium", "PossiblePlaybackStorageMedia",
                          "PossibleRecordStorageMedia", "PossibleRecordQualityModes", "CurrentMediaDuration",
                          "RecordMediumWriteStatus", "CurrentTrack", "CurrentTrackDuration",
                          "CurrentTrackMetaData", "CurrentTrackURI", "RelativeTimePosition",
                          "AbsoluteTimePosition", "A_ARG_TYPE_SeekMode", "A_ARG_TYPE_SeekTarget", "Integer"]
        } else if service == "rct" {
            actions += action("GetVolume", [("InstanceID", "A_ARG_TYPE_InstanceID"), ("Channel", "A_ARG_TYPE_Channel")],
                              [("CurrentVolume", "Volume")])
            actions += action("SetVolume", [("InstanceID", "A_ARG_TYPE_InstanceID"), ("Channel", "A_ARG_TYPE_Channel"),
                                            ("DesiredVolume", "Volume")], [])
            actions += action("GetMute", [("InstanceID", "A_ARG_TYPE_InstanceID"), ("Channel", "A_ARG_TYPE_Channel")],
                              [("CurrentMute", "Mute")])
            actions += action("SetMute", [("InstanceID", "A_ARG_TYPE_InstanceID"), ("Channel", "A_ARG_TYPE_Channel"),
                                          ("DesiredMute", "Mute")], [])
            actions += action("ListPresets", [("InstanceID", "A_ARG_TYPE_InstanceID")],
                              [("CurrentPresetNameList", "PresetNameList")])
            actions += action("SelectPreset", [("InstanceID", "A_ARG_TYPE_InstanceID"),
                                               ("PresetName", "A_ARG_TYPE_PresetName")], [])

            variables += ["Volume", "Mute", "A_ARG_TYPE_Channel", "PresetNameList", "A_ARG_TYPE_PresetName"]
        } else {
            actions += action("GetProtocolInfo", [], [("Source", "SourceProtocolInfo"),
                                                      ("Sink", "SinkProtocolInfo")])
            actions += action("GetCurrentConnectionIDs", [], [("ConnectionIDs", "CurrentConnectionIDs")])
            actions += action("GetCurrentConnectionInfo", [("ConnectionID", "A_ARG_TYPE_ConnectionID")],
                              [("RcsID", "A_ARG_TYPE_RcsID"),
                               ("AVTransportID", "A_ARG_TYPE_AVTransportID"),
                               ("ProtocolInfo", "A_ARG_TYPE_ProtocolInfo"),
                               ("PeerConnectionManager", "A_ARG_TYPE_ConnectionManager"),
                               ("PeerConnectionID", "A_ARG_TYPE_ConnectionID"),
                               ("Direction", "A_ARG_TYPE_Direction"),
                               ("Status", "A_ARG_TYPE_ConnectionStatus")])
            variables += ["SourceProtocolInfo", "SinkProtocolInfo", "CurrentConnectionIDs",
                          "A_ARG_TYPE_ConnectionStatus", "A_ARG_TYPE_ConnectionManager",
                          "A_ARG_TYPE_Direction", "A_ARG_TYPE_ProtocolInfo",
                          "A_ARG_TYPE_ConnectionID", "A_ARG_TYPE_AVTransportID", "A_ARG_TYPE_RcsID"]
        }

        var stateTable = ""
        var seen = Set<String>()
        for name in variables where !seen.contains(name) {
            seen.insert(name)
            stateTable += "<stateVariable sendEvents=\"no\"><name>" + name
                + "</name><dataType>string</dataType><allowedValueList><allowedValue>"
                + "NOT_IMPLEMENTED</allowedValue></allowedValueList></stateVariable>"
        }

        return "<?xml version=\"1.0\"?>\n"
            + "<scpd xmlns=\"urn:schemas-upnp-org:service-1-0\">"
            + "<specVersion><major>1</major><minor>0</minor></specVersion>"
            + "<actionList>" + actions + "</actionList>"
            + "<serviceStateTable>" + stateTable + "</serviceStateTable></scpd>\n"
    }

    private func action(_ name: String, _ inputs: [(String, String)], _ outputs: [(String, String)]) -> String {
        var text = "<action><name>" + name + "</name>"
        if !inputs.isEmpty {
            text += "<argumentList>"
            for item in inputs {
                text += "<argument><name>" + item.0 + "</name><direction>in</direction>"
                    + "<relatedStateVariable>" + item.1 + "</relatedStateVariable></argument>"
            }
            text += "</argumentList>"
        }
        if !outputs.isEmpty {
            text += "<argumentList>"
            for item in outputs {
                text += "<argument><name>" + item.0 + "</name><direction>out</direction>"
                    + "<relatedStateVariable>" + item.1 + "</relatedStateVariable></argument>"
            }
            text += "</argumentList>"
        }
        return text + "</action>"
    }

    // MARK: - HTTP 入口

    /// 返回 (contentType, extraHeaders, body)；不归 DLNA 管就返回 nil
    func handleHttp(method: String, path: String, headers: [String: String], body: String) -> (String, String, Data)? {
        guard path.hasPrefix("/dlna") else { return nil }

        if path.hasPrefix("/dlna/desc.xml") {
            return ("text/xml; charset=\"utf-8\"", "", Data(descXml().utf8))
        }
        if path.hasPrefix("/dlna/avtscpd.xml") {
            return ("text/xml; charset=\"utf-8\"", "", Data(scpdXml("avt").utf8))
        }
        if path.hasPrefix("/dlna/rctscpd.xml") {
            return ("text/xml; charset=\"utf-8\"", "", Data(scpdXml("rct").utf8))
        }
        if path.hasPrefix("/dlna/cmscpd.xml") {
            return ("text/xml; charset=\"utf-8\"", "", Data(scpdXml("cm").utf8))
        }

        if method == "SUBSCRIBE" {
            return subscribe(headers: headers)
        }
        if method == "UNSUBSCRIBE" {
            if let sid = headers["sid"] {
                subscribers.removeAll { $0.sid == sid }
            }
            return ("text/plain", "SID: " + (headers["sid"] ?? uuid) + "\r\n", Data())
        }

        if method == "POST" {
            return soap(path: path, headers: headers, body: body)
        }

        return ("text/plain; charset=utf-8", "", Data("dlna ok".utf8))
    }

    private func subscribe(headers: [String: String]) -> (String, String, Data) {
        let sid = headers["sid"]
        let finalSID = sid ?? ("uuid:" + UUID().uuidString)
        if let callback = headers["callback"] {
            let cleaned = callback.replacingOccurrences(of: "<", with: "")
                .replacingOccurrences(of: ">", with: "")
                .trimmingCharacters(in: .whitespaces)
            subscribers.removeAll { $0.sid == finalSID }
            subscribers.append((sid: finalSID, callback: cleaned, seq: 0))
            logHandler("控制端订阅事件：" + cleaned)
        }
        let extra = "SID: " + finalSID + "\r\nTIMEOUT: Second-1800\r\n"
        return ("text/xml; charset=\"utf-8\"", extra, Data())
    }

    private func soap(path: String, headers: [String: String], body: String) -> (String, String, Data) {
        let service = path.contains("/dlna/rct") ? "rct" : (path.contains("/dlna/cm") ? "cm" : "avt")
        let instance = service == "avt" ? "urn:schemas-upnp-org:service:AVTransport:1"
            : (service == "rct" ? "urn:schemas-upnp-org:service:RenderingControl:1"
               : "urn:schemas-upnp-org:service:ConnectionManager:1")

        var action = ""
        if let raw = headers["soapaction"] {
            var trimmed = raw.replacingOccurrences(of: "\"", with: "")
            if let hash = trimmed.firstIndex(of: "#") {
                trimmed = String(trimmed[trimmed.index(after: hash)...])
            }
            if let colon = trimmed.lastIndex(of: ":") {
                trimmed = String(trimmed[trimmed.index(after: colon)...])
            }
            action = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if action.isEmpty, let name = firstTagName(body) {
            action = name
        }
        logHandler("SOAP " + service + " / " + action)

        var inner = ""
        switch action {
        case "SetAVTransportURI":
            let uri = unescape(tag(body, "CurrentURI"))
            let meta = unescape(tag(body, "CurrentURIMetaData"))
            var title = unescape(tag(meta, "dc:title"))
            if title.isEmpty { title = unescape(tag(meta, "title")) }
            if !uri.isEmpty {
                DispatchQueue.main.async {
                    self.engine.open(uri, title: title)
                }
            }
        case "SetNextAVTransportURI":
            break
        case "Play":
            DispatchQueue.main.async { self.engine.play() }
            notifyTransportChange()
        case "Pause":
            DispatchQueue.main.async { self.engine.pause() }
            notifyTransportChange()
        case "Stop":
            DispatchQueue.main.async { self.engine.stop() }
            notifyTransportChange()
        case "Seek":
            let target = tag(body, "Target")
            let unit = tag(body, "Unit").uppercased()
            if unit == "TRACK_NR" {
                DispatchQueue.main.async { self.engine.seek(to: 0) }
            } else {
                let seconds = parseTime(target)
                DispatchQueue.main.async { self.engine.seek(to: Double(seconds) / 1000.0) }
            }
        case "Next", "Previous":
            break
        case "SetPlayMode":
            break
        case "GetTransportInfo":
            inner = element("CurrentTransportState", engine.transportState)
                + element("CurrentTransportStatus", "OK")
                + element("CurrentSpeed", "1")
        case "GetPositionInfo":
            let durationMs = Int(engine.duration * 1000)
            let positionMs = Int(engine.position * 1000)
            inner = element("Track", engine.hasItem ? "1" : "0")
                + element("TrackDuration", hms(durationMs))
                + element("TrackMetaData", "")
                + element("TrackURI", xmlEscape(engine.urlText))
                + element("RelTime", hms(positionMs))
                + element("AbsTime", hms(positionMs))
                + element("RelCount", "0") + element("AbsCount", "0")
        case "GetMediaInfo":
            inner = element("NrTracks", engine.hasItem ? "1" : "0")
                + element("MediaDuration", hms(Int(engine.duration * 1000)))
                + element("CurrentURI", xmlEscape(engine.urlText))
                + element("CurrentURIMetaData", "")
                + element("NextURI", "") + element("NextURIMetaData", "")
                + element("PlayMedium", "NETWORK") + element("RecordMedium", "NOT_IMPLEMENTED")
                + element("WriteStatus", "NOT_IMPLEMENTED")
        case "GetTransportSettings":
            inner = element("PlayMode", "NORMAL") + element("RecQualityMode", "NOT_IMPLEMENTED")
        case "GetDeviceCapabilities":
            inner = element("PlayMedia", "NETWORK") + element("RecMedia", "NOT_IMPLEMENTED")
                + element("RecQualityModes", "NOT_IMPLEMENTED")
        case "GetCurrentTransportActions":
            inner = element("Actions", "Play,Pause,Stop,Seek")
        case "GetProtocolInfo":
            inner = element("Source", "")
                + element("Sink", "http-get:*:video/mp4:*,http-get:*:application/vnd.apple.mpegurl:*,"
                           + "http-get:*:application/x-mpegurl:*,http-get:*:video/quicktime:*,"
                           + "http-get:*:video/x-matroska:*,http-get:*:audio/mpeg:*,"
                           + "http-get:*:audio/mp4:*,http-get:*:image/jpeg:*,http-get:*:*:*")
        case "GetVolume":
            inner = element("CurrentVolume", String(Int(engine.volumeValue * 100)))
        case "SetVolume":
            let volumeText = tag(body, "DesiredVolume")
            if let value = Double(volumeText.trimmingCharacters(in: .whitespaces)) {
                DispatchQueue.main.async { self.engine.setVolume(value / 100.0) }
            }
        case "GetMute":
            inner = element("CurrentMute", "0")
        case "SetMute":
            break
        case "ListPresets":
            inner = element("CurrentPresetNameList", "FactoryDefaults")
        case "GetCurrentConnectionIDs":
            inner = element("ConnectionIDs", "0")
        case "GetCurrentConnectionInfo":
            inner = element("RcsID", "0") + element("AVTransportID", "0") + element("ProtocolInfo", "")
                + element("PeerConnectionManager", "") + element("PeerConnectionID", "-1")
                + element("Direction", "Input") + element("Status", "OK")
        default:
            inner = ""
        }

        let response = "<?xml version=\"1.0\"?>\n"
            + "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" "
            + "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            + "<s:Body><u:" + action + "Response xmlns:u=\"" + instance + "\">"
            + inner
            + "</u:" + action + "Response></s:Body></s:Envelope>"
        return ("text/xml; charset=\"utf-8\"", "EXT:\r\n", Data(response.utf8))
    }

    // MARK: - GENA 事件

    func notifyTransportChange() {
        guard !subscribers.isEmpty else { return }
        let state = engine.transportState
        let inner = "<Event xmlns=\"urn:schemas-upnp-org:metadata-1-0/AVT/\">"
            + "<InstanceID val=\"0\">"
            + "<TransportState val=\"" + state + "\"/>"
            + "<CurrentTransportActions val=\"Play,Pause,Stop,Seek\"/>"
            + "</InstanceID></Event>"
        let payload = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
            + "<e:propertyset xmlns:e=\"urn:schemas-upnp-org:event-1-0\">"
            + "<e:property><LastChange>" + xmlEscape(inner) + "</LastChange></e:property>"
            + "</e:propertyset>"

        for index in subscribers.indices {
            subscribers[index].seq += 1
            let sid = subscribers[index].sid
            let callback = subscribers[index].callback
            let seq = subscribers[index].seq
            guard let url = URL(string: callback) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "NOTIFY"
            request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
            request.setValue("upnp:event", forHTTPHeaderField: "NT")
            request.setValue("upnp:propchange", forHTTPHeaderField: "NTS")
            request.setValue(sid, forHTTPHeaderField: "SID")
            request.setValue(String(seq), forHTTPHeaderField: "SEQ")
            request.httpBody = Data(payload.utf8)
            URLSession.shared.dataTask(with: request).resume()
        }
    }

    // MARK: - 小工具

    private func tag(_ text: String, _ name: String) -> String {
        let open = "<" + name + ">"
        let close = "</" + name + ">"
        guard let start = text.range(of: open) else {
            let openAttr = "<" + name + " "
            if let startAttr = text.range(of: openAttr),
               let endQuote = text.range(of: "\"", range: startAttr.upperBound..<text.endIndex) {
                return String(text[startAttr.upperBound..<endQuote.lowerBound])
            }
            return ""
        }
        guard let end = text.range(of: close, range: start.upperBound..<text.endIndex) else { return "" }
        return String(text[start.upperBound..<end.lowerBound])
    }

    private func firstTagName(_ body: String) -> String? {
        guard let start = body.range(of: "<u:") else { return nil }
        let rest = body[start.upperBound...]
        guard let end = rest.firstIndex(of: ">") else { return nil }
        var name = String(rest[..<end])
        if let space = name.firstIndex(of: " ") { name = String(name[..<space]) }
        if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
        return name.isEmpty ? nil : name
    }

    private func xmlEscape(_ text: String) -> String {
        return text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func unescape(_ text: String) -> String {
        return text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private func element(_ name: String, _ value: String) -> String {
        return "<" + name + ">" + value + "</" + name + ">"
    }

    private func hms(_ milliseconds: Int) -> String {
        let total = max(0, milliseconds / 1000)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    private func parseTime(_ text: String) -> Int {
        let parts = text.split(separator: ":").map { Int($0) ?? 0 }
        if parts.count == 3 { return (parts[0] * 3600 + parts[1] * 60 + parts[2]) * 1000 }
        if parts.count == 2 { return (parts[0] * 60 + parts[1]) * 1000 }
        return 0
    }
}
