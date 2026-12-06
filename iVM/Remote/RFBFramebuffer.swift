import CoreGraphics
import Foundation

/// A server pixel format, exactly as RFB defines it. The client asks for
/// 32-bit little-endian RGB; the decoder still handles what a server sends,
/// because a format mismatch would otherwise show up as a garbled screen.
struct RFBPixelFormat: Equatable {
    var bitsPerPixel: Int
    var depth: Int
    var bigEndian: Bool
    var trueColour: Bool
    var redMax: Int
    var greenMax: Int
    var blueMax: Int
    var redShift: Int
    var greenShift: Int
    var blueShift: Int

    init() {
        bitsPerPixel = 32
        depth = 24
        bigEndian = false
        trueColour = true
        redMax = 255
        greenMax = 255
        blueMax = 255
        redShift = 16
        greenShift = 8
        blueShift = 0
    }

    /// Reads the 16-byte PIXEL_FORMAT structure. The caller has bounds-checked
    /// the range; a shorter buffer yields the requested format instead of
    /// trapping.
    init(bytes: [UInt8], at offset: Int) {
        self.init()
        guard offset >= 0, offset + 16 <= bytes.count else { return }
        bitsPerPixel = Int(bytes[offset])
        depth = Int(bytes[offset + 1])
        bigEndian = bytes[offset + 2] != 0
        trueColour = bytes[offset + 3] != 0
        redMax = Int(bytes[offset + 4]) << 8 | Int(bytes[offset + 5])
        greenMax = Int(bytes[offset + 6]) << 8 | Int(bytes[offset + 7])
        blueMax = Int(bytes[offset + 8]) << 8 | Int(bytes[offset + 9])
        redShift = Int(bytes[offset + 10])
        greenShift = Int(bytes[offset + 11])
        blueShift = Int(bytes[offset + 12])
    }

    /// The format iVM asks for: 32 bpp, little-endian, eight bits per channel.
    /// Every VNC server since the 1990s supports it, and it matches a BGRA
    /// buffer with no conversion on the hot path.
    static let requested = RFBPixelFormat()

    var bytesPerPixel: Int { max(bitsPerPixel / 8, 1) }

    var encoded: [UInt8] {
        [
            UInt8(truncatingIfNeeded: bitsPerPixel),
            UInt8(truncatingIfNeeded: depth),
            bigEndian ? 1 : 0,
            trueColour ? 1 : 0,
            UInt8(truncatingIfNeeded: redMax >> 8), UInt8(truncatingIfNeeded: redMax),
            UInt8(truncatingIfNeeded: greenMax >> 8), UInt8(truncatingIfNeeded: greenMax),
            UInt8(truncatingIfNeeded: blueMax >> 8), UInt8(truncatingIfNeeded: blueMax),
            UInt8(truncatingIfNeeded: redShift),
            UInt8(truncatingIfNeeded: greenShift),
            UInt8(truncatingIfNeeded: blueShift),
            0, 0, 0,
        ]
    }

    /// One pixel as 0x00RRGGBB, from the bytes at `index`.
    func colour(in bytes: [UInt8], at index: Int) -> UInt32 {
        guard index >= 0, index + bytesPerPixel <= bytes.count else { return 0 }
        let raw: UInt32
        switch bytesPerPixel {
        case 4:
            if bigEndian {
                let high = UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16
                let low = UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
                raw = high | low
            } else {
                let low = UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
                let high = UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
                raw = low | high
            }
        case 2:
            let first = UInt32(bytes[index])
            let second = UInt32(bytes[index + 1])
            raw = bigEndian ? (first << 8 | second) : (second << 8 | first)
        default:
            raw = UInt32(bytes[index])
        }
        guard trueColour else { return 0 }
        let red = scale((raw >> UInt32(redShift)) & UInt32(max(redMax, 1)), maximum: redMax)
        let green = scale((raw >> UInt32(greenShift)) & UInt32(max(greenMax, 1)), maximum: greenMax)
        let blue = scale((raw >> UInt32(blueShift)) & UInt32(max(blueMax, 1)), maximum: blueMax)
        return UInt32(red << 16 | green << 8 | blue)
    }

    private func scale(_ value: UInt32, maximum: Int) -> UInt32 {
        guard maximum > 0 else { return 0 }
        if maximum == 255 { return min(value, 255) }
        return min(255, value * 255 / UInt32(maximum))
    }
}

/// The remote screen, as BGRA bytes ready for Core Graphics.
///
/// One lock guards the pixels. The network queue writes; the main queue reads
/// a finished `CGImage`, built under the same lock, so nothing outside this
/// class ever touches the buffer.
final class RFBFramebuffer {
    /// A 6K display is 6016×3384 (20.4 MP). 24 MP leaves room for a wide
    /// virtual desktop while bounding the buffer at 96 MB.
    static let maximumPixels = 24_000_000
    static let maximumDimension = 8192

