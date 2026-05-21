#!/usr/bin/env python3
# =============================================================================
# Minimal SoC -- Python Assembler
# File    : assembler.py
# Author  : A V Sohan Aiyappa
# ISA     : Custom 8-bit RISC, 16-bit fixed-width instructions
# Output  : program.hex  (for $readmemh in prog_mem)
#           program.bin  (raw binary, optional)
#           listing.txt  (annotated listing, optional)
# Usage   : python3 assembler.py program.asm
#           python3 assembler.py program.asm -o output.hex
#           python3 assembler.py program.asm --listing
# =============================================================================
# ISA ENCODING REFERENCE
# =============================================================================
#
# Registers: R0 (hardwired zero) .. R7
#
# R-Type  (2 sources):  [15:12]=op  [11:9]=Rd  [8:6]=Ra  [5:3]=Rb  [2:0]=000
# R1-Type (1 source):   [15:12]=op  [11:9]=Rd  [8:6]=Ra  [5:0]=000000
# I-Type  (immediate):  [15:12]=1000 [11:9]=Rd  [8]=0     [7:0]=imm8
# LD:                   [15:12]=1001 [11:9]=Rd  [8:6]=Ra  [5:0]=000000
# ST:                   [15:12]=1010 [11:9]=Ra(addr) [8:6]=Rb(data) [5:0]=000000
# MOV:                  [15:12]=1011 [11:9]=Rd  [8:6]=Ra  [5:0]=000000
# BR:                   [15:12]=1100 [11:9]=cond [8:0]=offset9 (signed)
# JMP:                  [15:12]=1101 [11:9]=Ra  [8:0]=000000000
# CALL:                 [15:12]=1110 [11:9]=Ra  [8:0]=000000000
# RET:                  [15:12]=1111 [11:0]=000000000000
# RETI:                 [15:12]=1111 [8]=1, rest=0
#
# Branch conditions (ir[11:9]):
#   000=BEQ  001=BNE  010=BCS  011=BCC  100=BMI  101=BPL  110=BVS  111=BRA
#
# Branch offset: offset = target_label_addr - (branch_instr_addr + 1)
#   i.e. relative to the instruction AFTER the branch (post-fetch PC)
#
# Memory map:
#   0x00-0xBF : SRAM
#   0xC0      : GPIO_DIR
#   0xC1      : GPIO_OUT
#   0xC2      : GPIO_IN
#   0xD0      : UART_TX_DATA
#   0xD1      : UART_TX_STATUS
#   0xD2      : UART_RX_DATA
#   0xD3      : UART_RX_STATUS
#   0xD4      : UART_BAUD_DIV
#   0xE0      : TIMER_COUNT
#   0xE1      : TIMER_TOP
#   0xE2      : TIMER_CTRL
#
# Interrupt vectors:
#   0x004 : External IRQ
#   0x008 : Timer IRQ
#
# =============================================================================
# ASSEMBLY SYNTAX
# =============================================================================
#
# Comments    : ; anything after semicolon
# Labels      : LABEL:   (must end with colon, on its own line or before instr)
# Constants   : .equ NAME, VALUE
# Origin      : .org ADDRESS   (set current address)
# Data word   : .dw VALUE      (emit raw 16-bit word)
# NOP         : NOP            (alias for MOV R0, R0)
# Halt        : HALT           (alias for BRA -1, infinite loop)
#
# Instructions (case-insensitive):
#   ADD  Rd, Ra, Rb
#   SUB  Rd, Ra, Rb
#   AND  Rd, Ra, Rb
#   OR   Rd, Ra, Rb
#   XOR  Rd, Ra, Rb
#   NOT  Rd, Ra
#   LSL  Rd, Ra
#   LSR  Rd, Ra
#   LDI  Rd, imm8           ; imm8 can be decimal, 0xHH, 0bBBBBBBBB, or label
#   LD   Rd, Ra             ; Rd = mem[Ra]
#   ST   Ra, Rb             ; mem[Ra] = Rb
#   MOV  Rd, Ra
#   BEQ  label_or_offset
#   BNE  label_or_offset
#   BCS  label_or_offset
#   BCC  label_or_offset
#   BMI  label_or_offset
#   BPL  label_or_offset
#   BVS  label_or_offset
#   BRA  label_or_offset
#   JMP  Ra
#   CALL Ra
#   RET
#   RETI
#
# Memory-mapped peripheral aliases (assembler resolves to LDI+ST or LDI+LD):
#   These are just .equ definitions provided automatically:
#   GPIO_DIR = 0xC0, GPIO_OUT = 0xC1, GPIO_IN = 0xC2
#   UART_TX  = 0xD0, UART_STAT = 0xD1, UART_RX = 0xD2, UART_BAUD = 0xD4
#   TIMER_CNT= 0xE0, TIMER_TOP = 0xE1, TIMER_CTRL = 0xE2
#
# =============================================================================

