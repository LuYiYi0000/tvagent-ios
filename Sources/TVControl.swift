import Foundation
import SwiftUI
import UIKit
import Security

struct TVDevice: Identifiable, Hashable {
    let host: String
    let openPorts: [Int]

    var id: String { host }
    var canPair: Bool { openPorts.contains(6467) }
    var canRemote: Bool { openPorts.contains(6466) }
    var portline: String { openPorts.map { String($0) }.joined(separator: " / ") }
}

enum TVKey {
    static let power = 26
    static let home = 3
    static let back = 4
    static let up = 19
    static let down = 20
    static let left = 21
    static let right = 22
    static let ok = 23
    static let menu = 82
    static let volumeUp = 24
    static let volumeDown = 25
    static let mute = 164
    static let playPause = 85
    static let next = 87
    static let previous = 88
}

enum TVScan {
    static let ports: [UInt16] = [6466, 6467, 8009]

    static func localAddress() -> (ip: String, mask: UInt32)? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }

        var fallback: (String, UInt32)?
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = current {
            let flags = Int32(interface.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
               let address = interface.pointee.ifa_addr,
               address.pointee.sa_family == UInt8(AF_INET),
               let mask = interface.pointee.ifa_netmask {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let maskPointer = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self)
                    let maskValue = UInt32(bigEndian: maskPointer.pointee.sin_addr.s_addr)
                    let result = (String(cString: host), maskValue)
                    if String(cString: interface.pointee.ifa_name).hasPrefix("en") { return result }
                    if fallback == nil { fallback = result }
                }
            }
            current = interface.pointee.ifa_next
        }
        return fallback
    }

    private static func ipValue(_ ip: String) -> UInt32? {
        var address = in_addr()
        guard inet_pton(AF_INET, ip, &address) == 1 else { return nil }
        return UInt32(bigEndian: address.s_addr)
    }

    static func candidates() -> [String] {
        guard let (ip, mask) = localAddress(), let value = ipValue(ip) else { return [] }
        let network = value & mask
        let base = network & 0xFFFFFF00
        let prefix = "\((base >> 24) & 0xFF).\((base >> 16) & 0xFF).\((base >> 8) & 0xFF)"
        var hosts: [String] = []
        for offset in 1...254 where base + UInt32(offset) != value {
            hosts.append("\(prefix).\(offset)")
        }
        return hosts
    }

    /// 单线程非阻塞扫描，一次 poll 收全部 fd（不会再触发 libdispatch 断言）
    static func scan(timeout: Double = 0.4) -> [TVDevice] {
        let hosts = candidates()
        guard !hosts.isEmpty else { return [] }

        var pending: [(fd: Int32, host: String, port: UInt16)] = []
        var result: [String: [Int]] = [:]

        for host in hosts {
            for port in ports {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                if fd < 0 { continue }
                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

                var address = sockaddr_in()
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = in_port_t(bigEndian: port)
                guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
                    close(fd)
                    continue
                }
                let rc = withUnsafePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if rc == 0 {
                    result[host, default: []].append(Int(port))
                    close(fd)
                } else if errno == EINPROGRESS {
                    pending.append((fd: fd, host: host, port: port))
                } else {
                    close(fd)
                }
            }
        }

        let waitMs = Int32(max(10.0, timeout * 1000))
        let deadline = Date().addingTimeInterval(timeout + 0.3)

        while !pending.isEmpty && Date() < deadline {
            var pollfds = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
            let ready = pollfds.withUnsafeMutableBufferPointer { buffer in
                poll(buffer.baseAddress, nfds_t(buffer.count), waitMs)
            }
            if ready <= 0 { break }

            var keep: [(fd: Int32, host: String, port: UInt16)] = []
            var index = 0
            while index < pending.count {
                let revents = pollfds[index].revents
                if revents == 0 {
                    keep.append(pending[index])
                } else {
                    var error: Int32 = 0
                    var length = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(pending[index].fd, SOL_SOCKET, SO_ERROR, &error, &length)
                    if error == 0 {
                        result[pending[index].host, default: []].append(Int(pending[index].port))
                    }
                    close(pending[index].fd)
                }
                index += 1
            }
            pending = keep
        }

        for item in pending { close(item.fd) }

        return result
            .map { TVDevice(host: $0.key, openPorts: $0.value.sorted()) }
            .sorted { lhs, rhs in
                if lhs.canRemote != rhs.canRemote { return lhs.canRemote }
                return lhs.host < rhs.host
            }
    }
}

final class TVControl: ObservableObject {
    @Published var devices: [TVDevice] = []
    @Published var scanning = false
    @Published var statusLine = "还没选电视"
    @Published var connected = false
    @Published var needPair = false
    @Published var waitingCode = false
    @Published var logs: [String] = []
    @Published var selected: TVDevice?
    @Published var tvName = ""
    @Published var volumeLine = ""
    @Published var pairingHint = ""
    @Published var busy = false

    private var pairing: PairingClient?
    private var remote: RemoteClient?
    private var watchdog: DispatchWorkItem?

