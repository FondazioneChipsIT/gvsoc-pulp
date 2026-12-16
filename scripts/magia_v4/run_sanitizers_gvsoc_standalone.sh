#!/usr/bin/env bash
# run_sanitizers_gvsoc_standalone.sh - run the MAGIA mesh tests of magia-sdk on standalone
# GVSoC (magia_v4 target without uma: ELF loader, private L2, no QEMU/RTEMS)
# with the sanitized GVSoC builds, one test after the other, and summarize.
#
# Modes:
#   asan  ASan + UBSan build (~/gvsoc/install-san, build_gvsoc_sanitized.sh asan)
#   tsan  TSan build         (~/gvsoc/install-tsan, build_gvsoc_sanitized.sh tsan)
#   none  normal build       (~/gvsoc/install), reference run
# The GVSoC install must contain the standalone target, i.e. be built with
#   make build TARGETS="$T $T,uma=true"
#   T=magia_v4:n_tiles_x=4,n_tiles_y=4,nb_pulp_cores=8
# (build_gvsoc_sanitized.sh asan|tsan builds these two targets by default)
#
# Usage: run_sanitizers_gvsoc_standalone.sh [options] asan|tsan|none [test ...]
#   no test given: every executable in <build-dir>/bin, except the excluded ones
#   tests given by name are always run, unless excluded with -x
#   ELFs that start Spatz (spatz_init(), e.g. the mgc kernels) are always skipped:
#   the run gives GVSoC no Spatz boot ROM (spatz_romfile), so Spatz never becomes
#   ready and the CV32 polls forever (SKIP spatz in the summary)
# Options:
#   -b, --build-dir DIR   magia-sdk build dir (default ~/magia-sdk/build_mesh_ubsan)
#   -g, --gvrun PATH      gvrun to use (default from the mode)
#   -t, --timeout SEC     per-test timeout (default: asan 900, tsan 1800, none 300)
#   -x, --exclude TEST    skip TEST (repeatable; replaces the default list
#                         DEFAULT_EXCLUDES below, used only without test names):
#                         test_omp_offload needs the host (RTEMS) to start the
#                         tiles; test_narrow_mcast, test_narrow_sync and
#                         test_idma_collective use the NoC collectives, not
#                         modelled by magia_v4 (pulp magia_v4/Readme.md): they
#                         poll forever and end in TIMEOUT
#   -o, --out DIR         logs and summary (default ~/gvsoc/simout/mesh-<mode>)
#       --tiles N         mesh side (default 4)
#       --leaks           ASan mode: enable LeakSanitizer on GVSoC (off by default:
#                         the 1 GB L2 allocated at start and never freed makes it fail)
#   -n, --dry-run         print the commands only
#   -h, --help
#
# Per test: <out>/<test>.log (make + GVSoC output; UBSan/ASan reports go to
# stderr, so they are in it), TSan reports in <out>/tsan-<test>.<pid>.
# Summary in <out>/summary.txt. A test is OK when make returns 0 and no
# sanitizer report is found. Exit code: 0 if every test is OK, 1 otherwise.

set -u

MAGIA_SDK=${MAGIA_SDK:-$HOME/magia-sdk}
GVSOC=${GVSOC:-$HOME/gvsoc}

usage() { sed -n '2,/^$/{s/^# \{0,1\}//;p}' "$0"; }

build_dir=$MAGIA_SDK/build_mesh_ubsan
gvrun=""
tmo=""
out=""
tiles=4
leaks=0
dry=0
# Skipped when no test is named (see -x in the help)
DEFAULT_EXCLUDES=(test_omp_offload test_narrow_mcast test_narrow_sync test_idma_collective)
excludes=()
excl_set=0
# Spatz: spatz_init() (targets/magia/include/utils/magia_spatz_utils.h) waits for
# SPATZ_READY printing this message, the only trace of the inline function in the ELF
has_spatz() { grep -aqF '[CV32] Waiting for Spatz to be ready' "$1"; }
mode=""
tests=()

while [ $# -gt 0 ]; do
    case "$1" in
        -b|--build-dir) build_dir=$2; shift 2 ;;
        -g|--gvrun)     gvrun=$2; shift 2 ;;
        -t|--timeout)   tmo=$2; shift 2 ;;
        -x|--exclude)   excludes+=("$2"); excl_set=1; shift 2 ;;
        -o|--out)       out=$2; shift 2 ;;
        --tiles)        tiles=$2; shift 2 ;;
        --leaks)        leaks=1; shift ;;
        -n|--dry-run)   dry=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        -*)             echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)              if [ -z "$mode" ]; then mode=$1; else tests+=("$1"); fi; shift ;;
    esac
done
[ $excl_set -eq 1 ] || [ ${#tests[@]} -gt 0 ] || excludes=("${DEFAULT_EXCLUDES[@]}")

case "$mode" in
    asan) inst=install-san;  def_tmo=900 ;;
    tsan) inst=install-tsan; def_tmo=1800 ;;
    none) inst=install;      def_tmo=300 ;;
    *)    echo "mode must be asan, tsan or none" >&2; usage >&2; exit 2 ;;
esac
gvrun=${gvrun:-$GVSOC/$inst/bin/gvrun}
tmo=${tmo:-$def_tmo}
out=${out:-$GVSOC/simout/mesh-$mode}
build_dir=$(readlink -f "$build_dir")
target="magia_v4:n_tiles_x=${tiles},n_tiles_y=${tiles},nb_pulp_cores=8"

# Checks: gvrun, standalone target built in that install, tests
if [ ! -x "$gvrun" ]; then
    echo "gvrun not found: $gvrun (build it with make build ...)" >&2; exit 2
