import Foundation

/// A small RV32I machine: one hart, flat little-endian RAM and a
/// 16550-flavoured UART. No MMU, no interrupts, no floating point — this is
/// the engine that makes iVM boot on a plain sideloaded build.
///
/// Memory map:
///
///     0x8000_0000  RAM (grows upward), entry point and stack base
///     0x1000_0000  UART  0x00 RBR/THR, 0x04 LSR (bit 0 = data ready)
///
/// The class is not thread safe by design: exactly one thread runs `step()`.
final class RV32Machine {
    static let ramBase: UInt32 = 0x8000_0000
    static let uartBase: UInt32 = 0x1000_0000

    private var ram: [UInt8]
    private var registers = [UInt32](repeating: 0, count: 32)
    private var pc: UInt32 = RV32Machine.ramBase
    private var incoming: [UInt8] = []
    private var outgoing: [UInt8] = []

    private(set) var cycles: UInt64 = 0

    /// Set by the bus helpers when the guest touches something that is not
    /// mapped, and reported by `step()`.
    private var invalid: String?

    init(image: [UInt8], memoryBytes: Int) {
        let size = max(memoryBytes, 4096)
        ram = [UInt8](repeating: 0, count: size)
        let count = min(image.count, size)
        if count > 0 {
            ram.replaceSubrange(0..<count, with: image[0..<count])
        }
    }

    // MARK: - Console plumbing

    func receive(_ bytes: [UInt8]) {
        incoming.append(contentsOf: bytes)
    }

    func takeOutput() -> [UInt8] {
        guard !outgoing.isEmpty else { return [] }
        let output = outgoing
        outgoing.removeAll(keepingCapacity: true)
        return output
    }

    var isWaitingForInput: Bool { incoming.isEmpty }

    // MARK: - Bus

    private func memoryRead(_ address: UInt32) -> UInt8 {
        if address >= Self.ramBase {
            let offset = address &- Self.ramBase
            if Int(offset) < ram.count { return ram[Int(offset)] }
            invalid = String(format: "Segmentation fault reading 0x%08X", address)
            return 0
        }
        if address >= Self.uartBase, address < Self.uartBase &+ 0x100 {
            switch address &- Self.uartBase {
            case 0x00:
                return incoming.isEmpty ? 0 : incoming.removeFirst()
            case 0x04:
                return incoming.isEmpty ? 0 : 0x01
            default:
                return 0
            }
        }
        invalid = String(format: "Segmentation fault reading 0x%08X", address)
        return 0
    }

    private func memoryWrite(_ address: UInt32, _ value: UInt8) {
        if address >= Self.ramBase {
            let offset = address &- Self.ramBase
            if Int(offset) < ram.count {
                ram[Int(offset)] = value
                return
            }
            invalid = String(format: "Segmentation fault writing 0x%08X", address)
            return
        }
        if address >= Self.uartBase, address < Self.uartBase &+ 0x100 {
            if address &- Self.uartBase == 0x00 {
                outgoing.append(value)
            }
            return
        }
        invalid = String(format: "Segmentation fault writing 0x%08X", address)
    }

