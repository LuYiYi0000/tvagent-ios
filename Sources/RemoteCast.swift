import Foundation
import Network
import UIKit
import Darwin

/// 远程投屏（跨网投屏）：这台 iPhone 的画面发到不在同一局域网的设备；
/// 也接收别人从外网投进来的地址，用系统播放器放出来。
/// 通道按顺序自动切：局域网 → IPv4 → IPv6 → 中继 → 拉流兜底；
/// 全都不通只报失败原因，软件照常用，可以再点一次重试。
final class RemoteCastHub: ObservableObject {

    @Published var attempts: [String] = []
    @Published var sending: Bool = false
    @Published var lastResult: String = ""
    @Published var incomingURL: String? = nil
    @Published var incomingTitle: String = ""

    private let d = UserDefaults.standard

    // MARK: - 配置

    var token: String {
        if let t = d.string(forKey: "rc_token"), t.count >= 4 { return t }
        let t = RemoteCastHub.randToken()
        d.set(t, forKey: "rc_token")
        return t
    }

    func newToken() -> String {
        let t = RemoteCastHub.randToken()
        d.set(t, forKey: "rc_token")
        objectWillChange.send()
        return t
    }

    var allowReceive: Bool {
        get { d.object(forKey: "rc_allow") == nil ? true : d.bool(forKey: "rc_allow") }
        set { d.set(newValue, forKey: "rc_allow") }
    }

    /// 总开关：默认关闭，跟本机原有的局域网投屏互不影响
    var enabled: Bool {
        get { d.bool(forKey: "rc_on") }
        set { d.set(newValue, forKey: "rc_on") }
    }

    var relay: String {
        get { d.string(forKey: "rc_relay") ?? "" }
        set { d.set(newValue, forKey: "rc_relay") }
    }

    var peer: String {
        get { d.string(forKey: "rc_peer") ?? "" }
        set { d.set(newValue, forKey: "rc_peer") }
    }

    var peerToken: String {
        get { d.string(forKey: "rc_peer_token") ?? "" }
        set { d.set(newValue, forKey: "rc_peer_token") }
    }

    var tries: Int {
        get { d.object(forKey: "rc_tries") == nil ? 3 : d.integer(forKey: "rc_tries") }
        set { d.set(max(1, min(10, newValue)), forKey: "rc_tries") }
    }

    private static func randToken() -> String {
        let abc = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var s = ""
        for _ in 0..<8 { s.append(abc[Int.random(in: 0..<abc.count)]) }
        return s
    }

    // MARK: - 地址

