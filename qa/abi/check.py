"""Compile and execute native C ABI probes. A missing target is never a pass."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EXT = ".exe" if os.name == "nt" else ""
FHS = Path(os.environ.get("FHS", ROOT / "bin" / ("fhs" + EXT))).resolve()
CLANG = os.environ.get("CLANG", "clang")
LEVELS = ("-O0", "-O1", "-O2")
OUTPUT = b"-128\n-32768\n255\n65535\n253\n-258\n-127\n87\n0\n"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(cmd, home=ROOT, data=b""):
    return subprocess.run(cmd, env=dict(os.environ, FASTHS_DIR=str(home)),
                          cwd=ROOT, input=data, capture_output=True, timeout=90)


def observe(report, name, proc, stdout=b"", stderr=b"", code=0, artifact=None):
    ok = (proc.returncode, proc.stdout, proc.stderr) == (code, stdout, stderr)
    row = {"name": name, "status": "dynamically_tested" if ok else "failed",
           "exit": proc.returncode}
    if artifact is not None and artifact.is_file():
        row["artifact_sha256"] = sha(artifact)
    if not ok:
        row["detail"] = f"expected {(code, stdout, stderr)!r}, got {(proc.returncode, proc.stdout, proc.stderr)!r}"[:3000]
    report["checks"].append(row)
    return ok


def build(report, name, directory, level, sources, home=ROOT):
    binary = directory / (name + level + EXT)
    proc = run([FHS, level, *sources, "-o", binary], home)
    if not observe(report, name + level + "/compile", proc, artifact=binary):
        return None
    if not binary.is_file():
        raise RuntimeError(f"compiler returned success without {binary.name}")
    return binary


def probe(report, directory):
    for level in LEVELS:
        binary = build(report, "abi", directory, level, [HERE / "Probe.hs", HERE / "probe.c"])
        if binary:
            observe(report, "abi" + level + "/call-return", run([binary]), OUTPUT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    args.report.parent.mkdir(parents=True, exist_ok=True)
    report = {"status": "pending", "platform": platform.system(), "machine": platform.machine(),
              "target": None, "levels": LEVELS, "checks": [], "passed": 0, "failed": 0}
    args.report.write_text(json.dumps(report), encoding="utf-8")
    try:
        if not FHS.is_file() or not shutil.which(CLANG):
            raise FileNotFoundError(f"requires {FHS} and {CLANG}")
        report["compiler_sha256"] = sha(FHS)
        target = run([CLANG, "-dumpmachine"])
        target.check_returncode()
        report["target"] = target.stdout.decode().strip()
        if (report["platform"], report["machine"].lower()) not in {
                ("Linux", "x86_64"), ("Darwin", "x86_64"), ("Darwin", "arm64"), ("Windows", "amd64")}:
            report["status"] = "unsupported"
        else:
            with tempfile.TemporaryDirectory(prefix="fasths-abi-") as tmp:
                probe(report, Path(tmp))
            report["status"] = "dynamically_tested" if len(report["checks"]) == len(LEVELS) * 2 else "failed"
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        report["detail"] = str(error)
        if not isinstance(error, FileNotFoundError) or report["checks"]:
            report["status"] = "failed"
    report["passed"] = sum(c["status"] == "dynamically_tested" for c in report["checks"])
    report["failed"] = len(report["checks"]) - report["passed"]
    if report["failed"]:
        report["status"] = "failed"
    args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"ABI {report['status']}, {report['passed']} passed, {report['failed']} failed ({args.report})")
    return 0 if report["status"] == "dynamically_tested" else 1


if __name__ == "__main__":
    raise SystemExit(main())
