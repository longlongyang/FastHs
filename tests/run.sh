#!/bin/sh
set -u

FHS="${FHS:-../bin/fhs}"
FASTHS_DIR="${FASTHS_DIR:-..}"
RT_C="${RT_C:-$FASTHS_DIR/rt/fastrt.c}"
export FASTHS_DIR

TMPDIR_RUN="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_RUN"' EXIT

PASS=0
FAIL=0

pass() {
  PASS=$((PASS + 1))
  printf 'PASS: %s\n' "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  printf 'FAIL: %s -- %s\n' "$1" "$2"
}

check_ll_declares() {
  llfile="$1"
  label="$2"
  bad="$(grep '^declare ' "$llfile" | grep -Ev '@(fast_rt_|llvm\.)' || true)"
  if [ -n "$bad" ]; then
    fail "$label (ll declares)" "disallowed declare: $bad"
    return 1
  fi
  return 0
}

# 1. MirCheck self-test
out_self="$TMPDIR_RUN/selftest.out"
if "$FHS" --selftest-mircheck >"$out_self" 2>&1; then
  if grep -Fq "mircheck selftest: 7/7 rejected as expected" "$out_self"; then
    pass "selftest-mircheck"
  else
    fail "selftest-mircheck" "unexpected output: $(cat "$out_self")"
  fi
else
  fail "selftest-mircheck" "non-zero exit: $(cat "$out_self")"
fi

