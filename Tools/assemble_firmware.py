#!/usr/bin/env python3
"""Reference assembler + RV32I interpreter for iVM's built-in firmware image.

The iOS app ships a small, dependency-free RISC-V (RV32I) machine so that a
freshly sideloaded iVM can boot something immediately, with no JIT, no
entitlements and no external engine binary.

This script is the source of truth for that firmware:

  1. assembles `build_program()` from a tiny RV32I assembler,
  2. executes the result on a reference CPU that mirrors
     `iVM/Engine/Core/RV32CPU.swift` instruction for instruction,
  3. prints the console output so the image can be sanity-checked,
  4. rewrites `iVM/Engine/Core/FirmwareImage.swift` with the new bytes.

Run from the repository root:

    python3 Tools/assemble_firmware.py

Exit status is non-zero if the firmware misbehaves, so CI can gate on it.
"""

from __future__ import annotations

import sys
from pathlib import Path

RAM_BASE = 0x8000_0000
UART_BASE = 0x1000_0000

# UART register offsets (a minimal 16550 look-alike).
UART_RBR = 0x00  # read: received byte
UART_THR = 0x00  # write: transmit byte
UART_LSR = 0x04  # bit 0 = data ready
LSR_DATA_READY = 0x01

REGS = (
    "zero ra sp gp tp t0 t1 t2 s0 s1 a0 a1 a2 a3 a4 a5 a6 a7 "
    "s2 s3 s4 s5 s6 s7 s8 s9 s10 s11 t3 t4 t5 t6"
).split()
X = {name: index for index, name in enumerate(REGS)}


# --------------------------------------------------------------------------
# Encoding
# --------------------------------------------------------------------------

