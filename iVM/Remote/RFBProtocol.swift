import Foundation

/// The client half of RFB (RFC 6143), with no networking inside it.
///
/// `receive` takes whatever bytes arrived and advances a small state machine
/// from the version banner to a live framebuffer. Everything it needs to send
/// goes out through the `send` closure, so the whole protocol — handshake,
/// VNC authentication, framebuffer updates, Hextile and RRE decoding — can be
/// driven by a test with byte arrays instead of a server.
///
/// Supported on purpose:
///
///   * versions 3.3, 3.7 and 3.8 (889, which Apple reports, is treated as 3.8)
///   * security types None (1) and VNC Authentication (2)
///   * encodings Raw, CopyRect, RRE, Hextile and the desktop-size extension
///
/// Everything else fails with a sentence naming what the server wanted, never
/// by hanging.
final class RFBProtocol {
    struct ServerInfo: Equatable {
        var width: Int
        var height: Int
        var name: String
    }

    enum SecurityType: UInt8 {
        case none = 1
        case vncAuthentication = 2
    }

    let framebuffer = RFBFramebuffer()

    /// Called once the handshake is complete and the first update is on its way.
    var onReady: ((ServerInfo) -> Void)?
    /// Called when a server wants a password; the UI shows "signing in".
    var onAuthenticating: (() -> Void)?
    /// Called after a complete FramebufferUpdate has been applied.
    /// Called after every complete FramebufferUpdate, including one with no
    /// rectangles. The argument says whether any pixel was written, so the
    /// session can skip the image rebuild but must still request the next
    /// update: a zero-rect update is a legal answer to an incremental request.
    var onUpdate: ((Bool) -> Void)?
    var onFailure: ((String) -> Void)?
    var onClosed: (() -> Void)?
    var onClipboard: ((String) -> Void)?

    private(set) var info: ServerInfo?

    private enum Phase {
        case version
        case security
        case challenge
        case securityResult
        case serverInit
        case ready
    }

    private let password: String
    private let sendBytes: (Data) -> Void
    private var phase: Phase = .version
    private var buffer: [UInt8] = []
    private var minor = 8
    private var securityType: UInt8 = 0
    private var failed = false
    private var unsupportedEncoding: Int32?
    /// Whether the last update actually wrote a pixel. Servers send empty
    /// updates as keepalives; copying a full framebuffer for one is waste.
    private var appliedPixels = false

    init(password: String = "", send: @escaping (Data) -> Void) {
        self.password = password
        self.sendBytes = send
    }

    // MARK: - Input

    func receive(_ data: Data) {
        guard !failed else { return }
        buffer.append(contentsOf: data)
        // A full raw update of the largest accepted screen is 96 MB; 128 MiB
        // leaves room for the header and rect records. Past that the server
        // is not speaking this protocol, and waiting would exhaust memory.
        guard buffer.count <= 128 * 1024 * 1024 else {
            fail("The server sent more than 128 MB without completing a message. The connection is not usable.")
            return
        }
        pump()
    }

    /// A transport-level failure, reported in the same place as a protocol one.
    func fail(_ message: String) {
        guard !failed else { return }
        failed = true
        onFailure?(message)
    }

    func serverClosed() {
        guard !failed else { return }
        failed = true
        onClosed?()
    }

    // MARK: - Outbound

    func requestUpdate(incremental: Bool) {
        guard phase == .ready, let info = info else { return }
        var bytes: [UInt8] = [3, incremental ? 1 : 0]
        Self.appendU16(&bytes, 0)
        Self.appendU16(&bytes, 0)
        Self.appendU16(&bytes, info.width)
        Self.appendU16(&bytes, info.height)
        sendBytes(Data(bytes))
    }

    func sendKey(keysym: UInt32, down: Bool) {
        guard phase == .ready else { return }
        var bytes: [UInt8] = [4, down ? 1 : 0, 0, 0]
        bytes.append(UInt8(truncatingIfNeeded: keysym >> 24))
        bytes.append(UInt8(truncatingIfNeeded: keysym >> 16))
        bytes.append(UInt8(truncatingIfNeeded: keysym >> 8))
        bytes.append(UInt8(truncatingIfNeeded: keysym))
        sendBytes(Data(bytes))
    }