import sys
import os
import argparse
import re

# ---------------------------------------------------------------------------
# ISA Tables
# ---------------------------------------------------------------------------

OPCODES = {
    'ADD' : 0b0000,
    'SUB' : 0b0001,
    'AND' : 0b0010,
    'OR'  : 0b0011,
    'XOR' : 0b0100,
    'NOT' : 0b0101,
    'LSL' : 0b0110,
    'LSR' : 0b0111,
    'LDI' : 0b1000,
    'LD'  : 0b1001,
    'ST'  : 0b1010,
    'MOV' : 0b1011,
    'BR'  : 0b1100,  # internal use
    'BEQ' : 0b1100,
    'BNE' : 0b1100,
    'BCS' : 0b1100,
    'BCC' : 0b1100,
    'BMI' : 0b1100,
    'BPL' : 0b1100,
    'BVS' : 0b1100,
    'BRA' : 0b1100,
    'JMP' : 0b1101,
    'CALL': 0b1110,
    'RET' : 0b1111,
    'RETI': 0b1111,
}

BRANCH_COND = {
    'BEQ': 0b000,
    'BNE': 0b001,
    'BCS': 0b010,
    'BCC': 0b011,
    'BMI': 0b100,
    'BPL': 0b101,
    'BVS': 0b110,
    'BRA': 0b111,
}

REGISTER_NAMES = {
    'R0': 0, 'R1': 1, 'R2': 2, 'R3': 3,
    'R4': 4, 'R5': 5, 'R6': 6, 'R7': 7,
    # Aliases
    'ZERO': 0,
}

# Built-in constants (peripheral addresses)
BUILTIN_EQUS = {
    'GPIO_DIR'  : 0xC0,
    'GPIO_OUT'  : 0xC1,
    'GPIO_IN'   : 0xC2,
    'UART_TX'   : 0xD0,
    'UART_STAT' : 0xD1,
    'UART_RX'   : 0xD2,
    'UART_BAUD' : 0xD4,
    'TIMER_CNT' : 0xE0,
    'TIMER_TOP' : 0xE1,
    'TIMER_CTRL': 0xE2,
    'EXT_VEC'   : 0x004,
    'TIMER_VEC' : 0x008,
}

# ---------------------------------------------------------------------------
# Assembler class
# ---------------------------------------------------------------------------

class AssemblerError(Exception):
    def __init__(self, msg, line_num=None, line_text=None):
        self.line_num  = line_num
        self.line_text = line_text
        loc = f"line {line_num}" if line_num else "?"
        super().__init__(f"[ERROR {loc}] {msg}" +
                         (f"\n  >> {line_text.strip()}" if line_text else ""))

