import Foundation

/// A small RV32IMA machine: one hart, flat little-endian RAM, a 16550-flavoured
/// UART, a machine timer and an optional read-only disc.
///
/// Still no MMU, no privilege levels beyond a single machine mode, and no
/// floating point. What it does have is enough of the privileged architecture
/// to take an interrupt and run a trap handler, which is the line between "a
/// CPU that runs a program" and "a CPU that could run a kernel".
///
/// Memory map:
///
///     0x0200_0000  TIMER  +0x00 mtime low, +0x04 mtime high
///                          +0x08 mtimecmp low, +0x0C mtimecmp high
///     0x1000_0000  UART   +0x00 RBR/THR, +0x04 LSR (bit 0 = data ready)
///     0x1000_1000  DISC   +0x00 LBA, +0x04 status (1 = disc present)
///                          +0x08 sector size, +0x1000 sector window (2048 B)
///     0x8000_0000  RAM (grows upward), entry point and stack base
///
/// The class is not thread safe by design: exactly one thread runs `step()`.
final class RV32Machine {
    static let ramBase: UInt32 = 0x8000_0000
    static let uartBase: UInt32 = 0x1000_0000
    static let discBase: UInt32 = 0x1000_1000
    static let timerBase: UInt32 = 0x0200_0000

    static let discWindow = 2048

    private var ram: [UInt8]
    private var registers = [UInt32](repeating: 0, count: 32)
    private var pc: UInt32 = RV32Machine.ramBase
    private var incoming: [UInt8] = []
    private var outgoing: [UInt8] = []

    private(set) var cycles: UInt64 = 0

    /// When true, `ecall` is a Linux-style syscall handled by the host instead
    /// of an exit or a trap. This is what Simulate mode uses: no firmware, no
    /// devices, one program talking straight to Swift.
    var simulateSyscalls = false

    // Machine-mode CSRs.
    private var mstatus: UInt32 = 0
    private var mie: UInt32 = 0
    private var mtvec: UInt32 = 0
    private var mepc: UInt32 = 0
    private var mcause: UInt32 = 0
    private var mtval: UInt32 = 0
    private var mscratch: UInt32 = 0

    // Machine timer.
    private var mtime: UInt64 = 0
    private var mtimeCompare: UInt64 = UInt64.max
    private var timerPending = false

    // Disc.
    private let disc: DiscImage?
    private var discLBA: UInt32 = 0
    private var discSector: [UInt8] = []

    /// Set by the bus helpers when the guest touches something that is not
    /// mapped, and reported by `step()`.
    private var invalid: String?

    /// The block translator, when the kernel allows executable pages.
    private var jitEngine: JITEngine?
    /// x0–x31 followed by the exit flag word, as the generated code expects.
    /// Raw storage on purpose: a guarded call must not hold a Swift
    /// exclusivity scope that a caught fault would jump over without closing.
    private let jitState: UnsafeMutablePointer<UInt32>
    /// Address set by lr.w and consumed by sc.w (single hart, so no tags).
    private var reservationAddress: UInt32?

    init(image: [UInt8], memoryBytes: Int, disc: DiscImage? = nil, enableJIT: Bool = true) {
        jitState = .allocate(capacity: JITEngine.stateWords)
        jitState.initialize(repeating: 0, count: JITEngine.stateWords)
        // The wizard offers 32–512 MB. A record edited by hand (or decoded
        // from an older library file) must not be able to ask for an
        // allocation the phone cannot survive.
        let size = min(max(memoryBytes, 4096), MachineSpec.maximumMemoryBytes)
        ram = [UInt8](repeating: 0, count: size)
        if image.count > size {
            // Callers validate the image against the RAM first; refuse rather
            // than silently boot a truncated kernel if one ever does not.
            invalid = String(format: "Boot image is %d bytes, larger than %d bytes of RAM", image.count, size)
        } else if !image.isEmpty {
            ram.replaceSubrange(0..<image.count, with: image)
        }
        self.disc = disc
        // Boot ROM convention, and what the docs promise: a fresh machine has
        // a stack at the top of RAM, 16-byte aligned. The image may still set
        // its own before pushing anything.
        registers[2] = (Self.ramBase &+ UInt32(size)) & ~0xF
        if enableJIT {
            jitEngine = JITEngine()
        }
    }

