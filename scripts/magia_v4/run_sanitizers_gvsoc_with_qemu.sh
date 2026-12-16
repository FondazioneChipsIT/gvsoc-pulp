#!/usr/bin/env bash
# run_sanitizers_gvsoc_with_qemu.sh - run the MAGIA tests in the full QEMU (RTEMS) +
# GVSoC (UMA) flow, one after the other, with the sanitizers, and summarize.
#
# Every mesh test of magia-sdk is embedded in the RTEMS sample test_elf_loader
# (make rtems MAGIA_ELF=<elf>), which loads it into the shared L2 and starts the
# tiles; the run ends when GVSoC exits (launcher --end-on-gvsoc-exit). The
# OpenMP tests (test_omp_<X>) are run with their own RTEMS sample, the host that
# offloads the target regions (cpu-benchmarks-collection
# target/cheshire/ports/rtems/test_omp_<X>, built by make rtems when MAGIA_ELF
# is named test_omp_<X>); an OpenMP ELF without its sample is skipped (under
# test_elf_loader nobody offloads and the tiles wait forever).
#
# Modes (simulators):
#   asan  ASan + UBSan on QEMU and GVSoC (launcher --sanitize: ~/qemu/build-san,
#         ~/gvsoc/install-san)
#   tsan  TSan on QEMU and GVSoC (launcher --tsan both: ~/qemu/build-tsan,
#         ~/gvsoc/install-tsan)
#   none  normal simulators (~/qemu/build, ~/gvsoc/install)
# Guest code, in every mode: UBSan on RTEMS (make rtems UBSAN=1) and on MAGIA
# (ELFs of a magia-sdk build made with ubsan=1, default build_mesh_ubsan).
# ASan does not exist for the guest code (RTEMS, MAGIA).
# The GVSoC install must contain the target $T,uma=true:
#   make build TARGETS="$T $T,uma=true"
#   T=magia_v4:n_tiles_x=4,n_tiles_y=4,nb_pulp_cores=8
# (build_gvsoc_sanitized.sh asan|tsan builds these two targets by default)
#
# Usage: run_sanitizers_gvsoc_with_qemu.sh [options] asan|tsan|none [test ...]
#   no test given: every executable in <build-dir>/bin, except DEFAULT_EXCLUDES;
#   tests given by name are always run, unless excluded with -x
#   ELFs that start Spatz (spatz_init(), e.g. the mgc kernels) are always skipped:
#   the launcher gives GVSoC no Spatz boot ROM (spatz_romfile), so Spatz never
#   becomes ready and the CV32 polls forever (SKIP spatz in the summary)
# Options:
#   -b, --build-dir DIR   magia-sdk build dir of the MAGIA ELFs
#                         (default ~/magia-sdk/build_mesh_ubsan, made with
#                         make build tiles=4 spatz=0 ubsan=1 CMAKE_BUILDDIR=...)
#   -t, --timeout SEC     per-test QEMU timeout of the launcher
#                         (default: asan 900, tsan 3600, none 300)
#   -x, --exclude TEST    skip TEST (repeatable; replaces DEFAULT_EXCLUDES)
#       --no-omp          skip the OpenMP tests: every test_omp_<X> and every ELF
#                         with OpenMP kernels (__omp_offloading_* functions)
#       --no-guest-ubsan  build RTEMS without UBSan (make rtems UBSAN=); changing
#                         UBSAN rebuilds the whole RTEMS (~1500 files)
#       --keep-rtems      at the end, leave RTEMS built with the last test's ELF
#                         (default: rebuild it with the MAGIA_ELF and
#                         MAGIA_BIN_DIR it had before)
#   -o, --out DIR         logs and summary (default ~/gvsoc/simout/qemu-<mode>)
#   -n, --dry-run         print the commands only
#   -h, --help
#
# Per test: <out>/<test>.rtems.log (make rtems) and <out>/<test>.log (launcher,
# with the RTEMS console, GVSoC and MAGIA output). Summary in <out>/summary.txt,
# one line per test:
#   rc          launcher exit code (GVSoC one for test_elf_loader, RTEMS one for
#               the OpenMP samples; 124 = timeout)
#   host_ubsan  UBSan errors of GVSoC + QEMU (launcher stderr copies)
#   asan, tsan  ASan/LSan and TSan reports of the simulators
#   rtems_ubsan, magia_ubsan  UBSan reports of the guest code
#   trap        MAGIA trap handler reports
# A test is OK when it passes (no error count > 0, no FAIL, PASS for the OpenMP
# test, rc 0, no trap) and no sanitizer reports anything; REPORTS when it passes
# with sanitizer reports. Exit code: 0 if every test is OK, 1 otherwise.
# One run at a time: the memfds of the launcher have fixed paths.

