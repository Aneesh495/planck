"""Compare the serial timing loop's memory references to a literal LRU."""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

binary = Path(sys.argv[1]).resolve()
addresses = [0x80010000 + 4096 * i for i in (0, 1, 2, 3, 0, 4, 1, 0, 3, 5, 6, 7, 8)]
unique = [0x80010000 + 4096 * i for i in range(5)]
failures = []

def run_trace(name, operations):
    sets = [[] for _ in range(64)]
    hits = misses = writebacks = 0
    lines = []
    for address, instruction, store in operations:
        cache = sets[(address >> 6) & 63]
        tag = address >> 12
        found = next((entry for entry in cache if entry[0] == tag), None)
        if found is not None:
            hits += 1
            cache.remove(found)
            dirty = found[1] or store
        else:
            misses += 1
            dirty = store
            if len(cache) == 4:
                writebacks += int(cache.pop()[1])
        cache.insert(0, (tag, dirty))
        lines += [f"li t0, {address - (1 << 32)}", instruction]
    lines += ["li a0, 0", "li a7, 0", "ecall"]
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory) / "cache.s"
        source.write_text("\n".join(lines) + "\n")
        run = subprocess.run([str(binary), "run", "--mode", "ooo", "--stats", str(source)],
                             capture_output=True, text=True, timeout=20)
        assert run.returncode == 0 and "halt reason=1 code=0" in run.stdout, run.stdout + run.stderr
        hm = re.findall(r"(?m)^l1d hits/misses\s+(\d+) / (\d+)\s*$", run.stdout)
        wb = re.findall(r"(?m)^l1d writebacks\s+(\d+)\s*$", run.stdout)
        expected = ([(str(hits), str(misses))], [str(writebacks)])
        actual = (hm, wb)
        print(f"{name}: actual {actual}, expected {expected}")
        if actual != expected:
            failures.append((name, actual, expected))

run_trace("separate destination", [(a, "lw t1, 0(t0)", False) for a in addresses])
run_trace("aliased destination", [(a, "lw t0, 0(t0)", False) for a in addresses])
run_trace("read-only eviction", [(a, "lw t1, 0(t0)", False) for a in unique])
run_trace("one dirty eviction", [(unique[0], "sw zero, 0(t0)", True)] +
          [(a, "lw t1, 0(t0)", False) for a in unique[1:]])
assert not failures, failures
