import json
import struct
import subprocess
import tempfile
from pathlib import Path

out = Path("build-encoding")
out.mkdir(exist_ok=True)
instructions = [
    ("addi t0, zero, 7", "I", 0x00700293),
    ("addi t1, zero, -3", "I", 0xffd00313),
    ("add t2, t0, t1", "R", 0x006283b3),
    ("sub s0, t0, t1", "R", 0x40628433),
    ("xor s1, t0, t1", "R", 0x0062c4b3),
    ("beq t0, t1, done", "B", 0x00628463),
    ("addi s0, s0, 1", "I", 0x00140413),
    ("done: add s1, s0, t2", "R", 0x007404b3),
]
source = ".globl _start\n_start:\n" + "\n".join(line for line, _, _ in instructions) + "\n"
with tempfile.TemporaryDirectory() as tmp:
    src = Path(tmp) / "examples.s"
    image = Path(tmp) / "examples.bin"
    src.write_text(source)
    subprocess.run(["bin/planck", "asm", str(src), "-o", str(image)], check=True)
    raw = image.read_bytes()
assert len(raw) == len(instructions) * 4
words = struct.unpack("<" + "I" * len(instructions), raw)
assert list(words) == [expected for _, _, expected in instructions]
rows = [
    {"line": line, "format": kind, "word": f"{word:08x}", "bits": f"{word:032b}",
     "littleEndian": [f"{b:02x}" for b in raw[i*4:i*4+4]]}
    for i, ((line, kind, _), word) in enumerate(zip(instructions, words))
]
(out / "cases.json").write_text(json.dumps(rows, indent=2) + "\n")
print("Eight fixed educational RV32 arithmetic/branch words match independent literal encoding; no guest executed.")