    deinit {
        jitState.deinitialize(count: JITEngine.stateWords)
        jitState.deallocate()
    }

    /// True while guest blocks are translated to ARM64 on this process. A
    /// mapping failure after the probe clears it, so the console can stop
    /// claiming JIT instead of lying about the engine.
    var jitActive: Bool { jitEngine?.usable == true }

    /// Set once a translated block has actually run. The console waits for
    /// this before it says JIT: a mapping is not the same as execution.
    private(set) var jitHasRun = false

    /// Installs the translator on a machine that started without one.
    ///
    /// The session calls this on its own worker thread between slices, which
    /// is the only moment the registers and RAM are not being read by the CPU
    /// loop. Enabling JIT in StikDebug therefore upgrades a running machine
    /// instead of demanding a restart.
    func installJIT() {
        guard jitEngine == nil else { return }
        jitEngine = JITEngine()
    }

    var discInfo: DiscInfo? { disc?.info }

    /// The RAM the machine actually allocated, after clamping.
    var memoryBytes: Int { ram.count }

    // MARK: - Saved state

    /// The whole machine at an instruction boundary: registers, CSRs, timer,
    /// cycle count, disc position and RAM. Called only from the worker thread,
    /// where nothing else is reading these fields.
    func savedState() -> Data {
        var writer = SnapshotWriter()
        writer.bytes(MachineSnapshot.magic)
        writer.u16(MachineSnapshot.version)
        writer.u16(0)
        writer.u32(UInt32(ram.count))
        writer.u32(pc)
        for index in 0..<32 {
            writer.u32(registers[index])
        }
        writer.u32(mstatus)
        writer.u32(mie)
        writer.u32(mtvec)
        writer.u32(mepc)
        writer.u32(mcause)
        writer.u32(mtval)
        writer.u32(mscratch)
        writer.u64(mtime)
        writer.u64(mtimeCompare)
        writer.u64(cycles)
        writer.u32(discLBA)
        writer.u8(timerPending ? 1 : 0)
        writer.zeros(7)
        writer.bytes(ram)
        return writer.data
    }

    /// Builds a machine from a saved state in memory.
    static func machine(restoring data: Data, disc: DiscImage?, enableJIT: Bool) throws -> RV32Machine {
        let bytes = try MachineSnapshot.ramBytes(in: data)
        let machine = try RV32Machine(restoringHeader: data, ramBytes: bytes, disc: disc, enableJIT: enableJIT)
        let start = data.startIndex + MachineSnapshot.headerBytes
        machine.ram.replaceSubrange(0..<bytes, with: data[start ..< start + bytes])
        machine.reloadDiscSector()
        return machine
    }

    /// Builds a machine from a saved state on disk, one chunk at a time. The
    /// RAM bytes go straight into the machine's array, so a restore never
    /// holds a second copy of a large saved state in memory.
    static func machine(restoringFrom url: URL, disc: DiscImage?, enableJIT: Bool) throws -> RV32Machine {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw SnapshotError.corrupt("the saved state could not be opened: \(error.localizedDescription)")
        }
        defer { try? handle.close() }

