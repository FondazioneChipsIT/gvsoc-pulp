# MAGIA v4 run scripts

Scripts to run the MAGIA v4 platform (`magia_v4` target) with GVSoC alone or
together with QEMU (Cheshire, RTEMS) on a shared memory (UMA), optionally with
the sanitizers. They are not installed by the build (`PATTERN scripts EXCLUDE`
in `pulp/CMakeLists.txt`).

| File | What it does |
|---|---|
| `launch_qemu_cheshire_gvsoc_magia_with_elf_loader.py` | Launcher of the UMA flow: creates the RAM/L2 and CSR memfds (`/tmp/magia_uma`, `/tmp/magia_csr`), starts GVSoC (`magia_v4:...,uma=true`) and QEMU on them. Options for ASan+UBSan (`--sanitize`), TSan (`--tsan`), Valgrind (`--valgrind`), `--end-on-gvsoc-exit`, `--report-tag`; see `-h`. |
| `run_sanitizers_gvsoc_standalone.sh` | Runs the magia-sdk tests on GVSoC alone (`magia_v4` target without `uma`: ELF loader, private L2), one after the other, in mode `asan`, `tsan` or `none`, and writes a summary. |
| `ubsan_gvsoc.supp` | UBSan suppressions for GVSoC (vptr false positives on the wire ports, whose typeinfo is local to each model `.so`), passed by the launcher (`--sanitize`) and by `run_sanitizers_gvsoc_standalone.sh asan`. |
| `valgrind_qemu.supp` | Valgrind suppressions for QEMU (Helgrind false positives on RCU and vCPU kick, synchronized with C11 atomics), applied automatically by the launcher to QEMU under `--valgrind qemu\|both`. |
| `run_sanitizers_gvsoc_with_qemu.sh` | Runs the same tests in the full QEMU + GVSoC flow: each MAGIA ELF is embedded in the RTEMS sample `test_elf_loader` (`make rtems MAGIA_ELF=...`); every OpenMP test `test_omp_<X>` uses its own RTEMS sample (`ports/rtems/test_omp_<X>` in cpu-benchmarks-collection), and an OpenMP ELF without one is skipped. Sanitizers on the simulators (`asan`, `tsan`) and UBSan on the guest code (RTEMS, MAGIA). |

## Mode selection in GVSoC

The `uma` target parameter (`pulp/chips/magia_v4/arch.py`, default `false`)
selects the mode. It reshapes the component tree, so both targets must be in
the build:

    T=magia_v4:n_tiles_x=4,n_tiles_y=4,nb_pulp_cores=8
    source sourceme.sh                     # gvrun in PATH
    make build TARGETS="$T $T,uma=true"    # install
    ./build_gvsoc_sanitized.sh asan        # build-san / install-san (ASan + UBSan)
    ./build_gvsoc_sanitized.sh tsan        # build-tsan / install-tsan (TSan)

`build_gvsoc_sanitized.sh` (default targets: the two above) runs the unmodified
top-level gvsoc `Makefile`, passing the sanitizer flags through
`CFLAGS`/`CXXFLAGS`/`LDFLAGS` (read by CMake at the first configure of the build
dir; the script stops if an existing build dir has other flags).

## Usage

    ./launch_qemu_cheshire_gvsoc_magia_with_elf_loader.py --bios <rtems>.exe --timeout 600
    ./run_sanitizers_gvsoc_standalone.sh asan|tsan|none [test ...]
    ./run_sanitizers_gvsoc_with_qemu.sh [--no-omp] asan|tsan|none [test ...]

Run any of them with `-h` for the options. Without test names the two suites
run every executable of the magia-sdk build dir except the tests using the NoC
collectives (not modelled by magia_v4). Both suites always skip the ELFs that
start Spatz (`spatz_init()`, e.g. the mgc kernels): GVSoC gets no Spatz boot ROM
(`spatz_romfile`), so the CV32 would wait for Spatz forever (`SKIP` line in the
summary). `run_sanitizers_gvsoc_with_qemu.sh` expects a
magia-sdk build made with `ubsan=1` (default `~/magia-sdk/build_mesh_ubsan`) and
RTEMS built with `make rtems UBSAN=1`.

## Paths

The scripts assume the usual layout of the work area, overridable where noted:

- GVSoC in `~/gvsoc` (installs `install`, `install-san`, `install-tsan`; work
  dir and reports in `~/gvsoc/simout`); `GVSOC=` for the suites;
- QEMU builds in `~/qemu/build`, `build-san`, `build-tsan` (TSan glib in
  `~/glib-tsan/build`);
- magia-sdk in `~/magia-sdk` (`MAGIA_SDK=`), cpu-benchmarks-collection (RTEMS) in
  `~/cpu-benchmarks-collection` (`CBC=`).

`run_sanitizers_gvsoc_with_qemu.sh` finds the launcher next to itself, also when it
is run through a symlink.

## Outputs

- `run_sanitizers_gvsoc_standalone.sh`: `~/gvsoc/simout/mesh-<mode>/` (`<test>.log`,
  `tsan-<test>.<pid>`, `summary.txt`).
- `run_sanitizers_gvsoc_with_qemu.sh`: `~/gvsoc/simout/qemu-<mode>/` (`<test>.log`,
  `<test>.rtems.log`, `summary.txt`); simulator reports in `~/gvsoc/simout/`
  named after the test: `sanitizer-<qemu|gvsoc>-<test>.<pid>`,
  `sanitizer-<qemu|gvsoc>-<test>-stderr.<pid>.log`, `tsan-<qemu|gvsoc>-<test>.<pid>`.

On WSL the TSan runtime of gcc 13 needs `setarch -R`: the launcher and the
gvsoc `Makefile` add it by themselves.