set -u

MAGIA_SDK=${MAGIA_SDK:-$HOME/magia-sdk}
GVSOC=${GVSOC:-$HOME/gvsoc}
CBC=${CBC:-$HOME/cpu-benchmarks-collection}
# The launcher sits next to this script (pulp/scripts/magia_v4), also when the
# script is run through a symlink
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
LAUNCHER=${LAUNCHER:-$SCRIPT_DIR/launch_qemu_cheshire_gvsoc_magia_with_elf_loader.py}
SAMPLES=$CBC/benchmarks/deps/rtems/build/riscv/rv64imafdc/testsuites/samples
CONFIG_INI=$CBC/benchmarks/deps/rtems/config.ini
TARGET="magia_v4:n_tiles_x=4,n_tiles_y=4,nb_pulp_cores=8,uma=true"

# Skipped when no test is named: test_narrow_mcast, test_narrow_sync and
# test_idma_collective use the NoC collectives, not modelled by magia_v4 (they
# poll forever)
DEFAULT_EXCLUDES=(test_narrow_mcast test_narrow_sync test_idma_collective)
# MAGIA ELFs run with their own RTEMS sample instead of test_elf_loader: every
# test_omp_<X> with a sample of the same name in ports/rtems
RTEMS_PORTS=$CBC/target/cheshire/ports/rtems
own_sample() {
    case "$1" in test_omp_*) [ -d "$RTEMS_PORTS/$1" ] && echo "$1" ;; esac
}

usage() { sed -n '2,/^$/{s/^# \{0,1\}//;p}' "$0"; }

build_dir=$MAGIA_SDK/build_mesh_ubsan
tmo=""; out=""; dry=0; no_omp=0; guest_ubsan=1; keep_rtems=0
excludes=(); excl_set=0; mode=""; tests=()

while [ $# -gt 0 ]; do
    case "$1" in
        -b|--build-dir)   build_dir=$2; shift 2 ;;
        -t|--timeout)     tmo=$2; shift 2 ;;
        -x|--exclude)     excludes+=("$2"); excl_set=1; shift 2 ;;
        --no-omp)         no_omp=1; shift ;;
        --no-guest-ubsan) guest_ubsan=0; shift ;;
        --keep-rtems)     keep_rtems=1; shift ;;
        -o|--out)         out=$2; shift 2 ;;
        -n|--dry-run)     dry=1; shift ;;
        -h|--help)        usage; exit 0 ;;
        -*)               echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)                if [ -z "$mode" ]; then mode=$1; else tests+=("$1"); fi; shift ;;
    esac
done
[ $excl_set -eq 1 ] || [ ${#tests[@]} -gt 0 ] || excludes=("${DEFAULT_EXCLUDES[@]}")

case "$mode" in
    asan) san_opt=(--sanitize);   inst=install-san;  qemu=$HOME/qemu/build-san;  def_tmo=900 ;;
    tsan) san_opt=(--tsan both);  inst=install-tsan; qemu=$HOME/qemu/build-tsan; def_tmo=3600 ;;
    none) san_opt=();             inst=install;      qemu=$HOME/qemu/build;      def_tmo=300 ;;
    *)    echo "mode must be asan, tsan or none" >&2; usage >&2; exit 2 ;;
esac
tmo=${tmo:-$def_tmo}
out=${out:-$GVSOC/simout/qemu-$mode}
build_dir=$(readlink -f "$build_dir")
ubsan_val=$([ $guest_ubsan -eq 1 ] && echo 1 || echo "")

# Checks: simulators, UMA target in the GVSoC install, launcher, ELFs
err=0
[ -x "$qemu/qemu-system-riscv64" ] || { echo "QEMU not found: $qemu/qemu-system-riscv64" >&2; err=1; }
tree_lib="$GVSOC/$inst/lib/libplatform_tree_${TARGET//[:,=]/_}.so"
[ -f "$tree_lib" ] || { echo "target $TARGET not built in $GVSOC/$inst" >&2
    echo "  (missing $(basename "$tree_lib")): make build TARGETS=\"\$T \$T,uma=true\"" >&2; err=1; }
[ -x "$LAUNCHER" ] || { echo "launcher not found: $LAUNCHER" >&2; err=1; }
[ -f "$CONFIG_INI" ] || { echo "RTEMS not configured: $CONFIG_INI (make rtems first)" >&2; err=1; }
[ $err -eq 0 ] || exit 2

