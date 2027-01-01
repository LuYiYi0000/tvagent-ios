import Foundation
import CryptoKit

// MARK: - MD4（NTLM 需要，CryptoKit 没提供）

enum MD4 {
    static func hash(_ message: [UInt8]) -> [UInt8] {
        var a: UInt32 = 0x67452301
        var b: UInt32 = 0xefcdab89
        var c: UInt32 = 0x98badcfe
        var d: UInt32 = 0x10325476

        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for i in 0..<8 {
            data.append(UInt8((bitLength >> (8 * UInt64(i))) & 0xff))
        }

        func f(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (~x & z) }
        func g(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (x & z) | (y & z) }
        func hh(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { x ^ y ^ z }
        func rot(_ v: UInt32, _ s: UInt32) -> UInt32 { (v << s) | (v >> (32 - s)) }

        let shifts1: [UInt32] = [3, 7, 11, 19]
        let shifts2: [UInt32] = [3, 5, 9, 13]
        let shifts3: [UInt32] = [3, 9, 11, 15]
        let order3 = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]

        var offset = 0
        while offset < data.count {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let base = offset + i * 4
                x[i] = UInt32(data[base]) | (UInt32(data[base + 1]) << 8)
                    | (UInt32(data[base + 2]) << 16) | (UInt32(data[base + 3]) << 24)
            }
            let aa = a, bb = b, cc = c, dd = d

            for i in 0..<16 {
                let s = shifts1[i % 4]
                switch i % 4 {
                case 0: a = rot(a &+ f(b, c, d) &+ x[i], s)
                case 1: d = rot(d &+ f(a, b, c) &+ x[i], s)
                case 2: c = rot(c &+ f(d, a, b) &+ x[i], s)
                default: b = rot(b &+ f(c, d, a) &+ x[i], s)
                }
            }

            for i in 0..<16 {
                let s = shifts2[i % 4]
                let k = (i % 4) * 4 + (i / 4)
                switch i % 4 {
                case 0: a = rot(a &+ g(b, c, d) &+ x[k] &+ 0x5a827999, s)
                case 1: d = rot(d &+ g(a, b, c) &+ x[k] &+ 0x5a827999, s)
                case 2: c = rot(c &+ g(d, a, b) &+ x[k] &+ 0x5a827999, s)
                default: b = rot(b &+ g(c, d, a) &+ x[k] &+ 0x5a827999, s)
                }
            }

            for i in 0..<16 {
                let s = shifts3[i % 4]
                let k = order3[i]
                switch i % 4 {
                case 0: a = rot(a &+ hh(b, c, d) &+ x[k] &+ 0x6ed9eba1, s)
                case 1: d = rot(d &+ hh(a, b, c) &+ x[k] &+ 0x6ed9eba1, s)
                case 2: c = rot(c &+ hh(d, a, b) &+ x[k] &+ 0x6ed9eba1, s)
                default: b = rot(b &+ hh(c, d, a) &+ x[k] &+ 0x6ed9eba1, s)
                }
            }

            a = a &+ aa
            b = b &+ bb
            c = c &+ cc
            d = d &+ dd
            offset += 64
        }

        var out = [UInt8]()
        for value in [a, b, c, d] {
            for i in 0..<4 {
                out.append(UInt8((value >> (8 * UInt32(i))) & 0xff))
            }
        }
        return out
    }
}

// MARK: - NTLMv2

enum NTLM {
    static let flagUnicode: UInt32 = 0x00000001
    static let flagRequestTarget: UInt32 = 0x00000004
    static let flagNTLM: UInt32 = 0x00000200
    static let flagAlwaysSign: UInt32 = 0x00008000
    static let flagExtendedSession: UInt32 = 0x00080000
    static let flagTargetInfo: UInt32 = 0x00800000

    static func utf16(_ text: String) -> [UInt8] {
        var out = [UInt8]()
        for unit in text.utf16 {
            out.append(UInt8(unit & 0xff))
            out.append(UInt8(unit >> 8))
        }
        return out
    }

