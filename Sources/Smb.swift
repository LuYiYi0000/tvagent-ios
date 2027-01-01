import Foundation
import Darwin
import CryptoKit
import Combine

struct SmbEntry: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    let isDir: Bool
    let size: Int64
}

final class SmbFault: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

final class SmbConnection {
    let host: String
    let share: String
    let user: String
    let password: String

    private var fd: Int32 = -1
    private var messageId: UInt64 = 1
    private var sessionId: UInt64 = 0
    private var treeId: UInt32 = 0
    private var signingKey: Data?
    private var signingActive = false
    private var signingRequired = false
    private var cachedPath: String?
    private var cachedId: Data?
    private var cachedSize: Int64 = 0
    private let lock = NSLock()

    private static let statusMoreProcessing: UInt32 = 0xC0000016
    private static let statusNoMoreFiles: UInt32 = 0x80000006
    private static let statusAccessDenied: UInt32 = 0xC0000022
    private static let statusLogonFailure: UInt32 = 0xC000006D
    private static let statusBadNetworkName: UInt32 = 0xC00000CC

    init(host: String, share: String, user: String, password: String) {
        self.host = host
        self.share = share
        self.user = user
        self.password = password
    }

    var isOpen: Bool { fd >= 0 }

    // MARK: - 连接

    func open() throws {
        lock.lock()
        defer { lock.unlock() }
        closeSocket()
        fd = try SmbConnection.connectSocket(host: host, port: 445)

        try negotiate()
        try sessionSetup()

        let path = "\\\\" + host + "\\" + share
        var body = Data()
        body.putU16(9)
        body.putU16(0)
        body.putU16(72)
        let pathBytes = NTLM.utf16(path)
        body.putU16(UInt16(pathBytes.count))
        body.append(contentsOf: pathBytes)

        let reply = try transact(command: 0x0003, body: body)
        if reply.status == SmbConnection.statusBadNetworkName || reply.status == 0xC0000022 {
            throw SmbFault("共享名「" + share + "」连不上，检查共享名和权限")
        }
        if reply.status != 0 {
            throw SmbFault("打开共享失败 0x" + String(reply.status, radix: 16))
        }
        treeId = reply.packet.u32(36)
    }

    private func negotiate() throws {
        var body = Data()
        body.putU16(36)
        body.putU16(2)
        body.putU16(1)
        body.putU16(0)
        body.putU32(0)
        body.append(contentsOf: [UInt8](repeating: 0, count: 16))
        body.append(contentsOf: [UInt8](repeating: 0, count: 8))
        body.putU16(0x0202)
        body.putU16(0x0210)

        let reply = try transact(command: 0x0000, body: body)
        guard reply.status == 0 else {
            throw SmbFault("协商失败 0x" + String(reply.status, radix: 16))
        }
        let dialect = reply.body.u16(4)
        if dialect == 0x0300 || dialect == 0x0302 || dialect == 0x0311 {
            throw SmbFault("这台电脑只让用 SMB3，请在共享设置里允许 SMB2")
        }
        let mode = reply.body.u16(2)
        signingRequired = (mode & 0x0002) != 0
        signingActive = (mode & 0x0001) != 0 || signingRequired
    }

