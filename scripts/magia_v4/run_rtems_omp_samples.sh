#!/usr/bin/env bash
# run_rtems_omp_samples.sh - run the RTEMS OpenMP samples of
# cpu-benchmarks-collection (ports/rtems/test_omp_*) in the QEMU (RTEMS) +
# GVSoC (UMA) flow, one after the other, and print OK / KO for each one.
#
# Each sample is the RTEMS host of the magia-sdk test with the same name. RTEMS
# is built once with all the MAGIA ELFs of BUILD_DIR
# (make rtems MAGIA_BIN_DIR=<build>/bin: each test_omp_<name>.exe embeds its own
# ELF, the samples without an ELF are not built), then the launcher boots each
# test_omp_<name>.exe. OK = launcher rc 0, "[host] TEST PASS" and
# "*** END OF TEST" in the log.
#
# Usage: run_rtems_omp_samples.sh [-b BUILD_DIR] [-t SEC] [-o DIR]
#                                 [--memfd-suffix SUFFIX] [test ...]
#   test         matvec gesummv gesummv_dma mathf axpy axpy_dma offload host_ptr
#                (default: all, in this order; host_ptr only if the build dir has
#                test_omp_host_ptr, i.e. magia-sdk built with omp_tc=llvm23)
#   -b BUILD_DIR magia-sdk build dir of the MAGIA ELFs (default ~/magia-sdk/build_4tile)
#   -t SEC       launcher timeout per test (default 600)
#   -o DIR       logs: <DIR>/rtems.log (make rtems) and <DIR>/<test>.log
#                (default ~/gvsoc/simout/rtems-omp)
#   --memfd-suffix SUFFIX  passed to the launcher: memfds /tmp/magia_uma_SUFFIX,
#                /tmp/magia_csr_SUFFIX (default /tmp/magia_uma, /tmp/magia_csr),
#                e.g. --memfd-suffix "$USER"
# The UBSAN setting of the current RTEMS configuration is kept (no full rebuild),
# and at the end RTEMS is rebuilt with the MAGIA_ELF / MAGIA_BIN_DIR it had before.
# Exit code: 0 if every test is OK, 1 otherwise.

set -u

CBC=${CBC:-$HOME/cpu-benchmarks-collection}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
LAUNCHER=$SCRIPT_DIR/launch_qemu_cheshire_gvsoc_magia_with_elf_loader.py
SAMPLES=$CBC/benchmarks/deps/rtems/build/riscv/rv64imafdc/testsuites/samples
CONFIG_INI=$CBC/benchmarks/deps/rtems/config.ini

build_dir=$HOME/magia-sdk/build_4tile
timeout=600
out=$HOME/gvsoc/simout/rtems-omp

memfd_suffix=

# Long option --memfd-suffix (getopts takes short ones only): taken out first
args=()
while [ $# -gt 0 ]; do
    case $1 in
        --memfd-suffix)
            [ $# -ge 2 ] || { echo "--memfd-suffix needs a value" >&2; exit 2; }
            memfd_suffix=$2; shift 2 ;;
        --memfd-suffix=*) memfd_suffix=${1#*=}; shift ;;
        *) args+=("$1"); shift ;;
    esac
done
set -- ${args[@]+"${args[@]}"}

while getopts "b:t:o:h" opt; do
    case $opt in
        b) build_dir=$OPTARG ;;
        t) timeout=$OPTARG ;;
        o) out=$OPTARG ;;
        *) sed -n '2,/^# Exit code/p' "$0"; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
tests=("$@")
if [ ${#tests[@]} -eq 0 ]; then
    tests=(matvec gesummv gesummv_dma mathf axpy axpy_dma offload)
    # host_ptr exists only in an omp_tc=llvm23 build (64-bit __host pointers)
    [ -f "$build_dir/bin/test_omp_host_ptr" ] && tests+=(host_ptr)
fi

[ -f "$CONFIG_INI" ] || { echo "RTEMS not configured: $CONFIG_INI (make rtems first)" >&2; exit 2; }
mkdir -p "$out"

# Keep UBSAN as configured; remember MAGIA_ELF / MAGIA_BIN_DIR to restore them
ubsan=$(grep -q '^UBSAN_FLAGS = .*fsanitize' "$CONFIG_INI" && echo 1 || echo "")
prev_elf=$(sed -n 's/^MAGIA_ELF_PATH = //p' "$CONFIG_INI")
prev_dir=$(sed -n 's/^MAGIA_BIN_DIR = //p' "$CONFIG_INI")

# One RTEMS build for all the samples
echo "make rtems MAGIA_BIN_DIR=$build_dir/bin (log: $out/rtems.log)"
if ! make -C "$CBC" rtems UBSAN="$ubsan" MAGIA_ELF= MAGIA_BIN_DIR="$build_dir/bin" \
        > "$out/rtems.log" 2>&1; then
    echo "make rtems failed, see $out/rtems.log" >&2
    exit 1
fi

fails=0
for t in "${tests[@]}"; do
    exe=$SAMPLES/test_omp_$t.exe
    log=$out/$t.log
    start=$SECONDS
    if [ ! -f "$exe" ]; then
        # not built: no test_omp_$t in the build dir
        res="KO (not built: no $build_dir/bin/test_omp_$t)"
    else
        # stdin from /dev/null: timeout runs the launcher in a background process
        # group, and QEMU -nographic setting up the terminal would be stopped
        # (SIGTTOU) when the script is started from an interactive shell
        timeout $((timeout + 100)) "$LAUNCHER" --bios "$exe" \
            --timeout "$timeout" ${memfd_suffix:+--memfd-suffix "$memfd_suffix"} \
            < /dev/null > "$log" 2>&1
        rc=$?
        if [ $rc -eq 0 ] && grep -aq '\[host\] TEST PASS' "$log" &&
           grep -aq '\*\*\* END OF TEST' "$log"; then
            res=OK
        else
            res="KO (rc=$rc, see $log)"
        fi
    fi
    [ "$res" = OK ] || fails=$((fails + 1))
    printf '%-10s %-4s %4ss\n' "$t" "$res" $((SECONDS - start))
done

# Restore the previous RTEMS configuration (a missing ELF / dir is dropped)
[ -f "$prev_elf" ] || prev_elf=
[ -d "$prev_dir" ] || prev_dir=
if [ "$prev_elf" != "" ] || [ "$prev_dir" != "" ]; then
    make -C "$CBC" rtems UBSAN="$ubsan" MAGIA_ELF="$prev_elf" MAGIA_BIN_DIR="$prev_dir" \
        > "$out/restore.rtems.log" 2>&1 ||
        echo "RTEMS restore failed, see $out/restore.rtems.log" >&2
fi

echo "---"
echo "$(( ${#tests[@]} - fails ))/${#tests[@]} OK"
[ $fails -eq 0 ]
