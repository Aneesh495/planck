"""Independently generated RV32 branch encoding and execution checks.

The functional interpreter and timed mode share the architectural retirement
backend, so agreement between those modes is not an independent ISA oracle.
The Python comparisons and B-type bit layout below supply that oracle.
"""
import argparse
import itertools
from pathlib import Path
import re
import struct
import subprocess
import tempfile

VALUES = (0, 1, 2, 0x7fffffff, 0x80000000, 0x80000001, 0xfffffffe, 0xffffffff)


def signed(value):
    return value - (1 << 32) if value & (1 << 31) else value


OPS = {
    "beq": (0, lambda a, b: a == b),
    "bne": (1, lambda a, b: a != b),
    "blt": (4, lambda a, b: signed(a) < signed(b)),
    "bge": (5, lambda a, b: signed(a) >= signed(b)),
    "bltu": (6, lambda a, b: a < b),
    "bgeu": (7, lambda a, b: a >= b),
}
HALT = re.compile(r"planck: halt reason=(\d+) code=(-?\d+) instret=(\d+) mcycle=(\d+)")


def encode_branch(funct3, offset):
    """Independent B-type encoding for rs1=t0 (x5), rs2=t1 (x6)."""
    imm = offset & 0x1fff
    return (((imm >> 12) & 1) << 31 | ((imm >> 5) & 0x3f) << 25
            | 6 << 20 | 5 << 15 | funct3 << 12
            | ((imm >> 1) & 0xf) << 8 | ((imm >> 11) & 1) << 7 | 0x63)


def program(op, compare, backwards):
    lines = [".globl _start", "_start:", " li a7, 0"]
    for i, (a, b) in enumerate(itertools.product(VALUES, repeat=2), 1):
        taken = compare(a, b)
        # The exit code identifies the first failed comparison.
        lines.extend((f" li a0, {i}", f" li t0, {signed(a)}", f" li t1, {signed(b)}"))
        target, following = f"target{i}", f"next{i}"
        if backwards:
            lines.extend((f" j check{i}", f"{target}:",
                          f" j {following if taken else 'failed'}", f"check{i}:",
                          f" {op} t0, t1, {target}",
                          f" j {'failed' if taken else following}", f"{following}:"))
        else:
            lines.extend((f" {op} t0, t1, {target}",
                          f" j {'failed' if taken else following}", f"{target}:",
                          f" j {following if taken else 'failed'}", f"{following}:"))
    return "\n".join(lines + [" li a0, 0", "failed:", " ecall"]) + "\n"


def invoke(binary, *args):
    return subprocess.run([str(binary), *map(str, args)], capture_output=True,
                          text=True, timeout=20)


def halt_statistics(stdout, returncode, expected_code):
    """Admit exactly one fully formed architectural termination record."""
    candidates = [line.strip() for line in stdout.splitlines()
                  if line.strip().startswith("planck: halt")]
    match = HALT.fullmatch(candidates[0]) if len(candidates) == 1 else None
    if (returncode != expected_code or match is None
            or tuple(map(int, match.group(1, 2))) != (1, expected_code)):
        raise ValueError("missing, ambiguous, or unsuccessful termination")
    retired, cycles = map(int, match.group(3, 4))
    if retired <= 0 or cycles <= 0:
        raise ValueError("empty termination statistics")
    return retired, cycles


def verify_halt_controls():
    """Permanent transcript controls, then the campaign uses the real engine."""
    good = "planck: halt reason=1 code=0 instret=5 mcycle=5"
    if halt_statistics(good + "\n", 0, 0) != (5, 5):
        raise RuntimeError("valid halt transcript rejected")
    if halt_statistics(good.replace("code=0", "code=1"), 1, 1) != (5, 5):
        raise RuntimeError("valid negative-control exit rejected")
    for bad in ("", good + "\n" + good,
                good + "\nplanck: halt reason=4 code=0 instret=9 mcycle=9",
                good + " trailing", "prefix " + good,
                good.replace("instret=5", "instret=0"),
                good.replace("mcycle=5", "mcycle=0"),
                good + "\nplanck: halt malformed"):
        try:
            halt_statistics(bad, 0, 0)
        except ValueError:
            continue
        raise RuntimeError(f"accepted invalid halt transcript: {bad!r}")
    print("Planck halt transcript controls passed")


