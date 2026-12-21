import Foundation

/// ARM64 instruction encodings the JIT needs, written out by hand.
///
/// Every constant here is a real encoding, not a mnemonic wrapper: iVM has no
/// assembler at runtime. The unit tests pin the encodings the compiler emits,
/// and the engine tests run the generated code against the interpreter.
enum ARM64 {
    // MARK: - Loads and stores (unsigned offset, 32-bit registers)

    static func ldrW(_ rt: Int, _ rn: Int, _ offset: Int = 0) -> UInt32 {
        precondition(offset % 4 == 0 && offset >= 0 && offset < 16384)
        return 0xB940_0000 | (UInt32(offset / 4) << 10) | (UInt32(rn) << 5) | UInt32(rt)
    }

    static func strW(_ rt: Int, _ rn: Int, _ offset: Int = 0) -> UInt32 {
        precondition(offset % 4 == 0 && offset >= 0 && offset < 16384)
        return 0xB900_0000 | (UInt32(offset / 4) << 10) | (UInt32(rn) << 5) | UInt32(rt)
    }

    static func ldrb(_ rt: Int, _ rn: Int) -> UInt32 { 0x3940_0000 | (UInt32(rn) << 5) | UInt32(rt) }
    static func ldrsb(_ rt: Int, _ rn: Int) -> UInt32 { 0x39C0_0000 | (UInt32(rn) << 5) | UInt32(rt) }
    static func ldrh(_ rt: Int, _ rn: Int) -> UInt32 { 0x7940_0000 | (UInt32(rn) << 5) | UInt32(rt) }
    static func ldrsh(_ rt: Int, _ rn: Int) -> UInt32 { 0x79C0_0000 | (UInt32(rn) << 5) | UInt32(rt) }
    static func strb(_ rt: Int, _ rn: Int) -> UInt32 { 0x3900_0000 | (UInt32(rn) << 5) | UInt32(rt) }
    static func strh(_ rt: Int, _ rn: Int) -> UInt32 { 0x7900_0000 | (UInt32(rn) << 5) | UInt32(rt) }

    // MARK: - Moves

    static func movz(_ rd: Int, _ imm: UInt16, shift: Int = 0) -> UInt32 {
        precondition(shift == 0 || shift == 16)
        return 0x5280_0000 | (UInt32(shift / 16) << 21) | (UInt32(imm) << 5) | UInt32(rd)
    }

    static func movk(_ rd: Int, _ imm: UInt16, shift: Int = 16) -> UInt32 {
        precondition(shift == 0 || shift == 16)
        return 0x7280_0000 | (UInt32(shift / 16) << 21) | (UInt32(imm) << 5) | UInt32(rd)
    }

    /// ORR Wd, WZR, Wm — a 32-bit move that zeroes the top half of the register.
    static func movReg32(_ rd: Int, _ rm: Int) -> UInt32 {
        orrReg32(rd, 31, rm)
    }

    /// ORR Xd, XZR, Xm.
    static func movReg64(_ rd: Int, _ rm: Int) -> UInt32 {
        0xAA00_0000 | (UInt32(rm) << 16) | (31 << 5) | UInt32(rd)
    }

    // MARK: - Arithmetic