    static func type1(domain: String, workstation: String) -> Data {
        let flags = flagUnicode | flagRequestTarget | flagNTLM | flagAlwaysSign | flagExtendedSession | flagTargetInfo
        let dom = utf16(domain.uppercased())
        let ws = utf16(workstation.uppercased())

        var message = Data()
        message.append(contentsOf: [0x4e, 0x54, 0x4c, 0x4d, 0x53, 0x53, 0x50, 0x00])
        message.putU32(1)
        message.putU32(flags)
        let payloadStart = 32
        message.putU16(UInt16(dom.count))
        message.putU16(UInt16(dom.count))
        message.putU32(UInt32(payloadStart + ws.count))
        message.putU16(UInt16(ws.count))
        message.putU16(UInt16(ws.count))
        message.putU32(UInt32(payloadStart))
        message.append(contentsOf: ws)
        message.append(contentsOf: dom)
        return message
    }

    struct Challenge {
        let serverChallenge: Data
        let targetInfo: Data
        let flags: UInt32
        let needsMIC: Bool
    }

    static func parseChallenge(_ data: Data) -> Challenge? {
        guard data.count > 48,
              data[0] == 0x4e, data[8] == 0x02 else { return nil }
        let flags = data.u32(20)
        let server = data.subdata(in: 24..<32)

        var targetInfo = Data()
        let infoLen = Int(data.u16(40))
        let infoOffset = Int(data.u32(44))
        if infoLen > 0, infoOffset + infoLen <= data.count {
            targetInfo = data.subdata(in: infoOffset..<(infoOffset + infoLen))
        }

        var needsMIC = false
        var index = 0
        while index + 4 <= targetInfo.count {
            let identifier = targetInfo.u16(index)
            let length = Int(targetInfo.u16(index + 2))
            if index + 4 + length > targetInfo.count { break }
            if identifier == 6, length == 4 {
                let value = targetInfo.u32(index + 4)
                if value & 0x00000002 != 0 { needsMIC = true }
            }
            index += 4 + length
        }
        if targetInfo.isEmpty { needsMIC = false }

        return Challenge(serverChallenge: server, targetInfo: targetInfo, flags: flags, needsMIC: needsMIC)
    }

    struct AuthResult {
        let message: Data
        let sessionKey: Data
    }

