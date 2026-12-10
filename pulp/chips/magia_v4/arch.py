# Copyright (C) 2025 Fondazione Chips-IT

# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at

#     http://www.apache.org/licenses/LICENSE-2.0

# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.



# Authors: Lorenzo Zuolo, Chips-IT (lorenzo.zuolo@chips.it)

from gvrun.attribute import Tree, Value
from gvrun.parameter import TargetParameter

class MagiaArch:
    # Single tile address map from magia_tile_pkg.sv
    #
    # Convention: *_SIZE is the real size of the window in bytes and *_ADDR_END
    # is its last byte, so a window covers [START, START + SIZE - 1] and the
    # next one opens at END + 1. The addresses seen by software are the ones of
    # the RTL map, so the SDK's own copy of the map stays valid.
    #
    # With true sizes the tile L1 windows and the L2 window are whole,
    # page-aligned multiples of the 4 KiB AXI page, which lets the NoC keep its
    # burst-legality check enabled: a burst can never straddle two targets.
    REDMULE_CTRL_ADDR_START = 0x0000_0100
    REDMULE_CTRL_SIZE       = 0x0000_0100
    REDMULE_CTRL_ADDR_END   = REDMULE_CTRL_ADDR_START + REDMULE_CTRL_SIZE - 1
    IDMA_CTRL_ADDR_START    = REDMULE_CTRL_ADDR_END + 1
    IDMA_CTRL_SIZE          = 0x0000_0400
    IDMA_CTRL_ADDR_END      = IDMA_CTRL_ADDR_START + IDMA_CTRL_SIZE - 1
    FSYNC_CTRL_ADDR_START   = IDMA_CTRL_ADDR_END + 1
    FSYNC_CTRL_SIZE         = 0x0000_0100
    FSYNC_CTRL_ADDR_END     = FSYNC_CTRL_ADDR_START + FSYNC_CTRL_SIZE - 1
    CTRL_EU_ADDR_START      = FSYNC_CTRL_ADDR_END + 1
    CTRL_EU_SIZE            = 0x0000_1000
    CTRL_EU_ADDR_END        = CTRL_EU_ADDR_START + CTRL_EU_SIZE - 1
    # Control registers of Spatz (0x1700), of the cluster (0x1740) and of
    # the collectives (0x1800), one window for tile_ctrl
    TILE_CTRL_ADDR_START    = CTRL_EU_ADDR_END + 1
    TILE_CTRL_SIZE          = 0x0000_0200
    TILE_CTRL_ADDR_END      = TILE_CTRL_ADDR_START + TILE_CTRL_SIZE - 1
    # Cluster event unit: the direct links of the cluster cores, then the
    # view of the other masters
    CLUSTER_EU_DIRECT_START = TILE_CTRL_ADDR_END + 1
    CLUSTER_EU_DIRECT_SIZE  = 0x0000_1000
    CLUSTER_EU_DIRECT_END   = CLUSTER_EU_DIRECT_START + CLUSTER_EU_DIRECT_SIZE - 1
    CLUSTER_EU_ADDR_START   = CLUSTER_EU_DIRECT_END + 1
    CLUSTER_EU_SIZE         = 0x0000_1000
    CLUSTER_EU_ADDR_END     = CLUSTER_EU_ADDR_START + CLUSTER_EU_SIZE - 1
    TILE_PERIPH_ADDR_END    = CLUSTER_EU_ADDR_END
    RESERVED_ADDR_START     = TILE_PERIPH_ADDR_END + 1
    RESERVED_SIZE           = 0x0001_0000 - RESERVED_ADDR_START
    RESERVED_ADDR_END       = RESERVED_ADDR_START + RESERVED_SIZE - 1
    STACK_ADDR_START        = RESERVED_ADDR_END + 1
    STACK_SIZE              = 0x0001_0000
    STACK_ADDR_END          = STACK_ADDR_START + STACK_SIZE - 1
    L1_ADDR_START           = STACK_ADDR_END + 1
    L1_SIZE                 = 0x000E_0000
    L1_ADDR_END             = L1_ADDR_START + L1_SIZE - 1
    L1_TILE_OFFSET          = 0x0010_0000
    L2_ADDR_START           = 0xC000_0000
    # Default L2 size, overridden by the l2_size target parameter: up to
    # 0xFFFF_EFFF, just below the CSR page (CSR_PAGE_ADDR, the last 4 KiB of
    # the 32-bit space), so that the L2 / host RAM memfd and the CSR memfd do
    # not overlap. The L2 window of the RTL (magia_tile_pkg.sv) goes up to
    # 0xFFFF_FFFF (L2_MAX_SIZE). It holds the stdout address, which the
    # testbench L2 takes as any other write.
    L2_SIZE                 = 0x3FFF_F000
    L2_MAX_SIZE             = 0x4000_0000
    L2_ADDR_END             = L2_ADDR_START + L2_SIZE - 1
    # Fixed, as in the RTL and SDK
    TEST_END_ADDR_START     = 0xCCFF_0000
    TEST_END_SIZE           = 0x400
    FETCH_ENABLE_SIZE       = 0x4
    # UMA control words (fetch enable, entry): held by a dedicated CSR memfd,
    # created by the launcher, holding the host page CSR_PAGE_ADDR, the last
    # 4 KiB of the 32-bit space (memfd offset 0 = CSR_PAGE_ADDR, the words at
    # offset 0x0 and 0x8). QEMU maps it as a whole page (-M cheshire,
    # csr-memdev=...), its RAM ends at or below CSR_PAGE_ADDR. The fetch enable
    # module reads the words from it directly, not through the L2. MAGIA cores
    # do not access them (the default L2 ends below CSR_PAGE_ADDR).
    # Empty UMA_CSR_MEMFD_PATH: the words stay in the host RAM / L2 memfd
    # (UMA_MEMFD_PATH) and the module reads them from there (single memfd,
    # which must then cover CSR_PAGE_ADDR).
    # Default of the run-time attribute uma_csr_memfd
    # (--attr magia_v4/uma_csr_memfd=<path>, e.g. /tmp/magia_csr_$USER).
    UMA_CSR_MEMFD_PATH      = '/tmp/magia_csr'
    CSR_PAGE_ADDR           = 0xFFFF_F000
    CSR_PAGE_SIZE           = 0x1000
    # Fetch enable word, first word of the CSR page (independent of TEST_END)
    FETCH_ENABLE_ADDR_START = CSR_PAGE_ADDR
    # Entry point word, written by the host (RTEMS) before the fetch enable pattern
    ENTRY_ADDR_START        = CSR_PAGE_ADDR + 0x8
    # Cycles between two reads of the fetch enable word
    FETCH_ENABLE_POLL_PERIOD = 1000
    # UMA: the shared memfd is the host RAM (QEMU/RTEMS), whose offset 0 is at
    # UMA_HOST_ADDR_START. The L2 is backed by the part of the memfd that the
    # host sees at L2_ADDR_START (memfd offset L2_ADDR_START -
    # UMA_HOST_ADDR_START, see pulp/memory/uma_memfd.cpp), so MAGIA and the
    # host use the same physical addresses for the L2. The host RAM must
    # therefore cover L2_ADDR_START + l2_size (e.g. 0x5FFF_F000 bytes with the
    # default L2, up to 0xFFFF_EFFF).
    # Must match the DRAM base of the QEMU cheshire machine
    # (CHESHIRE_DRAM in qemu/hw/riscv/cheshire.c), RTEMS is linked there too.
    UMA_HOST_ADDR_START     = 0xA000_0000
    # Shared memory file (host RAM), created by the launcher, used only with
    # the 'uma' target parameter set to true (see UMA_ENABLE). Default of the
    # run-time attribute uma_memfd (--attr magia_v4/uma_memfd=<path>, e.g.
    # /tmp/magia_uma_$USER).
    UMA_MEMFD_PATH          = '/tmp/magia_uma'
    # Default of the 'uma' target parameter (magia_v4:...,uma=true).
    # True: the L2 is the host RAM (memfd UMA_MEMFD_PATH) and the host starts
    # the tiles through the fetch enable word (CSR memfd UMA_CSR_MEMFD_PATH);
    # ENABLE_PCIE_VFIO must then be false, otherwise a runtime error is raised.
    # False (standalone GVSoC): the L2 is a private memory, the GVSoC ELF
    # loader (ENABLE_PCIE_VFIO false) or the PCIe VFIO bridge (ENABLE_PCIE_VFIO
    # true) loads the binary and starts the tiles.
    # The parameter reshapes the component tree, so it is part of the target
    # name: build both targets in the same install to run both modes, e.g.
    #   make build TARGETS="magia_v4:n_tiles_x=4,n_tiles_y=4,nb_pulp_cores=8 \
    #       magia_v4:n_tiles_x=4,n_tiles_y=4,nb_pulp_cores=8,uma=true"
    UMA_ENABLE              = False
    STDOUT_ADDR             = 0xFFFF_0004

    # Boot address of the tile (magia.sv boot_addr_i, the start of the code in
    # L2 for the SDK), which is also the reset value of mtvec (mtvec_addr_i)
    BOOT_ADDR               = 0xCC00_0000

    # From magia_pkg.sv
    N_MEM_BANKS         = 32        # Number of TCDM banks
    N_WORDS_BANK        = 8192      # Number of words per TCDM bank

    # Extra
    BYTES_PER_WORD      = 4
    TILE_WIDE_WIDTH     = 32        # WIDE_DATA_W / 8, the wide NoC channel and the iDMA data path
    TILE_CLK_FREQ       = 200 * (10 ** 6)

    # Snitch_Spatz
    SPATZ_ENABLE               = True
    SPATZ_BOOTROM_ADDR         = 0x1000_0000
    SPATZ_BOOTROM_SIZE         = 0x100
    # Spatz boot ROM image, given at run time (--attr magia_v4/spatz_romfile):
    # the SDK builds it (bin/bootrom/spatz_init.bin)
    SPATZ_ROMFILE              = ''
    # Default VLEN in bits, as in the RTL (SPATZ_VLEN), overridden by spatz_vlen
    SPATZ_VLEN                 = 256

    # Pulp Cores
    PULP_ENABLE         = True
    NB_PULP_CORES       = 8

    # Tiles assignment
    N_TILES_X           = 1
    N_TILES_Y           = 1

    ENABLE_PCIE_VFIO            = False