    /// ClientCutText: what the phone's clipboard holds, offered to the
    /// remote machine. Servers may ignore it; those that implement it paste
    /// it into the focused window.
    func sendClientCutText(_ text: String) {
        guard phase == .ready else { return }
        let utf8 = Array(text.utf8.prefix(1 << 20))
        var bytes: [UInt8] = [6, 0, 0, 0]
        Self.appendU32(&bytes, UInt32(utf8.count))
        bytes.append(contentsOf: utf8)
        sendBytes(Data(bytes))
    }

    func sendPointer(x: Int, y: Int, buttonMask: Int) {
        guard phase == .ready else { return }
        var bytes: [UInt8] = [5, UInt8(truncatingIfNeeded: buttonMask)]
        Self.appendU16(&bytes, max(0, min(x, 65535)))
        Self.appendU16(&bytes, max(0, min(y, 65535)))
        sendBytes(Data(bytes))
    }

    // MARK: - Pump

    private func pump() {
        var progressed = true
        while progressed, !failed {
            progressed = false
            switch phase {
            case .version: progressed = readVersion()
            case .security: progressed = readSecurityTypes()
            case .challenge: progressed = readChallenge()
            case .securityResult: progressed = readSecurityResult()
            case .serverInit: progressed = readServerInit()
            case .ready: progressed = readServerMessage()
            }
        }
    }

    // MARK: - Handshake

    private func readVersion() -> Bool {
        guard buffer.count >= 12 else { return false }
        let text = String(decoding: buffer[0..<12], as: UTF8.self)
        guard text.hasPrefix("RFB ") else {
            fail("The server did not answer with an RFB version banner. Is that address really a VNC server?")
            return false
        }
        guard let major = Int(text.dropFirst(4).prefix(3)) else {
            fail("The server's version banner could not be read: \(text.trimmingCharacters(in: .whitespacesAndNewlines)).")
            return false
        }
        guard major == 3 else {
            fail("RFB \(text.dropFirst(4)) is not supported. iVM speaks RFB 3.3, 3.7 and 3.8.")
            return false
        }
        let serverMinor = Int(text.dropFirst(8).prefix(3)) ?? 3
        // 889 is Apple's number; its handshake is the 3.8 one. Anything else
        // unknown in 3.x is treated as 3.3, which is what RFC 6143 asks for.
        if serverMinor >= 8 {
            minor = 8
        } else if serverMinor >= 7 {
            minor = 7
        } else {
            minor = 3
        }
        consume(12)
        send("RFB 003.00\(minor)\n")
        phase = .security
        return true
    }

    private func readSecurityTypes() -> Bool {
        if minor >= 7 {
            guard let count = buffer.first else { return false }
            if count == 0 {
                guard buffer.count >= 5 else { return false }
                let length = Int(be32(at: 1))
                guard buffer.count >= 5 + length else { return false }
                let reason = String(decoding: buffer[5..<(5 + length)], as: UTF8.self)
                fail(reason.isEmpty ? "The server refused the connection." : reason)
                return false
            }
            let total = 1 + Int(count)
            guard buffer.count >= total else { return false }
            let types = Array(buffer[1..<total])
            consume(total)
            return chooseSecurity(types, replyWithType: true)
        }

        guard buffer.count >= 4 else { return false }
        let type = be32(at: 0)
        if type == 0 {
            guard buffer.count >= 8 else { return false }
            let length = Int(be32(at: 4))
            guard buffer.count >= 8 + length else { return false }
            let reason = String(decoding: buffer[8..<(8 + length)], as: UTF8.self)
            fail(reason.isEmpty ? "The server refused the connection." : reason)
            return false
        }
        consume(4)
        return chooseSecurity([UInt8(truncatingIfNeeded: type)], replyWithType: false)
    }

    private func chooseSecurity(_ types: [UInt8], replyWithType: Bool) -> Bool {
        let available = Set(types)
        if available.contains(SecurityType.none.rawValue) {
            securityType = SecurityType.none.rawValue
        } else if available.contains(SecurityType.vncAuthentication.rawValue) {
            securityType = SecurityType.vncAuthentication.rawValue
        } else {
            let names = types.map(Self.securityName).joined(separator: ", ")
            fail("The server only offers \(names), which iVM does not implement. Turn on “None” or “VNC authentication” on the server, or use its built-in viewer.")
            return false
        }

        if replyWithType {
            if minor >= 7 {
                send([securityType])
            } else {
                var bytes: [UInt8] = []
                Self.appendU32(&bytes, UInt32(securityType))
                send(bytes)
            }
        }

        if securityType == SecurityType.vncAuthentication.rawValue {
            onAuthenticating?()
            phase = .challenge
        } else {
            finishSecurity()
        }
        return true
    }