    private func sessionSetup() throws {
        let type1 = NTLM.type1(domain: "", workstation: "iPhone")
        var body = Data()
        body.putU16(25)
        body.putU8(0)
        body.putU8(1)
        body.putU32(0)
        body.putU32(0)
        body.putU16(88)
        body.putU16(UInt16(type1.count))
        body.putU64(0)
        body.append(type1)

        var reply = try transact(command: 0x0001, body: body)
        // 保留服务器给的会话号
        if reply.packet.count >= 48 {
            sessionId = reply.packet.u64(40)
        }

        guard reply.status == SmbConnection.statusMoreProcessing else {
            if reply.status == SmbConnection.statusLogonFailure || reply.status == SmbConnection.statusAccessDenied {
                throw SmbFault("账号或密码不对（也可能这台电脑禁用了账号密码登录）")
            }
            if reply.status != 0 {
                throw SmbFault("登录被拒 0x" + String(reply.status, radix: 16))
            }
            return
        }

        let blobOffset = Int(reply.body.u16(4))
        let blobLength = Int(reply.body.u16(6))
        guard blobOffset >= 64, blobLength > 0 else {
            throw SmbFault("服务器没给 NTLM 挑战")
        }
        let start = blobOffset - 64
        guard start + blobLength <= reply.body.count else {
            throw SmbFault("NTLM 挑战数据不完整")
        }
        let type2 = reply.body.subdata(in: start..<(start + blobLength))
        guard let challenge = NTLM.parseChallenge(type2) else {
            throw SmbFault("NTLM 挑战解析失败")
        }

        let auth = NTLM.type3(challenge: challenge,
                              user: user,
                              password: password,
                              domain: "",
                              workstation: "iPhone",
                              type1Message: type1,
                              type2Message: type2)
        signingKey = auth.sessionKey

        var authBody = Data()
        authBody.putU16(25)
        authBody.putU8(0)
        authBody.putU8(1)
        authBody.putU32(0)
        authBody.putU32(0)
        authBody.putU16(88)
        authBody.putU16(UInt16(auth.message.count))
        authBody.putU64(0)
        authBody.append(auth.message)

        reply = try transact(command: 0x0001, body: authBody)
        if reply.status == SmbConnection.statusMoreProcessing {
            var emptyBody = Data()
            emptyBody.putU16(25)
            emptyBody.putU8(0)
            emptyBody.putU8(1)
            emptyBody.putU32(0)
            emptyBody.putU32(0)
            emptyBody.putU16(88)
            emptyBody.putU16(0)
            emptyBody.putU64(0)
            reply = try transact(command: 0x0001, body: emptyBody)
        }

        if reply.status == SmbConnection.statusLogonFailure || reply.status == SmbConnection.statusAccessDenied {
            throw SmbFault("账号或密码不对（用户名要填电脑上的账户，比如 Administrator）")
        }
        guard reply.status == 0 else {
            throw SmbFault("认证失败 0x" + String(reply.status, radix: 16))
        }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if fd >= 0 {
            try? simple(command: 0x0006, body: closeBody())   // 关缓存文件
            var body = Data()
            body.putU16(4)
            body.putU16(0)
            _ = try? simple(command: 0x0004, body: body)      // TREE_DISCONNECT
            var logoff = Data()
            logoff.putU16(4)
            logoff.putU16(0)
            _ = try? simple(command: 0x0002, body: logoff)     // LOGOFF
        }
        closeSocket()
    }

    private func closeBody() -> Data {
        var body = Data()
        body.putU16(24)
        body.putU16(0)
        body.putU32(0)
        body.append(cachedId ?? Data([UInt8](repeating: 0, count: 16)))
        return body
    }

