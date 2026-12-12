"""Content-bound evidence for the FastHs acceptance jobs, no external dependencies."""
import hashlib
import json
from pathlib import Path
import re

DYNAMIC = "dynamically_tested"
STATIC = "statically_established"
PROVEN = "formally_proven"
PASS = {STATIC, DYNAMIC, PROVEN}
COUNTS = {"valid": 100000, "negative": 100000, "parser": 1000000}
EVENTS = 100000000
SOAK = 168 * 3600
SHARDS = 64
TARGETS = {"Linux-x86_64", "Darwin-arm64", "Darwin-x86_64", "Windows-amd64"}
ENTRIES = ("qa_step", "qa_update")
SEED = 419


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def write(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    tmp.replace(path)


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def manifest(folder):
    return {p.relative_to(folder).as_posix(): sha(p) for p in sorted(folder.rglob("*"))
            if p.is_file() and p != folder / "manifest.json"}


def verify_folder(folder, commit):
    seal = read(folder / "manifest.json")
    require(seal == manifest(folder), f"manifest mismatch in {folder}")
    report = read(folder / "compiler-validation.json")
    require(report["kind"] == "compiler-validation" and report["source_commit"] == commit
            and report["source_dirty"] is False, "wrong or dirty source revision")
    require(report["status"] == DYNAMIC and report["properties"], "unverified job")
    for name, item in report["properties"].items():
        require(item["status"] in PASS and item["exit"] == 0 and name + ".log" in seal,
                f"missing, pending or failed job step {name}")
    require(re.fullmatch("[0-9a-f]{64}", report["artifact_sha256"]), "missing compiler hash")
    require(report["llvm_version"] and report["target"] and report["compiler_version"],
            "missing toolchain")
    return report


def native_checks(folder, report):
    props = report["properties"]
    required = {"bootstrap", "regression", "abi"}
    require(required <= set(props), "missing native steps")
    reg = props["regression"]
    require(reg["passed"] >= 245 and reg["failed"] == 0, "incomplete regressions")
    abi = read(folder / "abi.json")
    require(abi["status"] == DYNAMIC and abi["passed"] >= 78 and abi["failed"] == 0
            and len(abi["checks"]) == abi["passed"]
            and all(item["status"] in (STATIC, DYNAMIC) for item in abi["checks"])
            and abi["compiler_sha256"] == report["artifact_sha256"]
            and abi["target"] == report["target"]
            and abi["platform"] + "-" + abi["machine"].lower() == report["host"], "ABI coverage")
    require(report["seed_ir_sha256"] == props["bootstrap"]["ir_sha256"], "bootstrap mismatch")


def semantics(data, compiler, totals, shards, index, seed):
    require(data["status"] == "Dynamically tested" and data["compiler_sha256"] == compiler
            and data["totals"] == totals and data["shards"] == shards and data["shard_index"] == index
            and data["seed"] == seed and not data["failures"], "wrong campaign")
    for k, total in totals.items():
        expected = len(range(index, total, shards))
        require(data[k] == expected == data["requested"][k], f"incomplete {k}")
        require(sum(n for key, n in data["coverage"].items() if key.startswith(k + ".")) == expected,
                f"inconsistent {k} coverage")
    require(all(data[k] == 0 for k in ("mismatches", "crashes", "hangs", "llvm_failures")),
            "nonzero differential failures")
    checks = data["checks"]
    programs = data["valid"] + int(index == 0)
    ghc = data["ghc"]
    require(checks["llvm_verified"] == 3 * programs and checks["llvm_invalid_control"] == 1
            and all(checks[level] == programs for level in ("O0", "O1", "O2")), "incomplete LLVM checks")
    require(ghc["required"] is True and ghc["status"] == "Dynamically tested"
            and 0 < ghc["tested"] <= data["valid"]
            and ghc["tested"] + ghc["incompatible"] == data["valid"]
            and ghc["incompatible"] == data["coverage"].get("valid.strict-trap", 0)
            and (index != 0 or checks["ghc_upstream_lines"] == 32), "incomplete GHC coverage")


def application(data, entry, compiler, artifact):
    require(data["kind"] == "application-verification" and data["status"] == STATIC
            and data["entry"] == entry and data["compiler_sha256"] == compiler
            and data["artifact_sha256"] == sha(artifact), "application identity")
    props = data["properties"]
    for k in ("artifact", "safe", "llvm_verification", "native_stack", "effects", "region", "zero_allocation"):
        require(props[k]["status"] == STATIC, "inconclusive " + k)
    require(props["zero_allocation"]["value"] is True and not props["effects"]["unknown"]
            and props["effects"]["may_block"] is False, "unknown resource effects")
    for k, bound in (("region", 0), ("native_stack", 4096)):
        require(0 <= props[k]["bytes"] <= props[k]["budget"] == bound, "wrong " + k + " budget")


def replay(data, compiler, events, seconds):
    require(data["status"] == DYNAMIC and data["compiler_sha256"] == compiler
            and data["baseline"] is False and data["events"] >= events
            and data["elapsed_ns"] >= seconds * 10**9 and data["required_seconds"] >= seconds
            and sum(data["kinds"]) == data["events"] and min(data["kinds"]) > 0
            and data["allocations"] == data["region_peak_bytes"] == data["region_depth"] == 0,
            "incomplete or allocating stream")


def runtime(data, sanitizer, operations):
    require(data["status"] == DYNAMIC and data["sanitizer"] == sanitizer
            and data["operations"] == sum(data["operation_types"].values()) >= operations
            and len(data["checks"]) == data["passed"] and data["failed"] == 0
            and all(c["status"] == DYNAMIC for c in data["checks"])
            and "control_llvm" in {c["name"] for c in data["checks"]}, "runtime evidence incomplete")


def mutation(data, compiler, alive):
    require(data["compiler_sha256"] == compiler and data["status"] == DYNAMIC
            and data["critical"] == data["detected"] == len(data["mutants"]) >= 18
            and data["invalid"] == data["survived"] == data["pending"] == 0
            and len({m["name"] for m in data["mutants"] if m["status"] == "detected"}) == data["critical"],
            "incomplete critical mutation detection")
    for tool in (["z3", "alive2"] if alive else ["z3"]):
        require(data[tool]["status"] == PROVEN and len(data[tool]["kernels"]) == 2
                and all(k["status"] == PROVEN for k in data[tool]["kernels"].values()),
                "missing translation evidence for " + tool)