class MagiaTree(Tree):
    """Customizable knobs of the platform.

    The tree-reshaping knobs (mesh size n_tiles_x/n_tiles_y and the per-tile
    nb_pulp_cores) are **target parameters**, i.e. they belong to the target
    *name*, not to the run command line:

        make TARGETS="magia_v4:n_tiles_x=2,n_tiles_y=2" build
        gvrun --target=magia_v4:n_tiles_x=2,n_tiles_y=2 --param binary=<elf> run

    gvsoc bakes the whole component tree (its shape + every model's typed
    config) into libplatform_tree_<target>.so and checks it against the systree
    it rebuilds at run time. Reshaping the tree from a run-time --attr
    invalidates that library and drops to the JSON fallback, which cannot carry
    the typed (io_v2 / iss_v2) configurations -> a component comes up with an
    uninitialized config and the sim dies (std::bad_alloc) for no visible
    reason. Embedding the reshaping knobs in the target name makes build and run
    coherent by construction. Hence these are TargetParameters, not Values:
    --attr magia_v4/n_tiles_x=... is now rejected instead of silently
    mismatching.

    spatz_romfile stays a plain run-time attribute (--attr
    magia_v4/spatz_romfile=<path>) on purpose: it is a stim_file path that
    differs between build and run and is overlaid at run time, never entering
    the compiled tree.
    """
    def __init__(self, parent, name):
        super().__init__(parent, name)
        self.n_tiles_x = TargetParameter(parent, name='n_tiles_x',
            value=MagiaArch.N_TILES_X, cast=int,
            description='Number of tiles on X dimension').value
        self.n_tiles_y = TargetParameter(parent, name='n_tiles_y',
            value=MagiaArch.N_TILES_Y, cast=int,
            description='Number of tiles on Y dimension').value

        self.nb_clusters = self.n_tiles_x*self.n_tiles_y
        # Tiles the hart ids count (RTL InstanceCount): those of the mesh, or
        # 16 for one tile, as the single-tile testbench of the RTL (a tile of
        # a 4x4 mesh), which its tile tests are built for
        self.instance_count = self.nb_clusters if self.nb_clusters > 1 else 16

        # L2 size in bytes, a multiple of 4 KiB up to L2_MAX_SIZE
        self.l2_size = TargetParameter(parent, name='l2_size',
            value=MagiaArch.L2_SIZE, cast=int,
            description='L2 size in bytes').value
        if self.l2_size % 4096 != 0 or not 0 < self.l2_size <= MagiaArch.L2_MAX_SIZE:
            raise RuntimeError(f'l2_size must be a multiple of 4 KiB in '
                f'(0, {MagiaArch.L2_MAX_SIZE:#x}] (got {self.l2_size:#x})')

        # Design-space knobs: Spatz VLEN and RedMulE array size
        self.spatz_vlen = TargetParameter(parent, name='spatz_vlen',
            value=MagiaArch.SPATZ_VLEN, cast=int,
            description='Spatz VLEN in bits').value
        self.redmule_h = TargetParameter(parent, name='redmule_h',
            value=MagiaDSE.REDMULE_H, cast=int,
            description='RedMulE array height (RTL ARRAY_HEIGHT)').value
        self.redmule_w = TargetParameter(parent, name='redmule_w',
            value=MagiaDSE.REDMULE_W, cast=int,
            description='RedMulE array width (RTL ARRAY_WIDTH)').value
        for name in ('spatz_vlen', 'redmule_h', 'redmule_w'):
            v = getattr(self, name)
            if v <= 0 or v & (v - 1):
                raise RuntimeError(f'{name} must be a power of two (got {v})')

        if MagiaArch.SPATZ_ENABLE:
            self.romfile = Value(self, 'spatz_romfile', MagiaArch.SPATZ_ROMFILE, cast=str,
                description='Snitch_Spatz rom file')
            print("SNITCH_SPATZ complex enabled")

        if MagiaArch.PULP_ENABLE:
            self.nb_pulp_cores = TargetParameter(parent, name='nb_pulp_cores',
                value=MagiaArch.NB_PULP_CORES, cast=int,
                description='Number of pulp cores').value
            print(f"PULP complex enabled with {self.nb_pulp_cores} cores")
            
        # UMA with the host (QEMU/RTEMS), see MagiaArch.UMA_ENABLE
        self.uma = TargetParameter(parent, name='uma',
            value=MagiaArch.UMA_ENABLE, cast=bool,
            description='L2 shared with the host RAM (memfd) and tiles started '
                'by the host; false (default) to run GVSoC standalone').value
        if self.uma and MagiaArch.ENABLE_PCIE_VFIO:
            raise RuntimeError('uma=true is not supported when ENABLE_PCIE_VFIO is true')
        # UMA memfd paths: run-time attributes, like spatz_romfile. They are
        # plain properties, outside the platform tree signature, so they change
        # from run to run without a rebuild (e.g. one pair of memfds per user)
        self.uma_memfd = Value(self, 'uma_memfd', MagiaArch.UMA_MEMFD_PATH, cast=str,
            description='Host RAM / L2 memfd path (uma=true)')
        self.uma_csr_memfd = Value(self, 'uma_csr_memfd', MagiaArch.UMA_CSR_MEMFD_PATH,
            cast=str, description='CSR memfd path (uma=true); empty: the control '
                'words are read from the host RAM memfd')
        if self.uma and not self.uma_memfd:
            raise RuntimeError('uma=true requires a non-empty uma_memfd')
           
        