    private func closeSocket() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        cachedPath = nil
        cachedId = nil
        cachedSize = 0
        sessionId = 0
        treeId = 0
        signingActive = false
    }

    // MARK: - 目录

    func list(_ dirPath: String) throws -> [SmbEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { throw SmbFault("还没连上共享") }

        let fileId = try create(path: dirPath, directory: true, access: 0x00100081, options: 0x00000001)

        var results: [SmbEntry] = []
        var first = true
        while results.count < 4000 {
            var body = Data()
            body.putU16(33)
            body.putU8(0x25)                       // FileIdBothDirectoryInformation
            body.putU8(first ? 1 : 0)              // RESTART_SCANS
            body.putU32(0)
            body.append(fileId)
            body.putU16(96)
            let pattern = NTLM.utf16("*")
            body.putU16(first ? UInt16(pattern.count) : 0)
            body.putU32(65536)
            if first { body.append(contentsOf: pattern) }

            let reply = try transact(command: 0x000E, body: body)
            if reply.status == SmbConnection.statusNoMoreFiles { break }
            if reply.status != 0 {
                throw SmbFault("读目录失败 0x" + String(reply.status, radix: 16))
            }
            let start = Int(reply.body.u16(2)) - 64
            let length = Int(reply.body.u32(4))
            guard start >= 0, start + length <= reply.body.count, length > 0 else { break }
            let block = reply.body.subdata(in: start..<(start + length))

            var offset = 0
            var added = 0
            while offset + 104 <= block.count {
                let nextOffset = Int(block.u32(offset))
                let attributes = block.u32(offset + 56)
                let nameLength = Int(block.u32(offset + 60))
                let size = Int64(block.u64(offset + 40))
                guard offset + 104 + nameLength <= block.count else { break }
                let nameData = block.subdata(in: (offset + 104)..<(offset + 104 + nameLength))
                var units: [UInt16] = []
                var unitIndex = 0
                while unitIndex + 1 < nameData.count {
                    units.append(UInt16(nameData[unitIndex]) | (UInt16(nameData[unitIndex + 1]) << 8))
                    unitIndex += 2
                }
                let name = String(decoding: units, as: UTF16.self)
                if !name.isEmpty && name != "." && name != ".." {
                    let isDir = (attributes & 0x10) != 0
                    let childPath = dirPath.isEmpty ? name : dirPath + "\\" + name
                    results.append(SmbEntry(name: name, path: childPath, isDir: isDir, size: isDir ? 0 : size))
                    added += 1
                }
                if nextOffset == 0 { break }
                offset += nextOffset
            }
            first = false
            if added == 0 { break }
        }

        try? simpleClose(fileId)
        return results
    }

    // MARK: - 读文件

    func read(path: String, offset: Int64, length: Int) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { throw SmbFault("还没连上共享") }

        if cachedPath != path || cachedId == nil {
            if let old = cachedId { try? simpleClose(old) }
            let id = try create(path: path, directory: false, access: 0x00100081, options: 0x00000040)
            cachedId = id
            cachedPath = path
            cachedSize = 0
        }
        guard let fileId = cachedId else { throw SmbFault("打开文件失败") }

        var output = Data()
        var cursor = offset
        var remaining = length
        while remaining > 0 {
            let chunk = min(remaining, 65536)
            var body = Data()
            body.putU16(49)
            body.putU8(0)
            body.putU8(0)
            body.putU32(UInt32(chunk))
            body.putU64(UInt64(cursor))
            body.append(fileId)
            body.putU32(0)
            body.putU32(0)
            body.putU32(UInt32(chunk))
            body.putU16(0)
            body.putU16(0)
            body.putU8(0)

            let reply = try transact(command: 0x0008, body: body)
            if reply.status != 0 {
                if cachedPath == path {
                    cachedPath = nil
                    cachedId = nil
                }
                throw SmbFault("读取失败 0x" + String(reply.status, radix: 16))
            }
            let dataOffset = Int(reply.body.u8(2))
            let dataLength = Int(reply.body.u32(4))
            guard dataOffset >= 64, dataLength > 0, dataOffset - 64 + dataLength <= reply.body.count else { break }
            output.append(reply.body.subdata(in: (dataOffset - 64)..<(dataOffset - 64 + dataLength)))
            if dataLength < chunk { break }
            cursor += Int64(dataLength)
            remaining -= dataLength
        }
        cachedSize = max(cachedSize, cursor)
        return output
    }

    func fileSize(path: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { return nil }
        guard let id = try? create(path: path, directory: false, access: 0x00100081, options: 0x00000040) else { return nil }
        let size = lastCreateSize
        try? simpleClose(id)
        return size
    }

    private var lastCreateSize: Int64 = 0

    // MARK: - SMB2 基础动作

    private func create(path: String, directory: Bool, access: UInt32, options: UInt32) throws -> Data {
        let nameBytes = NTLM.utf16(path)
        var body = Data()
        body.putU16(57)
        body.putU8(0)
        body.putU8(0)
        body.putU32(2)                 // impersonation
        body.putU64(0)                 // create flags
        body.putU64(0)                 // reserved
        body.putU32(access)
        body.putU32(0x00000080)
        body.putU32(7)                 // share access
        body.putU32(1)                 // FILE_OPEN
        body.putU32(options)
        body.putU16(120)
        body.putU16(UInt16(nameBytes.count))
        body.putU32(0)                 // create contexts offset
        body.putU32(0)                 // create contexts length
        body.append(contentsOf: nameBytes)

        let reply = try transact(command: 0x0005, body: body)
        if reply.status != 0 {
            if reply.status == SmbConnection.statusAccessDenied {
                throw SmbFault("没有权限打开 " + (path.isEmpty ? "根目录" : path))
            }
            if reply.status == 0xC0000034 {
                throw SmbFault("文件不存在：" + path)
            }
            throw SmbFault("打开失败 0x" + String(reply.status, radix: 16) + " @" + (path.isEmpty ? "根目录" : path))
        }
        lastCreateSize = Int64(bitPattern: reply.body.u64(48))
        guard reply.body.count >= 80 else { throw SmbFault("创建响应不完整") }
        return reply.body.subdata(in: 64..<80)
    }

    private func simpleClose(_ fileId: Data) throws {
        var body = Data()
        body.putU16(24)
        body.putU16(0)
        body.putU32(0)
        body.append(fileId)
        _ = try? simple(command: 0x0006, body: body)
    }

    private func simple(command: UInt16, body: Data) throws -> UInt32 {
        let reply = try transact(command: command, body: body)
        return reply.status
    }

    private struct Reply {
        let status: UInt32
        let body: Data
        let packet: Data
    }

    private func transact(command: UInt16, body: Data) throws -> Reply {
        guard fd >= 0 else { throw SmbFault("连接已断开") }
        messageId += 1

        var packet = Data()
        packet.append(contentsOf: [0xFE, 0x53, 0x4D, 0x42])
        packet.putU16(64)
        packet.putU16(1)
        packet.putU32(0)
        packet.putU16(command)
        packet.putU16(64)
        packet.putU32(signingActive ? 0x00000008 : 0)
        packet.putU32(0)
        packet.putU64(messageId)
        packet.putU32(0x0000FEFF)
        packet.putU32(treeId)
        packet.putU64(sessionId)
        packet.append(contentsOf: [UInt8](repeating: 0, count: 16))
        packet.append(body)

        if signingActive, let key = signingKey {
            let mac = Data(HMAC<SHA256>.authenticationCode(for: packet, using: SymmetricKey(data: key)))
            packet.replaceSubrange(48..<64, with: mac.prefix(16))
        }

        var frame = Data()
        frame.putU8(0)
        let total = UInt32(packet.count)
        frame.putU8(UInt8((total >> 16) & 0xff))
        frame.putU8(UInt8((total >> 8) & 0xff))
        frame.putU8(UInt8(total & 0xff))
        frame.append(packet)

        try sendAll(frame)
        let header = try readExactly(4)
        let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
        guard length > 0 else { throw SmbFault("服务器没回数据") }
        let payload = try readExactly(length)

        let status = payload.u32(8)
        let bodyPart = payload.count > 64 ? payload.subdata(in: 64..<payload.count) : Data()
        return Reply(status: status, body: bodyPart, packet: payload)
    }

    // MARK: - 套接字

    private func sendAll(_ data: Data) throws {
        var sent = 0
        let bytes = [UInt8](data)
        while sent < bytes.count {
            let written = bytes.withUnsafeBufferPointer { pointer -> Int in
                guard let base = pointer.baseAddress else { return -1 }
                return Darwin.send(fd, base + sent, bytes.count - sent, 0)
            }
            if written <= 0 {
                throw SmbFault("发送失败（网络断了？）")
            }
            sent += written
        }
    }

    private func readExactly(_ count: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        var read = 0
        while read < count {
            let got = buffer.withUnsafeMutableBufferPointer { pointer -> Int in
                guard let base = pointer.baseAddress else { return -1 }
                return Darwin.recv(fd, base + read, count - read, 0)
            }
            if got <= 0 {
                throw SmbFault(got == 0 ? "服务器主动断开" : "读取超时（网络不稳或密码被拒）")
            }
            read += got
        }
        return Data(buffer)
    }

    private static func connectSocket(host: String, port: UInt16) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var infoPointer: UnsafeMutablePointer<addrinfo>?
        let code = getaddrinfo(host, String(port), &hints, &infoPointer)
        guard code == 0, let first = infoPointer else {
            throw SmbFault("找到不主机 " + host)
        }
        defer { freeaddrinfo(first) }

        var lastError: Int32 = 0
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let node = cursor {
            let socketFD = socket(node.pointee.ai_family, node.pointee.ai_socktype, node.pointee.ai_protocol)
            if socketFD >= 0 {
                var timeout = timeval(tv_sec: 12, tv_usec: 0)
                setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(socketFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                var yes: Int32 = 1
                setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

                if Darwin.connect(socketFD, node.pointee.ai_addr, node.pointee.ai_addrlen) == 0 {
                    return socketFD
                }
                lastError = errno
                Darwin.close(socketFD)
            }
            cursor = node.pointee.ai_next
        }
        throw SmbFault("连不上 " + host + ":445（errno " + String(lastError) + "），确认共享已开启、电脑防火墙放行 445")
    }
}

