import Foundation
import Network
import UIKit
import Darwin

final class AgentServer: ObservableObject {
    @Published var running = false
    @Published var events: [String] = []
    @Published var deviceName: String
    @Published var ipText: String = "—"
    @Published var macText: String = "—"
    @Published var modelText: String = "iPhone"

    let httpPort: Int = 8765
    let discoverPort: Int = 8767
    let version = "1.7"
    let cast = RemoteCastHub()
    let castEngine = CastEngine()
    let smb = SmbBrowser()
    lazy var dlna = DlnaRenderer(uuid: AgentServer.dlnaUUID(),
                                 engine: castEngine,
                                 port: { self.httpPort },
                                 ip: { self.ipText },
                                 name: { self.deviceName },
                                 log: { [weak self] text in self?.log(text) })

    private var listener: NWListener?
    private let httpQueue = DispatchQueue(label: "tvagent.http")
    private let smbQueue = DispatchQueue(label: "tvagent.smb")
    private let udpQueue = DispatchQueue(label: "tvagent.udp")
    private var udpFD: Int32 = -1
    private var stopFlag = false
    private var httpCount = 0
    private let logQueue = DispatchQueue(label: "tvagent.log")

    init() {
        deviceName = UserDefaults.standard.string(forKey: "agentName") ?? "电视助手"
        ipText = AgentServer.localIP()
        macText = AgentServer.makeMAC()
        modelText = AgentServer.machineName()
    }

    // MARK: - 日志

    func log(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = formatter.string(from: Date()) + "  " + text
        let fileLine = line
        logQueue.async { AgentServer.appendLogFile(fileLine) }
        DispatchQueue.main.async {
            self.events.append(line)
            if self.events.count > 200 {
                self.events.removeFirst(self.events.count - 200)
            }
        }
    }

    // MARK: - 启停

    func start() {
        guard !running else { return }
        ipText = AgentServer.localIP()
        stopFlag = false
        startHTTP()
        startUDP()
        dlna.start()
        DispatchQueue.main.async { self.running = true }
        log("服务已启动：HTTP \(httpPort) / 发现 \(discoverPort)")
    }

    func stop() {
        stopFlag = true
        listener?.cancel()
        listener = nil
        if udpFD >= 0 {
            close(udpFD)
            udpFD = -1
        }
        dlna.stop()
        DispatchQueue.main.async { self.running = false }
        log("服务已停止")
    }

