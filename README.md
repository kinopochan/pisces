# Pisces

A 64-bit CPU with its own instruction set, written from scratch in SystemVerilog for FPGAs.
It is a CPU for hobby computers: good at some things, bad at others, and honest about both.

オリジナル命令セットの 64bit CPU です。FPGA 向けに SystemVerilog でゼロから書きました。([日本語の説明](#日本語))

- **One big bite.** 64 registers of 128 bits, shared by integers, floats and vectors. 16 pixels or 16 characters are handled at a time.
- **Not fond of turning.** A mispredicted branch costs 4 cycles. A backward branch is predicted taken, and costs 1 when it is.
- **Division is there, but slow.** It runs beside the pipeline; only the instruction that needs the result waits.
- **Everything is within reach.** No protection, no virtual memory, no privilege levels. It can run wild, too.
- **If the manual says so, it is correct behaviour.** Every quirk is listed in chapter 7 of the manual.

## At a glance

| | |
|---|---|
| Instructions | 93 kinds (231 counting element widths), fixed 32-bit, little-endian |
| Registers | 64 x 128-bit, no flags |
| Elements | 8/16/32/64-bit integers, `f32` x 4, `f64` x 2 (with fused multiply-add) |
| Pipeline | in-order, single issue: IF0 IF1 ID RR EX WB |
| Cycles to result | add 1, compare/shift 2, load 4, multiply 6, `f32` 10, `f64` 13 |
| Caches | 32KB instruction + 32KB data, direct mapped, 64-byte lines, write-back |
| Interrupts | 7 levels; return addresses are kept in hardware for each level |
| Multi-CPU | `cas` with a LOCK signal |
| Size | about 26,400 LUTs, 23,200 FFs, 68 DSPs and 26.5 block RAMs (36Kb) on Kintex-7, measured inside the finished computer. About half of the LUTs are the FPU |
| Clock | runs at 250MHz on a Kintex-7 325T, speed grade -1, inside our own computer |

These timings describe the current version. They are not promised by the instruction set.

## Contents

| Directory | |
|---|---|
| `docs/isa.md` | The manual: instructions, exceptions, calling convention, quirks (Japanese) |
| `isa/` | The instruction table. The tables in the manual, the decoder and the emulator are generated from it |
| `rtl/` | The CPU. The top module is `int_core` (it started as an integer core; the FPU is inside) |
| `emu/` | Emulator, one C file |
| `tools/asm.py` | A tiny assembler, used as a Python library |
| `sim/` | Tests, and `tb_run.sv`, the smallest machine that runs a program |
| `examples/` | A small sample program |

Comments in the source are in Japanese.

## Try it

You need Verilator 5, gcc and Python 3. Tested with Verilator 5.020 on Linux.

    sim/run.sh hello      # run the sample on both the emulator and the RTL
    sim/run.sh            # all tests

To run only the emulator:

    emu/build.sh
    python3 examples/hello.py hello.mem
    emu/emu hello.mem     # -t prints every instruction

The core tests run random programs, with interrupts, cache misses and self-modifying code mixed in,
and check every instruction against a reference model.
The FPU is compared with the floating point of the PC it runs on.

## Using the core

`sim/tb_run.sv` shows the minimum wiring. There are three ports:

- `m_*` memory: writes are 16 bytes; reads return a 64-byte line in four beats
- `io_*` I/O and VRAM: any address with bit 39 set. Stores are never stalled. A load must be answered on the next cycle
- `x_*` `cas` to I/O space, for memory shared between CPUs. Tie `x_ack` to 1 if unused

`i_irq` takes interrupt requests, held until acknowledged by `o_irq_ack`.

## Not here

- The C compiler (an LLVM backend) is in [pisces-llvm](https://github.com/kinopochan/pisces-llvm)
- The computer around it (screen, sound, SD card, BASIC) is not part of this repository

## License

[0BSD](LICENSE). Use it for anything, no attribution needed. No warranty.

---

## 日本語

趣味で遊べるコンピュータの心臓として作った CPU です。何でも得意な CPU ではなく、得意と不得意で語れる CPU を目指しました。
名前は、以前手を入れた SH-2 互換コア Aquarius (水瓶座) の、隣の星座 (魚座) から取りました。

- **一口でやっちゃう。** レジスタは 128bit が 64 本。16ドット、16文字をまとめて片づけます
- **曲がるのは苦手。** 分岐の読みが外れると 4 サイクル損をします
- **割り算は、あるけど遅い。** 待つのは結果を使う命令だけです
- **すべてに手が届く。** 保護も仮想記憶も特権もありません。暴走もします
- **仕様に書いてあれば、それは正しい挙動。** 癖は全部、[仕様書](docs/isa.md)の 7 章にあります

Verilator 5、gcc、Python 3 があれば、`sim/run.sh hello` で見本が動きます。全部の試験は `sim/run.sh` です。

C コンパイラ (LLVM) は [pisces-llvm](https://github.com/kinopochan/pisces-llvm) にあります。画面や音、BASIC などの機械の側は、ここには入れていません。

ライセンスは [0BSD](LICENSE) です。好きに使ってください。表記も要りません。

RTL、ツール、文書は、きのぽと Claude (Anthropic の AI) が一緒に作りました。
The RTL, tools and documents were made by kinopochan together with Claude, an AI by Anthropic.