class MagiaDSE:
    # L2 of the testbench (magia_l2_mem_wrapper.sv): an axi_sim_mem answering
    # one cycle after the request, behind an axi_dw_upsizer on each narrow
    # port, which delays the narrow requests by two cycles (the wide ports
    # reach the memory directly)
    SOC_L2_LATENCY              = 1
    SOC_L2_NARROW_UPSIZER_LATENCY = 2
    TILE_TCDM_LATENCY           = 1

    # Outstanding bursts allowed per input port of the tile beat x-bars (the
    # RTL AXI x-bars register all ports and allow a few outstanding
    # transactions each). Per input, so one busy master cannot starve the
    # others.
    TILE_AXI_XBAR_MAX_BURSTS    = 4
    TILE_OBI_XBAR_MAX_BURSTS    = 4
    # The wide x-bar only joins the two iDMA channels onto the NoC wide
    # channel: in the RTL this is axi_rw_join, combinational and with no limit
    # of its own, so the bound is the iDMA one (iDMA_NumAxInFlight)
    TILE_WIDE_XBAR_MAX_BURSTS   = 16

    # iDMA channels (magia_tile_pkg.sv iDMA_* parameters)
    TILE_IDMA_NUM_AX_IN_FLIGHT  = 16
    TILE_IDMA_BUFFER_DEPTH      = 3
    TILE_IDMA_JOB_FIFO_DEPTH    = 16

    # RedMulE array, as in the RTL (ARRAY_HEIGHT, ARRAY_WIDTH, PIPE_REGS), overridden by
    # redmule_h and redmule_w
    REDMULE_H                   = 8
    REDMULE_W                   = 8
    REDMULE_PIPE                = 1
