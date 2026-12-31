# Planck

**An RV32IM interpreter, assembler, and experimental timing model written in pure x86-64 assembly.**

Zero libc. Zero C. Linux syscalls, NASM, and host and guest counters you can inspect.

**Engineering essay:** [How a label became four bytes](https://aneeshkrishna.dev/writing/planck/)

The shipped executable assembles and executes RV32IM programs, either through the functional interpreter or through the experimental `--mode ooo` timing path. That path currently calls the architectural interpreter once per instruction and adds modeled latency; it is **not a cycle-accurate out-of-order simulator**. The 2-wide scheduler, rename/ROB machinery, and detailed cache/prediction topology describe the intended architecture, not demonstrated integrated behavior.

The timing path records cache and branch-related counters. It does not yet schedule independent instructions concurrently, retire a real ROB, execute speculative branch recovery, or recursively access the modeled L2 on L1 misses. Do not interpret its IPC as superscalar throughput.

## Why this exists

A no-libc assembly implementation makes the ISA decoder, assembler, executable representation and host ABI inspectable without a C runtime. The experimental microarchitecture is a separate engineering goal, evaluated against the functional core.

## What it does

| Surface | What you get |
|---|---|
| **ISA** | RV32IM + privileged subset (`mstatus`, `mtvec`, `mepc`, `mcause`, `mcycle`, `minstret`, …) |
| **Assembler** | Two-pass RV32 assembler with pseudos (`li`, `call`, `ret`, `beqz`, …), locals, `.word`/`.ascii` |
| **Disassembler** | Round-trip capable dump of guest memory |
| **Functional core** | Spec-faithful interpreter used as the golden model |
| **Timing model** | Serial architectural execution with additive latency; experimental ROB/rename/RS structures |
| **Memory model** | Cache/TLB structures and modeled hit/miss latencies; L1 miss timing is not an actual recursive L2 access |
| **Prediction** | Resolved conditional tournament direction, miss counters and additive miss latency; BTB/RAS and speculative recovery are not integrated |
| **Monitor** | `ecall` ABI for exit/write/sbrk/cycles so guest programs can talk to the host |
| **Verification** | Self-hosted test binary: ALU, mem, branches, M-ext, assembler, cache, predictor, program suite |
| **Telemetry** | Per-structure hit/miss/kill counters and an HDR-style latency histogram of host `rdtsc` around the run loop |

## Quick start

The binary is Linux **x86-64**. On Apple Silicon or any non-amd64 host, Docker is the supported path.

```bash
# build
docker build --platform linux/amd64 -t planck .

# functional run of an in-tree program
docker run --rm --platform linux/amd64 planck run /opt/planck/programs/fib.s

# experimental timing run with a stats dump
docker run --rm --platform linux/amd64 planck run --mode ooo --stats /opt/planck/programs/matmul.s

# in-tree verification
docker run --rm --platform linux/amd64 planck test

# host-side microbench of the interpreter and timing model
docker run --rm --platform linux/amd64 planck bench
```

Without Docker, on an amd64 Linux box with `nasm` and GNU `ld`:

```bash
make
./bin/planck test
./bin/planck run programs/fib.s
./bin/planck run --mode ooo --stats programs/matmul.s
./bin/planck asm programs/branchy.s -o /tmp/branchy.bin
./bin/planck run --raw /tmp/branchy.bin
```

On macOS (Apple Silicon or Intel) you can **assemble and link** an ELF64 binary with Homebrew `nasm` and `x86_64-elf-binutils`. You still need Linux to **run** it (Docker, a VM, or CI): the host ABI is Linux syscalls, not Mach.

```bash
brew install nasm x86_64-elf-binutils
make                 # uses x86_64-elf-ld automatically on Darwin
file bin/planck      # ELF 64-bit LSB executable, x86-64
```

## CLI

```
planck <command> [flags] [file]

commands
  run       assemble source and execute a guest, or load a raw RV32 image
  asm       assemble to a raw RV32 image and write it
  disasm    disassemble a guest image
  test      run the assembly test suite
  bench     interpreter vs experimental timing host-cycle comparison
  version   print build identity

run flags
  --mode functional|ooo     default functional
  --raw                     load raw RV32 bytes at the normal reset address
                            (e.g. from planck asm -o image.bin)
  --mem <bytes>             guest RAM, default 64 MiB
  --trace                   print retired PC + disassembly
  --stats                   print microarchitectural counters
  --max-inst <n>            retire cap (safety)
  --max-cycle <n>           cycle cap in ooo mode
  --entry <addr>            override entry (default 0x80000000)
  --dump-regs               architectural register file at halt
```

## Architecture at one glance

Guest physical memory is a single `mmap` region. Guest addresses are `0x80000000`-based (SiFive / Spike convention). The host never allocates on the run loop: the CPU struct, ROB, reservation stations, caches, and predictor tables are carved out of one arena at boot.

```mermaid
flowchart LR
  subgraph Host["Host x86-64 (no libc)"]
    CLI[CLI / loader]
    ASM[Two-pass assembler]
    FUN[Functional interpreter]
    OOO[Experimental serial timing model]
    SYS[syscall layer]
    CLI --> ASM --> FUN
    ASM --> OOO
    FUN --> SYS
    OOO --> SYS
  end

  subgraph Guest["Guest RV32IM"]
    I[I$]
    D[D$]
    GPR[x0..x31]
    CSR[CSRs]
    MON[ecall monitor]
  end

  FUN --> GPR
  OOO --> I
  OOO --> D
  OOO --> GPR
  FUN --> MON
```

Deeper diagrams and invariants live in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md). The ISA contract is [`docs/ISA.md`](docs/ISA.md). Bit packing is [`docs/ENCODING.md`](docs/ENCODING.md). The intended microarchitectural design is [`docs/MICROARCHITECTURE.md`](docs/MICROARCHITECTURE.md), and the memory-system design is [`docs/MEMORY.md`](docs/MEMORY.md); these describe targets beyond the integrated timing path. The assembler grammar is [`docs/ASSEMBLER.md`](docs/ASSEMBLER.md). Guest programs are [`docs/PROGRAMS.md`](docs/PROGRAMS.md).