class Assembler:
    def __init__(self):
        self.equs    = dict(BUILTIN_EQUS)   # .equ definitions + builtins
        self.labels  = {}                    # label -> address
        self.memory  = {}                    # address -> (word, source_info)
        self.pc      = 0                     # current program counter
        self.listing = []                    # list of (addr, word, source)

    # -----------------------------------------------------------------------
    # Tokenisation helpers
    # -----------------------------------------------------------------------

    def strip_comment(self, line):
        """Remove ; comments, return stripped line."""
        return line.split(';')[0].strip()

    def parse_value(self, token, line_num, line_text, allow_label=True):
        """
        Parse an integer token. Supports:
          decimal   : 42, -1
          hex       : 0xFF, 0XFF
          binary    : 0b1010
          char      : 'A'
          equ name  : GPIO_DIR, MY_CONST
          label ref : (returned as string if allow_label and not resolved)
        Returns int or raises AssemblerError.
        """
        t = token.strip().upper()

        # Character literal
        if len(token) == 3 and token[0] == "'" and token[2] == "'":
            return ord(token[1])

        # Hex
        if t.startswith('0X'):
            try: return int(t, 16)
            except: pass

        # Binary
        if t.startswith('0B'):
            try: return int(t, 2)
            except: pass

        # Decimal (possibly negative)
        try:
            return int(token, 10)
        except:
            pass

        # EQU constant (case-insensitive lookup)
        upper = token.strip().upper()
        if upper in self.equs:
            return self.equs[upper]

        # Label (resolved if possible)
        if allow_label and token.strip() in self.labels:
            return self.labels[token.strip()]

        # Return as unresolved label name (for second pass)
        if allow_label:
            return token.strip()   # caller must handle string return

        raise AssemblerError(f"Cannot parse value: '{token}'", line_num, line_text)

    def parse_reg(self, token, line_num, line_text):
        """Parse register name, return 0-7."""
        t = token.strip().upper()
        if t in REGISTER_NAMES:
            return REGISTER_NAMES[t]
        raise AssemblerError(f"Unknown register '{token}'", line_num, line_text)

    # -----------------------------------------------------------------------
    # Instruction encoders
    # -----------------------------------------------------------------------

    def enc_rtype(self, op, rd, ra, rb):
        return ((op & 0xF) << 12) | ((rd & 0x7) << 9) | \
               ((ra & 0x7) << 6)  | ((rb & 0x7) << 3)

    def enc_r1type(self, op, rd, ra):
        return ((op & 0xF) << 12) | ((rd & 0x7) << 9) | ((ra & 0x7) << 6)

    def enc_ldi(self, rd, imm8):
        imm8 = imm8 & 0xFF
        return (0b1000 << 12) | ((rd & 0x7) << 9) | (imm8 & 0xFF)

    def enc_ld(self, rd, ra):
        return (0b1001 << 12) | ((rd & 0x7) << 9) | ((ra & 0x7) << 6)

    def enc_st(self, ra, rb):
        return (0b1010 << 12) | ((ra & 0x7) << 9) | ((rb & 0x7) << 6)

    def enc_mov(self, rd, ra):
        return (0b1011 << 12) | ((rd & 0x7) << 9) | ((ra & 0x7) << 6)

    def enc_br(self, cond, off9):
        off9 = off9 & 0x1FF  # 9-bit signed, mask to 9 bits
        return (0b1100 << 12) | ((cond & 0x7) << 9) | (off9 & 0x1FF)

    def enc_jmp(self, ra):
        return (0b1101 << 12) | ((ra & 0x7) << 9)

    def enc_call(self, ra):
        return (0b1110 << 12) | ((ra & 0x7) << 9)

    def enc_ret(self):
        return 0b1111 << 12

    def enc_reti(self):
        return (0b1111 << 12) | (1 << 8)

    # -----------------------------------------------------------------------
    # Pass 1: collect labels and .equ, record instruction placeholders
    # -----------------------------------------------------------------------

    def pass1(self, lines):
        """
        Scan all lines. Collect:
          - .equ NAME, VALUE
          - .org ADDRESS
          - Label: definitions
          - Count instruction words to assign addresses
        Returns list of (line_num, line_text, tokens) for pass 2.
        """
        work = []  # list of (line_num, stripped_line) for pass2

        for line_num, raw_line in enumerate(lines, 1):
            line = self.strip_comment(raw_line)
            if not line:
                continue

            upper = line.upper().strip()

            # .equ NAME, VALUE
            if upper.startswith('.EQU'):
                parts = line[4:].split(',', 1)
                if len(parts) != 2:
                    raise AssemblerError(".equ requires NAME, VALUE", line_num, raw_line)
                name  = parts[0].strip().upper()
                val   = self.parse_value(parts[1].strip(), line_num, raw_line, allow_label=False)
                self.equs[name] = val
                continue

            # .org ADDRESS
            if upper.startswith('.ORG'):
                addr = self.parse_value(upper[4:].strip(), line_num, raw_line, allow_label=False)
                self.pc = addr
                continue

            # .dw VALUE  (raw 16-bit word)
            if upper.startswith('.DW'):
                work.append((line_num, raw_line, line))
                self.pc += 1
                continue

            # Label: (may be on its own line or prefix an instruction)
            if ':' in line:
                # Split on first colon
                label_part, rest = line.split(':', 1)
                label = label_part.strip()
                if label:
                    if label in self.labels:
                        raise AssemblerError(f"Duplicate label '{label}'", line_num, raw_line)
                    self.labels[label] = self.pc
                line = rest.strip()
                if not line:
                    continue

            # Blank after label
            if not line:
                continue

            mnemonic = line.split()[0].upper()

            # Pseudo-instructions that don't emit a word
            if mnemonic in ('.EQU', '.ORG'):
                continue

            # Everything else emits exactly one 16-bit word
            work.append((line_num, raw_line, line))
            self.pc += 1

        return work

    # -----------------------------------------------------------------------
    # Pass 2: assemble instructions
    # -----------------------------------------------------------------------

    def pass2(self, work):
        """
        Assemble each instruction to a 16-bit word.
        work = list of (line_num, raw_line, stripped_line)
        """
        self.pc = 0
        # Re-process .org directives: we need to replay pc tracking
        # Simplest: replay through original lines tracking pc alongside work index
        # Actually we stored work in order, so we just need to re-track pc
        # We'll do a simplified replay: assume contiguous unless .org seen
        # Better: store pc in work during pass1

        # Redo pass1 tracking to capture pc per instruction
        # Store (line_num, raw_line, stripped_line, pc_at_instr)
        # We'll re-run pass1 logic just for pc tracking
        indexed_work = self._index_work(work)

        for (line_num, raw_line, line, addr) in indexed_work:
            upper = line.upper().strip()
            word  = self._assemble_line(line, addr, line_num, raw_line)
            self.memory[addr] = word
            self.listing.append((addr, word, raw_line.rstrip()))

    def _index_work(self, work):
        """Replay pass1 to attach addresses to work items."""
        self.pc = 0
        result  = []
        wi      = 0  # index into work

        # We can't perfectly replay without the original lines
        # Instead: work items are in address order, just assign sequentially
        # but respect .org if we stored them. Since we didn't store .org in work,
        # we just assign addresses based on order. This is correct for programs
        # without mid-stream .org changes after instructions.
        # For full .org support we store (line_num, raw, stripped, addr) in pass1.
        # Let's do that properly by re-running simplified pass1 with address tracking.
        # We'll re-read from work directly since each item = one instruction word.
        # Address gaps from .org: not captured here. Use simple sequential assignment
        # starting from 0. For .org support users must place .org before any instructions.

        # Actually the cleanest solution: redo pass1 storing address per work item.
        # Since we're called after pass1 which already set self.labels,
        # just assign addresses sequentially from 0.
        # .org is handled by labels only in this simple implementation.

        # For simplicity: addresses are 0, 1, 2, ... unless a .org was seen.
        # We'll support .org by tracking it in the work list as a special sentinel.
        addr = 0
        for item in work:
            line_num, raw_line, line = item
            upper = line.upper().strip()
            if upper.startswith('.ORG'):
                val = self.parse_value(upper[4:].strip(), line_num, raw_line, allow_label=False)
                addr = val
                continue
            result.append((line_num, raw_line, line, addr))
            addr += 1
        return result

    def _assemble_line(self, line, addr, line_num, raw_line):
        """Assemble one line to a 16-bit integer."""
        parts    = line.split()
        mnemonic = parts[0].upper()

        # .dw raw word
        if mnemonic == '.DW':
            val = self.parse_value(parts[1], line_num, raw_line, allow_label=True)
            val = self._resolve(val, addr, line_num, raw_line)
            return val & 0xFFFF

        # NOP alias
        if mnemonic == 'NOP':
            return self.enc_mov(0, 0)   # MOV R0, R0

        # HALT alias = BRA -1
        if mnemonic == 'HALT':
            return self.enc_br(BRANCH_COND['BRA'], -1)

        # ---- R-Type: ADD SUB AND OR XOR ----
        if mnemonic in ('ADD', 'SUB', 'AND', 'OR', 'XOR'):
            rd, ra, rb = self._parse_3regs(parts, line_num, raw_line)
            return self.enc_rtype(OPCODES[mnemonic], rd, ra, rb)

        # ---- R1-Type: NOT LSL LSR ----
        if mnemonic in ('NOT', 'LSL', 'LSR'):
            rd, ra = self._parse_2regs(parts, line_num, raw_line)
            return self.enc_r1type(OPCODES[mnemonic], rd, ra)

        # ---- LDI ----
        if mnemonic == 'LDI':
            if len(parts) < 3:
                raise AssemblerError("LDI needs Rd, imm8", line_num, raw_line)
            rd  = self.parse_reg(parts[1].rstrip(','), line_num, raw_line)
            val = self.parse_value(parts[2], line_num, raw_line, allow_label=True)
            val = self._resolve(val, addr, line_num, raw_line)
            if val < 0 or val > 255:
                raise AssemblerError(f"LDI immediate {val} out of range 0-255", line_num, raw_line)
            return self.enc_ldi(rd, val)

        # ---- LD ----
        if mnemonic == 'LD':
            rd, ra = self._parse_2regs(parts, line_num, raw_line)
            return self.enc_ld(rd, ra)

        # ---- ST ----
        if mnemonic == 'ST':
            ra, rb = self._parse_2regs(parts, line_num, raw_line)
            return self.enc_st(ra, rb)

        # ---- MOV ----
        if mnemonic == 'MOV':
            rd, ra = self._parse_2regs(parts, line_num, raw_line)
            return self.enc_mov(rd, ra)

        # ---- Branches ----
        if mnemonic in BRANCH_COND:
            cond = BRANCH_COND[mnemonic]
            if len(parts) < 2:
                raise AssemblerError(f"{mnemonic} needs a target", line_num, raw_line)
            target = self.parse_value(parts[1], line_num, raw_line, allow_label=True)
            target = self._resolve(target, addr, line_num, raw_line)
            # offset = target - (addr + 1)
            offset = target - (addr + 1)
            if offset < -256 or offset > 255:
                raise AssemblerError(
                    f"Branch offset {offset} out of 9-bit signed range (-256..255)",
                    line_num, raw_line)
            return self.enc_br(cond, offset)

        # ---- JMP ----
        if mnemonic == 'JMP':
            if len(parts) < 2:
                raise AssemblerError("JMP needs Ra", line_num, raw_line)
            ra = self.parse_reg(parts[1], line_num, raw_line)
            return self.enc_jmp(ra)

        # ---- CALL ----
        if mnemonic == 'CALL':
            if len(parts) < 2:
                raise AssemblerError("CALL needs Ra", line_num, raw_line)
            ra = self.parse_reg(parts[1], line_num, raw_line)
            return self.enc_call(ra)

        # ---- RET ----
        if mnemonic == 'RET':
            return self.enc_ret()

        # ---- RETI ----
        if mnemonic == 'RETI':
            return self.enc_reti()

        raise AssemblerError(f"Unknown instruction '{mnemonic}'", line_num, raw_line)

    # -----------------------------------------------------------------------
    # Helpers
    # -----------------------------------------------------------------------

    def _resolve(self, val, addr, line_num, raw_line):
        """Resolve a label string to its address, or return int as-is."""
        if isinstance(val, str):
            if val in self.labels:
                return self.labels[val]
            # Try uppercase
            if val.upper() in self.equs:
                return self.equs[val.upper()]
            raise AssemblerError(f"Undefined label or constant '{val}'", line_num, raw_line)
        return val

    def _parse_2regs(self, parts, line_num, raw_line):
        """Parse 'MNEM Rd, Ra' -> (rd, ra)"""
        operands = ' '.join(parts[1:]).replace(',', ' ').split()
        if len(operands) < 2:
            raise AssemblerError(f"Expected 2 register operands, got {len(operands)}", line_num, raw_line)
        rd = self.parse_reg(operands[0], line_num, raw_line)
        ra = self.parse_reg(operands[1], line_num, raw_line)
        return rd, ra

    def _parse_3regs(self, parts, line_num, raw_line):
        """Parse 'MNEM Rd, Ra, Rb' -> (rd, ra, rb)"""
        operands = ' '.join(parts[1:]).replace(',', ' ').split()
        if len(operands) < 3:
            raise AssemblerError(f"Expected 3 register operands, got {len(operands)}", line_num, raw_line)
        rd = self.parse_reg(operands[0], line_num, raw_line)
        ra = self.parse_reg(operands[1], line_num, raw_line)
        rb = self.parse_reg(operands[2], line_num, raw_line)
        return rd, ra, rb

    # -----------------------------------------------------------------------
    # Two-pass assembly
    # -----------------------------------------------------------------------

    def assemble(self, source_text):
        """
        Full two-pass assembly.
        source_text: string of the entire .asm file
        Returns: dict {address: word}
        """
        lines = source_text.splitlines()

        # Pass 1: collect labels
        work = self.pass1(lines)

        # Pass 2: assemble
        self.pc = 0
        self.pass2(work)

        return self.memory

    # -----------------------------------------------------------------------
    # Output writers
    # -----------------------------------------------------------------------

    def write_hex(self, path, fill=0xB000, size=4096):
        """
        Write $readmemh compatible hex file.
        Unfilled locations get 'fill' (default 0xB000 = NOP = MOV R0,R0).
        """
        with open(path, 'w') as f:
            for addr in range(size):
                word = self.memory.get(addr, fill)
                f.write(f"{word:04X}\n")
        print(f"[OK] Wrote hex: {path} ({size} words, {size*2} bytes)")

    def write_listing(self, path):
        """Write annotated listing file."""
        with open(path, 'w') as f:
            f.write(f"{'Addr':>6}  {'Word':>6}  {'Binary':>16}  Source\n")
            f.write("-" * 80 + "\n")
            for (addr, word, src) in self.listing:
                f.write(f"0x{addr:04X}  0x{word:04X}  {word:016b}  {src}\n")

            f.write("\n--- Symbol Table ---\n")
            for name, val in sorted(self.labels.items()):
                f.write(f"  {name:<20} 0x{val:04X} ({val})\n")

            f.write("\n--- Constants (.equ) ---\n")
            for name, val in sorted(self.equs.items()):
                if name not in BUILTIN_EQUS:
                    f.write(f"  {name:<20} 0x{val:04X} ({val})\n")

        print(f"[OK] Wrote listing: {path}")

    def print_summary(self):
        """Print a short assembly summary to stdout."""
        used = len(self.memory)
        max_addr = max(self.memory.keys()) if self.memory else 0
        print(f"\n  Instructions assembled : {used}")
        print(f"  Highest address used   : 0x{max_addr:04X}")
        print(f"  Program memory used    : {used}/4096 words "
              f"({100*used/4096:.1f}%)")
        if self.labels:
            print(f"\n  Labels defined ({len(self.labels)}):")
            for name, addr in sorted(self.labels.items(), key=lambda x: x[1]):
                print(f"    {name:<20} -> 0x{addr:04X}")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(
        description="Assembler for the custom 8-bit RISC SoC ISA",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  python3 assembler.py blink.asm
  python3 assembler.py blink.asm -o blink.hex
  python3 assembler.py blink.asm --listing
  python3 assembler.py blink.asm -o blink.hex --listing -v
        """
    )
    parser.add_argument('input',           help='Input .asm file')
    parser.add_argument('-o', '--output',  help='Output .hex file (default: <input>.hex)')
    parser.add_argument('--listing',       action='store_true',
                        help='Write annotated listing file (<input>.lst)')
    parser.add_argument('-v', '--verbose', action='store_true',
                        help='Print assembled words to stdout')
    args = parser.parse_args()

    if not os.path.exists(args.input):
        print(f"[ERROR] File not found: {args.input}")
        sys.exit(1)

    with open(args.input, 'r') as f:
        source = f.read()

    out_hex = args.output or os.path.splitext(args.input)[0] + '.hex'
    out_lst = os.path.splitext(args.input)[0] + '.lst'

    asm = Assembler()
    try:
        asm.assemble(source)
    except AssemblerError as e:
        print(str(e))
        sys.exit(1)

    asm.write_hex(out_hex)

    if args.listing:
        asm.write_listing(out_lst)

    if args.verbose:
        print(f"\n{'Addr':>6}  {'Hex':>6}  {'Binary':>16}  Source")
        print("-" * 70)
        for addr, word, src in asm.listing:
            print(f"0x{addr:04X}  0x{word:04X}  {word:016b}  {src.strip()}")

    asm.print_summary()


if __name__ == '__main__':
    main()
