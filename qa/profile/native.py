"""Bound stack on the linked Linux x86-64 image, not on MIR locals.

Clang's .su static sizes alone may omit pushed outgoing arguments. Trace
the actual stack deltas too, failing on inconsistent joins or dynamic frames.
"""
import re

from effects import ALLOC, ENTER, EXIT, FLUSH, Inconclusive


def stack_usage(reports):
    sizes = {}
    for report in reports:
        for row in report.splitlines():
            fields = row.split("\t")
            if len(fields) != 3 or not fields[1].isdigit():
                raise Inconclusive("malformed Clang stack-usage record")
            name = fields[0].rsplit(":", 1)[-1]
            if name in sizes:
                raise Inconclusive("ambiguous native frame: " + name)
            sizes[name] = int(fields[1]) if fields[2] == "static" else None
    return sizes


def decode(disassembly):
    functions = {}
    current = None
    for line in disassembly.splitlines():
        header = re.fullmatch(r"([0-9a-f]+) <([^>]+)>:", line)
        if header:
            current = header[2]
            if current in functions:
                raise Inconclusive("ambiguous native symbol: " + current)
            functions[current] = []
        elif current and line.strip():
            ins = re.fullmatch(r"\s*([0-9a-f]+):\s*(.+)", line)
            if not ins:
                raise Inconclusive("unparsed instruction: " + line)
            functions[current].append((int(ins[1], 16), ins[2].split("#")[0].strip()))
    return functions


# No implicit stack mutation or control transfer. Explicit destinations in
# the SP register family are rejected even on otherwise harmless opcodes.
ORDINARY = set(("adc add and bsf bsr bswap bt btc btr bts cmp dec endbr64 imul inc "
                "lea mov movabs movsx movsxd movzx mul neg nop not or rol ror sar "
                "sbb shl shld shr shrd sub test xor movaps movups movdqa movdqu "
                "movq movd movss movsd pxor xorps xorpd paddq punpcklqdq "
                "addss addsd subss subsd mulss mulsd divss divsd ucomisd ucomiss "
                "cvtsi2sd cvtsi2ss cvtsd2ss cvtss2sd cltq cdqe cdq cqo").split())
CONDITION = r"(?:a|ae|b|be|c|e|g|ge|l|le|na|nae|nb|nbe|nc|ne|ng|nge|nl|nle|no|np|ns|nz|o|p|pe|po|s|z)"


def delta(op, args):
    if op in ("push", "pop") and re.fullmatch(r"r(?:[abcd]x|[ds]i|bp|[89]|1[0-5])", args):
        return 8 if op == "push" else -8
    if op in ("sub", "add") and re.fullmatch(r"rsp,0x[\da-f]+", args):
        count = int(args[4:], 16)
        if count < 1 << 31:
            return count if op == "sub" else -count
    if op == "xchg" and args == "ax,ax":
        return 0
    if op in ("cs", "data16") and re.match(r"(?:(?:cs|data16) )*nop\b", args):
        return 0
    if ((op in ORDINARY or re.fullmatch(r"(?:set|cmov)" + CONDITION, op)) and
            not re.match(r"(?:rsp|esp|sp|spl)(?:,|$)", args)):
        return 0
    raise Inconclusive("unsupported native stack/control instruction: " + op + " " + args)


def bound(disassembly, reports, entry, allowed):
    sizes = stack_usage(reports)
    functions = decode(disassembly)
    frames, graph, totals = {}, {}, {}
    visiting = set()
    excluded = set()

    def visit(name):
        if name in totals:
            return totals[name]
        if name in visiting:
            raise Inconclusive("recursive native call: " + name)
        if name not in allowed or not functions.get(name) or sizes.get(name) is None:
            raise Inconclusive("unknown, dynamic or missing native frame: " + name)
        visiting.add(name)
        code = functions[name]
        locations = {addr: i for i, (addr, _) in enumerate(code)}
        todo, seen, callees = [(0, 0)], {}, set()
        peak = 0
        while todo:
            i, depth = todo.pop()
            if i in seen:
                if depth != seen[i]:
                    raise Inconclusive("inconsistent stack depth in " + name)
                continue
            if i >= len(code) or depth < 0:
                raise Inconclusive("unexpected fallthrough or stack underflow in " + name)
            seen[i] = depth
            peak = max(peak, depth)
            parts = code[i][1].split(None, 1)
            op = parts[0]
            args = parts[1] if len(parts) == 2 else ""
            if op == "ret":
                if depth or args:
                    raise Inconclusive("unbalanced native return in " + name)
                continue
            if op in ("call", "jmp") or re.fullmatch("j" + CONDITION, op):
                dest = re.fullmatch(r"([0-9a-f]+) <([^>]+)>", args)
                if not dest:
                    raise Inconclusive("indirect or unresolved control transfer: " + args)
                addr, target = int(dest[1], 16), dest[2]
                if op != "call" and addr in locations:
                    todo.append((locations[addr], depth))
                else:
                    if not functions.get(target) or functions[target][0][0] != addr:
                        raise Inconclusive("non-entry transfer: " + target)
                    # Trusted C contracts, used only after the LLVM analysis
                    # established all region preconditions and no output.
                    if name in (ENTER, EXIT, ALLOC) and target == "fast_rt_panic":
                        excluded.add((name, target))
                        if op == "call":  # noreturn
                            continue
                    elif name == FLUSH and target == "flush_slot":
                        excluded.add((name, target))
                    elif name in (ENTER, EXIT) and target == "sync_region_ptrs":
                        allowed.add(target)
                        callees.add(target)
                    else:
                        callees.add(target)
                if op == "jmp":
                    continue
            else:
                depth += delta(op, args)
            todo.append((i + 1, depth))

        # Charge the return address and the full SysV red zone at *each*
        # frame, even for tail calls. This intentionally overestimates.
        own = max(peak, sizes[name]) + 8 + 128
        frames[name] = {"clang_bytes": sizes[name], "observed_sp_delta": peak,
                        "charged_bytes": own}
        graph[name] = sorted(callees)
        totals[name] = own + max((visit(fn) for fn in sorted(callees)), default=0)
        visiting.remove(name)
        return totals[name]

    return {"bytes": visit(entry), "frames": frames, "calls": graph,
            "excluded_by_contract": sorted(excluded)}