def _r(opcode: int, funct3: int, funct7: int, rd: int, rs1: int, rs2: int) -> int:
    return (funct7 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | opcode


def _i(opcode: int, funct3: int, rd: int, rs1: int, imm: int) -> int:
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | opcode


def _s(opcode: int, funct3: int, rs1: int, rs2: int, imm: int) -> int:
    imm &= 0xFFF
    return ((imm >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | ((imm & 0x1F) << 7) | opcode


def _b(opcode: int, funct3: int, rs1: int, rs2: int, off: int) -> int:
    off &= 0x1FFF
    return (
        (((off >> 12) & 1) << 31)
        | (((off >> 5) & 0x3F) << 25)
        | (rs2 << 20)
        | (rs1 << 15)
        | (funct3 << 12)
        | (((off >> 1) & 0xF) << 8)
        | (((off >> 11) & 1) << 7)
        | opcode
    )


def _u(opcode: int, rd: int, imm: int) -> int:
    return ((imm & 0xFFFFF000) | (rd << 7) | opcode) & 0xFFFFFFFF


def _j(opcode: int, rd: int, off: int) -> int:
    off &= 0x1FFFFF
    return (
        (((off >> 20) & 1) << 31)
        | (((off >> 1) & 0x3FF) << 21)
        | (((off >> 11) & 1) << 20)
        | (((off >> 12) & 0xFF) << 12)
        | (rd << 7)
        | opcode
    )


# --------------------------------------------------------------------------
# Assembler
# --------------------------------------------------------------------------

class Assembler:
    """Two-pass assembler: emit instructions with symbolic fixups, patch later."""

    def __init__(self) -> None:
        self.words: list[int] = []
        self.labels: dict[str, int] = {}
        self._fixups: list[tuple] = []  # (word index, kind, label[, rd])

    # -- position bookkeeping -------------------------------------------------
    @property
    def pc(self) -> int:
        return len(self.words) * 4

    def label(self, name: str) -> None:
        if name in self.labels:
            raise SystemExit(f"duplicate label {name!r}")
        self.labels[name] = self.pc

    def _emit(self, word: int) -> None:
        self.words.append(word & 0xFFFFFFFF)

    # -- pseudo instructions --------------------------------------------------
    def li(self, rd: str, value: int) -> None:
        value &= 0xFFFFFFFF
        signed = value - (1 << 32) if value & 0x80000000 else value
        if -2048 <= signed <= 2047:
            self.addi(rd, "zero", signed)
        elif value & 0xFFF == 0:
            self.lui(rd, value)
        else:
            hi = (value + 0x800) >> 12
            lo = value - ((hi << 12) & 0xFFFFFFFF)
            lo = lo - (1 << 32) if lo & 0x80000000 else lo
            self.lui(rd, (hi << 12) & 0xFFFFFFFF)
            self.addi(rd, rd, lo)

    def la(self, rd: str, target: str) -> None:
        """PC-relative address of a label within +/-2KiB."""
        index = len(self.words)
        self._emit(0)  # auipc rd, hi
        self._emit(0)  # addi  rd, rd, lo
        self._fixups.append((index, "pcrel", target, X[rd]))

    # -- U-type ---------------------------------------------------------------
    def lui(self, rd: str, imm: int) -> None:
        self._emit(_u(0x37, X[rd], imm))

    def auipc(self, rd: str, imm: int) -> None:
        self._emit(_u(0x17, X[rd], imm))

    # -- jumps ----------------------------------------------------------------
    def jal(self, rd: str, target: str) -> None:
        self._emit(0)
        self._fixups.append((len(self.words) - 1, "jal", target, X[rd]))

    def j(self, target: str) -> None:
        self.jal("zero", target)

    def jalr(self, rd: str, rs1: str, imm: int = 0) -> None:
        self._emit(_i(0x67, 0, X[rd], X[rs1], imm))

    # -- branches -------------------------------------------------------------
    def _branch(self, funct3: int, rs1: str, rs2: str, target: str) -> None:
        self._emit(_b(0x63, funct3, X[rs1], X[rs2], 0))
        self._fixups.append((len(self.words) - 1, f"b{funct3}", target, 0))

    def beq(self, rs1: str, rs2: str, target: str) -> None:
        self._branch(0, rs1, rs2, target)

    def bne(self, rs1: str, rs2: str, target: str) -> None:
        self._branch(1, rs1, rs2, target)

    def blt(self, rs1: str, rs2: str, target: str) -> None:
        self._branch(4, rs1, rs2, target)

    def bge(self, rs1: str, rs2: str, target: str) -> None:
        self._branch(5, rs1, rs2, target)

    def bltu(self, rs1: str, rs2: str, target: str) -> None:
        self._branch(6, rs1, rs2, target)

    def bgeu(self, rs1: str, rs2: str, target: str) -> None:
        self._branch(7, rs1, rs2, target)

    # -- loads ----------------------------------------------------------------
    def lb(self, rd: str, rs1: str, imm: int = 0) -> None:
        self._emit(_i(0x03, 0, X[rd], X[rs1], imm))

    def lh(self, rd: str, rs1: str, imm: int = 0) -> None:
        self._emit(_i(0x03, 1, X[rd], X[rs1], imm))

    def lw(self, rd: str, rs1: str, imm: int = 0) -> None:
        self._emit(_i(0x03, 2, X[rd], X[rs1], imm))

    def lbu(self, rd: str, rs1: str, imm: int = 0) -> None:
        self._emit(_i(0x03, 4, X[rd], X[rs1], imm))

    def lhu(self, rd: str, rs1: str, imm: int = 0) -> None:
        self._emit(_i(0x03, 5, X[rd], X[rs1], imm))

    # -- stores ---------------------------------------------------------------
    def sb(self, rs2: str, rs1: str, imm: int = 0) -> None:
        self._emit(_s(0x23, 0, X[rs1], X[rs2], imm))

    def sh(self, rs2: str, rs1: str, imm: int = 0) -> None:
        self._emit(_s(0x23, 1, X[rs1], X[rs2], imm))

    def sw(self, rs2: str, rs1: str, imm: int = 0) -> None:
        self._emit(_s(0x23, 2, X[rs1], X[rs2], imm))

    # -- ALU immediate --------------------------------------------------------
    def addi(self, rd: str, rs1: str, imm: int) -> None:
        self._emit(_i(0x13, 0, X[rd], X[rs1], imm))

    def slti(self, rd: str, rs1: str, imm: int) -> None:
        self._emit(_i(0x13, 2, X[rd], X[rs1], imm))

    def xori(self, rd: str, rs1: str, imm: int) -> None:
        self._emit(_i(0x13, 4, X[rd], X[rs1], imm))

    def ori(self, rd: str, rs1: str, imm: int) -> None:
        self._emit(_i(0x13, 6, X[rd], X[rs1], imm))

    def andi(self, rd: str, rs1: str, imm: int) -> None:
        self._emit(_i(0x13, 7, X[rd], X[rs1], imm))

    def slli(self, rd: str, rs1: str, shamt: int) -> None:
        self._emit(_i(0x13, 1, X[rd], X[rs1], shamt))

    def srli(self, rd: str, rs1: str, shamt: int) -> None:
        self._emit(_i(0x13, 5, X[rd], X[rs1], shamt))

    def srai(self, rd: str, rs1: str, shamt: int) -> None:
        self._emit(_i(0x13, 5, X[rd], X[rs1], 0x400 | shamt))

    # -- ALU register ---------------------------------------------------------
    def _alu(self, funct3: int, funct7: int, rd: str, rs1: str, rs2: str) -> None:
        self._emit(_r(0x33, funct3, funct7, X[rd], X[rs1], X[rs2]))

    def add(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(0, 0, rd, rs1, rs2)

    def sub(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(0, 0x20, rd, rs1, rs2)

    def sll(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(1, 0, rd, rs1, rs2)

    def slt(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(2, 0, rd, rs1, rs2)

    def sltu(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(3, 0, rd, rs1, rs2)

    def xor(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(4, 0, rd, rs1, rs2)

    def srl(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(5, 0, rd, rs1, rs2)

    def sra(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(5, 0x20, rd, rs1, rs2)

    def or_(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(6, 0, rd, rs1, rs2)

    def and_(self, rd: str, rs1: str, rs2: str) -> None:
        self._alu(7, 0, rd, rs1, rs2)

    def ecall(self) -> None:
        self._emit(0x00000073)

    def ebreak(self) -> None:
        self._emit(0x00100073)

    def nop(self) -> None:
        self.addi("zero", "zero", 0)

    # -- data -----------------------------------------------------------------
    def bytes(self, data: bytes, align: int = 4) -> int:
        while self.pc % align:
            self.words.append(0)
        base = self.pc
        padded = data + b"\x00" * ((-len(data)) % 4)
        for offset in range(0, len(padded), 4):
            self.words.append(int.from_bytes(padded[offset:offset + 4], "little"))
        return base

    # -- resolve --------------------------------------------------------------
    def assemble(self) -> bytes:
        for index, kind, target, rd in self._fixups:
            if target not in self.labels:
                raise SystemExit(f"undefined label {target!r}")
            dest = self.labels[target]
            here = index * 4
            delta = dest - here
            word = self.words[index]
            if kind == "jal":
                if not (-(1 << 20) <= delta < (1 << 20)):
                    raise SystemExit("jal out of range")
                self.words[index] = _j(0x6F, rd, delta)
            elif kind == "pcrel":
                if not (-(1 << 11) <= delta < (1 << 11)):
                    raise SystemExit("la target out of range")
                hi = (delta + 0x800) >> 12
                lo = delta - (hi << 12)
                self.words[index] = _u(0x17, rd, (hi << 12) & 0xFFFFFFFF)
                self.words[index + 1] = _i(0x13, 0, rd, rd, lo)
            else:
                if not (-(1 << 12) <= delta < (1 << 12)):
                    raise SystemExit("branch out of range")
                funct3 = int(kind[1:])
                rs2 = (word >> 20) & 0x1F
                rs1 = (word >> 15) & 0x1F
                self.words[index] = _b(0x63, funct3, rs1, rs2, delta)
        return b"".join(w.to_bytes(4, "little") for w in self.words)


# --------------------------------------------------------------------------
# Firmware
# --------------------------------------------------------------------------

BANNER = (
    "\n"
    "iVM core 0.2  \xc2\xb7  RISC-V RV32IMA\n"
    "a machine, not an emulator of one\n"
    "\n"
    "no JIT, no entitlements, just a CPU.\n"
    "type something and it shouts back.\n"
    "\n"
)


def build_program() -> tuple[bytes, int]:
    """Boot banner, then an echo loop that uppercases what you type."""
    asm = Assembler()
    asm.label("_start")

    # Print the banner, byte by byte, until the NUL terminator.
    asm.la("s0", "banner")
    asm.li("s1", UART_BASE)
    asm.label("print")
    asm.lbu("a0", "s0", 0)
    asm.beq("a0", "zero", "echo")
    asm.sb("a0", "s1", UART_THR)
    asm.addi("s0", "s0", 1)
    asm.j("print")

    # Poll the UART, uppercase ASCII lower case, echo it back.
    asm.label("echo")
    asm.label("poll")
    asm.lbu("a0", "s1", UART_LSR)
    asm.andi("a0", "a0", LSR_DATA_READY)
    asm.beq("a0", "zero", "poll")
    asm.lbu("a1", "s1", UART_RBR)
    asm.addi("a2", "zero", ord("a"))
    asm.blt("a1", "a2", "emit")
    asm.addi("a2", "zero", ord("z"))
    asm.blt("a2", "a1", "emit")
    asm.addi("a1", "a1", -32)
    asm.label("emit")
    asm.sb("a1", "s1", UART_THR)
    asm.j("poll")

    asm.label("banner")
    asm.bytes(BANNER.encode("latin-1") + b"\x00")

    return asm.assemble(), RAM_BASE + asm.labels["_start"]


# --------------------------------------------------------------------------
# Reference machine (mirrors RV32CPU.swift)
# --------------------------------------------------------------------------

class UART:
    def __init__(self, rx: bytes = b"") -> None:
        self.rx = bytearray(rx)
        self.tx = bytearray()

    def read(self, offset: int) -> int:
        if offset == UART_LSR:
            return LSR_DATA_READY if self.rx else 0
        if offset == UART_RBR:
            return self.rx.pop(0) if self.rx else 0
        return 0

    def write(self, offset: int, value: int) -> None:
        if offset == UART_THR:
            self.tx.append(value & 0xFF)


class Machine:
    def __init__(self, program: bytes, ram_size: int = 1 << 20, rx: bytes = b"") -> None:
        self.ram = bytearray(ram_size)
        self.ram[: len(program)] = program
        self.x = [0] * 32
        self.pc = RAM_BASE
        self.uart = UART(rx)
        self.cycles = 0

    # -- memory ---------------------------------------------------------------
    def _region(self, address: int) -> tuple[str, int]:
        if RAM_BASE <= address < RAM_BASE + len(self.ram):
            return "ram", address - RAM_BASE
        if UART_BASE <= address < UART_BASE + 0x100:
            return "uart", address - UART_BASE
        raise SystemExit(f"bus fault at 0x{address:08x} (pc=0x{self.pc:08x})")

    def load(self, address: int, size: int, signed: bool) -> int:
        kind, offset = self._region(address)
        if kind == "uart":
            return self.uart.read(offset)
        raw = int.from_bytes(self.ram[offset:offset + size], "little")
        if signed and raw & (1 << (size * 8 - 1)):
            raw -= 1 << (size * 8)
        return raw

    def store(self, address: int, size: int, value: int) -> None:
        kind, offset = self._region(address)
        if kind == "uart":
            self.uart.write(offset, value)
            return
        self.ram[offset:offset + size] = (value & ((1 << (size * 8)) - 1)).to_bytes(size, "little")

    # -- helpers --------------------------------------------------------------
    @staticmethod
    def _sx(value: int, bits: int) -> int:
        sign = 1 << (bits - 1)
        return (value & (sign - 1)) - (value & sign)

    def _write(self, rd: int, value: int) -> None:
        if rd:
            self.x[rd] = value & 0xFFFFFFFF

    # -- execution ------------------------------------------------------------
    def step(self) -> None:
        instr = self.load(self.pc, 4, False)
        pc = self.pc
        next_pc = (pc + 4) & 0xFFFFFFFF
        opcode = instr & 0x7F
        rd = (instr >> 7) & 0x1F
        funct3 = (instr >> 12) & 0x7
        rs1 = (instr >> 15) & 0x1F
        rs2 = (instr >> 20) & 0x1F
        funct7 = (instr >> 25) & 0x7F
        a = self.x[rs1]
        b = self.x[rs2]
        imm_i = self._sx(instr >> 20, 12)
        imm_s = self._sx(((instr >> 25) << 5) | ((instr >> 7) & 0x1F), 12)
        imm_b = self._sx(
            (((instr >> 31) & 1) << 12)
            | (((instr >> 7) & 1) << 11)
            | (((instr >> 25) & 0x3F) << 5)
            | (((instr >> 8) & 0xF) << 1),
            13,
        )
        imm_u = instr & 0xFFFFF000
        imm_j = self._sx(
            (((instr >> 31) & 1) << 20)
            | (((instr >> 12) & 0xFF) << 12)
            | (((instr >> 20) & 1) << 11)
            | (((instr >> 21) & 0x3FF) << 1),
            21,
        )

        if opcode == 0x37:  # LUI
            self._write(rd, imm_u)
        elif opcode == 0x17:  # AUIPC
            self._write(rd, (pc + imm_u) & 0xFFFFFFFF)
        elif opcode == 0x6F:  # JAL
            self._write(rd, next_pc)
            next_pc = (pc + imm_j) & 0xFFFFFFFF
        elif opcode == 0x67:  # JALR
            target = (a + imm_i) & 0xFFFFFFFE
            self._write(rd, next_pc)
            next_pc = target
        elif opcode == 0x63:  # BRANCH
            taken = {
                0: a == b,
                1: a != b,
                4: self._sx(a, 32) < self._sx(b, 32),
                5: self._sx(a, 32) >= self._sx(b, 32),
                6: a < b,
                7: a >= b,
            }[funct3]
            if taken:
                next_pc = (pc + imm_b) & 0xFFFFFFFF
        elif opcode == 0x03:  # LOAD
            address = (a + imm_i) & 0xFFFFFFFF
            if funct3 == 0:
                self._write(rd, self.load(address, 1, True))
            elif funct3 == 1:
                self._write(rd, self.load(address, 2, True))
            elif funct3 == 2:
                self._write(rd, self.load(address, 4, True))
            elif funct3 == 4:
                self._write(rd, self.load(address, 1, False))
            elif funct3 == 5:
                self._write(rd, self.load(address, 2, False))
            else:
                raise SystemExit(f"illegal load funct3={funct3}")
        elif opcode == 0x23:  # STORE
            address = (a + imm_s) & 0xFFFFFFFF
            if funct3 == 0:
                self.store(address, 1, b)
            elif funct3 == 1:
                self.store(address, 2, b)
            elif funct3 == 2:
                self.store(address, 4, b)
            else:
                raise SystemExit(f"illegal store funct3={funct3}")
        elif opcode == 0x13:  # ALU immediate
            if funct3 == 0:
                self._write(rd, a + imm_i)
            elif funct3 == 2:
                self._write(rd, 1 if self._sx(a, 32) < imm_i else 0)
            elif funct3 == 3:
                self._write(rd, 1 if a < (imm_i & 0xFFFFFFFF) else 0)
            elif funct3 == 4:
                self._write(rd, a ^ (imm_i & 0xFFFFFFFF))
            elif funct3 == 6:
                self._write(rd, a | (imm_i & 0xFFFFFFFF))
            elif funct3 == 7:
                self._write(rd, a & (imm_i & 0xFFFFFFFF))
            elif funct3 == 1:
                self._write(rd, a << ((instr >> 20) & 0x1F))
            elif funct3 == 5:
                shamt = (instr >> 20) & 0x1F
                if funct7 & 0x20:
                    self._write(rd, self._sx(a, 32) >> shamt)
                else:
                    self._write(rd, a >> shamt)
            else:
                raise SystemExit(f"illegal alu funct3={funct3}")
        elif opcode == 0x33:  # ALU register
            if funct7 & 0x20:
                if funct3 == 0:
                    self._write(rd, a - b)
                elif funct3 == 5:
                    self._write(rd, self._sx(a, 32) >> (b & 0x1F))
                else:
                    raise SystemExit("illegal extended alu")
            else:
                if funct3 == 0:
                    self._write(rd, a + b)
                elif funct3 == 1:
                    self._write(rd, a << (b & 0x1F))
                elif funct3 == 2:
                    self._write(rd, 1 if self._sx(a, 32) < self._sx(b, 32) else 0)
                elif funct3 == 3:
                    self._write(rd, 1 if a < b else 0)
                elif funct3 == 4:
                    self._write(rd, a ^ b)
                elif funct3 == 5:
                    self._write(rd, a >> (b & 0x1F))
                elif funct3 == 6:
                    self._write(rd, a | b)
                elif funct3 == 7:
                    self._write(rd, a & b)
                else:
                    raise SystemExit("illegal alu")
        elif opcode == 0x0F:  # FENCE
            pass
        elif opcode == 0x73:  # SYSTEM
            raise SystemExit(f"ecall/ebreak at 0x{pc:08x}")
        else:
            raise SystemExit(f"illegal instruction 0x{instr:08x} at 0x{pc:08x}")

        self.pc = next_pc
        self.cycles += 1

    def run(self, budget: int = 2_000_000) -> None:
        while self.cycles < budget:
            self.step()


# --------------------------------------------------------------------------
# Emit the Swift resource
# --------------------------------------------------------------------------

SWIFT_TEMPLATE = '''// Generated by Tools/assemble_firmware.py - do not edit by hand.
//
// RV32I image for the built-in machine: a boot banner followed by an echo
// loop that uppercases lower-case ASCII typed on the console.

import Foundation

enum FirmwareImage {{
    /// Machine code, loaded at `entryPoint`.
    static let programHex = "{hex}"

    static let entryPoint: UInt32 = 0x{entry:08X}

    static let program: [UInt8] = {{
        let bytes = [UInt8](hex: programHex)
        precondition(!bytes.isEmpty, "firmware image is empty")
        return bytes
    }}()
}}

private extension UInt8 {{
    init(hex: UInt8) {{
        switch hex {{
        case 48...57: self = hex - 48          // 0-9
        case 97...102: self = hex - 97 + 10    // a-f
        default: fatalError("invalid hex digit")
        }}
    }}
}}

private extension Array where Element == UInt8 {{
    init(hex: String) {{
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var high: UInt8?
        for scalar in hex.utf8 {{
            let nibble = UInt8(hex: scalar)
            if let pending = high {{
                bytes.append((pending << 4) | nibble)
                high = nil
            }} else {{
                high = nibble
            }}
        }}
        self = bytes
    }}
}}
'''


def main() -> int:
    program, entry = build_program()
    machine = Machine(program, rx=b"hello world\n")
    machine.run()

    output = machine.uart.tx.decode("latin-1")
    print("--- console ---")
    print(output, end="")
    print("--- end ---")
    print(f"cycles: {machine.cycles}  bytes: {len(program)}")

    expected = BANNER.encode("latin-1") + b"HELLO WORLD\n"
    if bytes(machine.uart.tx) != expected:
        print("FIRMWARE MISMATCH", file=sys.stderr)
        print(f"expected: {expected!r}", file=sys.stderr)
        print(f"actual:   {bytes(machine.uart.tx)!r}", file=sys.stderr)
        return 1

    if "--check" in sys.argv:
        print("firmware OK")
        return 0

    target = Path(__file__).resolve().parent.parent / "iVM" / "Engine" / "Core" / "FirmwareImage.swift"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(
        SWIFT_TEMPLATE.format(hex=program.hex(), entry=entry),
        encoding="utf-8",
    )
    print(f"wrote {target.relative_to(target.parent.parent.parent.parent)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