    private func readWord(_ address: UInt32) -> UInt32 {
        let b0 = UInt32(memoryRead(address))
        let b1 = UInt32(memoryRead(address &+ 1))
        let b2 = UInt32(memoryRead(address &+ 2))
        let b3 = UInt32(memoryRead(address &+ 3))
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    private func readHalf(_ address: UInt32, signed: Bool) -> UInt32 {
        let raw = UInt32(memoryRead(address)) | (UInt32(memoryRead(address &+ 1)) << 8)
        guard signed else { return raw }
        return UInt32(bitPattern: Int32(Int16(bitPattern: UInt16(raw))))
    }

    // MARK: - Immediates

    private func immI(_ instruction: UInt32) -> UInt32 {
        UInt32(bitPattern: Int32(bitPattern: instruction) >> 20)
    }

    private func immS(_ instruction: UInt32) -> UInt32 {
        let high = Int32(bitPattern: instruction) >> 25
        let low = Int32(bitPattern: (instruction >> 7) & 0x1F)
        return UInt32(bitPattern: (high << 5) | low)
    }

    private func immB(_ instruction: UInt32) -> UInt32 {
        let raw = (((instruction >> 31) & 1) << 12)
            | (((instruction >> 7) & 1) << 11)
            | (((instruction >> 25) & 0x3F) << 5)
            | (((instruction >> 8) & 0xF) << 1)
        return UInt32(bitPattern: Int32(bitPattern: raw << 19) >> 19)
    }

    private func immJ(_ instruction: UInt32) -> UInt32 {
        let raw = (((instruction >> 31) & 1) << 20)
            | (((instruction >> 12) & 0xFF) << 12)
            | (((instruction >> 20) & 1) << 11)
            | (((instruction >> 21) & 0x3FF) << 1)
        return UInt32(bitPattern: Int32(bitPattern: raw << 11) >> 11)
    }

    // MARK: - Execution

    private func setRegister(_ index: Int, _ value: UInt32) {
        guard index != 0 else { return }
        registers[index] = value
    }

    private func branch(_ funct3: Int, _ a: UInt32, _ b: UInt32) -> Bool {
        switch funct3 {
        case 0: return a == b
        case 1: return a != b
        case 4: return Int32(bitPattern: a) < Int32(bitPattern: b)
        case 5: return Int32(bitPattern: a) >= Int32(bitPattern: b)
        case 6: return a < b
        case 7: return a >= b
        default: return false
        }
    }

    /// Executes one instruction. Returns a reason when the machine stops.
    func step() -> String? {
        let instruction = readWord(pc)
        if let invalid = invalid { return invalid }

        let opcode = instruction & 0x7F
        let rd = Int((instruction >> 7) & 0x1F)
        let funct3 = Int((instruction >> 12) & 0x07)
        let rs1 = Int((instruction >> 15) & 0x1F)
        let rs2 = Int((instruction >> 20) & 0x1F)
        let funct7 = (instruction >> 25) & 0x7F
        let a = registers[rs1]
        let b = registers[rs2]
        var nextPC = pc &+ 4

        switch opcode {
        case 0x37: // LUI
            setRegister(rd, instruction & 0xFFFF_F000)

        case 0x17: // AUIPC
            setRegister(rd, pc &+ (instruction & 0xFFFF_F000))

        case 0x6F: // JAL
            setRegister(rd, nextPC)
            nextPC = pc &+ immJ(instruction)

        case 0x67: // JALR
            let target = (a &+ immI(instruction)) & ~UInt32(1)
            setRegister(rd, nextPC)
            nextPC = target

        case 0x63: // BRANCH
            if branch(funct3, a, b) {
                nextPC = pc &+ immB(instruction)
            }

        case 0x03: // LOAD
            let address = a &+ immI(instruction)
            switch funct3 {
            case 0: setRegister(rd, UInt32(bitPattern: Int32(Int8(bitPattern: memoryRead(address)))))
            case 1: setRegister(rd, readHalf(address, signed: true))
            case 2: setRegister(rd, readWord(address))
            case 4: setRegister(rd, UInt32(memoryRead(address)))
            case 5: setRegister(rd, readHalf(address, signed: false))
            default: return "Illegal load in 0x\(String(instruction, radix: 16))"
            }

        case 0x23: // STORE
            let address = a &+ immS(instruction)
            switch funct3 {
            case 0: memoryWrite(address, UInt8(truncatingIfNeeded: b))
            case 1: memoryWrite(address, UInt8(truncatingIfNeeded: b))
                    memoryWrite(address &+ 1, UInt8(truncatingIfNeeded: b >> 8))
            case 2: memoryWrite(address, UInt8(truncatingIfNeeded: b))
                    memoryWrite(address &+ 1, UInt8(truncatingIfNeeded: b >> 8))
                    memoryWrite(address &+ 2, UInt8(truncatingIfNeeded: b >> 16))
                    memoryWrite(address &+ 3, UInt8(truncatingIfNeeded: b >> 24))
            default: return "Illegal store in 0x\(String(instruction, radix: 16))"
            }

        case 0x13: // ALU immediate
            let immediate = immI(instruction)
            let shamt = (instruction >> 20) & 0x1F
            switch funct3 {
            case 0: setRegister(rd, a &+ immediate)
            case 1: setRegister(rd, a << shamt)
            case 2: setRegister(rd, Int32(bitPattern: a) < Int32(bitPattern: immediate) ? 1 : 0)
            case 3: setRegister(rd, a < immediate ? 1 : 0)
            case 4: setRegister(rd, a ^ immediate)
            case 5:
                if funct7 & 0x20 != 0 {
                    setRegister(rd, UInt32(bitPattern: Int32(bitPattern: a) >> Int32(shamt)))
                } else {
                    setRegister(rd, a >> shamt)
                }
            case 6: setRegister(rd, a | immediate)
            case 7: setRegister(rd, a & immediate)
            default: return "Illegal immediate ALU op"
            }

        case 0x33: // ALU register
            let shamt = b & 0x1F
            switch (funct3, funct7 & 0x20 != 0) {
            case (0, false): setRegister(rd, a &+ b)
            case (0, true): setRegister(rd, a &- b)
            case (1, _): setRegister(rd, a << shamt)
            case (2, _): setRegister(rd, Int32(bitPattern: a) < Int32(bitPattern: b) ? 1 : 0)
            case (3, _): setRegister(rd, a < b ? 1 : 0)
            case (4, _): setRegister(rd, a ^ b)
            case (5, false): setRegister(rd, a >> shamt)
            case (5, true): setRegister(rd, UInt32(bitPattern: Int32(bitPattern: a) >> Int32(shamt)))
            case (6, _): setRegister(rd, a | b)
            case (7, _): setRegister(rd, a & b)
            default: return "Illegal register ALU op"
            }

        case 0x0F: // FENCE
            break

        case 0x73: // SYSTEM
            if instruction == 0x0000_0073 { return "Guest exited (ecall)" }
            if instruction == 0x0010_0073 { return "Guest hit a breakpoint" }
            return "Unsupported system instruction 0x\(String(instruction, radix: 16))"

        default:
            return "Illegal instruction 0x\(String(instruction, radix: 16)) at 0x\(String(pc, radix: 16))"
        }

        if let invalid = invalid { return invalid }

        registers[0] = 0
        pc = nextPC
        cycles &+= 1
        return nil
    }

    var programCounter: UInt32 { pc }

    /// Visible for tests; the guest's own view of a register.
    func registerValue(_ index: Int) -> UInt32 {
        registers[index]
    }

    /// Runs up to `count` instructions and returns the halt reason, if any.
    @discardableResult
    func step(reasonFor count: Int) -> String? {
        for _ in 0..<count {
            if let reason = step() { return reason }
        }
        return nil
    }
}