    /// Versions 3.3 and 3.7 skip SecurityResult for "None" and go straight to
    /// the initialisation messages. 3.8 always sends it.
    private func finishSecurity() {
        if minor >= 8 {
            phase = .securityResult
        } else {
            sendClientInit()
        }
    }

    private func readChallenge() -> Bool {
        guard buffer.count >= 16 else { return false }
        let challenge = Array(buffer[0..<16])
        consume(16)
        send(DES.vncResponse(password: password, challenge: challenge))
        phase = .securityResult
        return true
    }

    private func readSecurityResult() -> Bool {
        guard buffer.count >= 4 else { return false }
        let result = be32(at: 0)
        guard result != 0 else {
            consume(4)
            sendClientInit()
            return true
        }

        // Only 3.8 sends a reason string. Reading one in 3.3 or 3.7 would
        // consume the beginning of the next message and hang the session.
        guard minor >= 8 else {
            consume(4)
            fail("Authentication failed. Check the VNC password.")
            return false
        }
        guard buffer.count >= 8 else { return false }
        let length = Int(be32(at: 4))
        guard buffer.count >= 8 + length else { return false }
        let reason = String(decoding: buffer[8..<(8 + length)], as: UTF8.self)
        consume(8 + length)
        fail(reason.isEmpty ? "Authentication failed. Check the VNC password." : reason)
        return false
    }

    private func sendClientInit() {
        // Shared = 1: do not disconnect anybody else who is watching.
        send([1])
        phase = .serverInit
    }

    private func readServerInit() -> Bool {
        guard buffer.count >= 24 else { return false }
        let width = Int(be16(at: 0))
        let height = Int(be16(at: 2))
        let nameLength = Int(be32(at: 20))
        // The length is server-controlled; refuse it before waiting for bytes
        // that a hostile or broken server may never send.
        guard nameLength <= 4096 else {
            fail("The server named its desktop with \(nameLength) bytes, which is not a name.")
            return false
        }
        guard buffer.count >= 24 + nameLength else { return false }
        let name = String(decoding: buffer[24..<(24 + nameLength)], as: UTF8.self)
        consume(24 + nameLength)

        // A 5K iMac and a 6K Pro Display XDR must both be able to connect:
        // the limit is total pixels, not a 4K width. Beyond it the allocation
        // would be something a phone cannot afford, and the number is named.
        guard width > 0, height > 0,
              width <= RFBFramebuffer.maximumDimension,
              height <= RFBFramebuffer.maximumDimension,
              width * height <= RFBFramebuffer.maximumPixels else {
            fail("The server reported \(width)×\(height). iVM accepts up to 24 megapixels (a 6K display) and \(RFBFramebuffer.maximumDimension) pixels per side.")
            return false
        }

        framebuffer.resize(width: width, height: height)
        sendSetPixelFormat()
        sendSetEncodings()

        let serverInfo = ServerInfo(width: width, height: height, name: name)
        info = serverInfo
        phase = .ready
        onReady?(serverInfo)
        requestUpdate(incremental: false)
        return true
    }

    private func sendSetPixelFormat() {
        var bytes: [UInt8] = [0, 0, 0, 0]
        bytes.append(contentsOf: RFBPixelFormat.requested.encoded)
        send(bytes)
    }

    private func sendSetEncodings() {
        // Order matters: the server picks the first one it understands.
        let encodings: [Int32] = [5, 2, 1, 0, -223]
        var bytes: [UInt8] = [2, 0]
        Self.appendU16(&bytes, encodings.count)
        for encoding in encodings {
            Self.appendI32(&bytes, encoding)
        }
        send(bytes)
    }

    // MARK: - Ready