    private let lock = NSLock()
    private var pixels: [UInt8] = []
    private(set) var width = 0
    private(set) var height = 0

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return width == 0 || height == 0
    }

    /// Allocates for a new screen size. Returns true when the size changed.
    @discardableResult
    func resize(width newWidth: Int, height newHeight: Int) -> Bool {
        // Four bytes per pixel. A server asking for more than this is
        // refused by the protocol before allocation, and this guard keeps any
        // other caller honest too.
        guard newWidth > 0, newHeight > 0,
              newWidth <= Self.maximumDimension, newHeight <= Self.maximumDimension,
              newWidth * newHeight <= Self.maximumPixels else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard newWidth != width || newHeight != height else { return false }
        width = newWidth
        height = newHeight
        pixels = [UInt8](repeating: 0, count: newWidth * newHeight * 4)
        // Opaque black, not transparent: a remote screen is never see-through.
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index + 3] = 255
        }
        return true
    }

    /// The bytes and size, copied. Visible for tests.
    func snapshot() -> (width: Int, height: Int, bytes: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        return (width, height, pixels)
    }

    /// One pixel as 0xRRGGBB, for tests and for the colour picker.
    func pixel(x: Int, y: Int) -> UInt32? {
        lock.lock()
        defer { lock.unlock() }
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let index = (y * width + x) * 4
        let red = UInt32(pixels[index + 2]) << 16
        let green = UInt32(pixels[index + 1]) << 8
        let blue = UInt32(pixels[index])
        return red | green | blue
    }

    /// A Core Graphics image of the current frame, or nil before the first one.
    func image() -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: info),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - Encodings

    /// Raw: every pixel in the rectangle, in the server's format.
    func applyRaw(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, bytes: [UInt8], cursor: inout Int, format: RFBPixelFormat) {
        lock.lock()
        defer { lock.unlock() }
        guard rectWidth > 0, rectHeight > 0 else { return }
        let step = format.bytesPerPixel
        for row in 0..<rectHeight {
            for column in 0..<rectWidth {
                guard cursor + step <= bytes.count else { return }
                let colour = format.colour(in: bytes, at: cursor)
                cursor += step
                writePixel(x + column, y + row, colour)
            }
        }
    }

    /// CopyRect: move a rectangle already on screen. The source must be copied
    /// first because the rectangles commonly overlap while scrolling.
    func applyCopyRect(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, sourceX: Int, sourceY: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard rectWidth > 0, rectHeight > 0, self.width > 0, self.height > 0 else { return }

        let destinationX = max(x, 0)
        let destinationY = max(y, 0)
        let clampedWidth = min(rectWidth, self.width - destinationX)
        let clampedHeight = min(rectHeight, self.height - destinationY)
        guard clampedWidth > 0, clampedHeight > 0 else { return }

        let offsetX = destinationX - x
        let offsetY = destinationY - y
        var copy = [UInt32](repeating: 0, count: clampedWidth * clampedHeight)
        for row in 0..<clampedHeight {
            for column in 0..<clampedWidth {
                copy[row * clampedWidth + column] = readPixel(sourceX + offsetX + column, sourceY + offsetY + row)
            }
        }
        for row in 0..<clampedHeight {
            for column in 0..<clampedWidth {
                writePixel(destinationX + column, destinationY + row, copy[row * clampedWidth + column])
            }
        }
    }

    /// RRE: a background colour plus coloured sub-rectangles.
    func applyRRE(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, bytes: [UInt8], cursor: inout Int) -> Bool {
        let step = 4
        guard cursor + step + 4 <= bytes.count else { return false }
        let background = RFBPixelFormat.requested.colour(in: bytes, at: cursor)
        cursor += step
        var count: UInt32 = 0
        for index in 0..<4 {
            count = (count << 8) | UInt32(bytes[cursor + index])
        }
        cursor += 4

        lock.lock()
        defer { lock.unlock() }
        fill(x: x, y: y, width: rectWidth, height: rectHeight, colour: background)

        for _ in 0..<count {
            guard cursor + step + 8 <= bytes.count else { return false }
            let colour = RFBPixelFormat.requested.colour(in: bytes, at: cursor)
            cursor += step
            let subX = read16(bytes, cursor)
            let subY = read16(bytes, cursor + 2)
            let subWidth = read16(bytes, cursor + 4)
            let subHeight = read16(bytes, cursor + 6)
            cursor += 8
            fill(x: x + subX, y: y + subY, width: subWidth, height: subHeight, colour: colour)
        }
        return true
    }

    /// Hextile: 16×16 tiles, each raw, a flat colour, or a background with
    /// sub-rectangles. Everything remains valid between tiles, which is what
    /// makes the encoding small enough for a phone connection.
    func applyHextile(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, bytes: [UInt8], cursor: inout Int) {
        lock.lock()
        defer { lock.unlock() }
        guard rectWidth > 0, rectHeight > 0 else { return }

        let step = RFBPixelFormat.requested.bytesPerPixel
        var background: UInt32 = 0
        var foreground: UInt32 = 0
        var row = 0
        while row < rectHeight {
            let tileHeight = min(16, rectHeight - row)
            var column = 0
            while column < rectWidth {
                let tileWidth = min(16, rectWidth - column)
                guard cursor < bytes.count else { return }
                let subencoding = bytes[cursor]
                cursor += 1

                if subencoding & 0x01 != 0 {
                    // Raw tile.
                    for tileRow in 0..<tileHeight {
                        for tileColumn in 0..<tileWidth {
                            guard cursor + step <= bytes.count else { return }
                            let colour = RFBPixelFormat.requested.colour(in: bytes, at: cursor)
                            cursor += step
                            writePixel(x + column + tileColumn, y + row + tileRow, colour)
                        }
                    }
                } else {
                    let hasBackground = subencoding & 0x02 != 0
                    if hasBackground {
                        guard cursor + step <= bytes.count else { return }
                        background = RFBPixelFormat.requested.colour(in: bytes, at: cursor)
                        cursor += step
                    }
                    if subencoding & 0x04 != 0 {
                        guard cursor + step <= bytes.count else { return }
                        foreground = RFBPixelFormat.requested.colour(in: bytes, at: cursor)
                        cursor += step
                    }

                    // A tile that names a background is cleared to it first;
                    // the subrectangles are drawn on top. Without bit 1 the
                    // previous tile's background stays, which is the point of
                    // the encoding.
                    if hasBackground {
                        fill(
                            x: x + column,
                            y: y + row,
                            width: tileWidth,
                            height: tileHeight,
                            colour: background
                        )
                    }

                    if subencoding & 0x08 != 0 {
                        guard cursor < bytes.count else { return }
                        let count = Int(bytes[cursor])
                        cursor += 1
                        let coloured = subencoding & 0x10 != 0
                        for _ in 0..<count {
                            var colour = foreground
                            if coloured {
                                guard cursor + step <= bytes.count else { return }
                                colour = RFBPixelFormat.requested.colour(in: bytes, at: cursor)
                                cursor += step
                            }
                            guard cursor + 2 <= bytes.count else { return }
                            let packed = UInt16(bytes[cursor]) << 8 | UInt16(bytes[cursor + 1])
                            cursor += 2
                            let subX = Int((packed >> 12) & 0x0F)
                            let subY = Int((packed >> 8) & 0x0F)
                            let subWidth = Int((packed >> 4) & 0x0F) + 1
                            let subHeight = Int(packed & 0x0F) + 1
                            fill(
                                x: x + column + subX,
                                y: y + row + subY,
                                width: min(subWidth, tileWidth),
                                height: min(subHeight, tileHeight),
                                colour: colour
                            )
                        }
                    }
                }
                column += 16
            }
            row += 16
        }
    }

    // MARK: - Unlocked primitives

    private func read16(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

    private func index(_ x: Int, _ y: Int) -> Int? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return (y * width + x) * 4
    }

    private func writePixel(_ x: Int, _ y: Int, _ colour: UInt32) {
        guard let index = index(x, y) else { return }
        pixels[index] = UInt8(truncatingIfNeeded: colour)
        pixels[index + 1] = UInt8(truncatingIfNeeded: colour >> 8)
        pixels[index + 2] = UInt8(truncatingIfNeeded: colour >> 16)
        pixels[index + 3] = 255
    }

    private func readPixel(_ x: Int, _ y: Int) -> UInt32 {
        guard let index = index(x, y) else { return 0 }
        return UInt32(pixels[index]) | UInt32(pixels[index + 1]) << 8 | UInt32(pixels[index + 2]) << 16
    }

    private func fill(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, colour: UInt32) {
        guard rectWidth > 0, rectHeight > 0 else { return }
        let startX = max(x, 0)
        let startY = max(y, 0)
        let endX = min(x + rectWidth, width)
        let endY = min(y + rectHeight, height)
        guard startX < endX, startY < endY else { return }
        let red = UInt8(truncatingIfNeeded: colour >> 16)
        let green = UInt8(truncatingIfNeeded: colour >> 8)
        let blue = UInt8(truncatingIfNeeded: colour)
        for row in startY..<endY {
            var index = (row * width + startX) * 4
            for _ in startX..<endX {
                pixels[index] = blue
                pixels[index + 1] = green
                pixels[index + 2] = red
                pixels[index + 3] = 255
                index += 4
            }
        }
    }
}