    var pairedHosts: [String] {
        get { UserDefaults.standard.stringArray(forKey: "tvPairedHosts") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "tvPairedHosts") }
    }

    init() {
        log("电视助手启动，控制模块就绪")
    }

    // MARK: - 日志

    func log(_ text: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = stamp + "  " + text
        DispatchQueue.main.async {
            self.logs.append(line)
            if self.logs.count > 400 { self.logs.removeFirst(self.logs.count - 400) }
        }
        writeToFile(line)
    }

    private func writeToFile(_ line: String) {
        let fm = FileManager.default
        guard let base = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = base.appendingPathComponent("日志", isDirectory: true)
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let file = folder.appendingPathComponent("日志-" + formatter.string(from: Date()) + ".log")
        let data = Data((line + "\n").utf8)
        if fm.fileExists(atPath: file.path), let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }

    // MARK: - 身份证书

    private func identity() -> SecIdentity? {
        if let identity = Certs.loadIdentity() { return identity }
        log("客户端证书加载失败：" + Certs.lastError)
        return nil
    }

    // MARK: - 扫描

    func scan() {
        guard !scanning else { return }
        scanning = true
        statusLine = "正在扫局域网里的电视…"
        log("开始扫描 6466 / 6467 / 8009")
        DispatchQueue.global(qos: .userInitiated).async {
            let found = TVScan.scan()
            DispatchQueue.main.async {
                self.devices = found
                self.scanning = false
                if found.isEmpty {
                    self.statusLine = "没扫到电视，确认电视和手机连同一个 Wi-Fi、电视开着"
                } else {
                    self.statusLine = "扫到 \(found.count) 台设备"
                }
                self.log("扫描结束，\(found.count) 台")
            }
        }
    }

    // MARK: - 连接

    func select(_ device: TVDevice) {
        selected = device
        needPair = false
        waitingCode = false
        pairingHint = ""
        tvName = ""
        volumeLine = ""
        connect()
    }

    func connect() {
        guard let device = selected else { return }
        guard let identity = identity() else {
            statusLine = "证书有问题：" + Certs.lastError
            return
        }
        pairing?.cancel()
        pairing = nil
        remote?.disconnect()
        remote = nil
        connected = false
        needPair = false
        busy = true
        statusLine = "正在连 " + device.host + ":6466 …"
        log("连接 \(device.host):6466")

        let client = RemoteClient(host: device.host, identity: identity)
        client.onLog = { [weak self] text in self?.log(text) }
        client.onStatus = { [weak self] status in self?.handle(status) }
        client.onDeviceInfo = { [weak self] model, vendor in
            guard let self = self else { return }
            self.tvName = model.isEmpty ? vendor : model + (vendor.isEmpty ? "" : " · " + vendor)
        }
        client.onVolume = { [weak self] level, maxLevel, muted in
            self?.volumeLine = muted ? "静音" : "音量 \(level)" + (maxLevel > 0 ? "/\(maxLevel)" : "")
        }
        client.onStarted = { [weak self] alive in
            self?.log("电视 started=\(alive)")
        }
        remote = client
        client.connect()

        watchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if !self.connected {
                self.busy = false
                self.needPair = true
                self.statusLine = "连不上，需要配对才能控"
                self.log("6 秒内没连上，多半是没配对过")
            }
        }
        watchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: item)
    }

    private func handle(_ status: RemoteClient.Status) {
        switch status {
        case .connecting:
            statusLine = "正在连电视…"
        case .connected:
            statusLine = "握手完成，等电视就绪"
        case .ready:
            connected = true
            busy = false
            needPair = false
            watchdog?.cancel()
            statusLine = "已连上，可以遥控了"
            log("电视已就绪，可以发按键")
            if let host = selected?.host, !pairedHosts.contains(host) {
                var list = pairedHosts
                list.append(host)
                pairedHosts = list
            }
        case .idle:
            statusLine = "已断开"
        case .failed(let reason):
            connected = false
            busy = false
            statusLine = "连接断了：" + reason
            log("连接失败：" + reason)
            if !needPair {
                needPair = true
            }
        }
    }

    func disconnect() {
        watchdog?.cancel()
        remote?.disconnect()
        remote = nil
        connected = false
        busy = false
        statusLine = "已断开"
    }

    // MARK: - 配对

    func startPair() {
        guard let device = selected else { return }
        guard let identity = identity() else {
            statusLine = "证书有问题：" + Certs.lastError
            return
        }
        pairing?.cancel()
        waitingCode = false
        pairingHint = ""
        needPair = true
        statusLine = "正在发起配对，等电视显示 6 位码"
        log("开始配对 \(device.host):6467")

        let client = PairingClient(host: device.host,
                                   clientName: UIDevice.current.model + " 电视助手",
                                   identity: identity)
        client.onLog = { [weak self] text in self?.log(text) }
        client.onNeedCode = { [weak self] in
            guard let self = self else { return }
            self.waitingCode = true
            self.statusLine = "电视上出现 6 位配对码，输进来"
            self.pairingHint = "看电视机屏幕上的 6 个字符，输进下面的框（0-9、A-F）"
        }
        client.onResult = { [weak self] ok, text in
            guard let self = self else { return }
            self.waitingCode = false
            if ok {
                self.pairingHint = "配对成功，正在连电视"
                self.log("配对成功")
                self.pairing = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.connect()
                }
            } else {
                self.pairingHint = text
                self.statusLine = "配对没成：" + text
                self.needPair = true
            }
        }
        pairing = client
        client.start()
    }

    func submitCode(_ code: String) {
        guard let pairing = pairing else {
            pairingHint = "先点「开始配对」，等电视出码"
            return
        }
        pairingHint = "正在核对…"
        pairing.submit(code: code)
    }

    // MARK: - 按键

    func send(_ key: Int, _ label: String) {
        guard let remote = remote else {
            statusLine = "还没连上电视，先配对"
            return
        }
        remote.sendKey(key, label: label)
    }

    func sendText(_ text: String) {
        guard let remote = remote else {
            statusLine = "还没连上电视，先配对"
            return
        }
        remote.sendText(text)
    }
}