    private func readServerMessage() -> Bool {
        guard let type = buffer.first else { return false }
        switch type {
        case 0:
            return readFramebufferUpdate()
        case 1:
            // SetColourMapEntries: header, then count × 6-byte entries. Ignored
            // on a true-colour connection, but the bytes still have to go or
            // the next message is read from the middle of this one.
            guard buffer.count >= 6 else { return false }
            let entries = be16(at: 4)
            let total = 6 + entries * 6
            guard buffer.count >= total else { return false }
            consume(total)
            return true
        case 2:
            consume(1)
            return true
        case 3:
            guard buffer.count >= 8 else { return false }
            let length = Int(be32(at: 4))
            guard length <= 4 * 1024 * 1024 else {
                fail("The server sent \(length) bytes of clipboard text; iVM caps it at 4 MB.")
                return false
            }
            guard buffer.count >= 8 + length else { return false }
            let text = String(decoding: buffer[8..<(8 + length)], as: UTF8.self)
            consume(8 + length)
            onClipboard?(text)
            return true
        default:
            fail("The server sent message type \(type), which iVM does not understand.")
            return false
        }
    }

    private func readFramebufferUpdate() -> Bool {
        unsupportedEncoding = nil
        guard let total = measureUpdate() else {
            if let encoding = unsupportedEncoding {
                fail("The server used encoding \(encoding), which iVM did not ask for. Turn off tight, ZRLE or Zlib compression on the server.")
            }
            return false
        }
        guard buffer.count >= total else { return false }

        guard applyRects() else {
            fail("A framebuffer update from the server was malformed.")
            return false
        }
        consume(total)
        onUpdate?(appliedPixels)
        return true
    }

    /// How many bytes the update needs, without touching the framebuffer.
    /// Returns nil when more bytes are needed — or when the encoding is one
    /// this client never advertised.
    private func measureUpdate() -> Int? {
        var reader = ByteReader(buffer)
        guard reader.u8() == 0, reader.u8() != nil, let count = reader.u16() else { return nil }
        let step = RFBPixelFormat.requested.bytesPerPixel
        for _ in 0..<count {
            guard reader.u16() != nil, reader.u16() != nil,
                  let rectWidth = reader.u16(), let rectHeight = reader.u16(),
                  let encoding = reader.i32() else { return nil }
            switch encoding {
            case 0:
                guard reader.skip(rectWidth * rectHeight * step) else { return nil }
            case 1:
                guard reader.skip(4) else { return nil }
            case 2:
                // RRE is a background pixel, then a count, then subrects.
                guard reader.skip(step), let subrects = reader.u32() else { return nil }
                guard reader.skip(Int(subrects) * (step + 8)) else { return nil }
            case 5:
                guard measureHextile(&reader, width: rectWidth, height: rectHeight, step: step) else { return nil }
            case -223:
                break
            default:
                unsupportedEncoding = encoding
                return nil
            }
        }
        return reader.index
    }

    private func measureHextile(_ reader: inout ByteReader, width: Int, height: Int, step: Int) -> Bool {
        var row = 0
        while row < height {
            let tileHeight = min(16, height - row)
            var column = 0
            while column < width {
                let tileWidth = min(16, width - column)
                guard let subencoding = reader.u8() else { return false }
                if subencoding & 0x01 != 0 {
                    guard reader.skip(tileWidth * tileHeight * step) else { return false }
                } else {
                    if subencoding & 0x02 != 0, !reader.skip(step) { return false }
                    if subencoding & 0x04 != 0, !reader.skip(step) { return false }
                    if subencoding & 0x08 != 0 {
                        guard let count = reader.u8() else { return false }
                        let perSubrect = subencoding & 0x10 != 0 ? step + 2 : 2
                        guard reader.skip(Int(count) * perSubrect) else { return false }
                    }
                }
                column += 16
            }
            row += 16
        }
        return true
    }