fi
inst_dir=$(dirname "$(dirname "$(readlink -f "$gvrun")")")
tree_lib="$inst_dir/lib/libplatform_tree_${target//[:,]/_}.so"
tree_lib=${tree_lib//=/_}
if [ ! -f "$tree_lib" ]; then
    echo "standalone target $target not built in $inst_dir" >&2
    echo "  (missing $(basename "$tree_lib")): make build TARGETS=\"\$T \$T,uma=true\"" >&2
    exit 2
fi
if [ ${#tests[@]} -eq 0 ]; then
    for f in "$build_dir"/bin/*; do
        [ -f "$f" ] && [ -x "$f" ] && tests+=("$(basename "$f")")
    done
fi
if [ ${#tests[@]} -eq 0 ]; then
    echo "no test found in $build_dir/bin" >&2; exit 2
fi

# TSan under WSL: the gcc 13 runtime needs the ASLR disabled
setarch=()
if [ "$mode" = tsan ] && grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
    setarch=(setarch -R)
fi

# Sanitizer options, as the QEMU launcher
unset ASAN_OPTIONS UBSAN_OPTIONS TSAN_OPTIONS
if [ "$mode" = asan ]; then
    # verify_asan_link_order=0: stdbuf (below) preloads libstdbuf before the ASan
    # runtime, which would otherwise refuse to start
    export ASAN_OPTIONS="detect_odr_violation=0:detect_leaks=$leaks:halt_on_error=1:verify_asan_link_order=0"
    # suppressions of the GVSoC vptr false positives (wire ports), see the file
    supp=$(dirname "$(readlink -f "$0")")/ubsan_gvsoc.supp
    export UBSAN_OPTIONS="print_stacktrace=1"
    [ -f "$supp" ] && UBSAN_OPTIONS+=":suppressions=$supp"
fi

mkdir -p "$out"
summary=$out/summary.txt
[ $dry -eq 1 ] || : > "$summary"
echo "mode=$mode gvrun=$gvrun build=$build_dir timeout=${tmo}s out=$out" | { [ $dry -eq 1 ] && cat || tee -a "$summary"; }

n_ok=0; n_ko=0; n_skip=0
for t in "${tests[@]}"; do
    skip=0
    for e in "${excludes[@]}"; do [ "$t" = "$e" ] && skip=1; done
    if [ ! -x "$build_dir/bin/$t" ] || [ ! -f "$build_dir/bin/$t" ]; then
        echo "$t: not found in $build_dir/bin" >&2; skip=1
    fi
    if [ $skip -eq 0 ] && has_spatz "$build_dir/bin/$t"; then
        skip=1
        if [ $dry -eq 1 ]; then echo "$t: SKIP spatz"
        else printf '%-24s %-8s (Spatz: no boot ROM given to GVSoC)\n' "$t" SKIP | tee -a "$summary"; fi
    fi
    if [ $skip -eq 1 ]; then n_skip=$((n_skip+1)); continue; fi

    log=$out/$t.log
    work=$out/work/$t
    if [ "$mode" = tsan ]; then
        rm -f "$out"/tsan-"$t".*
        export TSAN_OPTIONS="exitcode=0:halt_on_error=0:history_size=7:second_deadlock_stack=1:log_path=$out/tsan-$t"
    fi
    # timeout runs the command in its own process group: on expiry it kills
    # make, gvrun and GVSoC together. stdbuf: GVSoC stdout to a file is block
    # buffered and would be lost when the test is killed
    cmd=(timeout -k 10 "$tmo" "${setarch[@]}" stdbuf -o0 -e0 make -C "$MAGIA_SDK" run test="$t" platform=gvsoc
         tiles="$tiles" CMAKE_BUILDDIR="$build_dir" GVRUN="$gvrun"
         GVRUN_COMMON_ARGS="--work-dir $work --trace-level=trace --trace=kill-module")
    if [ $dry -eq 1 ]; then printf '%q ' "${cmd[@]}"; echo; continue; fi

    start=$(date +%s)
    "${cmd[@]}" > "$log" 2>&1
    rc=$?
    secs=$(( $(date +%s) - start ))

    ubsan=$(grep -c 'runtime error' "$log")
    asan=$(grep -c 'ERROR: AddressSanitizer' "$log")
    tsan=$(cat "$out"/tsan-"$t".* 2>/dev/null | grep -c 'WARNING: ThreadSanitizer')
    # MAGIA guest: UBSan runtime of magia-sdk (make build ubsan=1) and trap handler
    magia=$(grep -c '^UBSan: .*(hart [0-9]*)' "$log")
    trap=$(grep -c '\[MAGIA trap\]' "$log")
    if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then res=TIMEOUT
    elif [ $rc -ne 0 ] || [ $trap -gt 0 ]; then res=FAIL
    elif [ $((ubsan + asan + tsan + magia)) -gt 0 ]; then res=REPORTS
    else res=OK; fi
    [ $res = OK ] && n_ok=$((n_ok+1)) || n_ko=$((n_ko+1))
    printf '%-24s %-8s rc=%-3s ubsan=%-3s asan=%-3s tsan=%-3s magia_ubsan=%-3s trap=%-2s %5ss\n' \
        "$t" "$res" "$rc" "$ubsan" "$asan" "$tsan" "$magia" "$trap" "$secs" | tee -a "$summary"
done

[ $dry -eq 1 ] && exit 0
echo "OK=$n_ok not OK=$n_ko skipped=$n_skip (logs in $out)" | tee -a "$summary"
[ $n_ko -eq 0 ]