    static func localV4() -> String? {
        var p: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&p) == 0, let first = p else { return nil }
        defer { freeifaddrs(p) }
        var fallback: String?
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let i = cur {
            let flags = Int32(i.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0, let sa = i.pointee.ifa_addr,
               sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let v = String(cString: host)
                    if String(cString: i.pointee.ifa_name).hasPrefix("en") { return v }
                    if fallback == nil { fallback = v }
                }
            }
            cur = i.pointee.ifa_next
        }
        return fallback
    }

    static func localV6() -> String? {
        var p: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&p) == 0, let first = p else { return nil }
        defer { freeifaddrs(p) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let i = cur {
            let flags = Int32(i.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0, let sa = i.pointee.ifa_addr,
               sa.pointee.sa_family == UInt8(AF_INET6) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    var v = String(cString: host)
                    if let pct = v.firstIndex(of: "%") { v = String(v[..<pct]) }
                    if !v.hasPrefix("fe80"), v != "::1", !v.isEmpty { return v }
                }
            }
            cur = i.pointee.ifa_next
        }
        return nil
    }

    func dialText(port: Int) -> String {
        let v6 = RemoteCastHub.localV6()
        let v4 = RemoteCastHub.localV4() ?? "没有地址"
        let host = v6 != nil ? "[\(v6!)]" : v4
        return host + ":" + String(port) + "  令牌 " + token
    }

    /// 二维码里放的内容：地址 + 令牌 + 设备名
    func qrPayload(port: Int) -> String {
        let addr = RemoteCastHub.addr(port: port)
        return "tvagent://rc?addr=" + RemoteCastHub.enc(addr)
            + "&token=" + RemoteCastHub.enc(token)
            + "&name=" + RemoteCastHub.enc(UIDevice.current.name)
    }

    static func addr(port: Int) -> String {
        if let v6 = localV6() { return "[\(v6)]:\(port)" }
        return (localV4() ?? "127.0.0.1") + ":" + String(port)
    }

    /// 解析扫到的内容，认自家码，也认手写的「[2408::1]:8765  令牌 abcd」
    static func parseScan(_ raw: String) -> (addr: String, token: String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.hasPrefix("tvagent://") {
            let addr = query(s, "addr") ?? ""
            let tk = query(s, "token") ?? ""
            if !addr.isEmpty { return (addr, tk) }
            return nil
        }
        var addr = ""
        if let r = s.range(of: "\\[[0-9a-fA-F:]+\\]:\\d{1,5}", options: .regularExpression) {
            addr = String(s[r])
        } else if let r = s.range(of: "\\b(\\d{1,3}\\.){3}\\d{1,3}:\\d{1,5}\\b", options: .regularExpression) {
            addr = String(s[r])
        }
        var tk = ""
        if let r = s.range(of: "(令牌|token)\\s*[:：]?\\s*([A-Za-z0-9]{4,16})", options: .regularExpression) {
            let hit = String(s[r])
            tk = String(hit.replacingOccurrences(of: "令牌", with: "").replacingOccurrences(of: "token", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ：:").union(.whitespaces)))
        }
        if addr.isEmpty && tk.isEmpty { return nil }
        return (addr, tk)
    }

    // MARK: - 收发（给 AgentServer 的路由用）

    /// 返回 nil 表示不是 /remote 请求
    func handle(path: String, port: Int) -> (type: String, body: Data)? {
        guard path.hasPrefix("/remote") else { return nil }
        let json = "application/json; charset=utf-8"
        if path.hasPrefix("/remote/hello") {
            let text = "{\"ok\":true,\"svc\":\"tvagent\",\"type\":\"phone\",\"name\":\""
                + RemoteCastHub.esc(UIDevice.current.name) + "\",\"ver\":\"1.2\"}"
            return (json, Data(text.utf8))
        }
        let tk = RemoteCastHub.query(path, "token")
        guard tk == token else {
            return (json, Data("{\"ok\":false,\"err\":\"令牌不对\"}".utf8))
        }
        guard enabled else {
            return (json, Data("{\"ok\":false,\"err\":\"对方没开远程投屏\"}".utf8))
        }
        if path.hasPrefix("/remote/info") {
            let v6 = RemoteCastHub.localV6() ?? ""
            let text = "{\"ok\":true,\"svc\":\"tvagent\",\"type\":\"phone\",\"name\":\"" + RemoteCastHub.esc(UIDevice.current.name)
                + "\",\"ver\":\"1.2\",\"port\":" + String(port)
                + ",\"allow\":" + (allowReceive ? "true" : "false")
                + ",\"on\":true"
                + ",\"v4\":\"" + RemoteCastHub.esc(RemoteCastHub.localV4() ?? "") + "\""
                + ",\"v6\":[\"" + RemoteCastHub.esc(v6) + "\"]}"
            return (json, Data(text.utf8))
        }
        if path.hasPrefix("/remote/receive") {
            guard allowReceive else {
                return (json, Data("{\"ok\":false,\"err\":\"接收已关闭\"}".utf8))
            }
            guard let u = RemoteCastHub.query(path, "url"), !u.isEmpty else {
                return (json, Data("{\"ok\":false,\"err\":\"no url\"}".utf8))
            }
            let title = RemoteCastHub.query(path, "title") ?? ""
            DispatchQueue.main.async {
                self.incomingTitle = title
                self.incomingURL = u
            }
            append("收到投屏：" + (title.isEmpty ? u : title))
            return (json, Data("{\"ok\":true,\"res\":\"ok\"}".utf8))
        }
        if path.hasPrefix("/remote/ping") {
            return (json, Data("{\"ok\":true,\"name\":\"\(RemoteCastHub.esc(UIDevice.current.name))\",\"type\":\"phone\"}".utf8))
        }
        if path.hasPrefix("/remote/stream") {
            return (json, Data("{\"ok\":false,\"err\":\"iOS 版不做转流，请用公网地址或 \\/files 链接\"}".utf8))
        }
        return (json, Data("{\"ok\":true}".utf8))
    }

    // MARK: - 发出去

    func send(port: Int, currentURL: String?, currentTitle: String) {
        if sending { append("上一次还在试，稍等"); return }
        guard enabled else {
            append("远程投屏还没打开：先在这一页把上面的开关点开，再发")
            lastResult = "远程投屏没打开"
            return
        }
        guard let raw = currentURL, !raw.isEmpty else {
            append("本机没有正在播的内容，先在文件页放点东西再发")
            lastResult = "本机没有正在播的内容"
            return
        }
        let eps = RemoteCastHub.parsePeer(peer, defaultPort: port)
        guard !eps.isEmpty else {
            append("还没填对方地址")
            lastResult = "还没填对方地址"
            return
        }
        sending = true
        attempts.removeAll()
        let target = urlForPeer(raw, port: port)
        DispatchQueue.global(qos: .userInitiated).async {
            var okEp: Endpoint?
            for round in 1...self.tries {
                if okEp != nil { break }
                self.appendSync("—— 第 \(round) 轮 ——")
                for ep in eps {
                    if okEp != nil { break }
                    let t0 = Date()
                    let err = RemoteCastHub.push(ep, token: self.peerToken, url: target, title: currentTitle)
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    if err == nil {
                        okEp = ep
                        self.appendSync("✓ \(ep.transport) \(ep.text)（\(ms)ms）已投过去")
                    } else {
                        self.appendSync("✗ \(ep.transport) \(ep.text) → \(err!)")
                    }
                }
                if okEp == nil && round < self.tries { Thread.sleep(forTimeInterval: 0.4) }
            }
            if okEp == nil, !self.relay.isEmpty {
                let err = RemoteCastHub.pushRelay(self.relay, peer: eps[0].text, token: self.peerToken, url: target, title: currentTitle)
                if err == nil {
                    self.appendSync("✓ 中继转发 已交给中继服务器")
                } else {
                    self.appendSync("✗ 中继转发 → \(err!)")
                }
            }
            DispatchQueue.main.async {
                self.sending = false
                if okEp != nil || self.attempts.contains(where: { $0.hasPrefix("✓") }) {
                    self.lastResult = "已投过去，对面应该开始播了"
                } else {
                    self.lastResult = "所有通道都没通，可以把拉流链接发给对方"
                }
            }
        }
    }

    /// 本机能直接给公网地址就给，Documents 里的本地文件转成 /files 链接
    private func urlForPeer(_ raw: String, port: Int) -> String {
        if raw.hasPrefix("file://") {
            let path = raw.replacingOccurrences(of: "file://", with: "")
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
            if path.hasPrefix(base) {
                var rel = String(path.dropFirst(base.count))
                while rel.hasPrefix("/") { rel = String(rel.dropFirst()) }
                return baseURL(port: port) + "/files/" + rel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
            }
        }
        return raw
    }

    func baseURL(port: Int) -> String {
        if let v6 = RemoteCastHub.localV6() { return "http://[\(v6)]:\(port)" }
        return "http://" + (RemoteCastHub.localV4() ?? "127.0.0.1") + ":" + String(port)
    }

    func pullLink(port: Int, url: String?) -> String {
        guard let u = url, !u.isEmpty else { return "（有内容在播时才生成）" }
        if u.hasPrefix("http") { return u }
        return urlForPeer(u, port: port)
    }

    // MARK: - 日志

    private func append(_ s: String) {
        DispatchQueue.main.async { self.pushLog(s) }
    }

    private func appendSync(_ s: String) {
        DispatchQueue.main.async { self.pushLog(s) }
    }

    private func pushLog(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        attempts.append(f.string(from: Date()) + "  " + s)
        if attempts.count > 40 { attempts.removeFirst(attempts.count - 40) }
    }

    // MARK: - 静态工具

    struct Endpoint {
        let transport: String
        let host: String
        let port: Int
        var text: String {
            (host.contains(":") ? "[\(host)]" : host) + ":" + String(port)
        }
    }

    static func parsePeer(_ raw: String, defaultPort: Int) -> [Endpoint] {
        var v4: [Endpoint] = []
        var v6: [Endpoint] = []
        let parts = raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
        for piece in parts {
            var s = String(piece).trimmingCharacters(in: .whitespaces)
            if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
            if s.isEmpty { continue }
            if s.hasPrefix("[") {
                guard let rb = s.firstIndex(of: "]") else { continue }
                let host = String(s[s.index(after: s.startIndex)..<rb])
                var port = defaultPort
                let rest = String(s[s.index(after: rb)...])
                if rest.hasPrefix(":"), let p = Int(rest.dropFirst()) { port = p }
                v6.append(Endpoint(transport: "IPv6 直连", host: host, port: port))
                continue
            }
            let colons = s.filter { $0 == ":" }.count
            if colons >= 2 {
                v6.append(Endpoint(transport: "IPv6 直连", host: s, port: defaultPort))
            } else if colons == 1 {
                let comps = s.split(separator: ":")
                let host = String(comps[0])
                let port = Int(comps[1]) ?? defaultPort
                v4.append(Endpoint(transport: isLan(host) ? "局域网直连" : "IPv4 直连", host: host, port: port))
            } else {
                v4.append(Endpoint(transport: isLan(s) ? "局域网直连" : "IPv4 直连", host: s, port: defaultPort))
            }
        }
        return v4 + v6
    }

    static func isLan(_ h: String) -> Bool {
        if h.hasPrefix("192.168.") || h.hasPrefix("10.") { return true }
        if h.hasPrefix("172.") {
            let comps = h.split(separator: ".")
            if comps.count > 1, let sec = Int(comps[1]), sec >= 16, sec <= 31 { return true }
        }
        return false
    }

    /// 推一次，返回 nil 表示成功
    static func push(_ ep: Endpoint, token: String, url: String, title: String) -> String? {
        let hostPart = ep.host.contains(":") ? "[\(ep.host)]" : ep.host
        let q = "/remote/receive?token=" + enc(token)
            + "&url=" + enc(url) + "&title=" + enc(title) + "&pos=0"
        guard let u = URL(string: "http://" + hostPart + ":" + String(ep.port) + q) else {
            return "地址写法不对"
        }
        var req = URLRequest(url: u)
        req.timeoutInterval = 2.5
        var out: String?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err = err {
                let ns = err as NSError
                if ns.code == NSURLErrorTimedOut { out = "连接超时" }
                else if ns.code == NSURLErrorCannotConnectToHost { out = "连接被拒" }
                else if ns.code == NSURLErrorCannotFindHost { out = "地址解析不了" }
                else { out = err.localizedDescription }
                return
            }
            guard let http = resp as? HTTPURLResponse else { out = "没有响应"; return }
            if http.statusCode != 200 { out = "HTTP \(http.statusCode)"; return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            out = text.contains("\"ok\":true") ? nil : shortErr(text)
        }.resume()
        _ = sem.wait(timeout: .now() + 4)
        return out ?? "没有响应"
    }

    static func pushRelay(_ relay: String, peer: String, token: String, url: String, title: String) -> String? {
        let base = relay.hasPrefix("http") ? relay : "http://" + relay
        guard let u = URL(string: base + "/relay/push") else { return "中继地址不对" }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let json = "{\"peer\":\"\(esc(peer))\",\"token\":\"\(esc(token))\",\"url\":\"\(esc(url))\",\"title\":\"\(esc(title))\",\"pos\":0}"
        req.httpBody = Data(json.utf8)
        var out: String?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err = err { out = err.localizedDescription; return }
            guard let http = resp as? HTTPURLResponse else { out = "没有响应"; return }
            if http.statusCode != 200 { out = "HTTP \(http.statusCode)"; return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            out = text.contains("\"ok\":true") ? nil : shortErr(text)
        }.resume()
        _ = sem.wait(timeout: .now() + 8)
        return out ?? "没有响应"
    }

    static func shortErr(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "\"err\"") {
            let after = s[r.upperBound...]
            let quoted = after.split(separator: "\"")
            if quoted.count >= 2 { s = "对方回：" + String(quoted[1]) }
        }
        if s.count > 80 { s = String(s.prefix(80)) + "…" }
        return s.isEmpty ? "无响应" : s
    }

    static func query(_ path: String, _ key: String) -> String? {
        guard let q = path.firstIndex(of: "?") else { return nil }
        let qs = String(path[path.index(after: q)...])
        for pair in qs.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if kv.count == 1, String(kv[0]) == key { return "" }
            if kv.count == 2, String(kv[0]) == key {
                return String(kv[1]).removingPercentEncoding ?? String(kv[1])
            }
        }
        return nil
    }

    static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    static func esc(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": break
            default: out.append(ch)
            }
        }
        return out
    }
}
