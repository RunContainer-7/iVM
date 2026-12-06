import XCTest

@testable import iVM

/// The remote desktop's wire protocol, driven with bytes instead of a server:
/// every handshake, every encoding and the authentication path.
final class RFBProtocolTests: XCTestCase {

    // MARK: - Handshake

    func testNoneAuthenticationOn38() {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }
        var ready: RFBProtocol.ServerInfo?
        proto.onReady = { ready = $0 }

        proto.receive(Data("RFB 003.008\n".utf8))
        XCTAssertEqual(String(decoding: output.bytes, as: UTF8.self), "RFB 003.008\n")

        output.reset()
        proto.receive(Data([1, 1])) // one security type: None
        XCTAssertEqual(output.bytes, [1], "the client must answer with one byte on 3.8")

        output.reset()
        proto.receive(Data([0, 0, 0, 0])) // SecurityResult OK
        XCTAssertEqual(output.bytes, [1], "ClientInit, shared")

        output.reset()
        proto.receive(Data(serverInit(width: 4, height: 2, name: "Test Desktop")))
        XCTAssertEqual(ready?.name, "Test Desktop")
        XCTAssertEqual(ready?.width, 4)
        XCTAssertEqual(proto.framebuffer.snapshot().width, 4)
        XCTAssertEqual(proto.framebuffer.snapshot().height, 2)