if [ ${#tests[@]} -eq 0 ]; then
    for f in "$build_dir"/bin/*; do
        [ -f "$f" ] && [ -x "$f" ] && tests+=("$(basename "$f")")
    done
fi
[ ${#tests[@]} -gt 0 ] || { echo "no test found in $build_dir/bin" >&2; exit 2; }

# OpenMP kernels: FUNC symbols __omp_offloading_* (as gen_magia_omp_entries.py);
# the section omp_offloading_entries is in every ELF, often empty
has_omp() { readelf -sW "$1" 2>/dev/null | grep -q ' FUNC .* __omp_offloading_'; }
# Spatz: spatz_init() (targets/magia/include/utils/magia_spatz_utils.h) waits for
# SPATZ_READY printing this message, the only trace of the inline function in the ELF
has_spatz() { grep -aqF '[CV32] Waiting for Spatz to be ready' "$1"; }

# State of RTEMS before the suite, restored at the end
prev_elf=$(sed -n 's/^MAGIA_ELF_PATH = //p' "$CONFIG_INI")
prev_dir=$(sed -n 's/^MAGIA_BIN_DIR = //p' "$CONFIG_INI")   # OpenMP samples
prev_ubsan=$(sed -n 's/^UBSAN_FLAGS = //p' "$CONFIG_INI")

mkdir -p "$out"
summary=$out/summary.txt
[ $dry -eq 1 ] || : > "$summary"
hdr="mode=$mode guest_ubsan=$guest_ubsan build=$build_dir timeout=${tmo}s out=$out"
if [ $dry -eq 1 ]; then echo "$hdr"; else echo "$hdr" | tee -a "$summary"; fi
prev_on=$([ -n "$prev_ubsan" ] && echo 1 || echo 0)
if [ "$prev_on" != "$guest_ubsan" ]; then
    echo "note: RTEMS UBSAN changes ($prev_on -> $guest_ubsan): the first make rtems rebuilds all RTEMS"
fi

n_ok=0; n_ko=0; n_skip=0
for t in "${tests[@]}"; do
    elf=$build_dir/bin/$t
    skip=0
    for e in "${excludes[@]}"; do [ "$t" = "$e" ] && skip=1; done
    if [ ! -f "$elf" ] || [ ! -x "$elf" ]; then echo "$t: not found in $build_dir/bin" >&2; skip=1; fi
    own=$(own_sample "$t")
    if [ $skip -eq 0 ] && [ $no_omp -eq 1 ] && { [ -n "$own" ] || has_omp "$elf"; }; then skip=1; fi
    if [ $skip -eq 0 ] && [ -z "$own" ] && has_omp "$elf"; then
        skip=1
        if [ $dry -eq 1 ]; then echo "$t: SKIP omp (no RTEMS sample)"
        else printf '%-24s %-8s (OpenMP: no RTEMS sample %s)\n' "$t" SKIP "$RTEMS_PORTS/$t" | tee -a "$summary"; fi
    fi
    if [ $skip -eq 0 ] && has_spatz "$elf"; then
        skip=1
        if [ $dry -eq 1 ]; then echo "$t: SKIP spatz"
        else printf '%-24s %-8s (Spatz: no boot ROM in the UMA flow)\n' "$t" SKIP | tee -a "$summary"; fi
    fi
    if [ $skip -eq 1 ]; then n_skip=$((n_skip+1)); continue; fi

    sample=${own:-test_elf_loader}
    exe=$SAMPLES/$sample.exe
    end_opt=()
    [ "$sample" = test_elf_loader ] && end_opt=(--end-on-gvsoc-exit)
    rcmd=(make -C "$CBC" rtems UBSAN="$ubsan_val" MAGIA_ELF="$elf")
    # timeout: safety net above the launcher one (it kills the whole group);
    # stdbuf: keep the output of the simulators when they are stopped
    # --report-tag: the test name in the report files (~/gvsoc/simout/tsan-gvsoc-<test>.<pid>, ...)
    lcmd=(timeout -k 30 $((tmo + 300)) stdbuf -o0 -e0 "$LAUNCHER" --bios "$exe"
          --timeout "$tmo" "${san_opt[@]}" "${end_opt[@]}" --report-tag "$t")
    if [ $dry -eq 1 ]; then
        printf '%q ' "${rcmd[@]}"; echo; printf '%q ' "${lcmd[@]}"; echo; continue
    fi

    log=$out/$t.log
    start=$(date +%s)
    if ! "${rcmd[@]}" > "$out/$t.rtems.log" 2>&1; then
        n_ko=$((n_ko+1))
        printf '%-24s %-8s (see %s)\n' "$t" BUILD_KO "$out/$t.rtems.log" | tee -a "$summary"
        continue
    fi
    # stdin from /dev/null: timeout runs the launcher in a background process
    # group; QEMU -nographic would set up the terminal and the whole group would
    # be stopped by SIGTTOU when the script runs from a terminal
    (cd "$GVSOC" && "${lcmd[@]}") < /dev/null > "$log" 2>&1
    rc=$?
    secs=$(( $(date +%s) - start ))

    # Simulators: UBSan errors from the launcher stderr copies, ASan/LSan and TSan
    # reports from the files the launcher lists (warnings are not counted)
    host_ubsan=$(sed -n 's/.*stderr copy .*: \([0-9]*\) UBSan runtime error.*/\1/p' "$log" | awk '{s+=$1} END{print s+0}')
    reports=$(sed -n 's/^\[launcher\]   //p' "$log")
    asan=0; tsan=0
    for r in $reports; do
        [ -f "$r" ] || continue
        asan=$((asan + $(grep -c 'ERROR: AddressSanitizer\|ERROR: LeakSanitizer' "$r")))
        tsan=$((tsan + $(grep -c 'WARNING: ThreadSanitizer' "$r")))
    done
    asan=$((asan + $(grep -c 'ERROR: AddressSanitizer\|ERROR: LeakSanitizer' "$log")))
    # Guest: RTEMS (ubsanmin, printk) and MAGIA (magia-sdk ubsan_minimal.c, trap.c)
    rtems_ubsan=$(grep -c 'UBSan: .*(cpu [0-9]*)' "$log")
    magia_ubsan=$(grep -c 'UBSan: .*(hart [0-9]*)' "$log")
    trap=$(grep -c '\[MAGIA trap\]' "$log")
    # Test result: error counts, FAIL lines, PASS line of the OpenMP test
    errors=$(grep -ciE '(number of errors|n\. errors)[: ]+[1-9]|with [1-9][0-9]* errors|test fail|\] FAIL' "$log")
    passed=1
    [ $errors -eq 0 ] || passed=0
    # own RTEMS sample: "*** END OF TEST <name> ***" only on success; matched without
    # the leading "*** ", which the GVSoC output can split from the rest of the line
    # (as it can split "[host] TEST PASS")
    [ "$sample" = test_elf_loader ] || grep -aq 'END OF TEST' "$log" || passed=0
    # test_elf_loader: the line "[RTEMS] MAGIA started, entry=..." (its prefix can
    # also be split by the GVSoC output)
    [ "$sample" != test_elf_loader ] || grep -q 'MAGIA started, entry=' "$log" || passed=0

    if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then res=TIMEOUT
    elif [ $rc -ne 0 ] || [ $trap -gt 0 ] || [ $passed -eq 0 ]; then res=FAIL
    elif [ $((host_ubsan + asan + tsan + rtems_ubsan + magia_ubsan)) -gt 0 ]; then res=REPORTS
    else res=OK; fi
    [ $res = OK ] && n_ok=$((n_ok+1)) || n_ko=$((n_ko+1))
    printf '%-22s %-8s rc=%-3s host_ubsan=%-3s asan=%-2s tsan=%-2s rtems_ubsan=%-2s magia_ubsan=%-3s trap=%-2s %5ss\n' \
        "$t" "$res" "$rc" "$host_ubsan" "$asan" "$tsan" "$rtems_ubsan" "$magia_ubsan" "$trap" "$secs" \
        | tee -a "$summary"
done

[ $dry -eq 1 ] && exit 0
echo "OK=$n_ok not OK=$n_ko skipped=$n_skip (logs in $out)" | tee -a "$summary"

# Restore the MAGIA ELF / MAGIA_BIN_DIR RTEMS had before (UBSAN kept as in the
# suite: changing it rebuilds all RTEMS); a missing ELF or dir is dropped
if [ $keep_rtems -eq 0 ] && { [ -n "$prev_elf" ] || [ -n "$prev_dir" ]; }; then
    [ -z "$prev_elf" ] || [ -f "$prev_elf" ] ||
        { echo "note: the previous MAGIA_ELF ($prev_elf) no longer exists"; prev_elf=; }
    [ -z "$prev_dir" ] || [ -d "$prev_dir" ] ||
        { echo "note: the previous MAGIA_BIN_DIR ($prev_dir) no longer exists"; prev_dir=; }
    if [ -n "$prev_elf" ] || [ -n "$prev_dir" ]; then
        echo "restoring RTEMS: make rtems UBSAN=$ubsan_val MAGIA_ELF=$prev_elf MAGIA_BIN_DIR=$prev_dir"
        make -C "$CBC" rtems UBSAN="$ubsan_val" MAGIA_ELF="$prev_elf" MAGIA_BIN_DIR="$prev_dir" \
            > "$out/restore.rtems.log" 2>&1 \
            || echo "RTEMS restore failed, see $out/restore.rtems.log" >&2
    else
        echo "note: RTEMS keeps the last test's ELF"
    fi
fi
[ $n_ko -eq 0 ]