// MARK: - 界面用状态

final class SmbBrowser: ObservableObject {
    @Published var host: String
    @Published var share: String
    @Published var user: String
    @Published var password: String
    @Published var state: String = "没连上"
    @Published var connected = false
    @Published var busy = false
    @Published var listFailed = false
    @Published var path: String = ""
    @Published var entries: [SmbEntry] = []
    @Published var keyword: String = ""
    @Published var hits: [SmbEntry] = []
    @Published var searching = false

    private var connection: SmbConnection?
    private var generation = 0

    init() {
        let defaults = UserDefaults.standard
        host = defaults.string(forKey: "smbHost") ?? ""
        share = defaults.string(forKey: "smbShare") ?? ""
        user = defaults.string(forKey: "smbUser") ?? ""
        password = defaults.string(forKey: "smbPassword") ?? ""
    }

    var streamPort: Int { 8765 }

    var canConnect: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !share.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func connect() {
        guard !busy else { return }
        busy = true
        state = "正在连接 " + host + " …"
        listFailed = false
        let hostValue = host.trimmingCharacters(in: .whitespaces)
        let shareValue = share.trimmingCharacters(in: .whitespaces)
        let userValue = user.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(hostValue, forKey: "smbHost")
        UserDefaults.standard.set(shareValue, forKey: "smbShare")
        UserDefaults.standard.set(userValue, forKey: "smbUser")
        UserDefaults.standard.set(password, forKey: "smbPassword")

        DispatchQueue.global(qos: .userInitiated).async {
            let conn = SmbConnection(host: hostValue, share: shareValue, user: userValue, password: self.password)
            do {
                try conn.open()
                let items = try conn.list("")
                DispatchQueue.main.async {
                    self.connection = conn
                    self.connected = true
                    self.busy = false
                    self.path = ""
                    self.entries = items
                    self.state = "已连上 " + hostValue + "\\" + shareValue + " · " + String(items.count) + " 项"
                }
            } catch {
                conn.close()
                DispatchQueue.main.async {
                    self.connected = false
                    self.busy = false
                    self.state = (error as? SmbFault)?.text ?? error.localizedDescription
                    self.entries = []
                }
            }
        }
    }