## Module map

```
src/
  include/     ABI, structure offsets, ISA constants, macros
  host/        _start, syscalls, mmap arena, formatting, hashmap
  core/        decode, execute, CSRs, traps, functional run loop
  asm/         lexer, parse, encode, pseudos, relocs, symbols
  disasm/      printer
  cache/       L1I, L1D, L2, TLB
  predict/     bimodal, gshare, tournament, BTB, RAS
  ooo/         rename, ROB, RS, FUs, pipeline tick
  stats/       counters, host rdtsc histogram, report
  monitor/     ecall ABI, image loader
programs/      guest RISC-V: fib, fact, memcpy, isort, matmul, crc32, …
tests/         assembly unit + integration tests
```

The native engine and assembly test binary are NASM; ancillary verification scripts use other languages. The guest programs are RISC-V assembly assembled by Planck itself.

## Performance model (what `--stats` means)

The table below records design constants, not an integrated measurement of a 2-wide pipeline. The current timing path is serial, and several structures are experimental or exercised only separately:

| Resource | Default |
|---|---|
| Fetch / decode / issue / commit width | 2 |
| ROB | 64 |
| Physical registers | 96 |
| ALU RS / latency | 8 / 1c |
| Branch RS / latency | 4 / 1c |
| Mul RS / latency | 2 / 3c |
| Div RS / latency | 1 / 16c |
| Load / store RS | 8 / 8 |
| L1I | 16 KiB, 2-way, 64 B, 1c |
| L1D | 16 KiB, 4-way, 64 B, 3c hit, WB/WA |
| L2 | 256 KiB, 8-way, 12c, inclusive |
| DRAM | 100c |
| Gshare history | 12 bits, 4 K counters |
| BTB | 128 entries |
| RAS | 16 |

IPC is `minstret / mcycle` using the modeled counters, not host throughput; the serial timing path does not demonstrate IPC above one. Host `rdtsc` is reported separately so you can see how expensive the *model* is, which is a different (and also interesting) number.

## Design constraints I actually kept

1. **No libc.** `write`, `read`, `openat`, `close`, `mmap`, `munmap`, `clock_gettime`, `exit`. That is the host ABI.
2. **No allocation after `cpu_init`.** If a structure is on the run path, it was carved from the arena.
3. **Integer guest.** RV32IM only. No IEEE-754 in the core. Fixed-width prices of a different kind.
4. **Functional core is the architectural reference.** Timing-mode register and memory outcomes must agree with functional execution; that does not validate a superscalar schedule.
5. **x0 is immutable in the architectural core.** The rename-table invariant remains part of the intended timing architecture.

## Documentation

| Document | Contents |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Host/guest split, data layout, boot, run loops |
| [docs/ISA.md](docs/ISA.md) | RV32IM encodings, traps, CSRs, `ecall` ABI |
| [docs/MICROARCHITECTURE.md](docs/MICROARCHITECTURE.md) | Rename, ROB, RS, LSU, recovery |
| [docs/MEMORY.md](docs/MEMORY.md) | Caches, TLB, miss status, inclusion |
| [docs/PREDICTION.md](docs/PREDICTION.md) | Tournament predictor, BTB, RAS |
| [docs/ASSEMBLER.md](docs/ASSEMBLER.md) | Grammar, pseudos, relocation, SysV operand stash |
| [docs/ENCODING.md](docs/ENCODING.md) | RV32 bit layouts, `pack_*`, `li`/`la` |
| [docs/PROGRAMS.md](docs/PROGRAMS.md) | Guest suite and how to add one |
| [docs/HOST.md](docs/HOST.md) | Syscalls, arena, formatting, hashmap |
| [docs/VERIFICATION.md](docs/VERIFICATION.md) | Test philosophy, golden model |
| [docs/LAYOUT.md](docs/LAYOUT.md) | Byte offsets of every struct (the ABI between `.asm` files) |
| [docs/diagrams.md](docs/diagrams.md) | Extra mermaid: pipeline, cache fill, mispredict |

## Building from source (Linux amd64)

```
nasm 2.16+
GNU ld
make
```

```bash
make            # bin/planck
make test       # assemble tests, run ./bin/planck test
make lines      # count instruction and source lines
```

`make lines` is the honest accounting: NASM source under `src/` and `tests/`, not generated junk.

## What I would ask a reviewer to look at

If you only open a handful of files, make them:

1. `src/ooo/pipeline.asm`, the serial timing loop and modeled counter updates.
2. `src/ooo/fu.asm`, the experimental ALU/branch/M functional units.
3. `src/asm/compile.asm`, two-pass parse/encode, BSS operand stash, pseudo expansions.
4. `src/asm/tables.asm`, the ISA as a mnemonic table, not a switch-statement novel.

Then `docs/MICROARCHITECTURE.md` for the intended architecture and its invariants.

## License

MIT. See [LICENSE](LICENSE).
