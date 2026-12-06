import Foundation

/// DES, implemented for one reason: VNC authentication still uses it.
///
/// RFB's security type 2 sends a 16-byte challenge and expects the password to
/// be used as a DES key. There is no modern alternative in the protocol, so a
/// client that cannot do DES cannot log in to a normal VNC server. This is a
/// protocol requirement, not a choice about how to protect anything.
///
/// The implementation is the textbook one: no key parity enforcement (DES
/// ignores the parity bits anyway, and VNC keys rarely have them set).
enum DES {
    static func encrypt(_ block: [UInt8], key: [UInt8]) -> [UInt8] {
        precondition(block.count == 8, "DES works on one 8-byte block")
        var keyBytes = [UInt8](repeating: 0, count: 8)
        for index in 0..<min(8, key.count) {
            keyBytes[index] = key[index]
        }

        let permutedInput = permute(uint64(from: block), inputBits: 64, table: ip)
        let permutedKey = permute(uint64(from: keyBytes), inputBits: 64, table: pc1)
        var leftKey = UInt32((permutedKey >> 28) & 0x0FFF_FFFF)
        var rightKey = UInt32(permutedKey & 0x0FFF_FFFF)

        var subkeys: [UInt64] = []
        subkeys.reserveCapacity(16)
        for round in 0..<16 {
            let shift = shifts[round]
            leftKey = rotate28(leftKey, by: shift)
            rightKey = rotate28(rightKey, by: shift)
            let combined = (UInt64(leftKey) << 28) | UInt64(rightKey)
            subkeys.append(permute(combined, inputBits: 56, table: pc2))
        }

        var left = UInt32((permutedInput >> 32) & 0xFFFF_FFFF)
        var right = UInt32(permutedInput & 0xFFFF_FFFF)
        for round in 0..<16 {
            let next = left ^ feistel(right, subkey: subkeys[round])
            left = right
            right = next
        }

        // The final swap is part of DES: the pre-output is R16 then L16.
        let preoutput = (UInt64(right) << 32) | UInt64(left)
        return bytes(from: permute(preoutput, inputBits: 64, table: fp))
    }

    /// The key VNC derives from a password: at most eight bytes, zero-padded,
    /// with the bits of each byte reversed. That reversal is a quirk of the
    /// original AT&T client and every server still expects it.
    static func vncKey(_ password: String) -> [UInt8] {
        var key = [UInt8](repeating: 0, count: 8)
        for (index, byte) in Array(password.utf8).prefix(8).enumerated() {
            key[index] = reverseBits(byte)
        }
        return key
    }

    /// The 16 bytes a client sends for a 16-byte VNC challenge.
    static func vncResponse(password: String, challenge: [UInt8]) -> [UInt8] {
        guard challenge.count == 16 else { return [] }
        let key = vncKey(password)
        return encrypt(Array(challenge[0..<8]), key: key)
            + encrypt(Array(challenge[8..<16]), key: key)
    }

    // MARK: - Block primitive

    private static func feistel(_ right: UInt32, subkey: UInt64) -> UInt32 {
        let expanded = permute(UInt64(right), inputBits: 32, table: e) ^ subkey
        var substituted: UInt32 = 0
        for box in 0..<8 {
            let six = UInt8((expanded >> UInt64((7 - box) * 6)) & 0x3F)
            // Row is the outer two bits of the six; column is the middle four.
            let row = Int(((six & 0x20) >> 4) | (six & 0x01))
            let column = Int((six >> 1) & 0x0F)
            substituted = (substituted << 4) | UInt32(sBoxes[box][row * 16 + column])
        }
        return UInt32(permute(UInt64(substituted), inputBits: 32, table: p))
    }

    private static func permute(_ input: UInt64, inputBits: Int, table: [Int]) -> UInt64 {
        var output: UInt64 = 0
        for position in table {
            let shift = inputBits - position
            let bit = shift >= 0 ? (input >> UInt64(shift)) & 1 : 0
            output = (output << 1) | bit
        }
        return output
    }