    private func applyRects() -> Bool {
        appliedPixels = false
        var reader = ByteReader(buffer)
        guard reader.u8() != nil, reader.u8() != nil, let count = reader.u16() else { return false }
        for _ in 0..<count {
            guard let x = reader.u16(), let y = reader.u16(),
                  let width = reader.u16(), let height = reader.u16(),
                  let encoding = reader.i32() else { return false }
            switch encoding {
            case 0:
                var cursor = reader.index
                framebuffer.applyRaw(
                    x: x, y: y, width: width, height: height,
                    bytes: buffer, cursor: &cursor, format: .requested
                )
                reader.index = cursor
                appliedPixels = true
            case 1:
                guard let sourceX = reader.u16(), let sourceY = reader.u16() else { return false }
                framebuffer.applyCopyRect(x: x, y: y, width: width, height: height, sourceX: sourceX, sourceY: sourceY)
                appliedPixels = true
            case 2:
                var cursor = reader.index
                guard framebuffer.applyRRE(
                    x: x, y: y, width: width, height: height,
                    bytes: buffer, cursor: &cursor
                ) else { return false }
                reader.index = cursor
                appliedPixels = true
            case 5:
                var cursor = reader.index
                framebuffer.applyHextile(
                    x: x, y: y, width: width, height: height,
                    bytes: buffer, cursor: &cursor
                )
                reader.index = cursor
                appliedPixels = true
            case -223:
                // Desktop size extension: the rectangle *is* the new screen.
                // If it cannot be allocated, the session must fail rather
                // than request and draw a size the framebuffer does not have.
                let accepted = framebuffer.resize(width: width, height: height)
                    || (framebuffer.width == width && framebuffer.height == height)
                guard accepted else {
                    fail("The server resized the desktop to \(width)×\(height), beyond iVM's 24-megapixel limit.")
                    return false
                }
                if let current = info {
                    info = ServerInfo(width: width, height: height, name: current.name)
                }
                appliedPixels = true
            default:
                return false
            }
        }
        return true
    }

    // MARK: - Bytes

    private func send(_ bytes: [UInt8]) {
        sendBytes(Data(bytes))
    }

    private func send(_ text: String) {
        sendBytes(Data(text.utf8))
    }

    private func consume(_ count: Int) {
        guard count > 0 else { return }
        buffer.removeFirst(min(count, buffer.count))
    }

    private func be16(at index: Int) -> Int {
        guard index >= 0, index + 1 < buffer.count else { return 0 }
        return Int(buffer[index]) << 8 | Int(buffer[index + 1])
    }

    private func be32(at index: Int) -> UInt32 {
        guard index >= 0, index + 4 <= buffer.count else { return 0 }
        let high = UInt32(buffer[index]) << 24 | UInt32(buffer[index + 1]) << 16
        let low = UInt32(buffer[index + 2]) << 8 | UInt32(buffer[index + 3])
        return high | low
    }

    private static func appendU16(_ bytes: inout [UInt8], _ value: Int) {
        let clamped = max(0, min(value, 65535))
        bytes.append(UInt8(truncatingIfNeeded: clamped >> 8))
        bytes.append(UInt8(truncatingIfNeeded: clamped))
    }

    private static func appendU32(_ bytes: inout [UInt8], _ value: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    private static func appendI32(_ bytes: inout [UInt8], _ value: Int32) {
        appendU32(&bytes, UInt32(bitPattern: value))
    }

    private static func securityName(_ type: UInt8) -> String {
        switch type {
        case 1: return "None (1)"
        case 2: return "VNC authentication (2)"
        case 16: return "Tight (16)"
        case 18: return "TLS (18)"
        case 19: return "VeNCrypt (19)"
        case 20: return "SASL (20)"
        case 21: return "MD5 (21)"
        case 22: return "xvp (22)"
        case 30: return "Apple Remote Management (30)"
        case 35: return "Apple ARD (35)"
        default: return "type \(type)"
        }
    }
}

/// A cursor over the receive buffer that reports "not yet" instead of
/// trapping. Measurement runs first, so the apply pass can trust the bounds.
private struct ByteReader {
    let bytes: [UInt8]
    var index: Int

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        self.index = 0
    }

    mutating func u8() -> UInt8? {
        guard index < bytes.count else { return nil }
        defer { index += 1 }
        return bytes[index]
    }

    mutating func u16() -> Int? {
        guard index + 2 <= bytes.count else { return nil }
        let value = Int(bytes[index]) << 8 | Int(bytes[index + 1])
        index += 2
        return value
    }

    mutating func u32() -> UInt32? {
        guard index + 4 <= bytes.count else { return nil }
        let high = UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16
        let low = UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
        index += 4
        return high | low
    }

    mutating func i32() -> Int32? {
        guard let value = u32() else { return nil }
        return Int32(bitPattern: value)
    }

    mutating func skip(_ count: Int) -> Bool {
        guard count >= 0, index + count <= bytes.count else { return false }
        index += count
        return true
    }
}
