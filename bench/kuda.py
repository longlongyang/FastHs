"""Time the same FastHs binary with the worker pool and with mandatory CUDA."""
from array import array
import math
import os
from pathlib import Path
from statistics import median
import struct
import time
import subprocess

ROOT = Path(__file__).resolve().parents[1]
RUNS = int(os.environ.get("RUNS", "9"))
TINY_RUNS = int(os.environ.get("TINY_RUNS", "5"))
SIZES = (32, 128, 512, 1024)


def run(mode):
    data = subprocess.check_output(
        [ROOT / "build/kuda-bench"], cwd=ROOT, text=True, input=f"{RUNS}\n",
        env=dict(os.environ, FASTHS_KUDA=mode), timeout=180).splitlines()
    print(data[0])
    times = {n: ([], []) for n in SIZES}
    for line in data[1:]:
        n, compute, transfers = map(int, line.split())
        times[n][0].append(compute / 1e6)
        times[n][1].append(transfers / 1e6)
    result = {}
    for n, (compute, transfers) in times.items():
        if len(compute) != RUNS:
            raise ValueError(f"missing samples for {n}")
        with (ROOT / f"build/gemm-{n}.fhk").open("rb") as f:
            if struct.unpack("<4sIII", f.read(16)) != (b"FHK1", 1, n, n):
                raise ValueError("invalid matrix shape")
            output = array("f")
            output.fromfile(f, n * n)
        result[n] = median(compute), median(transfers), output
    return result


def tiny():
    # Alternate process order. Include context creation, generation, saving and
    # restoration in the process time, and time just the train loop separately.
    train = {"cpu": [], "cuda": []}
    wall = {"cpu": [], "cuda": []}
    for trial in range(TINY_RUNS):
        for mode in (train if trial % 2 == 0 else reversed(train)):
            start = time.perf_counter_ns()
            data = subprocess.check_output([ROOT / "build/tiny"], cwd=ROOT, text=True, timeout=120,
                                           env=dict(os.environ, FASTHS_KUDA=mode))
            wall[mode].append((time.perf_counter_ns() - start) / 1e6)
            if "model reload OK" not in data:
                raise ValueError("TinyGPT validation failed")
            train[mode].append(float(data.split("train_ms=")[1].split()[0]))
    print(f"TinyGPT, median of {TINY_RUNS} processes per backend")
    for label, samples in (("600 steps", train), ("whole process", wall)):
        a, b = median(samples["cpu"]), median(samples["cuda"])
        print(f"{label} CPU {a:.2f} ms, GPU {b:.2f} ms, {a / b:.2f}x")


if __name__ == "__main__":
    if not 1 <= RUNS <= 100:
        raise SystemExit("RUNS must be in 1..100")
    if not 0 <= TINY_RUNS <= 100:
        raise SystemExit("TINY_RUNS must be in 0..100")
    subprocess.run(["make", "-s", "build/kuda-bench", "build/tiny"], cwd=ROOT, check=True)
    cpu, gpu = run("cpu"), run("cuda")
    print(f"FP32 GEMM, median of {RUNS} synchronized calls after 2 warmups, ms")
    print("| n | CPU | GPU | speedup | CPU + copies | GPU + copies | speedup | max abs error |")
    print("|---:|---:|---:|---:|---:|---:|---:|---:|")
    for n in SIZES:
        a, b, x = cpu[n]
        c, d, y = gpu[n]
        if not all(math.isclose(v, w, abs_tol=1e-4, rel_tol=1e-5) for v, w in zip(x, y)):
            raise ValueError(f"CPU / GPU mismatch for {n}")
        err = max(abs(v - w) for v, w in zip(x, y))
        print(f"| {n} | {a:.4f} | {c:.4f} | {a/c:.2f}x | {b:.4f} | {d:.4f} | {b/d:.2f}x | {err:.2g} |")
    if TINY_RUNS:
        tiny()