    func toggle() {
        if running { stop() } else { start() }
    }

    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            log("名字不能为空")
            return
        }
        deviceName = trimmed
        UserDefaults.standard.set(trimmed, forKey: "agentName")
        log("设备名改成 " + trimmed)
    }

    // MARK: - HTTP 8765

    private func startHTTP() {
        guard let port = NWEndpoint.Port(rawValue: UInt16(httpPort)) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        do {
            let newListener = try NWListener(using: params, on: port)
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                if case let .failed(error) = state {
                    self?.log("HTTP 监听失败：\(error.localizedDescription)")
                }
            }
            newListener.start(queue: httpQueue)
            listener = newListener
        } catch {
            log("HTTP 启动失败：\(error.localizedDescription)")
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: httpQueue)
        pump(connection, Data())
    }

    private func pump(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var collected = buffer
            if let data = data { collected.append(data) }

            if let request = AgentServer.parseRequest(collected) {
                self.dispatch(connection, request)
                return
            }
            if isComplete || error != nil || collected.count > 262144 {
                connection.cancel()
                return
            }
            self.pump(connection, collected)
        }
    }

    private struct HttpRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: String
    }

    private static func parseRequest(_ data: Data) -> HttpRequest? {
        let marker = Data([13, 10, 13, 10])
        guard let range = data.range(of: marker) else { return nil }
        let headData = data.subdata(in: 0..<range.lowerBound)
        guard let head = String(data: headData, encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        guard let start = lines.first else { return nil }
        let parts = start.components(separatedBy: " ")
        guard parts.count >= 2 else { return nil }
        let method = parts[0].uppercased()
        let path = parts[1]

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let bodyStart = range.upperBound
        var need = 0
        if let lengthText = headers["content-length"], let length = Int(lengthText) {
            need = length
        }
        if need > 0 {
            if data.count - bodyStart < need { return nil }
            let bodyData = data.subdata(in: bodyStart..<(bodyStart + need))
            let body = String(data: bodyData, encoding: .utf8) ?? ""
            return HttpRequest(method: method, path: path, headers: headers, body: body)
        }
        return HttpRequest(method: method, path: path, headers: headers, body: "")
    }

    private func dispatch(_ connection: NWConnection, _ request: HttpRequest) {
        httpCount += 1

        if let dlnaReply = dlna.handleHttp(method: request.method,
                                           path: request.path,
                                           headers: request.headers,
                                           body: request.body) {
            send(connection, type: dlnaReply.0, extra: dlnaReply.1, body: dlnaReply.2)
            return
        }

        if request.path.hasPrefix("/smb/play") {
            handleStream(connection, request)
            return
        }

        let payload = response(for: request.path)
        send(connection, type: payload.type, extra: "", body: payload.body)
    }

    private func send(_ connection: NWConnection, type: String, extra: String, body: Data) {
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: " + type + "\r\n"
        header += "Content-Length: " + String(body.count) + "\r\n"
        header += extra
        header += "Connection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(body)
        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func response(for path: String) -> (type: String, body: Data) {
        let jsonType = "application/json; charset=utf-8"
        // 远程投屏（跨网）：/remote/* 交给 RemoteCastHub
        if let r = cast.handle(path: path, port: httpPort) {
            return r
        }
        if path.hasPrefix("/ping") {
            log("遥控器来 ping 了")
            let text = "{\"ok\":true,\"overlay\":true,\"model\":\"" + modelText
                + "\",\"mac\":\"" + macText.uppercased() + "\",\"ver\":\"" + version
                + "\",\"type\":\"phone\"}"
            return (jsonType, Data(text.utf8))
        }
        if path.hasPrefix("/apps") {
            log("遥控器要应用列表（iOS 不给）")
            return (jsonType, Data("{\"apps\":[]}".utf8))
        }
        if path.hasPrefix("/launch") {
            log("遥控器要打开 App：iOS 不允许")
            return (jsonType, Data("{\"ok\":false,\"reason\":\"iOS 不能启动别的 App\"}".utf8))
        }
        if path.hasPrefix("/power") {
            log("遥控器要关机：iOS 不支持")
            return (jsonType, Data("{\"ok\":false,\"reason\":\"iOS 不支持关机\"}".utf8))
        }
        if path.hasPrefix("/icon") {
            return ("text/plain; charset=utf-8", Data("no icon".utf8))
        }
        if path.hasPrefix("/files") {
            log("浏览器访问文件共享")
            return fileResponse(path)
        }
        return (jsonType, Data("{\"ok\":true,\"agent\":\"ios\"}".utf8))
    }

    private func fileResponse(_ rawPath: String) -> (type: String, body: Data) {
        let plain = "text/plain; charset=utf-8"
        var rel = rawPath
        if rel.hasPrefix("/files") {
            rel = String(rel.dropFirst("/files".count))
        }
        if let cut = rel.firstIndex(of: "?") {
            rel = String(rel[..<cut])
        }
        if let decoded = rel.removingPercentEncoding {
            rel = decoded
        }
        while rel.hasPrefix("/") {
            rel = String(rel.dropFirst())
        }
        if rel.contains("..") {
            return (plain, Data("bad path".utf8))
        }

        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let target = base.appendingPathComponent(rel)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) else {
            return (plain, Data("not found".utf8))
        }

        if isDirectory.boolValue {
            let folder = rel.isEmpty ? "" : rel + "/"
            let items = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []
            var html = "<!doctype html><meta charset='utf-8'><title>" + folder + "</title>"
            html += "<body style='background:#0b0e14;color:#e8eefc;font:16px -apple-system'>"
            html += "<h3>电视助手 · 文件</h3><p style='color:#9aa7bc'>/" + folder + "</p><ul>"
            if !rel.isEmpty {
                html += "<li><a style='color:#8fb5ff' href='/files/'>返回上一级</a></li>"
            }
            for name in items.sorted() {
                html += "<li><a style='color:#8fb5ff' href='/files/" + folder + name + "'>" + name + "</a></li>"
            }
            html += "</ul></body>"
            return ("text/html; charset=utf-8", Data(html.utf8))
        }

        let data = (try? Data(contentsOf: target)) ?? Data()
        return ("application/octet-stream", data)
    }

    private func discoveryReply() -> String {
        return "{\"svc\":\"tvremote\",\"type\":\"phone\",\"name\":\"" + deviceName
            + "\",\"mac\":\"" + macText.uppercased() + "\",\"port\":" + String(httpPort)
            + ",\"caps\":[],\"ver\":\"" + version + "\"}"
    }

    // MARK: - UDP 8767

    private func startUDP() {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            log("UDP socket 创建失败")
            return
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(bigEndian: UInt16(discoverPort))
        address.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            log("UDP 端口 \(discoverPort) 绑定失败")
            close(fd)
            return
        }

        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        udpFD = fd

        udpQueue.async { [weak self] in
            guard let self = self else { return }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while !self.stopFlag && self.udpFD >= 0 {
                var from = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buffer, buffer.count, 0, $0, &length)
                    }
                }
                if count <= 0 {
                    continue
                }
                let text = String(decoding: buffer[0..<count], as: UTF8.self)
                if !text.contains("TVREMOTE_DISCOVER") {
                    continue
                }
                let reply = Array(self.discoveryReply().utf8)
                _ = withUnsafePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, reply, reply.count, 0, $0, length)
                    }
                }
                self.log("收到遥控器发现请求，已回复")
            }
        }
    }

    // MARK: - 设备信息

    static func localIP() -> String {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return "—" }
        defer { freeifaddrs(pointer) }
        var fallback = "—"
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = current {
            let flags = Int32(interface.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
               let addr = interface.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let value = String(cString: host)
                    if String(cString: interface.pointee.ifa_name).hasPrefix("en") {
                        return value
                    }
                    if fallback == "—" {
                        fallback = value
                    }
                }
            }
            current = interface.pointee.ifa_next
        }
        return fallback
    }

    static func makeMAC() -> String {
        let uuid = UIDevice.current.identifierForVendor?.uuidString ?? "00000000-0000-0000-0000-000000000000"
        let hex = uuid.replacingOccurrences(of: "-", with: "")
        let chars = Array(hex.prefix(10))
        var parts: [String] = ["02"]
        var index = 0
        while index + 1 < chars.count {
            parts.append(String([chars[index], chars[index + 1]]))
            index += 2
        }
        return parts.joined(separator: ":").uppercased()
    }

    static func machineName() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        var value = ""
        for child in mirror.children {
            if let byte = child.value as? Int8, byte != 0 {
                value.append(Character(UnicodeScalar(UInt8(byte))))
            }
        }
        return value.isEmpty ? UIDevice.current.model : value
    }

    static func dlnaUUID() -> String {
        let key = "dlnaUUID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let value = "uuid:" + UUID().uuidString
        UserDefaults.standard.set(value, forKey: key)
        return value
    }

    // MARK: - SMB 视频流

    private func handleStream(_ connection: NWConnection, _ request: HttpRequest) {
        smbQueue.async { [weak self] in
            guard let self = self else { return }
            let isHead = request.method == "HEAD"
            guard let raw = AgentServer.queryValue(request.path, "p"),
                  let path = raw.removingPercentEncoding,
                  self.smb.isConnected else {
                self.sendRaw(connection, status: "404 Not Found",
                             headers: "Content-Type: text/plain; charset=utf-8\r\n",
                             body: Data("SMB 没连上".utf8), omitBody: isHead)
                return
            }

            let total = self.smb.size(path: path)
            var start: Int64 = 0
            var end: Int64 = total > 0 ? total - 1 : 0
            var partial = false
            if let header = request.headers["range"], let parsed = AgentServer.parseRange(header) {
                start = max(0, parsed.0)
                end = parsed.1 > 0 ? min(parsed.1, total > 0 ? total - 1 : parsed.1) : (total > 0 ? total - 1 : parsed.1)
                partial = true
            }
            if total <= 0 { partial = false }
            let cap: Int64 = 6 * 1024 * 1024
            if end - start + 1 > cap { end = start + cap - 1 }
            if total > 0 && start >= total {
                self.sendRaw(connection, status: "416 Range Not Satisfiable",
                             headers: "Content-Range: bytes */" + String(total) + "\r\n",
                             body: Data(), omitBody: isHead)
                return
            }

            let length = max(0, Int(end - start + 1))
            let data = (try? self.smb.read(path: path, offset: start, length: length)) ?? Data()
            if data.isEmpty {
                self.sendRaw(connection, status: "500 Internal Server Error",
                             headers: "Content-Type: text/plain; charset=utf-8\r\n",
                             body: Data("读不到 SMB 文件".utf8), omitBody: isHead)
                return
            }

            var headers = "Content-Type: " + AgentServer.mimeType(path) + "\r\n"
            headers += "Accept-Ranges: bytes\r\n"
            if total > 0 {
                headers += "Content-Range: bytes " + String(start) + "-" + String(start + Int64(data.count) - 1)
                    + "/" + String(total) + "\r\n"
            }
            self.sendRaw(connection, status: partial ? "206 Partial Content" : "200 OK",
                         headers: headers, body: data, omitBody: isHead)
        }
    }

    private func sendRaw(_ connection: NWConnection, status: String, headers: String, body: Data, omitBody: Bool) {
        var head = "HTTP/1.1 " + status + "\r\n"
        head += headers
        head += "Content-Length: " + String(body.count) + "\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        if !omitBody { out.append(body) }
        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func queryValue(_ path: String, _ key: String) -> String? {
        guard let mark = path.firstIndex(of: "?") else { return nil }
        let query = path[path.index(after: mark)...]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2, String(parts[0]) == key {
                return String(parts[1])
            }
        }
        return nil
    }

    static func parseRange(_ text: String) -> (Int64, Int64)? {
        guard text.hasPrefix("bytes=") else { return nil }
        let body = text.dropFirst("bytes=".count)
        let pieces = body.split(separator: "-", maxSplits: 1)
        guard let first = pieces.first, let start = Int64(first.trimmingCharacters(in: .whitespaces)) else { return nil }
        if pieces.count > 1 {
            let endText = pieces[1].trimmingCharacters(in: .whitespaces)
            if let end = Int64(endText), end > start { return (start, end) }
        }
        return (start, 0)
    }

    static func mimeType(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "avi": return "video/x-msvideo"
        case "ts": return "video/mp2t"
        case "flv": return "video/x-flv"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        default: return "application/octet-stream"
        }
    }

    // MARK: - 日志文件

    static func logFolder() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("日志", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder
    }

    static func appendLogFile(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let name = "日志-" + formatter.string(from: Date()) + ".log"
        let url = logFolder().appendingPathComponent(name)
        let text = line + "\n"
        guard let data = text.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
        } else {
            try? data.write(to: url)
        }
    }

    /// 把所有日志合并导出成一个带日期时间的文件，返回路径
    func exportLogs() -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: Date())

        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("导出日志", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let target = folder.appendingPathComponent("日志导出-" + stamp + ".log")

        var text = "电视助手 v" + version + " · 日志导出 " + stamp + "\n设备：" + deviceName
            + "\n型号：" + modelText + " · IP " + ipText + "\n\n"
        let files = (try? FileManager.default.contentsOfDirectory(atPath: AgentServer.logFolder().path)) ?? []
        for name in files.sorted() {
            text += "===== " + name + " =====\n"
            let path = AgentServer.logFolder().appendingPathComponent(name)
            text += (try? String(contentsOf: path, encoding: .utf8)) ?? "(读不出来)\n"
            text += "\n"
        }
        if events.isEmpty && files.isEmpty {
            text += "（还没有日志）\n"
        }
        do {
            try text.write(to: target, atomically: true, encoding: .utf8)
            log("日志已导出：" + target.lastPathComponent)
            return target
        } catch {
            log("导出日志失败：" + error.localizedDescription)
            return nil
        }
    }
}
