#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# pyfastx is a CPython extension. Instead of a shared module we link its C sources statically into
# an embedded-Python libFuzzer harness (mayhem/fuzz_pyfastx.c); the project objects are built with
# $SANITIZER_FLAGS + $DEBUG_FLAGS. zlib and sqlite3 come from apt (-dev packages, uninstrumented);
# zran.c (indexed_gzip 1.10.3, which setup.py would download) is cached in /opt/toolchains/deps.
ZRAN_DIR=/opt/toolchains/deps/indexed_gzip-1.10.3/src/indexed_gzip
[ -f "$ZRAN_DIR/zran.c" ] || { echo "missing $ZRAN_DIR (the Dockerfile caches it)" >&2; exit 1; }
PYCFG=python3-config
PY_INC=$($PYCFG --includes)
PY_LIBS=$($PYCFG --ldflags --embed)
B="$SRC/mayhem/build"
mkdir -p "$B/san" "$B/fz" "$B/norm"
COMMON="-O1 -Wno-unused-result -D_FILE_OFFSET_BITS=64 -D_LFS64_LARGEFILE -D_LARGEFILE64_SOURCE -I$SRC/src -I$ZRAN_DIR $PY_INC"
SRCS="$(ls "$SRC"/src/*.c) $ZRAN_DIR/zran.c $ZRAN_DIR/zran_file_util.c"

# generate the embedded drivers source
python3 - "$SRC/mayhem/drivers.py" "$B/drivers_py.h" <<'PYEOF'
import sys, json
src = open(sys.argv[1]).read()
open(sys.argv[2], "w").write("#define DRIVERS_PY " + json.dumps(src) + "\n")
PYEOF

# project objects: with libFuzzer coverage (fuzzer binaries) and without (standalone reproducers)
objs_fz=""; objs_st=""
for f in $SRCS; do
  o=$(basename "$f" .c).o
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $COMMON -fsanitize=fuzzer-no-link -c "$f" -o "$B/fz/$o" &
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $COMMON -c "$f" -o "$B/san/$o" &
  objs_fz="$objs_fz $B/fz/$o"; objs_st="$objs_st $B/san/$o"
  while [ "$(jobs -rp | wc -l)" -ge "$MAYHEM_JOBS" ]; do wait -n; done
done
wait
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$B/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$B/standalone_main.o"

i=0
for t in fastq fasta gz fastx fxi; do
  i=$((i+1))
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $COMMON -DTARGET=$i -I"$B" -fsanitize=fuzzer-no-link -c "$SRC/mayhem/fuzz_pyfastx.c" -o "$B/h_fz_$t.o"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $COMMON -DTARGET=$i -I"$B" -c "$SRC/mayhem/fuzz_pyfastx.c" -o "$B/h_st_$t.o"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$B/h_fz_$t.o" $objs_fz "$B/lsan_off.o" \
      $PY_LIBS -lsqlite3 -lz -lm -o "/mayhem/fuzz_$t"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS "$B/standalone_main.o" "$B/h_st_$t.o" $objs_st "$B/lsan_off.o" \
      $PY_LIBS -lsqlite3 -lz -lm -o "/mayhem/fuzz_$t-standalone"
done

# 3) test runner: a python with pyfastx built in, NORMAL flags (no sanitizers), used by mayhem/test.sh
for f in $SRCS "$SRC/mayhem/pyfastx_python.c"; do
  o=$(basename "$f" .c).o
  $CC -O2 $COVERAGE_FLAGS -Wno-unused-result -D_FILE_OFFSET_BITS=64 -D_LFS64_LARGEFILE -D_LARGEFILE64_SOURCE \
      -I"$SRC/src" -I"$ZRAN_DIR" $PY_INC -c "$f" -o "$B/norm/$o" &
  while [ "$(jobs -rp | wc -l)" -ge "$MAYHEM_JOBS" ]; do wait -n; done
done
wait
$CC $COVERAGE_FLAGS "$B"/norm/*.o $PY_LIBS -lsqlite3 -lz -lm -o "$B/pyfastx_python"