    static func addReg32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x0B00_0000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func subReg32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x4B00_0000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func andReg32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x0A00_0000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func orrReg32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x2A00_0000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func eorReg32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x4A00_0000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    /// BIC Wd, Wn, Wm — AND with the complement, used to clear a low bit.
    static func bicReg32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x0A20_0000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func addReg64(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x8B00_0000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func subImm32(_ rd: Int, _ rn: Int, _ imm: UInt32) -> UInt32 {
        precondition(imm < 4096)
        return 0x5100_0000 | (imm << 10) | (UInt32(rn) << 5) | UInt32(rd)
    }

    /// SUBS WZR, Wn, Wm — the 32-bit compare.
    static func cmpReg32(_ rn: Int, _ rm: Int) -> UInt32 {
        0x6B00_001F | (UInt32(rm) << 16) | (UInt32(rn) << 5)
    }

    /// CSET Wd, cond — conditional set to 0 or 1.
    static func cset(_ rd: Int, _ cond: UInt32) -> UInt32 {
        0x1A80_0400 | (31 << 16) | ((cond ^ 1) << 12) | (31 << 5) | UInt32(rd)
    }

    // MARK: - Multiply and divide

    /// MADD Wd, Wn, Wm, WZR.
    static func mul32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x1B00_7C00 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    /// SMADDL Xd, Wn, Wm, XZR.
    static func smull(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x9B20_7C00 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    /// UMADDL Xd, Wn, Wm, XZR.
    static func umull(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x9BA0_7C00 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    /// MADD Xd, Xn, Xm, XZR.
    static func mul64(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x9B00_7C00 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    /// SXTB? No — SXTW Xd, Wn.
    static func sxtw(_ rd: Int, _ rn: Int) -> UInt32 {
        0x9340_7C00 | (UInt32(rn) << 5) | UInt32(rd)
    }

    /// LSR Xd, Xn, #32.
    static func lsr64By32(_ rd: Int, _ rn: Int) -> UInt32 {
        0xD360_FC00 | (UInt32(rn) << 5) | UInt32(rd)
    }

    // MARK: - Variable shifts

    static func lslv32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x1AC0_2000 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func lsrv32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x1AC0_2400 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    static func asrv32(_ rd: Int, _ rn: Int, _ rm: Int) -> UInt32 {
        0x1AC0_2800 | (UInt32(rm) << 16) | (UInt32(rn) << 5) | UInt32(rd)
    }

    // MARK: - Stack and branches

    static func stpPre(_ rt: Int, _ rt2: Int, _ rn: Int, offset: Int) -> UInt32 {
        precondition(offset <= 0 && offset % 8 == 0)
        let imm7 = UInt32((offset / 8) & 0x7F)
        return 0xA980_0000 | (imm7 << 15) | (UInt32(rt2) << 10) | (UInt32(rn) << 5) | UInt32(rt)
    }

    static func ldpPost(_ rt: Int, _ rt2: Int, _ rn: Int, offset: Int) -> UInt32 {
        precondition(offset >= 0 && offset % 8 == 0)
        let imm7 = UInt32((offset / 8) & 0x7F)
        return 0xA8C0_0000 | (imm7 << 15) | (UInt32(rt2) << 10) | (UInt32(rn) << 5) | UInt32(rt)
    }

    static func b(_ delta: Int) -> UInt32 {
        0x1400_0000 | (UInt32(bitPattern: Int32(delta)) & 0x03FF_FFFF)
    }

    static func bCond(_ cond: UInt32, _ delta: Int) -> UInt32 {
        0x5400_0000 | ((UInt32(bitPattern: Int32(delta)) & 0x7FFFF) << 5) | cond
    }

    static let ret: UInt32 = 0xD65F_03C0

    // Conditions.
    static let eq: UInt32 = 0
    static let ne: UInt32 = 1
    static let hs: UInt32 = 2
    static let lo: UInt32 = 3
    static let hi: UInt32 = 8
    static let ge: UInt32 = 10
    static let lt: UInt32 = 11
}

/// Translates one basic block of RV32IMA into ARM64.
///
/// Guest registers live in memory (`x19` points at a 33-word state: x0–x31,
/// then a flag word). Each guest instruction loads what it needs, computes and
/// writes the result back, so an exit can happen at any instruction boundary
/// without unwinding. Loads and stores bounds-check against guest RAM and hand
/// control back to the interpreter when the address is not RAM, which is how
/// UART and disc accesses stay correct.
struct ARM64BlockCompiler {
    static let flagOffset = 128
    static let maxInstructions = 48

    let start: UInt32
    let reader: (UInt32) -> UInt32?

    private var body: [UInt32] = []
    private var stubs: [Stub] = []
    private var branchSites: [BranchSite] = []
    private var epilogueSites: [Int] = []
    private var instructionCount = 0

    private struct Stub {
        var pc: UInt32
        var help: Bool
        var branch: Int = -1
    }

    private struct BranchSite {
        var index: Int
        var stub: Int
        var condition: UInt32?
    }

    init(start: UInt32, reader: @escaping (UInt32) -> UInt32?) {
        self.start = start
        self.reader = reader
    }

    /// The encoded block, or nil when there is nothing worth translating here.
    mutating func compile() -> (words: [UInt32], instructions: Int)? {
        var address = start
        var finished = false
        var helpAt: UInt32?

        while instructionCount < Self.maxInstructions, !finished {
            guard let instruction = reader(address) else {
                helpAt = address
                break
            }

            let opcode = instruction & 0x7F
            let rd = Int((instruction >> 7) & 0x1F)
            let funct3 = Int((instruction >> 12) & 0x07)
            let rs1 = Int((instruction >> 15) & 0x1F)
            let rs2 = Int((instruction >> 20) & 0x1F)
            let funct7 = (instruction >> 25) & 0x7F

            switch opcode {
            case 0x37: // LUI
                materialize(9, instruction & 0xFFFF_F000)
                writeRegister(9, rd)

            case 0x17: // AUIPC
                materialize(9, address &+ (instruction & 0xFFFF_F000))
                writeRegister(9, rd)

            case 0x6F: // JAL
                materialize(9, address &+ 4)
                writeRegister(9, rd)
                let target = stub(address &+ Self.immJ(instruction), help: false)
                branchToStub(target)
                finished = true

            case 0x67: // JALR
                load(rs1, into: 9)
                materialize(10, Self.immI(instruction))
                emit(ARM64.addReg32(9, 9, 10))
                materialize(10, 1)
                emit(ARM64.bicReg32(9, 9, 10))
                materialize(10, address &+ 4)
                writeRegister(10, rd)
                emit(ARM64.movReg32(0, 9))
                epilogueSites.append(body.count)
                body.append(0)
                finished = true

            case 0x63: // BRANCH
                guard let condition = Self.branchCondition(funct3) else {
                    helpAt = address
                    finished = true
                    break
                }
                load(rs1, into: 9)
                load(rs2, into: 10)
                emit(ARM64.cmpReg32(9, 10))
                let taken = stub(address &+ Self.immB(instruction), help: false)
                let fallThrough = stub(address &+ 4, help: false)
                branchToStub(taken, condition: condition)
                branchToStub(fallThrough)
                finished = true

            case 0x03: // LOAD
                guard let width = Self.loadWidth(funct3) else {
                    helpAt = address
                    finished = true
                    break
                }
                addressRegister(rs1, Self.immI(instruction), width: width, helpPC: address)
                switch funct3 {
                case 0: emit(ARM64.ldrsb(9, 10))   // lb: sign-extended
                case 1: emit(ARM64.ldrsh(9, 10))   // lh: sign-extended
                case 2: emit(ARM64.ldrW(9, 10))
                case 4: emit(ARM64.ldrb(9, 10))    // lbu: zero-extended
                case 5: emit(ARM64.ldrh(9, 10))    // lhu: zero-extended
                default: break
                }
                writeRegister(9, rd)

            case 0x23: // STORE
                guard let width = Self.storeWidth(funct3) else {
                    helpAt = address
                    finished = true
                    break
                }
                addressRegister(rs1, Self.immS(instruction), width: width, helpPC: address)
                load(rs2, into: 9)
                switch funct3 {
                case 0: emit(ARM64.strb(9, 10))
                case 1: emit(ARM64.strh(9, 10))
                default: emit(ARM64.strW(9, 10))
                }

            case 0x13: // ALU immediate
                load(rs1, into: 9)
                let immediate = Self.immI(instruction)
                switch funct3 {
                case 0:
                    materialize(10, immediate)
                    emit(ARM64.addReg32(9, 9, 10))
                case 2:
                    materialize(10, immediate)
                    emit(ARM64.cmpReg32(9, 10))
                    emit(ARM64.cset(9, ARM64.lt))
                case 3:
                    materialize(10, immediate)
                    emit(ARM64.cmpReg32(9, 10))
                    emit(ARM64.cset(9, ARM64.lo))
                case 4:
                    materialize(10, immediate)
                    emit(ARM64.eorReg32(9, 9, 10))
                case 6:
                    materialize(10, immediate)
                    emit(ARM64.orrReg32(9, 9, 10))
                case 7:
                    materialize(10, immediate)
                    emit(ARM64.andReg32(9, 9, 10))
                case 1:
                    materialize(10, (instruction >> 20) & 0x1F)
                    emit(ARM64.lslv32(9, 9, 10))
                default:
                    materialize(10, (instruction >> 20) & 0x1F)
                    emit(funct7 & 0x20 != 0 ? ARM64.asrv32(9, 9, 10) : ARM64.lsrv32(9, 9, 10))
                }
                writeRegister(9, rd)

            case 0x33: // ALU register
                if funct7 == 0x01, funct3 >= 4 {
                    // Divide and remainder need RV's edge cases (divide by zero
                    // returns -1, INT_MIN/-1 does not trap); the interpreter
                    // owns those.
                    helpAt = address
                    finished = true
                    break
                }
                load(rs1, into: 9)
                load(rs2, into: 10)
                if funct7 == 0x01 {
                    switch funct3 {
                    case 0:
                        emit(ARM64.mul32(9, 9, 10))
                    case 1:
                        emit(ARM64.smull(9, 9, 10))
                        emit(ARM64.lsr64By32(9, 9))
                    case 2:
                        emit(ARM64.sxtw(9, 9))
                        emit(ARM64.mul64(9, 9, 10))
                        emit(ARM64.lsr64By32(9, 9))
                    default:
                        emit(ARM64.umull(9, 9, 10))
                        emit(ARM64.lsr64By32(9, 9))
                    }
                } else {
                    switch funct3 {
                    case 0:
                        emit(funct7 & 0x20 != 0 ? ARM64.subReg32(9, 9, 10) : ARM64.addReg32(9, 9, 10))
                    case 1:
                        emit(ARM64.lslv32(9, 9, 10))
                    case 2:
                        emit(ARM64.cmpReg32(9, 10))
                        emit(ARM64.cset(9, ARM64.lt))
                    case 3:
                        emit(ARM64.cmpReg32(9, 10))
                        emit(ARM64.cset(9, ARM64.lo))
                    case 4:
                        emit(ARM64.eorReg32(9, 9, 10))
                    case 5:
                        emit(funct7 & 0x20 != 0 ? ARM64.asrv32(9, 9, 10) : ARM64.lsrv32(9, 9, 10))
                    case 6:
                        emit(ARM64.orrReg32(9, 9, 10))
                    default:
                        emit(ARM64.andReg32(9, 9, 10))
                    }
                }
                writeRegister(9, rd)

            case 0x0F: // FENCE / FENCE.I — no ordering to enforce in one thread
                break

            default:
                // SYSTEM (CSRs, ecall, mret), illegal opcodes and anything
                // unknown are executed by the interpreter.
                helpAt = address
                finished = true
            }

            if finished {
                if helpAt == nil { instructionCount += 1 }
                break
            }
            address &+= 4
            instructionCount += 1
        }

        if !finished, helpAt == nil {
            let next = stub(address, help: false)
            branchToStub(next)
        }
        if let helpAt = helpAt {
            let unsupported = stub(helpAt, help: true)
            branchToStub(unsupported)
        }
        guard instructionCount > 0 else { return nil }

        // Lay the exits out after the body, then patch every branch.
        var output: [UInt32] = [
            ARM64.stpPre(19, 20, 31, offset: -16),
            ARM64.stpPre(21, 22, 31, offset: -16),
            ARM64.movReg64(19, 0),
            ARM64.movReg32(20, 1),
            ARM64.movReg64(21, 2),
            ARM64.movz(22, 0x8000, shift: 16)
        ]
        // Branch sites are recorded in body coordinates; everything below is
        // laid out in output coordinates. The prologue shifts the two apart.
        let bodyOffset = output.count
        output.append(contentsOf: body)

        var stubOffsets: [Int] = []
        for index in stubs.indices {
            stubOffsets.append(output.count)
            Self.appendMaterialize(&output, 0, stubs[index].pc)
            if stubs[index].help {
                output.append(ARM64.movz(9, 1))
                output.append(ARM64.strW(9, 19, Self.flagOffset))
            }
            stubs[index].branch = output.count
            output.append(0)
        }

        let epilogue = output.count
        output.append(ARM64.ldpPost(21, 22, 31, offset: 16))
        output.append(ARM64.ldpPost(19, 20, 31, offset: 16))
        output.append(ARM64.ret)

        for site in branchSites {
            let delta = stubOffsets[site.stub] - (site.index + bodyOffset)
            output[site.index + bodyOffset] = site.condition.map { ARM64.bCond($0, delta) } ?? ARM64.b(delta)
        }
        for stub in stubs {
            let delta = epilogue - stub.branch
            output[stub.branch] = ARM64.b(delta)
        }
        for site in epilogueSites {
            let index = site + bodyOffset
            output[index] = ARM64.b(epilogue - index)
        }

        return (output, instructionCount)
    }

    // MARK: - Emission helpers

    private mutating func emit(_ instruction: UInt32) {
        body.append(instruction)
    }

    private mutating func load(_ guest: Int, into register: Int) {
        emit(ARM64.ldrW(register, 19, guest * 4))
    }

    private mutating func writeRegister(_ register: Int, _ guest: Int) {
        guard guest != 0 else { return }
        emit(ARM64.strW(register, 19, guest * 4))
    }

    private mutating func materialize(_ register: Int, _ value: UInt32) {
        Self.appendMaterialize(&body, register, value)
    }

    /// Static so it can append to a local array without exclusivity clash on
    /// `self` while the compiler is mutating.
    private static func appendMaterialize(_ output: inout [UInt32], _ register: Int, _ value: UInt32) {
        output.append(ARM64.movz(register, UInt16(truncatingIfNeeded: value)))
        let high = UInt16(truncatingIfNeeded: value >> 16)
        if high != 0 {
            output.append(ARM64.movk(register, high))
        }
    }

    private mutating func stub(_ pc: UInt32, help: Bool) -> Int {
        stubs.append(Stub(pc: pc, help: help))
        return stubs.count - 1
    }

    private mutating func branchToStub(_ stub: Int, condition: UInt32? = nil) {
        branchSites.append(BranchSite(index: body.count, stub: stub, condition: condition))
        body.append(0)
    }

    /// Leaves the address of guest memory in `x10`, or jumps to the interpreter
    /// when the access is not inside RAM (UART, disc, or a real fault).
    private mutating func addressRegister(_ rs1: Int, _ immediate: UInt32, width: Int, helpPC: UInt32) {
        load(rs1, into: 11)
        materialize(10, immediate)
        emit(ARM64.addReg32(11, 11, 10))
        emit(ARM64.subReg32(10, 11, 22))
        // w12 = ramSize - width: the highest valid first byte for this access.
        // Using width - 1 here lets an access start in the last bytes of RAM
        // and run one byte past the buffer.
        emit(ARM64.subImm32(12, 20, UInt32(width)))
        emit(ARM64.cmpReg32(10, 12))
        let help = stub(helpPC, help: true)
        branchToStub(help, condition: ARM64.hi)
        emit(ARM64.addReg64(10, 21, 10))
    }

    // MARK: - Decoding

    static func immI(_ instruction: UInt32) -> UInt32 {
        UInt32(bitPattern: Int32(bitPattern: instruction) >> 20)
    }

    static func immS(_ instruction: UInt32) -> UInt32 {
        let high = Int32(bitPattern: instruction) >> 25
        let low = Int32(bitPattern: (instruction >> 7) & 0x1F)
        return UInt32(bitPattern: (high << 5) | low)
    }

    static func immB(_ instruction: UInt32) -> UInt32 {
        let raw = (((instruction >> 31) & 1) << 12)
            | (((instruction >> 7) & 1) << 11)
            | (((instruction >> 25) & 0x3F) << 5)
            | (((instruction >> 8) & 0xF) << 1)
        return UInt32(bitPattern: Int32(bitPattern: raw << 19) >> 19)
    }

    static func immJ(_ instruction: UInt32) -> UInt32 {
        let raw = (((instruction >> 31) & 1) << 20)
            | (((instruction >> 12) & 0xFF) << 12)
            | (((instruction >> 20) & 1) << 11)
            | (((instruction >> 21) & 0x3FF) << 1)
        return UInt32(bitPattern: Int32(bitPattern: raw << 11) >> 11)
    }

    static func branchCondition(_ funct3: Int) -> UInt32? {
        switch funct3 {
        case 0: return ARM64.eq
        case 1: return ARM64.ne
        case 4: return ARM64.lt
        case 5: return ARM64.ge
        case 6: return ARM64.lo
        case 7: return ARM64.hs
        default: return nil
        }
    }

    static func loadWidth(_ funct3: Int) -> Int? {
        switch funct3 {
        case 0, 4: return 1
        case 1, 5: return 2
        case 2: return 4
        default: return nil
        }
    }

    static func storeWidth(_ funct3: Int) -> Int? {
        switch funct3 {
        case 0: return 1
        case 1: return 2
        case 2: return 4
        default: return nil
        }
    }
}

/// A translated block plus the executable page it lives on.
final class JITBlock {
    typealias Function = @convention(c) (UnsafeMutablePointer<UInt32>, UInt32, UnsafeMutableRawPointer) -> UInt32

    let instructionCount: Int
    /// The guest word this block was compiled from. A store that rewrites the
    /// block's first instruction makes every cached block suspect, and this is
    /// how the engine notices without checking RAM on every instruction.
    let firstWord: UInt32
    private let function: Function

    init(instructionCount: Int, firstWord: UInt32, page: UnsafeMutableRawPointer, bytes: Int) {
        self.instructionCount = instructionCount
        self.firstWord = firstWord
        self.function = unsafeBitCast(page, to: Function.self)
        // The CPU may still hold stale instructions for a page it has never
        // run; `sys_icache_invalidate` is the Darwin call for that (declared in
        // JITShims.swift, because it is a C symbol, not a Swift function).
        ivm_icache_invalidate(page, bytes)
    }

    /// Runs the block under the fault guard. Returns the next guest PC and a
    /// zero fault, or the signal that interrupted the block; a flag word of 1
    /// in the state means the interpreter must execute the instruction at the
    /// returned PC.
    func run(
        state: UnsafeMutablePointer<UInt32>,
        ramSize: UInt32,
        ram: UnsafeMutableRawPointer
    ) -> (nextPC: UInt32, fault: Int32) {
        JITFaultGuard.call(function, state: state, ramSize: ramSize, ram: ram)
    }
}

/// Keeps translated blocks for a running machine.
final class JITEngine {
    static let stateWords = 33
    static let maxBlocks = 768

    private var cache: [UInt32: JITBlock] = [:]
    private var pages: [UnsafeMutableRawPointer] = []
    /// The size of one code page. 16 KB is far more than 48 translated
    /// instructions need, which keeps block allocation to one mmap.
    private let pageSize = 16384
    /// Set when a page could not be allocated or sealed after the probe
    /// succeeded, so the machine can stop claiming JIT and fall back.
    private(set) var failed = false

    var usable: Bool { !failed }

    /// Stops the translator after generated code faulted. The interpreter
    /// takes over and the session reports it in the console.
    func disable() {
        failed = true
        flush()
    }

    init?() {
        guard JITSupport.canCreateExecutableMemory else { return nil }
    }

    deinit {
        for page in pages {
            munmap(page, pageSize)
        }
    }

    func block(at pc: UInt32, reader: @escaping (UInt32) -> UInt32?) -> JITBlock? {
        // A page that could not be mapped means this host cannot JIT; asking
        // again for every instruction would turn a fallback into a slowdown.
        guard !failed else { return nil }

        if let cached = cache[pc] {
            if reader(pc) == cached.firstWord {
                return cached
            }
            // The guest rewrote the code this block came from. Every block was
            // translated from the same RAM, so none of them can be trusted.
            flush()
        }

        var compiler = ARM64BlockCompiler(start: pc, reader: reader)
        guard let compiled = compiler.compile() else { return nil }

        let words = compiled.words
        let byteCount = words.count * 4
        guard byteCount <= pageSize else { return nil }
        guard let code = JITSupport.allocateCodePage(size: pageSize) else {
            failed = true
            return nil
        }
        let page = code.pointer

        let destination = page.assumingMemoryBound(to: UInt32.self)
        for (index, word) in words.enumerated() {
            destination[index] = word
        }
        // A page that needed sealing is read-only once sealed, so the code must
        // be in it first; a plain RWX page needs nothing.
        if code.needsSeal, !JITSupport.seal(page, size: pageSize) {
            JITSupport.release(page, size: pageSize)
            failed = true
            return nil
        }

        if cache.count >= Self.maxBlocks {
            flush()
        }
        let block = JITBlock(
            instructionCount: compiled.instructions,
            firstWord: reader(pc) ?? 0,
            page: page,
            bytes: byteCount
        )
        pages.append(page)
        cache[pc] = block
        return block
    }

    func flush() {
        cache.removeAll(keepingCapacity: true)
        for page in pages {
            munmap(page, pageSize)
        }
        pages.removeAll(keepingCapacity: true)
    }
}