        // SetPixelFormat, SetEncodings, then a full update request.
        XCTAssertEqual(output.bytes.first, 0, "SetPixelFormat is message type 0")
        XCTAssertEqual(output.bytes[20], 2, "SetEncodings follows the 20-byte pixel format")
        XCTAssertEqual(Int(output.bytes[22]) << 8 | Int(output.bytes[23]), 5, "five encodings")
        XCTAssertEqual(output.bytes[44], 3, "FramebufferUpdateRequest")
        XCTAssertEqual(output.bytes[45], 0, "the first request is not incremental")
    }

    func testNoneAuthenticationOn33SkipsSecurityResult() {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }

        proto.receive(Data("RFB 003.003\n".utf8))
        XCTAssertEqual(String(decoding: output.bytes, as: UTF8.self), "RFB 003.003\n")

        output.reset()
        proto.receive(Data([0, 0, 0, 1])) // the server decides: None
        XCTAssertEqual(output.bytes, [1], "3.3 answers the type itself, then sends ClientInit")
    }

    func testNoneAuthenticationOn37SkipsSecurityResult() {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }

        proto.receive(Data("RFB 003.007\n".utf8))
        XCTAssertEqual(String(decoding: output.bytes, as: UTF8.self), "RFB 003.007\n")

        output.reset()
        proto.receive(Data([1, 1]))
        XCTAssertEqual(output.bytes, [1, 1], "one-byte choice, then ClientInit")
    }

    func testAppleVersionIsTreatedAs38() {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }
        proto.receive(Data("RFB 003.889\n".utf8))
        XCTAssertEqual(String(decoding: output.bytes, as: UTF8.self), "RFB 003.008\n")
    }

    func testUnknownVersionIsRefusedWithItsName() {
        let proto = RFBProtocol { _ in }
        var failure: String?
        proto.onFailure = { failure = $0 }
        proto.receive(Data("RFB 004.000\n".utf8))
        XCTAssertNotNil(failure)
        XCTAssertTrue(failure?.contains("RFB") == true)
    }

    func testUnsupportedSecurityTypeNamesIt() {
        let proto = RFBProtocol { _ in }
        var failure: String?
        proto.onFailure = { failure = $0 }

        proto.receive(Data("RFB 003.008\n".utf8))
        proto.receive(Data([1, 19])) // VeNCrypt only

        let message = failure ?? ""
        XCTAssertTrue(message.contains("VeNCrypt"), message)
        XCTAssertTrue(message.contains("None"), message)
    }

    // MARK: - VNC authentication

    func testVNCAuthenticationSendsTheChallengeResponse() {
        let output = Recipient()
        let proto = RFBProtocol(password: "secret") { output.data.append($0) }
        var authenticating = false
        proto.onAuthenticating = { authenticating = true }

        proto.receive(Data("RFB 003.008\n".utf8))
        output.reset()
        proto.receive(Data([1, 2])) // only VNC authentication
        XCTAssertTrue(authenticating)
        XCTAssertEqual(output.bytes, [2])

        output.reset()
        proto.receive(Data((0..<16).map { UInt8($0) }))
        XCTAssertEqual(
            bytesToHex(output.bytes),
            "EE22539F33A5983EC12F9C2EDBC995DD",
            "DES challenge-response regression"
        )

        output.reset()
        proto.receive(Data([0, 0, 0, 0]))
        XCTAssertEqual(output.bytes, [1], "ClientInit after a successful sign-in")
    }

    func testAuthenticationFailureCarriesTheReason() {
        let output = Recipient()
        let proto = RFBProtocol(password: "wrong") { output.data.append($0) }
        var failure: String?
        proto.onFailure = { failure = $0 }

        proto.receive(Data("RFB 003.008\n".utf8))
        proto.receive(Data([1, 2]))
        proto.receive(Data((0..<16).map { UInt8($0) }))

        let reason = Array("Bad password".utf8)
        var result: [UInt8] = [0, 0, 0, 1, 0, 0, 0, UInt8(reason.count)]
        result.append(contentsOf: reason)
        proto.receive(Data(result))

        XCTAssertEqual(failure, "Bad password")
    }

    // MARK: - Framebuffer updates

    func testRawUpdateLandsInTheFramebuffer() {
        let (proto, output) = ready(width: 4, height: 2)
        var updates = 0
        proto.onUpdate = { _ in updates += 1 }
        output.reset()

        var update = updateHeader(count: 1)
        update.append(contentsOf: rect(x: 0, y: 0, width: 2, height: 1, encoding: 0))
        update.append(contentsOf: pixel(0xFF0000))
        update.append(contentsOf: pixel(0x00FF00))
        proto.receive(Data(update))

        XCTAssertEqual(updates, 1)
        XCTAssertEqual(proto.framebuffer.pixel(x: 0, y: 0), 0xFF0000)
        XCTAssertEqual(proto.framebuffer.pixel(x: 1, y: 0), 0x00FF00)
        XCTAssertEqual(proto.framebuffer.pixel(x: 3, y: 1), 0x000000, "untouched pixels stay black")
    }

    func testAnEmptyUpdateStillCompletesTheRequest() {
        let (proto, output) = ready(width: 4, height: 2)
        var changes: [Bool] = []
        var failure: String?
        proto.onUpdate = { changes.append($0) }
        proto.onFailure = { failure = $0 }
        output.reset()

        proto.receive(Data(updateHeader(count: 0)))

        XCTAssertEqual(changes, [false], "a zero-rect update is a complete answer, not silence")
        XCTAssertNil(failure, "an empty update is not a protocol error")
    }

    func testSplitDeliveryDoesNotLoseAPixel() {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }
        var readyInfo: RFBProtocol.ServerInfo?
        proto.onReady = { readyInfo = $0 }

        var all = Array("RFB 003.008\n".utf8)
        all.append(contentsOf: [1, 1])
        all.append(contentsOf: [0, 0, 0, 0])
        all.append(contentsOf: serverInit(width: 2, height: 1, name: "Slow"))

        for byte in all {
            proto.receive(Data([byte]))
        }
        XCTAssertEqual(readyInfo?.name, "Slow", "a server that dribbles bytes must still complete")
    }

    func testHextileRawTile() {
        let (proto, _) = ready(width: 2, height: 2)

        var update = updateHeader(count: 1)
        update.append(contentsOf: rect(x: 0, y: 0, width: 2, height: 2, encoding: 5))
        update.append(0x01) // raw tile
        update.append(contentsOf: pixel(0xFF0000))
        update.append(contentsOf: pixel(0x00FF00))
        update.append(contentsOf: pixel(0x0000FF))
        update.append(contentsOf: pixel(0xFFFFFF))
        proto.receive(Data(update))

        XCTAssertEqual(proto.framebuffer.pixel(x: 0, y: 0), 0xFF0000)
        XCTAssertEqual(proto.framebuffer.pixel(x: 1, y: 0), 0x00FF00)
        XCTAssertEqual(proto.framebuffer.pixel(x: 0, y: 1), 0x0000FF)
        XCTAssertEqual(proto.framebuffer.pixel(x: 1, y: 1), 0xFFFFFF)
    }

    func testHextileBackgroundAndColouredSubrect() {
        let (proto, _) = ready(width: 4, height: 4)

        var update = updateHeader(count: 1)
        update.append(contentsOf: rect(x: 0, y: 0, width: 4, height: 4, encoding: 5))
        update.append(0x02 | 0x08 | 0x10) // background, subrects, coloured
        update.append(contentsOf: pixel(0x0000FF)) // background blue
        update.append(1) // one subrect
        update.append(contentsOf: pixel(0xFFFFFF)) // white
        update.append(contentsOf: [0x11, 0x11]) // x=1, y=1, w=2, h=2
        proto.receive(Data(update))

        XCTAssertEqual(proto.framebuffer.pixel(x: 0, y: 0), 0x0000FF)
        XCTAssertEqual(proto.framebuffer.pixel(x: 3, y: 3), 0x0000FF)
        XCTAssertEqual(proto.framebuffer.pixel(x: 1, y: 1), 0xFFFFFF)
        XCTAssertEqual(proto.framebuffer.pixel(x: 2, y: 2), 0xFFFFFF)
    }

    func testRREUpdate() {
        let (proto, _) = ready(width: 4, height: 4)

        var update = updateHeader(count: 1)
        update.append(contentsOf: rect(x: 0, y: 0, width: 4, height: 4, encoding: 2))
        update.append(contentsOf: pixel(0xFF0000)) // background red
        update.append(contentsOf: [0, 0, 0, 1]) // one subrect
        update.append(contentsOf: pixel(0xFFFFFF))
        update.append(contentsOf: [0, 1, 0, 1, 0, 2, 0, 2]) // x, y, w, h
        proto.receive(Data(update))

        XCTAssertEqual(proto.framebuffer.pixel(x: 0, y: 0), 0xFF0000)
        XCTAssertEqual(proto.framebuffer.pixel(x: 1, y: 1), 0xFFFFFF)
        XCTAssertEqual(proto.framebuffer.pixel(x: 3, y: 3), 0xFF0000)
    }

    func testCopyRectMovesPixelsAlreadyOnScreen() {
        let (proto, _) = ready(width: 4, height: 1)

        var first = updateHeader(count: 1)
        first.append(contentsOf: rect(x: 0, y: 0, width: 4, height: 1, encoding: 0))
        for colour in [UInt32(0xFF0000), 0x00FF00, 0x0000FF, 0xFFFFFF] {
            first.append(contentsOf: pixel(colour))
        }
        proto.receive(Data(first))

        var second = updateHeader(count: 1)
        second.append(contentsOf: rect(x: 2, y: 0, width: 2, height: 1, encoding: 1))
        second.append(contentsOf: [0, 0, 0, 0]) // source x, y
        proto.receive(Data(second))

        XCTAssertEqual(proto.framebuffer.pixel(x: 2, y: 0), 0xFF0000)
        XCTAssertEqual(proto.framebuffer.pixel(x: 3, y: 0), 0x00FF00)
    }

    func testDesktopSizeExtensionResizesTheScreen() {
        let (proto, _) = ready(width: 4, height: 2)

        var update = updateHeader(count: 1)
        update.append(contentsOf: rect(x: 0, y: 0, width: 8, height: 6, encoding: -223))
        proto.receive(Data(update))

        XCTAssertEqual(proto.framebuffer.snapshot().width, 8)
        XCTAssertEqual(proto.framebuffer.snapshot().height, 6)
        XCTAssertEqual(proto.info?.width, 8)
    }

    func testUnrequestedEncodingFailsWithAName() {
        let (proto, _) = ready(width: 4, height: 4)
        var failure: String?
        proto.onFailure = { failure = $0 }

        var update = updateHeader(count: 1)
        update.append(contentsOf: rect(x: 0, y: 0, width: 4, height: 4, encoding: 16)) // ZRLE
        proto.receive(Data(update))

        let message = failure ?? ""
        XCTAssertTrue(message.contains("16"), message)
        XCTAssertTrue(message.contains("did not ask for"), message)
    }

    func testAnImpossibleScreenSizeIsRefusedBeforeAllocating() {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }
        var failure: String?
        proto.onFailure = { failure = $0 }

        proto.receive(Data("RFB 003.008\n".utf8))
        proto.receive(Data([1, 1]))
        proto.receive(Data([0, 0, 0, 0]))
        proto.receive(Data(serverInit(width: 9000, height: 100, name: "big")))

        let message = failure ?? ""
        XCTAssertTrue(message.contains("8192"), message)
        XCTAssertEqual(proto.framebuffer.snapshot().width, 0, "nothing may be allocated for a refused size")
    }

    func testAFiveKDesktopIsAccepted() {
        // A 5K iMac is 5120×2880 and must be able to connect: this is the
        // computer most likely to be running Screen Sharing.
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }
        proto.receive(Data("RFB 003.008\n".utf8))
        proto.receive(Data([1, 1]))
        proto.receive(Data([0, 0, 0, 0]))
        proto.receive(Data(serverInit(width: 5120, height: 2880, name: "iMac")))

        XCTAssertEqual(proto.framebuffer.snapshot().width, 5120)
        XCTAssertEqual(proto.framebuffer.snapshot().height, 2880)
    }

    func testADesktopResizeBeyondTheLimitIsRefused() {
        let (proto, _) = ready(width: 4, height: 2)
        var failure: String?
        proto.onFailure = { failure = $0 }

        var update = updateHeader(count: 1)
        update.append(contentsOf: rect(x: 0, y: 0, width: 9000, height: 6000, encoding: -223))
        proto.receive(Data(update))

        XCTAssertNotNil(failure)
        XCTAssertEqual(proto.framebuffer.snapshot().width, 4, "the old screen must stay usable")
    }

    func testAnOversizedNameIsRefused() {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }
        var failure: String?
        proto.onFailure = { failure = $0 }

        proto.receive(Data("RFB 003.008\n".utf8))
        proto.receive(Data([1, 1]))
        proto.receive(Data([0, 0, 0, 0]))

        var initMessage: [UInt8] = [0, 4, 0, 2]
        initMessage.append(contentsOf: RFBPixelFormat.requested.encoded)
        initMessage.append(contentsOf: [0, 0x01, 0x86, 0xA0]) // 100,000 bytes
        proto.receive(Data(initMessage))

        XCTAssertNotNil(failure)
        XCTAssertTrue(failure?.contains("100000") == true, failure ?? "")
    }

    func testClientCutTextHasTheProtocolsLayout() {
        let (proto, output) = ready(width: 4, height: 2)
        output.reset()
        proto.sendClientCutText("hi")
        XCTAssertEqual(output.bytes, [6, 0, 0, 0, 0, 0, 0, 2, 0x68, 0x69])
    }

    func testClipboardTextIsForwarded() {
        let (proto, _) = ready(width: 2, height: 1)
        var clipboard: String?
        proto.onClipboard = { clipboard = $0 }

        let text = Array("hello".utf8)
        var message: [UInt8] = [3, 0, 0, 0, 0, 0, 0, UInt8(text.count)]
        message.append(contentsOf: text)
        proto.receive(Data(message))

        XCTAssertEqual(clipboard, "hello")
    }

    // MARK: - Input messages

    func testPointerAndKeyMessagesHaveTheProtocolsLayout() {
        let (proto, output) = ready(width: 100, height: 50)
        output.reset()

        proto.sendPointer(x: 12, y: 34, buttonMask: 1)
        XCTAssertEqual(output.bytes, [5, 1, 0, 12, 0, 34])

        output.reset()
        proto.sendKey(keysym: 0xD800 + 0x61, down: true)
        XCTAssertEqual(output.bytes, [4, 1, 0, 0, 0, 0, 0xD8, 0x61])
    }

    // MARK: - DES

    func testDESKnownAnswer() {
        let cipher = DES.encrypt(hexToBytes("0123456789ABCDEF"), key: hexToBytes("133457799BBCDFF1"))
        XCTAssertEqual(bytesToHex(cipher), "85E813540F0AB405")
    }

    func testVNCKeyReversesEveryBit() {
        XCTAssertEqual(bytesToHex(DES.vncKey("secret")), "CEA6C64EA62E0000")
        XCTAssertEqual(DES.vncKey("123456789"), DES.vncKey("12345678"), "only eight bytes count")
        XCTAssertEqual(DES.vncKey(""), [0, 0, 0, 0, 0, 0, 0, 0])
    }

    func testVNCResponseIsECBOverBothHalves() {
        let challenge = (0..<16).map { UInt8($0) }
        XCTAssertEqual(bytesToHex(DES.vncResponse(password: "secret", challenge: challenge)), "EE22539F33A5983EC12F9C2EDBC995DD")
        XCTAssertEqual(DES.vncResponse(password: "secret", challenge: [1, 2, 3]), [])
    }

    // MARK: - Keysyms

    func testKeysymMapping() {
        XCTAssertEqual(RemoteKeysym.keysym(for: "a"), 0x61)
        XCTAssertEqual(RemoteKeysym.keysym(for: " "), 0x20)
        XCTAssertEqual(RemoteKeysym.keysym(for: "\u{0D}"), RemoteKeysym.return)
        XCTAssertEqual(RemoteKeysym.keysym(for: "\u{7F}"), RemoteKeysym.backspace)
        XCTAssertEqual(RemoteKeysym.keysym(for: "\u{00E9}"), 0x0100_00E9)
        XCTAssertEqual(RemoteKeysym.keysyms(for: "ab"), [0x61, 0x62])
        XCTAssertEqual(RemoteModifier.command.keysym, 0xFFE7)
        XCTAssertEqual(RemoteModifier.control.keysym, 0xFFE3)
    }

    // MARK: - Framebuffer primitives

    func testPixelFormatConvertsSixteenBitColour() {
        var format = RFBPixelFormat()
        format.bitsPerPixel = 16
        format.depth = 16
        format.redMax = 31
        format.greenMax = 63
        format.blueMax = 31
        format.redShift = 11
        format.greenShift = 5
        format.blueShift = 0

        // 0xF800 is pure red in RGB565.
        let bytes: [UInt8] = [0x00, 0xF8]
        XCTAssertEqual(format.colour(in: bytes, at: 0), 0xFF0000)
        XCTAssertEqual(format.bytesPerPixel, 2)
    }

    func testCopyRectHandlesAnOverlappingMove() {
        let framebuffer = RFBFramebuffer()
        framebuffer.resize(width: 4, height: 1)
        var cursor = 0
        let colours: [UInt32] = [0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF]
        let raw = colours.flatMap { pixel($0) }
        framebuffer.applyRaw(x: 0, y: 0, width: 4, height: 1, bytes: raw, cursor: &cursor, format: .requested)

        framebuffer.applyCopyRect(x: 1, y: 0, width: 3, height: 1, sourceX: 0, sourceY: 0)
        XCTAssertEqual(framebuffer.pixel(x: 1, y: 0), 0xFF0000)
        XCTAssertEqual(framebuffer.pixel(x: 2, y: 0), 0x00FF00)
        XCTAssertEqual(framebuffer.pixel(x: 3, y: 0), 0x0000FF)
    }

    func testOutOfBoundsWritesAreClipped() {
        let framebuffer = RFBFramebuffer()
        framebuffer.resize(width: 2, height: 2)
        var cursor = 0
        let raw = pixel(0xFFFFFF)
        framebuffer.applyRaw(x: 1, y: 1, width: 2, height: 2, bytes: raw + raw + raw + raw, cursor: &cursor, format: .requested)
        XCTAssertEqual(framebuffer.pixel(x: 1, y: 1), 0xFFFFFF)
        XCTAssertNil(framebuffer.pixel(x: 2, y: 0))
    }

    // MARK: - Fixtures

    private final class Recipient {
        var data = Data()
        var bytes: [UInt8] { Array(data) }
        func reset() { data.removeAll() }
    }

    private func ready(width: Int, height: Int) -> (RFBProtocol, Recipient) {
        let output = Recipient()
        let proto = RFBProtocol { output.data.append($0) }
        proto.receive(Data("RFB 003.008\n".utf8))
        proto.receive(Data([1, 1]))
        proto.receive(Data([0, 0, 0, 0]))
        proto.receive(Data(serverInit(width: width, height: height, name: "Test")))
        return (proto, output)
    }

    private func serverInit(width: Int, height: Int, name: String) -> [UInt8] {
        var bytes: [UInt8] = [
            UInt8(truncatingIfNeeded: width >> 8), UInt8(truncatingIfNeeded: width),
            UInt8(truncatingIfNeeded: height >> 8), UInt8(truncatingIfNeeded: height),
        ]
        bytes.append(contentsOf: RFBPixelFormat.requested.encoded)
        let nameBytes = Array(name.utf8)
        bytes.append(contentsOf: [0, 0, 0, UInt8(truncatingIfNeeded: nameBytes.count)])
        bytes.append(contentsOf: nameBytes)
        return bytes
    }

    private func updateHeader(count: Int) -> [UInt8] {
        [0, 0, UInt8(truncatingIfNeeded: count >> 8), UInt8(truncatingIfNeeded: count)]
    }

    private func rect(x: Int, y: Int, width: Int, height: Int, encoding: Int32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: x >> 8), UInt8(truncatingIfNeeded: x),
            UInt8(truncatingIfNeeded: y >> 8), UInt8(truncatingIfNeeded: y),
            UInt8(truncatingIfNeeded: width >> 8), UInt8(truncatingIfNeeded: width),
            UInt8(truncatingIfNeeded: height >> 8), UInt8(truncatingIfNeeded: height),
            UInt8(truncatingIfNeeded: encoding >> 24), UInt8(truncatingIfNeeded: encoding >> 16),
            UInt8(truncatingIfNeeded: encoding >> 8), UInt8(truncatingIfNeeded: encoding),
        ]
    }

    /// One pixel in the format iVM asks for: little-endian BGRA.
    private func pixel(_ colour: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: colour),
            UInt8(truncatingIfNeeded: colour >> 8),
            UInt8(truncatingIfNeeded: colour >> 16),
            0,
        ]
    }

    private func hexToBytes(_ hex: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return bytes
    }

    private func bytesToHex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }
}