def run_guest(binary, mode, path, *, raw=False, expected_code=0):
    flags = ["--raw"] if raw else []
    result = invoke(binary, "run", "--mode", mode, "--max-inst", "10000", *flags, path)
    try:
        return halt_statistics(result.stdout, result.returncode, expected_code)
    except ValueError as error:
        raise RuntimeError(f"{mode}, {path.name}: expected exit {expected_code}; "
                           f"host={result.returncode}\n{result.stdout}\n{result.stderr}") from error


def require_failure(result, message):
    if result.returncode == 0 or message not in result.stderr:
        raise RuntimeError(f"expected rejection {message!r}: {result.stdout}\n{result.stderr}")


def verify_wide_ipc(binary, directory):
    """Check report arithmetic from the recorded architectural counter values."""
    # CSR high halves let a short, deterministic guest cover wide counter
    # arithmetic without billions of simulated instructions.
    def csr_write(csr):
        return (csr << 20) | (5 << 15) | (1 << 12) | 0x73  # csrrw x0, csr, t0

    for name, high, cycle_high in (("wide-quotient", 0x10000000, 0x10000000),
                                   ("saturated-quotient", 0xffffffff, None)):
        lines = [f"li t0, {signed(high)}", f".word {csr_write(0xb82)}"]
        if cycle_high is not None:
            lines.extend((f"li t0, {signed(cycle_high)}", f".word {csr_write(0xb80)}"))
        lines.extend(("li a0, 0", "li a7, 0", "ecall"))
        source = directory / (name + ".s")
        source.write_text("\n".join(lines) + "\n", encoding="ascii")
        result = invoke(binary, "run", "--mode", "functional", "--stats",
                        "--max-inst", "18446744073709551615", source)
        retired, cycles = halt_statistics(result.stdout, result.returncode, 0)
        reported = re.findall(r"(?m)^ipc \(x1000\)\s+(\d+)\s*$", result.stdout)
        expected = min((1 << 64) - 1, retired * 1000 // cycles)
        if len(reported) != 1 or int(reported[0]) != expected:
            raise RuntimeError(f"{name}: IPC report {reported}, expected {expected}; "
                               f"retired={retired} cycles={cycles}")
        print(f"wide IPC {name}: {retired=} {cycles=} {expected=} passed")


def campaign(binary, directory):
    records = []
    first_image = None
    for op, (funct3, compare) in OPS.items():
        for backwards in (False, True):
            direction = "backward" if backwards else "forward"
            source = directory / f"{op}-{direction}.s"
            image = source.with_suffix(".bin")
            source.write_text(program(op, compare, backwards), encoding="ascii")
            result = invoke(binary, "asm", source, "-o", image)
            if result.returncode != 0:
                raise RuntimeError(f"assembly failed: {result.stderr}")
            data = image.read_bytes()
            branches = [word for (word,) in struct.iter_unpack("<I", data)
                        if word & 0x7f == 0x63]
            expected = encode_branch(funct3, -4 if backwards else 8)
            if branches != [expected] * (len(VALUES) ** 2):
                raise RuntimeError(f"{source.name}: independent encoding mismatch")
            if first_image is None:
                first_image = data
            # Re-execute the very bytes verified above, not just a second assembly.
            paths = [(mode, raw, run_guest(binary, mode, image if raw else source, raw=raw))
                     for mode in ("functional", "ooo") for raw in (False, True)]
            if len({stats[0] for _, _, stats in paths}) != 1:
                raise RuntimeError(f"{source.name}: retired instruction count mismatch: {paths}")
            records.append((direction, paths))
            print(f"{op:4} {direction:8}: 64 encodings and 4 execution paths passed")

    # Deliberately invert BEQ for the first (0, 0) pair. Both execution paths
    # must detect the wrong outcome rather than accepting a failing oracle.
    mutant = bytearray(first_image)
    expected = encode_branch(OPS["beq"][0], 8)
    first_offset = next(i for i in range(0, len(mutant), 4)
                        if struct.unpack_from("<I", mutant, i)[0] == expected)
    struct.pack_into("<I", mutant, first_offset, expected ^ (1 << 12))
    altered = directory / "negative.bin"
    altered.write_bytes(mutant)
    for mode in ("functional", "ooo"):
        run_guest(binary, mode, altered, raw=True, expected_code=1)

    # Empty and sub-instruction-sized files must fail before guest execution.
    for length in range(4):
        malformed = directory / f"short-{length}.bin"
        malformed.write_bytes(bytes(length))
        require_failure(invoke(binary, "run", "--raw", malformed), "raw image")
    for command in ("asm", "disasm"):
        require_failure(invoke(binary, command, "--raw", altered), "--raw is only supported by run")

    # Raw images may include trailing bytes of data, not just instructions.
    trailing = directory / "trailing-data.bin"
    trailing.write_bytes(first_image + b"x")
    for mode in ("functional", "ooo"):
        run_guest(binary, mode, trailing, raw=True)
    print(f"{len(records) * len(VALUES)**2} branch encodings; "
          f"{len(records) * len(VALUES)**2 * 4} execution checks; "
          "negative control and raw-image boundary checks passed")
    for direction in ("forward", "backward"):
        counts = sorted({paths[0][2][0] for key, paths in records if key == direction})
        print(f"{direction} retired instructions per 64-case guest: {counts}")


def verify_tournament(binary, directory):
    for count in (1, 16, 128, 1024):
        # Conditional branch to the following instruction (offset +4)
        # is still taken on even iterations; PC-delta inference is incorrect.
        source = directory / f"tournament-{count}.s"
        image = source.with_suffix(".bin")
        source.write_text(
            f"li t0, {count}\nloop:\n andi t1, t0, 1\n"
            " beq t1, x0, following\nfollowing:\n addi t0, t0, -1\n"
            " bne t0, x0, loop\n li a0, 0\n li a7, 0\n ecall\n",
            encoding="ascii")
        assembled = invoke(binary, "asm", source, "-o", image)
        if assembled.returncode != 0:
            raise RuntimeError(assembled.stderr)
        pcs = [0x80000000 + offset for offset in range(0, len(image.read_bytes()), 4)
               if struct.unpack_from("<I", image.read_bytes(), offset)[0] & 0x7f == 0x63]
        if len(pcs) != 2:
            raise RuntimeError("expected precisely two conditional branches")
        bim, gshare, chooser = [1] * 4096, [1] * 4096, [1] * 4096
        history = looks = taken = misses = bimodal_misses = 0
        for remaining in range(count, 0, -1):
            for pc, outcome in zip(pcs, (remaining % 2 == 0, remaining != 1)):
                index = (pc >> 2) & 4095
                slot = index ^ history
                bp, gp = bim[index] >= 2, gshare[slot] >= 2
                prediction = gp if chooser[index] >= 2 else bp
                looks += 1
                taken += int(outcome)
                misses += int(prediction != outcome)
                bimodal_misses += int(bp != outcome)
                if bp != gp:
                    chooser[index] = min(3, chooser[index] + 1) if gp == outcome else max(0, chooser[index] - 1)
                bim[index] = min(3, bim[index] + 1) if outcome else max(0, bim[index] - 1)
                gshare[slot] = min(3, gshare[slot] + 1) if outcome else max(0, gshare[slot] - 1)
                history = ((history << 1) | int(outcome)) & 4095
        result = invoke(binary, "run", "--mode", "ooo", "--raw", "--stats",
                        "--max-inst", "100000", image)
        halt_statistics(result.stdout, result.returncode, 0)
        for name, expected in (("branch predictions", looks), ("branch taken", taken), ("branch misses", misses)):
            actual = re.findall(r"(?m)^" + name + r"\s+(\d+)\s*$", result.stdout)
            if actual != [str(expected)]:
                raise RuntimeError(f"{count=} {name}: {actual}, expected {expected}")
        print(f"tournament trace {count}: branches={looks}, taken={taken}, misses={misses}, bimodal-only={bimodal_misses}")
        if count == 1024 and misses >= bimodal_misses:
            raise RuntimeError("alternating branch fixture did not exercise chooser improvement")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()
    verify_halt_controls()
    with tempfile.TemporaryDirectory(prefix="planck-branch-matrix-") as tmp:
        verify_wide_ipc(args.binary.resolve(), Path(tmp))
        campaign(args.binary.resolve(), Path(tmp))
        verify_tournament(args.binary.resolve(), Path(tmp))


if __name__ == "__main__":
    main()
