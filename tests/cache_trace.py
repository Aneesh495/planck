"""Compare the actual serial timing loop's data-cache trace to exact LRU."""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

binary = Path(sys.argv[1]).resolve()
addresses = [0x80010000 + 4096 * index for index in (0, 1, 2, 3, 0, 4, 1, 0, 3, 5, 6, 7, 8)]
sets = [[] for _ in range(64)]
hits = misses = 0
lines = []
for address in addresses:
    cache = sets[(address >> 6) & 63]
    tag = address >> 12
    if tag in cache:
        hits += 1
        cache.remove(tag)
    else:
        misses += 1
        if len(cache) == 4:
            cache.pop()
    cache.insert(0, tag)
    lines += [f"li t0, {address - (1 << 32)}", "lw t1, 0(t0)"]
lines += ["li a0, 0", "li a7, 0", "ecall"]
with tempfile.TemporaryDirectory() as directory:
    source = Path(directory) / "cache.s"
    source.write_text("\n".join(lines) + "\n")
    run = subprocess.run([str(binary), "run", "--mode", "ooo", "--stats", str(source)],
                         capture_output=True, text=True, timeout=20)
    assert run.returncode == 0 and "halt reason=1 code=0" in run.stdout, run.stdout + run.stderr
    actual = re.findall(r"(?m)^l1d hits/misses\s+(\d+) / (\d+)\s*$", run.stdout)
    assert actual == [(str(hits), str(misses))], (actual, hits, misses, run.stdout)
    print(f"Native timed data-cache trace: {hits} hits, {misses} misses; independent exact LRU oracle.")
