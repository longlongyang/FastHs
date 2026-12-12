"""Run one uninterrupted, monotonic-time native stream, with independent C results."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "qa/runtime"))
from instrument import instrument


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def validate(measure, events, seconds, elapsed_ns, baseline=False):
    if (measure["events"] < events or sum(measure["kinds"]) != measure["events"]
            or measure["samples"] != (measure["events"] + 1023) // 1024
            or not 0 < measure["elapsed_ns"] <= elapsed_ns
            or measure["elapsed_ns"] < seconds * 10**9):
        raise ValueError("incomplete stream or inconsistent timing")
    if not baseline and any(measure[k] != 0 for k in ("allocations", "region_peak_bytes", "region_depth")):
        raise ValueError("unexpected allocation or unbalanced region")


def run(args, folder, report):
    baseline = bool(args.baseline)
    target = args.baseline.resolve() if baseline else ROOT
    compiler, src = target / "bin/fhs", ROOT / "qa/profile/zero.hs"
    cc = os.environ.get("CLANG", "clang")
    ll, exe = folder / "stream.ll", folder / "stream"
    options = ["-O2", "-S"] if baseline else ["--safe", "-O2", "-S"]
    report.update(compiler_sha256=digest(compiler), input_sha256=digest(src), options=options,
                  seed=args.seed, baseline=baseline, required_events=args.events, required_seconds=args.seconds)
    subprocess.run([compiler, *options, src, "-o", ll], env=dict(os.environ, FASTHS_DIR=str(target)),
                   check=True, timeout=90)
    report["llvm_ir_sha256"] = digest(ll)
    if not baseline:
        ll.write_text(instrument(ll.read_text()))
    subprocess.run([os.environ.get("OPT", "opt"), "-passes=verify", "-disable-output", ll],
                   check=True, timeout=60)
    flags = ["-O2", "-Wno-override-module", "-fno-builtin", "-ffunction-sections", "-fdata-sections",
             "-Wl,--gc-sections", "-I" + str(target / "rt")]
    if not baseline:
        flags.append("-DFAST_RT_TRACK")
    subprocess.run([cc, *flags, ll, HERE / "replay.c", "-o", exe], check=True, timeout=120)
    report.update(artifact_sha256=digest(exe), flags=flags)
    start = time.monotonic_ns()
    proc = subprocess.run([exe, str(args.events), str(args.seconds), str(args.seed)], stdout=subprocess.PIPE,
                          check=True, timeout=args.seconds + max(120, args.events // 500000))
    elapsed = time.monotonic_ns() - start
    measure = json.loads(proc.stdout)
    report.update(measure)
    validate(measure, args.events, args.seconds, elapsed, baseline)
    if digest(exe) != report["artifact_sha256"] or digest(compiler) != report["compiler_sha256"]:
        raise ValueError("artifact changed during run")
    report["status"] = "dynamically_tested"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--events", type=int, default=1000000)
    p.add_argument("--seconds", type=int, default=0)
    p.add_argument("--seed", type=int, default=419)
    p.add_argument("--report", required=True, type=Path)
    p.add_argument("--baseline", type=Path, help="untracked comparison only, excluded from acceptance")
    args = p.parse_args()
    if not (0 < args.events < 2**63 and 0 <= args.seconds <= 31536000 and 0 < args.seed < 2**64):
        p.error("expected positive event count, nonzero uint64 seed and duration in [0, 31536000]")
    args.report.parent.mkdir(parents=True, exist_ok=True)
    report = {"kind": "stream-replay", "status": "pending"}
    args.report.write_text(json.dumps(report))
    try:
        with tempfile.TemporaryDirectory() as d:
            run(args, Path(d), report)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
        report.update(status="failed", detail=str(exc))
    args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))
    return int(report["status"] != "dynamically_tested")


if __name__ == "__main__":
    raise SystemExit(main())