    /// A 28-bit rotate used by the key schedule.
    private static func rotate28(_ value: UInt32, by shift: Int) -> UInt32 {
        let masked = value & 0x0FFF_FFFF
        let rotated = (masked << UInt32(shift)) | (masked >> UInt32(28 - shift))
        return rotated & 0x0FFF_FFFF
    }

    private static func reverseBits(_ byte: UInt8) -> UInt8 {
        var value = byte
        var result: UInt8 = 0
        for _ in 0..<8 {
            result = (result << 1) | (value & 1)
            value >>= 1
        }
        return result
    }

    private static func uint64(from bytes: [UInt8]) -> UInt64 {
        var value: UInt64 = 0
        for byte in bytes.prefix(8) {
            value = (value << 8) | UInt64(byte)
        }
        return value
    }

    private static func bytes(from value: UInt64) -> [UInt8] {
        (0..<8).map { index in UInt8(truncatingIfNeeded: value >> UInt64(56 - index * 8)) }
    }

    // MARK: - Tables (FIPS 46-3)

    private static let shifts = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1]

    private static let pc1 = [
        57, 49, 41, 33, 25, 17, 9,
        1, 58, 50, 42, 34, 26, 18,
        10, 2, 59, 51, 43, 35, 27,
        19, 11, 3, 60, 52, 44, 36,
        63, 55, 47, 39, 31, 23, 15,
        7, 62, 54, 46, 38, 30, 22,
        14, 6, 61, 53, 45, 37, 29,
        21, 13, 5, 28, 20, 12, 4,
    ]

    private static let pc2 = [
        14, 17, 11, 24, 1, 5,
        3, 28, 15, 6, 21, 10,
        23, 19, 12, 4, 26, 8,
        16, 7, 27, 20, 13, 2,
        41, 52, 31, 37, 47, 55,
        30, 40, 51, 45, 33, 48,
        44, 49, 39, 56, 34, 53,
        46, 42, 50, 36, 29, 32,
    ]

    private static let ip = [
        58, 50, 42, 34, 26, 18, 10, 2,
        60, 52, 44, 36, 28, 20, 12, 4,
        62, 54, 46, 38, 30, 22, 14, 6,
        64, 56, 48, 40, 32, 24, 16, 8,
        57, 49, 41, 33, 25, 17, 9, 1,
        59, 51, 43, 35, 27, 19, 11, 3,
        61, 53, 45, 37, 29, 21, 13, 5,
        63, 55, 47, 39, 31, 23, 15, 7,
    ]

    private static let fp = [
        40, 8, 48, 16, 56, 24, 64, 32,
        39, 7, 47, 15, 55, 23, 63, 31,
        38, 6, 46, 14, 54, 22, 62, 30,
        37, 5, 45, 13, 53, 21, 61, 29,
        36, 4, 44, 12, 52, 20, 60, 28,
        35, 3, 43, 11, 51, 19, 59, 27,
        34, 2, 42, 10, 50, 18, 58, 26,
        33, 1, 41, 9, 49, 17, 57, 25,
    ]

    private static let e = [
        32, 1, 2, 3, 4, 5,
        4, 5, 6, 7, 8, 9,
        8, 9, 10, 11, 12, 13,
        12, 13, 14, 15, 16, 17,
        16, 17, 18, 19, 20, 21,
        20, 21, 22, 23, 24, 25,
        24, 25, 26, 27, 28, 29,
        28, 29, 30, 31, 32, 1,
    ]

    private static let p = [
        16, 7, 20, 21,
        29, 12, 28, 17,
        1, 15, 23, 26,
        5, 18, 31, 10,
        2, 8, 24, 14,
        32, 27, 3, 9,
        19, 13, 30, 6,
        22, 11, 4, 25,
    ]

    private static let sBoxes: [[Int]] = [
        [
            14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
            0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
            4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
            15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
        ],
        [
            15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
            3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
            0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
            13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
        ],
        [
            10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
            13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
            13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
            1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
        ],
        [
            7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
            13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
            10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
            3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
        ],
        [
            2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
            14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
            4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
            11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
        ],
        [
            12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
            10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
            9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
            4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
        ],
        [
            4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
            13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
            1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
            6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
        ],
        [
            13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
            1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
            7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
            2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
        ],
    ]
}
