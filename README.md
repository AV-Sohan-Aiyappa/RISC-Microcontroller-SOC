# Minimal 8-bit RISC System-on-Chip (SoC)

A custom-designed 8-bit RISC System-on-Chip built completely from scratch in Verilog-2001, including architecture definition, RTL implementation, simulation, formal verification, physical implementation, and a custom Python assembler.

The design targets the open-source SkyWater SKY130 130nm process using the LibreLane/OpenROAD RTL-to-GDS flow.

---

## Project Overview

This project implements a minimal Harvard-architecture RISC microcontroller with:

- Custom 16-instruction ISA
- 8-bit datapath
- 12-bit program counter
- Multi-cycle hardwired FSM control unit
- Memory-mapped peripherals
- Interrupt support
- Formal verification
- Full RTL-to-GDS physical implementation

Unlike educational CPUs built from existing architectures, this processor, ISA, assembler, and verification environment were designed entirely from scratch.

---

## Features

### CPU Core

- 8-bit datapath
- 16-bit fixed-width instructions
- Harvard architecture
- 8 general-purpose registers
- 12-bit PC (4K instruction memory space)
- Multi-cycle execution FSM
- Stack support
- Conditional branches
- Subroutine call/return
- Interrupt handling

### ISA

The processor implements 16 instructions:

| Category | Instructions |
|---|---|
| Arithmetic | ADD, SUB |
| Logic | AND, OR, XOR, NOT |
| Shift | LSL, LSR |
| Data Movement | MOV, LDI |
| Memory | LD, ST |
| Control Flow | BR, JMP, CALL, RET, RETI |

---

## Peripherals

### GPIO
- 8-bit memory-mapped GPIO
- Separate input/output/direction control
- Synthesis-safe implementation

### UART
- Full duplex UART
- Configurable baud divisor
- Memory-mapped TX/RX registers

### Timer
- Programmable timer peripheral
- Interrupt generation on overflow

---

## Interrupt System

Supports:
- External interrupt
- Timer interrupt

Features:
- Automatic context save/restore
- Interrupt masking
- RETI instruction
- Fixed interrupt vectors

---

## Verification

### Functional Verification
- Directed Verilog testbench
- 40/40 directed tests passing
- Coverage includes:
  - ALU operations
  - Memory access
  - Branching
  - Stack operations
  - Interrupt handling
  - CALL/RET flow

### Formal Verification
Using:
- SymbiYosys
- Yosys
- Z3 SMT solver

Verified:
- 28 formal safety/protocol properties
- FSM correctness
- PC control correctness
- Stack safety assumptions
- Mutual exclusion of control signals

---

## Physical Implementation

RTL-to-GDS implemented using:

- LibreLane
- OpenROAD
- Magic
- Netgen
- KLayout

Target PDK:
- SkyWater SKY130 Open PDK

Final results:
- Clean GDSII generated
- Zero DRC violations
- Zero LVS errors
- No timing violations across tested corners

---

## Repository Structure

```text
.
├── Assembler/              # Python two-pass assembler
├── verification/           # Testbenches and formal verification
├── runs/                   # LibreLane/OpenROAD physical implementation runs
├── config.json             # LibreLane configuration
├── program.hex             # Program memory initialization
├── soc_top_synth.v         # Synthesizable top-level RTL
```

---

## Toolchain

| Tool | Purpose |
|---|---|
| Verilog-2001 | RTL design |
| Vivado xsim | Functional simulation |
| Yosys | Synthesis |
| SymbiYosys | Formal verification |
| Z3 | SMT solver |
| LibreLane | RTL-to-GDS flow |
| OpenROAD | PnR + STA |
| Magic | DRC + extraction |
| Netgen | LVS |
| KLayout | GDS viewing |
| Python 3 | Assembler |

---

## Architecture Summary

| Parameter | Value |
|---|---|
| Architecture | Harvard |
| Datapath Width | 8-bit |
| Instruction Width | 16-bit |
| Program Memory | 4096 × 16-bit |
| Data Memory | 192-byte SRAM |
| Registers | 8 |
| Interrupt Sources | 2 |
| ISA Instructions | 16 |
| Stack | SRAM-based downward-growing |
| Process Node | SKY130 (130nm) |

---

## Running Simulation

Example Vivado/xsim workflow:

```bash
xvlog *.v
xelab soc_tb
xsim soc_tb
```

---

## Running Formal Verification

Example:

```bash
sby formal.sby
```

---

## Running LibreLane Flow

Example:

```bash
librelane flow config.json
```

Outputs will appear in:

```text
runs/RUN_*/
```

---

## Assembler

A custom Python two-pass assembler is included.

Features:
- Labels
- Constants
- Pseudo-instructions
- Hex generation for program memory

Example usage:

```bash
python3 assembler.py program.asm
```

---

## Future Improvements

Potential extensions:
- Pipelining
- SRAM macros
- Additional instructions
- SPI/I2C peripherals
- Hardware multiplier
- Tiny Tapeout / efabless fabrication
- C compiler backend
- RISC-V compatibility layer

---

## Author

A V Sohan Aiyappa  
Department of Electronics and Communication Engineering  
University Visvesvaraya College of Engineering (UVCE)

---

## License

This project is open-source and intended for educational and research purposes.
