#!/usr/bin/env bash
# build_gvsoc_sanitized.sh - build GVSoC with the sanitizers, using the
# unmodified top-level gvsoc Makefile (no SANITIZE variable needed there).
#
#   asan  ASan + UBSan (diagnostic mode, no trap) -> build-san / install-san
#   tsan  TSan                                    -> build-tsan / install-tsan
#
# These are the dirs used by the launcher (--sanitize / --tsan),
# run_sanitizers_gvsoc_standalone.sh and run_sanitizers_gvsoc_with_qemu.sh.
#
# Usage: build_gvsoc_sanitized.sh [-g GVSOC_DIR] [-j N] [-n] asan|tsan [TARGET ...]
#   TARGET        gvsoc targets (default: the magia_v4 4x4 target, standalone and
#                 uma=true)
#   -g GVSOC_DIR  gvsoc repository (default ~/gvsoc)
#   -j N          parallel build jobs (default: the Makefile CMAKE_FLAGS, -j 16)
#   -n            print the command, do not run it
# Extra compiler flags can be added with SAN_EXTRA_FLAGS (e.g.
# SAN_EXTRA_FLAGS=-fno-sanitize=vptr).
#
# How: the flags go through CFLAGS / CXXFLAGS / LDFLAGS, which CMake reads only
# at the FIRST configure of a build dir (CMAKE_C_FLAGS, CMAKE_CXX_FLAGS and the
# EXE / SHARED / MODULE linker flags). If an existing build dir was configured
# with other flags the script stops: remove that build dir and run it again.
# gvrun / config_tree are configured with the same environment but are pure
# Python, so they are not instrumented.
# Under WSL (kernel 6.x, high mmap ASLR entropy) the gcc 13 TSan runtime aborts
# with "unexpected memory mapping": the TSan build runs under 'setarch -R'
# (the launcher runs the TSan GVSoC the same way).

set -eu

gvsoc_dir=$HOME/gvsoc
jobs=
dry=0

usage() { sed -n '2,29p' "$0"; exit "${1:-2}"; }

while getopts "g:j:nh" opt; do
    case $opt in
        g) gvsoc_dir=$OPTARG ;;
        j) jobs=$OPTARG ;;
        n) dry=1 ;;
        h) usage 0 ;;
        *) usage ;;
    esac
done
shift $((OPTIND - 1))
[ $# -ge 1 ] || usage
mode=$1; shift

T=magia_v4:n_tiles_x=4,n_tiles_y=4,nb_pulp_cores=8
targets=${*:-"$T $T,uma=true"}

is_wsl() { tr A-Z a-z < /proc/sys/kernel/osrelease 2>/dev/null | grep -q microsoft; }

setarch=()
case $mode in
    asan)
        builddir=build-san; installdir=install-san
        san=-fsanitize=address,undefined ;;
    tsan)
        builddir=build-tsan; installdir=install-tsan
        san=-fsanitize=thread
        if is_wsl; then setarch=(setarch -R); fi ;;
    *) echo "unknown mode '$mode' (asan or tsan)" >&2; usage ;;
esac

cflags="-fno-omit-frame-pointer $san${SAN_EXTRA_FLAGS:+ $SAN_EXTRA_FLAGS}"
ldflags=$san

[ -f "$gvsoc_dir/Makefile" ] || { echo "no gvsoc Makefile in $gvsoc_dir" >&2; exit 2; }

# CMake ignores CFLAGS / CXXFLAGS on an already configured build dir: check that
# the cached flags are the ones requested
cache=$gvsoc_dir/$builddir/CMakeCache.txt
if [ -f "$cache" ]; then
    cached=$(sed -n 's/^CMAKE_CXX_FLAGS:STRING=//p' "$cache")
    if [ "$cached" != "$cflags" ]; then
        echo "$builddir was configured with CMAKE_CXX_FLAGS='$cached'," >&2
        echo "not '$cflags'. Remove it and run again:" >&2
        echo "  rm -rf $gvsoc_dir/$builddir $gvsoc_dir/$installdir" >&2
        exit 1
    fi
fi

make_args=(build BUILDDIR="$builddir" INSTALLDIR="$installdir"
           BUILD_TYPE=RelWithDebInfo TARGETS="$targets")
[ -z "$jobs" ] || make_args+=(CMAKE_FLAGS="-j $jobs")

# gvrun of this install must be the first in PATH (it generates the component
# list during the build)
env_args=(CFLAGS="$cflags" CXXFLAGS="$cflags" LDFLAGS="$ldflags"
          PATH="$gvsoc_dir/$installdir/bin:$PATH"
          PYTHONPATH="$gvsoc_dir/$installdir/python${PYTHONPATH:+:$PYTHONPATH}")

if [ $dry -eq 1 ]; then
    # PATH / PYTHONPATH shown relative to the current ones
    echo "cd $gvsoc_dir"
    printf '%q ' CFLAGS="$cflags" CXXFLAGS="$cflags" LDFLAGS="$ldflags"
    printf 'PATH=%s:$PATH PYTHONPATH=%s:$PYTHONPATH ' \
        "$gvsoc_dir/$installdir/bin" "$gvsoc_dir/$installdir/python"
    printf '%q ' "${setarch[@]}" make "${make_args[@]}"
    echo
    exit 0
fi

cd "$gvsoc_dir"
exec env "${env_args[@]}" "${setarch[@]}" make "${make_args[@]}"
