#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

PY="$SRC/mayhem/build/pyfastx_python"
[ -x "$PY" ] || { echo "missing $PY (mayhem/build.sh builds it)" >&2; exit 2; }

# Run every upstream unittest module (pyfaidx comes from the python3-pyfaidx apt package, see the Dockerfile)
# plus mayhem/test_known.py (known-answer tests), in a scratch copy: the tests write .fxi index files
# next to their data.
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cp -r "$SRC/tests" "$W/tests"
mkdir "$W/src" && cp "$SRC/src/version.h" "$W/src/version.h"   # test_fasta.test_module reads it
cp "$SRC/mayhem/test_known.py" "$W/tests/test_known.py"
cd "$W"
# One upstream test is left out: test_sequence.test_seq_by_index indexes pyfaidx with a negative number, which the
# Debian pyfaidx 0.8.1.3 rejects (islice) -- the oracle's reference library breaks, not pyfastx.
NAMES=$("$PY" - <<'PYEOF'
import unittest
def walk(s):
    for t in s:
        if isinstance(t, unittest.TestSuite):
            yield from walk(t)
        else:
            yield t.id()
mods = "test_fasta test_fakeys test_fastq test_fastx test_fqkeys test_read test_sequence test_sequence_error test_known".split()
suite = unittest.defaultTestLoader.loadTestsFromNames(["tests." + m for m in mods])
print(" ".join(i for i in walk(suite) if not i.endswith("SequenceTest.test_seq_by_index")))
PYEOF
)
[ -n "$NAMES" ] || { echo "no tests collected" >&2; exit 2; }
OUT=$("$PY" -m unittest -v $NAMES 2>&1)
rc=$?
echo "$OUT" | tail -40

ran=$(echo "$OUT" | sed -n 's/^Ran \([0-9]*\) test.*/\1/p' | tail -1)
ran=${ran:-0}
failed=0; skipped=0
line=$(echo "$OUT" | grep -E '^(OK|FAILED)' | tail -1)
n=$(echo "$line" | sed -n 's/.*failures=\([0-9]*\).*/\1/p'); failed=$((failed + ${n:-0}))
n=$(echo "$line" | sed -n 's/.*errors=\([0-9]*\).*/\1/p');   failed=$((failed + ${n:-0}))
n=$(echo "$line" | sed -n 's/.*skipped=\([0-9]*\).*/\1/p');  skipped=${n:-0}
# no "Ran N tests" line at all (crash / neutered interpreter) is a failure, not a pass
if [ "$ran" -eq 0 ] || { [ "$rc" -ne 0 ] && [ "$failed" -eq 0 ]; }; then failed=$((failed + 1)); fi
passed=$((ran - failed - skipped)); [ "$passed" -ge 0 ] || passed=0
cd "$SRC"
emit_ctrf "unittest" "$passed" "$failed" "$skipped"