    func disconnect() {
        let conn = connection
        connection = nil
        connected = false
        entries = []
        hits = []
        path = ""
        state = "没连上"
        DispatchQueue.global(qos: .utility).async { conn?.close() }
    }

    func open(_ entry: SmbEntry) {
        if entry.isDir {
            load(path: entry.path)
        }
    }

    func back() {
        guard connected else { return }
        if path.isEmpty { return }
        var parts = path.components(separatedBy: "\\")
        parts.removeLast()
        load(path: parts.joined(separator: "\\"))
    }

    func up() {
        back()
    }

    func load(path target: String) {
        guard let conn = connection else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let items = try conn.list(target)
                DispatchQueue.main.async {
                    self.busy = false
                    self.path = target
                    self.entries = items
                    self.state = "已连上 · " + String(items.count) + " 项"
                    self.listFailed = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.state = (error as? SmbFault)?.text ?? error.localizedDescription
                    self.listFailed = true
                }
            }
        }
    }

    func search() {
        let word = keyword.trimmingCharacters(in: .whitespaces)
        guard connected, let conn = connection, !word.isEmpty else { return }
        generation += 1
        let token = generation
        searching = true
        hits = []
        let root = path
        let lowered = word.lowercased()

        DispatchQueue.global(qos: .userInitiated).async {
            var queue: [(String, Int)] = [(root, 0)]
            var found: [SmbEntry] = []
            var visited = 0

            while !queue.isEmpty && found.count < 300 {
                let (current, depth) = queue.removeFirst()
                guard let items = try? conn.list(current) else { continue }
                visited += 1
                for item in items {
                    if item.name.lowercased().contains(lowered) {
                        found.append(item)
                        if found.count >= 300 { break }
                    }
                    if item.isDir && depth < 4 {
                        queue.append((item.path, depth + 1))
                    }
                }
                if visited % 3 == 0 {
                    let snapshot = found
                    DispatchQueue.main.async {
                        if self.generation == token { self.hits = snapshot }
                    }
                }
            }

            DispatchQueue.main.async {
                guard self.generation == token else { return }
                self.searching = false
                self.hits = found
                self.state = found.isEmpty ? "没找到「" + word + "」" : "找到 " + String(found.count) + " 个匹配"
            }
        }
    }

    func clearSearch() {
        generation += 1
        keyword = ""
        hits = []
        searching = false
    }

    func streamURL(_ entry: SmbEntry) -> URL? {
        guard let escaped = entry.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "http://127.0.0.1:" + String(streamPort) + "/smb/play?p=" + escaped)
    }

    func read(path target: String, offset: Int64, length: Int) throws -> Data {
        guard let conn = connection else { throw SmbFault("SMB 没连上") }
        return try conn.read(path: target, offset: offset, length: length)
    }

    func size(path target: String) -> Int64 {
        guard let conn = connection else { return 0 }
        return conn.fileSize(path: target) ?? 0
    }

    var isConnected: Bool { connected && connection != nil }
}