        var header = Data()
        do {
            while header.count < MachineSnapshot.headerBytes {
                let want = MachineSnapshot.headerBytes - header.count
                guard let part = try handle.read(upToCount: want), !part.isEmpty else { break }
                header.append(part)
            }
        } catch {
            throw SnapshotError.corrupt("the saved state could not be read: \(error.localizedDescription)")
        }
        guard header.count == MachineSnapshot.headerBytes else {
            throw SnapshotError.corrupt("the saved state is truncated")
        }
        let bytes = try MachineSnapshot.headerRAMBytes(header)
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            try MachineSnapshot.validateFileSize(bytes: bytes, fileSize: size)
        }
        let machine = try RV32Machine(restoringHeader: header, ramBytes: bytes, disc: disc, enableJIT: enableJIT)

        var filled = 0
        let chunkSize = 1 << 20
        while filled < bytes {
            let want = min(chunkSize, bytes - filled)
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: want) ?? Data()
            } catch {
                throw SnapshotError.corrupt("the saved state could not be read: \(error.localizedDescription)")
            }
            guard !chunk.isEmpty else {
                throw SnapshotError.corrupt("the saved state is truncated")
            }
            chunk.withUnsafeBytes { raw in
                machine.ram.withUnsafeMutableBytes { destination in
                    let count = min(raw.count, bytes - filled)
                    destination.baseAddress!.advanced(by: filled)
                        .copyMemory(from: raw.baseAddress!, byteCount: count)
                }
            }
            filled += chunk.count
        }
        machine.reloadDiscSector()
        return machine
    }

    /// The register and CSR half of a restore, shared by the in-memory and
    /// on-disk loaders. The caller has already taken `ramBytes` from a valid
    /// header and checked the memory budget.
    private convenience init(restoringHeader header: Data, ramBytes: Int, disc: DiscImage?, enableJIT: Bool) throws {
        let reader = SnapshotReader(data: header)
        guard let pc = reader.u32(12) else {
            throw SnapshotError.corrupt("the saved state has no program counter")
        }
        self.init(
            image: [],
            memoryBytes: ramBytes,
            disc: disc,
            enableJIT: enableJIT
        )
        for index in 0..<32 {
            guard let value = reader.u32(16 + index * 4) else {
                throw SnapshotError.corrupt("the saved state is missing registers")
            }
            registers[index] = value
        }
        registers[0] = 0
        self.pc = pc
        mstatus = reader.u32(144) ?? 0
        mie = reader.u32(148) ?? 0
        mtvec = reader.u32(152) ?? 0
        mepc = reader.u32(156) ?? 0
        mcause = reader.u32(160) ?? 0
        mtval = reader.u32(164) ?? 0
        mscratch = reader.u32(168) ?? 0
        mtime = reader.u64(172) ?? 0
        mtimeCompare = reader.u64(180) ?? UInt64.max
        cycles = reader.u64(188) ?? 0
        discLBA = reader.u32(196) ?? 0
        timerPending = (reader.u8(200) ?? 0) != 0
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
        if let disc = disc, address >= Self.discBase, address < Self.discBase &+ 0x1000 &+ UInt32(Self.discWindow) {
            return discRead(address &- Self.discBase, disc)
        }
        if address >= Self.timerBase, address < Self.timerBase &+ 0x10 {
            switch address &- Self.timerBase {
            case 0x00: return UInt8(truncatingIfNeeded: mtime)
            case 0x01: return UInt8(truncatingIfNeeded: mtime >> 8)
            case 0x02: return UInt8(truncatingIfNeeded: mtime >> 16)
            case 0x03: return UInt8(truncatingIfNeeded: mtime >> 24)
            case 0x04: return UInt8(truncatingIfNeeded: mtime >> 32)
            case 0x05: return UInt8(truncatingIfNeeded: mtime >> 40)
            case 0x06: return UInt8(truncatingIfNeeded: mtime >> 48)
            case 0x07: return UInt8(truncatingIfNeeded: mtime >> 56)
            case 0x08: return UInt8(truncatingIfNeeded: mtimeCompare)
            case 0x09: return UInt8(truncatingIfNeeded: mtimeCompare >> 8)
            case 0x0A: return UInt8(truncatingIfNeeded: mtimeCompare >> 16)
            case 0x0B: return UInt8(truncatingIfNeeded: mtimeCompare >> 24)
            case 0x0C: return UInt8(truncatingIfNeeded: mtimeCompare >> 32)
            case 0x0D: return UInt8(truncatingIfNeeded: mtimeCompare >> 40)
            case 0x0E: return UInt8(truncatingIfNeeded: mtimeCompare >> 48)
            default: return UInt8(truncatingIfNeeded: mtimeCompare >> 56)
            }
        }
        invalid = String(format: "Segmentation fault reading 0x%08X", address)
        return 0
    }

    private func discRead(_ offset: UInt32, _ disc: DiscImage) -> UInt8 {
        switch offset {
        case 0x00: return UInt8(truncatingIfNeeded: discLBA)
        case 0x01: return UInt8(truncatingIfNeeded: discLBA >> 8)
        case 0x02: return UInt8(truncatingIfNeeded: discLBA >> 16)
        case 0x03: return UInt8(truncatingIfNeeded: discLBA >> 24)
        case 0x04: return 1
        case 0x05, 0x06, 0x07: return 0
        case 0x08: return UInt8(truncatingIfNeeded: disc.info.sectorSize)
        case 0x09: return UInt8(truncatingIfNeeded: disc.info.sectorSize >> 8)
        case 0x0A, 0x0B: return 0
        default:
            let index = Int(offset &- 0x1000)
            guard index >= 0, index < Self.discWindow, index < discSector.count else { return 0 }
            return discSector[index]
        }
    }

    private func memoryWrite(_ address: UInt32, _ value: UInt8) {
        // Any store can invalidate a reservation. The JIT is skipped while one
        // is live, so this covers interpreter and translated stores alike.
        reservationAddress = nil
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
        if disc != nil, address >= Self.discBase, address < Self.discBase &+ 0x1000 {
            // Only the LBA register is writable; the window is read-only.
            let offset = address &- Self.discBase
            if offset < 4 {
                let shift = UInt32(offset) * 8
                discLBA = (discLBA & ~(0xFF << shift)) | (UInt32(value) << shift)
                reloadDiscSector()
            }
            return
        }
        if address >= Self.timerBase, address < Self.timerBase &+ 0x10 {
            let offset = address &- Self.timerBase
            let shift = UInt64((offset % 4) * 8)
            switch offset {
            case 0x08, 0x09, 0x0A, 0x0B:
                mtimeCompare = (mtimeCompare & ~(0xFF << shift)) | (UInt64(value) << shift)
                timerPending = mtime >= mtimeCompare
            case 0x0C, 0x0D, 0x0E, 0x0F:
                let high = UInt64((offset - 0x0C) * 8)
                mtimeCompare = (mtimeCompare & ~(0xFF << (high + 32))) | (UInt64(value) << (high + 32))
                timerPending = mtime >= mtimeCompare
            default:
                break
            }
            return
        }
        invalid = String(format: "Segmentation fault writing 0x%08X", address)
    }

    private func reloadDiscSector() {
        guard let disc = disc else {
            discSector = []
            return
        }
        discSector = disc.sector(Int(discLBA))
    }

    /// Atomics are supported against RAM only. Failing here is better than
    /// letting an AMO pop a UART byte or half-write a device register.
    private func addressIsAtomicAccessible(_ address: UInt32) -> Bool {
        guard address & 3 == 0, address >= Self.ramBase else { return false }
        let offset = address &- Self.ramBase
        return Int(offset) <= ram.count - 4
    }

    private func writeWord(_ address: UInt32, _ value: UInt32) {
        memoryWrite(address, UInt8(truncatingIfNeeded: value))
        memoryWrite(address &+ 1, UInt8(truncatingIfNeeded: value >> 8))
        memoryWrite(address &+ 2, UInt8(truncatingIfNeeded: value >> 16))
        memoryWrite(address &+ 3, UInt8(truncatingIfNeeded: value >> 24))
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

    // MARK: - CSRs

    private func readCSR(_ address: UInt16) -> UInt32 {
        switch address {
        case 0x300: return mstatus
        case 0x301: return 0x4000_1101 // misa: RV32I + M + A
        case 0x304: return mie
        case 0x305: return mtvec
        case 0x340: return mscratch
        case 0x341: return mepc
        case 0x342: return mcause
        case 0x343: return mtval
        case 0x344: return timerPending ? 0x80 : 0 // mip.MTIP
        case 0xB00, 0xC00: return UInt32(truncatingIfNeeded: cycles)
        case 0xB02, 0xC02: return UInt32(truncatingIfNeeded: cycles)
        default: return 0
        }
    }

    private func writeCSR(_ address: UInt16, _ value: UInt32) {
        switch address {
        case 0x300:
            // Only MIE, MPIE and MPP are writable here.
            mstatus = (mstatus & ~0x1888) | (value & 0x1888)
        case 0x304: mie = value
        case 0x305: mtvec = value & ~UInt32(3)
        case 0x340: mscratch = value
        case 0x341: mepc = value & ~UInt32(1)
        case 0x342: mcause = value
        case 0x343: mtval = value
        default: break
        }
    }

    @discardableResult
    private func takeTrap(code: UInt32, value: UInt32) -> Bool {
        guard mtvec != 0 else { return false }
        reservationAddress = nil
        mepc = pc
        mcause = code
        mtval = value
        let previousInterrupts = (mstatus >> 3) & 1
        mstatus = (mstatus & ~UInt32(0x1888)) | (previousInterrupts << 7) | (3 << 11)
        pc = mtvec
        return true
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
        mtime &+= 1
        if mtime >= mtimeCompare { timerPending = true }

        // A timer interrupt is taken between instructions, never mid-way.
        if timerPending, mtvec != 0,
           (mstatus & 0x8) != 0, (mie & 0x80) != 0 {
            timerPending = false
            takeTrap(code: 0x8000_0007, value: 0)
            cycles &+= 1
            registers[0] = 0
            return nil
        }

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
        var redirected = false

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
            case 2: writeWord(address, b)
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
            default: setRegister(rd, a & immediate)
            }

        case 0x33: // ALU register, including the M extension
            let shamt = b & 0x1F
            if funct7 == 0x01 {
                switch funct3 {
                case 0: setRegister(rd, a &* b)
                case 1: setRegister(rd, multiplyHigh(a, b, signedA: true, signedB: true))
                case 2: setRegister(rd, multiplyHigh(a, b, signedA: true, signedB: false))
                case 3: setRegister(rd, multiplyHigh(a, b, signedA: false, signedB: false))
                case 4: setRegister(rd, divide(a, b))
                case 5: setRegister(rd, b == 0 ? 0xFFFF_FFFF : a / b)
                case 6: setRegister(rd, remainder(a, b))
                default: setRegister(rd, b == 0 ? a : a % b)
                }
            } else {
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
                default: setRegister(rd, a & b)
                }
            }

        case 0x2F: // AMO (A extension): lr.w, sc.w and the amos
            let funct5 = (instruction >> 27) & 0x1F
            if funct3 != 2 {
                if takeTrap(code: 2, value: instruction) {
                    redirected = true
                } else {
                    return "Illegal atomic width in 0x\(String(instruction, radix: 16))"
                }
            } else if a & 3 != 0 {
                // RISC-V splits misaligned faults: lr.w is a load-address
                // misalignment (4); sc.w and the amos are store/AMO (6).
                let code: UInt32 = funct5 == 0x02 ? 4 : 6
                if takeTrap(code: code, value: a) {
                    redirected = true
                } else {
                    return String(format: "Misaligned atomic access at 0x%08X", a)
                }
            } else if !addressIsAtomicAccessible(a) {
                // MMIO has no atomic semantics here; RAM does. LR faults as a
                // load, everything else as a store/AMO.
                let code: UInt32 = funct5 == 0x02 ? 5 : 7
                if takeTrap(code: code, value: a) {
                    redirected = true
                } else {
                    return String(format: "Atomic access outside RAM at 0x%08X", a)
                }
            } else {
                let old = readWord(a)
                if let invalid = invalid { return invalid }

                switch funct5 {
                case 0x02: // lr.w
                    reservationAddress = a
                    setRegister(rd, old)
                case 0x03: // sc.w
                    if reservationAddress == a {
                        writeWord(a, b)
                        setRegister(rd, 0)
                    } else {
                        setRegister(rd, 1)
                    }
                    reservationAddress = nil
                default:
                    var stored: UInt32?
                    switch funct5 {
                    case 0x00: stored = old &+ b                             // amoadd.w
                    case 0x01: stored = b                                    // amoswap.w
                    case 0x04: stored = old ^ b                              // amoxor.w
                    case 0x08: stored = old | b                              // amoor.w
                    case 0x0C: stored = old & b                              // amoand.w
                    case 0x10: stored = UInt32(bitPattern: min(Int32(bitPattern: old), Int32(bitPattern: b)))
                    case 0x14: stored = UInt32(bitPattern: max(Int32(bitPattern: old), Int32(bitPattern: b)))
                    case 0x18: stored = min(old, b)                          // amominu.w
                    case 0x1C: stored = max(old, b)                          // amomaxu.w
                    default:
                        if takeTrap(code: 2, value: instruction) {
                            redirected = true
                        } else {
                            return String(format: "Illegal atomic 0x%08X at 0x%08X", instruction, pc)
                        }
                    }
                    if let stored = stored {
                        writeWord(a, stored)
                        setRegister(rd, old)
                        reservationAddress = nil
                    }
                }
            }

        case 0x0F: // FENCE
            break

        case 0x73: // SYSTEM: CSRs, ecall, ebreak
            if funct3 == 0 {
                if instruction == 0x0000_0073 {
                    if simulateSyscalls {
                        if let reason = performSyscall() { return reason }
                    } else if !takeTrap(code: 11, value: 0) {
                        return "Guest exited (ecall)"
                    } else {
                        redirected = true
                    }
                } else if instruction == 0x0010_0073 {
                    if !takeTrap(code: 3, value: 0) {
                        return "Guest hit a breakpoint"
                    }
                    redirected = true
                } else if instruction == 0x3020_0073 {
                    // mret: return from a trap. MIE <- MPIE, MPIE <- 1, PC <- mepc.
                    let previous = (mstatus >> 7) & 1
                    mstatus = (mstatus & ~UInt32(0x88)) | (previous << 3) | 0x80
                    pc = mepc
                    redirected = true
                } else {
                    return "Unsupported system instruction 0x\(String(instruction, radix: 16))"
                }
            } else {
                let address = UInt16((instruction >> 20) & 0xFFF)
                let old = readCSR(address)
                let source = (funct3 & 0x4) != 0 ? UInt32(rs1) : a
                switch funct3 & 0x3 {
                case 1: writeCSR(address, source)
                case 2: writeCSR(address, old | source)
                case 3: writeCSR(address, old & ~source)
                default: return "Illegal system instruction 0x\(String(instruction, radix: 16))"
                }
                setRegister(rd, old)
            }

        default:
            if !takeTrap(code: 2, value: instruction) {
                return "Illegal instruction 0x\(String(instruction, radix: 16)) at 0x\(String(pc, radix: 16))"
            }
            redirected = true
        }

        if let invalid = invalid { return invalid }

        registers[0] = 0
        if !redirected { pc = nextPC }
        cycles &+= 1
        return nil
    }

    // MARK: - M extension helpers

    private func multiplyHigh(_ a: UInt32, _ b: UInt32, signedA: Bool, signedB: Bool) -> UInt32 {
        if signedA && signedB {
            let product = Int64(Int32(bitPattern: a)) &* Int64(Int32(bitPattern: b))
            return UInt32(truncatingIfNeeded: product >> 32)
        }
        if !signedA && !signedB {
            return UInt32((UInt64(a) * UInt64(b)) >> 32)
        }
        if signedA {
            let product = Int64(Int32(bitPattern: a)) &* Int64(b)
            return UInt32(truncatingIfNeeded: product >> 32)
        }
        let product = Int64(a) &* Int64(Int32(bitPattern: b))
        return UInt32(truncatingIfNeeded: product >> 32)
    }

    private func divide(_ a: UInt32, _ b: UInt32) -> UInt32 {
        guard b != 0 else { return 0xFFFF_FFFF }
        let dividend = Int32(bitPattern: a)
        let divisor = Int32(bitPattern: b)
        if dividend == Int32.min && divisor == -1 { return 0x8000_0000 }
        return UInt32(bitPattern: dividend / divisor)
    }

    private func remainder(_ a: UInt32, _ b: UInt32) -> UInt32 {
        guard b != 0 else { return a }
        let dividend = Int32(bitPattern: a)
        let divisor = Int32(bitPattern: b)
        if dividend == Int32.min && divisor == -1 { return 0 }
        return UInt32(bitPattern: dividend % divisor)
    }

    // MARK: - Simulate mode syscalls

    /// A tiny slice of the Linux RISC-V ABI: write(1) and exit(93). Enough for
    /// a program to print without a firmware, a bootloader or a machine.
    private func performSyscall() -> String? {
        let number = registers[17]
        switch number {
        case 64:
            let buffer = registers[11]
            let length = min(Int(registers[12]), 1 << 20)
            var bytes: [UInt8] = []
            bytes.reserveCapacity(length)
            for offset in 0..<length {
                bytes.append(memoryRead(buffer &+ UInt32(offset)))
                if invalid != nil { return invalid }
            }
            outgoing.append(contentsOf: bytes)
            setRegister(10, UInt32(length))
            return nil
        case 93:
            return "Guest exited (status \(Int32(bitPattern: registers[10])))"
        default:
            return "Unimplemented syscall \(number) at 0x\(String(pc, radix: 16))"
        }
    }

    // MARK: - Introspection

    var programCounter: UInt32 { pc }

    /// Visible for tests; the guest's own view of a register.
    func registerValue(_ index: Int) -> UInt32 {
        registers[index]
    }

    /// Visible for tests: the machine-mode registers a trap handler sees.
    func controlValue(_ address: UInt16) -> UInt32 {
        readCSR(address)
    }

    /// Runs up to `count` instructions and returns the halt reason, if any.
    ///
    /// With a translator available, a slice is a run of ARM64 blocks; blocks
    /// hand back to `step()` for CSRs, system calls and any access that is not
    /// plain RAM, so the interpreter stays the reference implementation.
    @discardableResult
    func runSlice(_ count: Int) -> String? {
        var executed = 0
        while executed < count {
            if let invalid = invalid { return invalid }

            // The timer must be taken before a block is looked up. A trap
            // rewrites pc, and a block compiled for the old pc would run and
            // then overwrite that pc with its own exit address, swallowing the
            // interrupt.
            if jitEngine != nil, serviceTimerTrap() {
                executed += 1
                continue
            }

            // Never run translated code between lr.w and sc.w: a JIT store
            // writes RAM directly, so the interpreter must see every store
            // that could invalidate the reservation.
            if reservationAddress == nil,
               let engine = jitEngine,
               let block = engine.block(at: pc, reader: { self.instructionWord($0) }) {
                let state = jitState
                for index in 0..<32 { state[index] = registers[index] }
                state[32] = 0
                // Take the RAM pointer in its own scope so no Swift exclusivity
                // access is open while generated code runs: a caught fault
                // returns without unwinding Swift frames, and an access left
                // open would trap the interpreter's next RAM access.
                let ramPointer = ram.withUnsafeMutableBytes { $0.baseAddress! }
                let result = block.run(
                    state: state,
                    ramSize: UInt32(ram.count),
                    ram: ramPointer
                )
                if result.fault != 0 {
                    // Generated code faulted. The signal guard caught it, so
                    // the app is still alive. Stop translating and let the
                    // interpreter run from this block's starting PC: Swift's
                    // registers and pc never advanced, and guest RAM stores
                    // the abandoned block made are replayed by the interpreter.
                    engine.disable()
                    EngineLog.write(String(
                        format: "JIT fault: signal %d at pc=0x%08X; interpreter continues",
                        result.fault, pc
                    ))
                    continue
                }
                let next = result.nextPC
                let help = state[32] == 1
                for index in 1..<32 { registers[index] = state[index] }
                registers[0] = 0
                jitHasRun = true
                pc = next
                cycles &+= UInt64(block.instructionCount)
                mtime &+= UInt64(block.instructionCount)
                if mtime >= mtimeCompare { timerPending = true }
                executed += block.instructionCount
                if help {
                    if let reason = step() { return reason }
                    executed += 1
                }
                continue
            }

            if let reason = step() { return reason }
            executed += 1
        }
        return nil
    }

    /// The timer is taken between blocks, never in the middle of one.
    private func serviceTimerTrap() -> Bool {
        guard timerPending, mtvec != 0,
              (mstatus & 0x8) != 0, (mie & 0x80) != 0 else { return false }
        timerPending = false
        takeTrap(code: 0x8000_0007, value: 0)
        cycles &+= 1
        registers[0] = 0
        return true
    }

    /// Runs up to `count` instructions and returns the halt reason, if any.
    @discardableResult
    func step(reasonFor count: Int) -> String? {
        for _ in 0..<count {
            if let reason = step() { return reason }
        }
        return nil
    }

    /// Instruction fetch for the compiler: RAM only, no side effects, no MMIO.
    private func instructionWord(_ address: UInt32) -> UInt32? {
        guard address >= Self.ramBase else { return nil }
        let offset = Int(address &- Self.ramBase)
        guard offset >= 0, offset + 4 <= ram.count else { return nil }
        return UInt32(ram[offset])
            | (UInt32(ram[offset + 1]) << 8)
            | (UInt32(ram[offset + 2]) << 16)
            | (UInt32(ram[offset + 3]) << 24)
    }
}