    static func type3(challenge: Challenge,
                      user: String,
                      password: String,
                      domain: String,
                      workstation: String,
                      type1Message: Data,
                      type2Message: Data) -> AuthResult {
        let passwordBytes = utf16(password)
        let ntHash = MD4.hash(passwordBytes)

        var identity = utf16(user.uppercased())
        identity.append(contentsOf: utf16(domain.uppercased()))
        let identityKey = SymmetricKey(data: Data(ntHash))
        let ntlmv2Hash = Data(HMAC<Insecure.MD5>.authenticationCode(for: Data(identity), using: identityKey))

        let seconds = Date().timeIntervalSince1970 + 11644473600
        let timestamp = UInt64(seconds * 10_000_000)
        var clientChallenge = [UInt8]()
        var random = SystemRandomNumberGenerator()
        for _ in 0..<8 { clientChallenge.append(UInt8.random(in: 0...255, using: &random)) }

        var blob = Data()
        blob.append(contentsOf: [0x01, 0x01, 0x00, 0x00])
        blob.putU32(0)
        blob.putU64(timestamp)
        blob.append(contentsOf: clientChallenge)
        blob.putU32(0)
        blob.append(challenge.targetInfo)
        blob.putU32(0)

        var proofInput = Data()
        proofInput.append(challenge.serverChallenge)
        proofInput.append(blob)
        let v2Key = SymmetricKey(data: ntlmv2Hash)
        let proof = Data(HMAC<Insecure.MD5>.authenticationCode(for: proofInput, using: v2Key))
        let sessionBaseKey = Data(HMAC<Insecure.MD5>.authenticationCode(for: proof, using: v2Key))

        var ntResponse = Data()
        ntResponse.append(proof)
        ntResponse.append(blob)

        let domainBytes = utf16(domain)
        let userBytes = utf16(user)
        let workstationBytes = utf16(workstation)
        let lmResponse = Data([UInt8](repeating: 0, count: 24))

        let micBytes = challenge.needsMIC ? 16 : 0
        let payloadStart = 64 + 8 + micBytes

        var payload = Data()
        let domainOffset = payloadStart
        payload.append(contentsOf: domainBytes)
        let userOffset = payloadStart + payload.count
        payload.append(contentsOf: userBytes)
        let workstationOffset = payloadStart + payload.count
        payload.append(contentsOf: workstationBytes)
        let lmOffset = payloadStart + payload.count
        payload.append(lmResponse)
        let ntOffset = payloadStart + payload.count
        payload.append(ntResponse)

        var message = Data()
        message.append(contentsOf: [0x4e, 0x54, 0x4c, 0x4d, 0x53, 0x53, 0x50, 0x00])
        message.putU32(3)
        message.putU16(UInt16(lmResponse.count))
        message.putU16(UInt16(lmResponse.count))
        message.putU32(UInt32(lmOffset))
        message.putU16(UInt16(ntResponse.count))
        message.putU16(UInt16(ntResponse.count))
        message.putU32(UInt32(ntOffset))
        message.putU16(UInt16(domainBytes.count))
        message.putU16(UInt16(domainBytes.count))
        message.putU32(UInt32(domainOffset))
        message.putU16(UInt16(userBytes.count))
        message.putU16(UInt16(userBytes.count))
        message.putU32(UInt32(userOffset))
        message.putU16(UInt16(workstationBytes.count))
        message.putU16(UInt16(workstationBytes.count))
        message.putU32(UInt32(workstationOffset))
        message.putU16(0)
        message.putU16(0)
        message.putU32(UInt32(payloadStart))
        let flags = flagUnicode | flagRequestTarget | flagNTLM | flagAlwaysSign | flagExtendedSession
        message.putU32(flags)
        message.append(contentsOf: [UInt8](repeating: 0, count: 8))
        if challenge.needsMIC {
            message.append(contentsOf: [UInt8](repeating: 0, count: 16))
        }
        message.append(payload)

        if challenge.needsMIC {
            var micInput = Data()
            micInput.append(type1Message)
            micInput.append(type2Message)
            micInput.append(message)
            let mic = Data(HMAC<Insecure.MD5>.authenticationCode(for: micInput, using: SymmetricKey(data: sessionBaseKey)))
            message.replaceSubrange(72..<88, with: mic)
        }

        return AuthResult(message: message, sessionKey: sessionBaseKey)
    }
}

// MARK: - 小工具

extension Data {
    mutating func putU8(_ value: UInt8) { append(value) }
    mutating func putU16(_ value: UInt16) {
        append(UInt8(value & 0xff))
        append(UInt8(value >> 8))
    }
    mutating func putU32(_ value: UInt32) {
        for i in 0..<4 { append(UInt8((value >> (8 * UInt32(i))) & 0xff)) }
    }
    mutating func putU64(_ value: UInt64) {
        for i in 0..<8 { append(UInt8((value >> (8 * UInt64(i))) & 0xff)) }
    }
    func u8(_ offset: Int) -> UInt8 {
        guard offset < count else { return 0 }
        return self[offset]
    }
    func u16(_ offset: Int) -> UInt16 {
        guard offset + 1 < count else { return 0 }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }
    func u32(_ offset: Int) -> UInt32 {
        guard offset + 3 < count else { return 0 }
        var value: UInt32 = 0
        for i in 0..<4 { value |= UInt32(self[offset + i]) << (8 * UInt32(i)) }
        return value
    }
    func u64(_ offset: Int) -> UInt64 {
        guard offset + 7 < count else { return 0 }
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(self[offset + i]) << (8 * UInt64(i)) }
        return value
    }
}