# 2. ok/ tests at -O0 and -O2
LAMBDA_BIN=""
for src in ok/*.hs; do
  base="$(basename "$src" .hs)"
  exp="ok/$base.out"
  inp="ok/$base.in"
  argsf="ok/$base.args"
  for opt in O0 O2; do
    label="ok/$base (-$opt)"
    exe="$TMPDIR_RUN/${base}_${opt}"
    ll="$exe.ll"
    errf="$TMPDIR_RUN/${base}_${opt}.compile.err"
    outf="$TMPDIR_RUN/${base}_${opt}.run.out"
    if ! "$FHS" "-$opt" "$src" -o "$exe" >"$errf" 2>&1; then
      fail "$label" "compile failed: $(cat "$errf")"
      continue
    fi
    if ! check_ll_declares "$ll" "$label"; then
      continue
    fi
    if [ "$base" = "class" ] && [ "$opt" = "O0" ]; then
      int_defs="$(grep -Ec '^define .*@fh[0-9]+_ClassSupport_API_score_inst_Int\(' "$ll")"
      if [ "$int_defs" -eq 1 ] && ! grep -Eq 'unusedMethod|score_inst_Str|unused (default|Int) method' "$ll"; then
        pass "class specialization emits only used methods and shares repeated calls"
      else
        fail "class specialization" "unexpected method definitions in emitted LLVM"
      fi
    fi
    if [ "$base" = "deriving" ] && [ "$opt" = "O0" ]; then
      eq_defs="$(grep -Ec '^define .*@fh[0-9]+_FastPrelude____inst__DerivingSupport_Models_Tree_a_\(' "$ll")"
      if [ "$eq_defs" -eq 1 ] && ! grep -Eq 'Dormant|HiddenConstructor|show(Prec)?_inst_Deriving_Singleton' "$ll" &&
         grep -Eq '^define internal i64 @fh[0-9]+_FastPrelude_maxBound_inst_DerivingSupport_Models_Age\(\)' "$ll"; then
        pass "derived instances share reachable methods and erase newtype wrappers"
      else
        fail "derived specialization" "unexpected derived methods or newtype representation in LLVM"
      fi
    fi
    if [ "$base" = "float" ] && [ "$opt" = "O0" ]; then
      if grep -q 'fdiv float ' "$ll" && grep -q 'fadd double ' "$ll" &&
         grep -q 'fcmp une double ' "$ll" &&
         ! grep -Eq 'call .*@fast_rt_(f(32|64)_parse|decimal_bits)\(' "$ll"; then
        pass "native float operations and compile-time decimal literals"
      else
        fail "float code generation" "unexpected arithmetic, comparison or literal conversion in emitted LLVM"
      fi
    fi
    extra_args=""
    if [ -f "$argsf" ]; then
      extra_args="$(cat "$argsf")"
    fi
    if [ -f "$inp" ]; then
      # shellcheck disable=SC2086
      TMPDIR="$TMPDIR_RUN" FASTHS_TEST_ENV="hello_env" "$exe" $extra_args <"$inp" >"$outf" 2>"$TMPDIR_RUN/${base}_${opt}.run.err"
      rc=$?
    else
      # shellcheck disable=SC2086
      TMPDIR="$TMPDIR_RUN" FASTHS_TEST_ENV="hello_env" "$exe" $extra_args >"$outf" 2>"$TMPDIR_RUN/${base}_${opt}.run.err"
      rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
      fail "$label" "runtime exit $rc: $(cat "$TMPDIR_RUN/${base}_${opt}.run.err")"
      continue
    fi
    if diff -u "$exp" "$outf" >"$TMPDIR_RUN/${base}_${opt}.diff" 2>&1; then
      pass "$label"
    else
      fail "$label" "output mismatch:\n$(cat "$TMPDIR_RUN/${base}_${opt}.diff")"
    fi
    if [ "$base" = "lambda" ] && [ "$opt" = "O2" ]; then
      LAMBDA_BIN="$exe"
    fi
  done
done

# 3. err/ tests (must fail with expected error substring)
for src in err/*.hs; do
  base="$(basename "$src" .hs)"
  exp_file="err/$base.err"
  exp_str="$(cat "$exp_file" | tr -d '\r\n')"
  label="err/$base"
  outbin="$TMPDIR_RUN/err_${base}"
  errf="$TMPDIR_RUN/err_${base}.stderr"
  first_line="$(head -n 1 "$src")"
  extra_flags=""
  case "$first_line" in
    "-- FLAGS:"*)
      extra_flags="${first_line#-- FLAGS:}"
      ;;
  esac
  # shellcheck disable=SC2086
  if "$FHS" $extra_flags "$src" -o "$outbin" >"$TMPDIR_RUN/err_${base}.stdout" 2>"$errf"; then
    fail "$label" "expected compile failure, but succeeded"
  else
    if grep -Fq "$exp_str" "$errf"; then
      pass "$label"
    else
      fail "$label" "stderr missing '$exp_str'; got: $(cat "$errf")"
    fi
  fi
done

# 4. rt/ tests (runtime traps at -O0 and -O2)
for src in rt/*.hs; do
  base="$(basename "$src" .hs)"
  exp_str="$(cat "rt/$base.err" | tr -d '\r\n')"
  inp="rt/$base.in"
  for opt in O0 O2; do
    label="rt/$base (-$opt)"
    exe="$TMPDIR_RUN/rt_${base}_${opt}"
    ll="$exe.ll"
    cerr="$TMPDIR_RUN/rt_${base}_${opt}.compile.err"
    rerr="$TMPDIR_RUN/rt_${base}_${opt}.run.err"
    if ! "$FHS" "-$opt" "$src" -o "$exe" >"$cerr" 2>&1; then
      fail "$label" "compile failed: $(cat "$cerr")"
      continue
    fi
    if ! check_ll_declares "$ll" "$label"; then
      continue
    fi
    if [ -f "$inp" ]; then
      "$exe" <"$inp" >"$TMPDIR_RUN/rt_${base}_${opt}.run.out" 2>"$rerr"
      rc=$?
    else
      "$exe" >"$TMPDIR_RUN/rt_${base}_${opt}.run.out" 2>"$rerr"
      rc=$?
    fi
    if [ "$rc" -ne 1 ]; then
      fail "$label" "expected exit 1, got $rc (stderr: $(cat "$rerr"))"
    elif grep -Fq "$exp_str" "$rerr"; then
      pass "$label"
    else
      fail "$label" "stderr missing '$exp_str'; got: $(cat "$rerr")"
    fi
  done
done

# 5. No-alloc binary & runtime symbol verification
if [ -n "$LAMBDA_BIN" ] && [ -x "$LAMBDA_BIN" ]; then
  bad_syms="$(nm -D --undefined-only "$LAMBDA_BIN" | grep -E '(^|[[:space:]])(malloc|calloc|realloc|free|mmap|sbrk|brk|memalign|posix_memalign|aligned_alloc|valloc|_Zn)($|@)' || true)"
  if [ -n "$bad_syms" ]; then
    fail "no-alloc/lambda-exe" "allocator symbols found: $bad_syms"
  else
    pass "no-alloc/lambda-exe"
  fi
  if nm "$LAMBDA_BIN" | grep -Eq 'fast_rt_(f32_|f64_|decimal_bits)'; then
    fail "integer-only binary" "unused floating-point runtime linked"
  else
    pass "integer-only binary omits floating-point runtime"
  fi
else
  fail "no-alloc/lambda-exe" "lambda binary not built"
fi

rt_obj="$TMPDIR_RUN/fastrt.o"
if clang -O2 -fno-stack-protector -fno-builtin -c "$RT_C" -o "$rt_obj" 2>"$TMPDIR_RUN/rt.err"; then
  bad_rt="$(nm -u "$rt_obj" | awk '{print $NF}' | grep -Ev '^(write|read|open|close|lseek|_exit|fork|execve|waitpid|environ|__errno_location)$' || true)"
  if [ -n "$bad_rt" ]; then
    fail "no-alloc/fastrt.o" "unexpected external symbols in fastrt.o: $bad_rt"
  else
    pass "no-alloc/fastrt.o"
  fi
else
  fail "no-alloc/fastrt.o" "failed to compile $RT_C: $(cat "$TMPDIR_RUN/rt.err")"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
exit 0
