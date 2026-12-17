"""Derive the Papilio Retrocade top from upstream C64Nano's Tang Nano 20K top.

usage: python port_top.py <tn20k c64nano.vhd> <output retrocade c64nano.vhd>

Every edit asserts that its anchor occurs exactly once, so a changed upstream
file fails loudly instead of being half-ported.
"""
import sys

src, dst = sys.argv[1], sys.argv[2]
t = open(src, encoding="utf-8", newline="").read()
nl = "\r\n" if "\r\n" in t else "\n"
t = t.replace("\r\n", "\n")
t = "\n".join(l.rstrip(" \t") for l in t.split("\n"))  # anchors ignore trailing blanks


def sub(old, new, count=1):
    global t
    old = "\n".join(l.rstrip(" \t") for l in old.split("\n"))
    n = t.count(old)
    assert n == count, f"anchor found {n}x (want {count}): {old[:70]!r}"
    t = t.replace(old, new)


# 1. header
sub("--  C64 Top level for Tang Nano 20k\n",
    "--  C64 Top level for Papilio Retrocade (GW2A-18C + ESP32-S3 companion,\n"
    "--  external 16 bit SDRAM). Derived from the Tang Nano 20k top.\n")

# 2. entity ports: no LEDs, D9 ports, BL616, MIDI pins; 16 bit external SDRAM
sub("""    leds_n      : out std_logic_vector(5 downto 0);
    io          : inout std_logic_vector(5 downto 0); -- JS0 Joystick D9
    ext_drive_interface : out std_logic;
    -- USB-C BL616 UART
    uart_rx     : in std_logic;
  --uart_tx     : out std_logic; -- is now spi_irqn ! 
    -- monitor port
    bl616_mon_tx : out std_logic;
    -- SPI interface external uC
""", """    -- SPI interface external uC (ESP32-S3 FPGA-Companion)
""")
sub("""    -- SPI connection to onboard BL616
    spi_sclk    : in std_logic;
    spi_csn     : in std_logic;
    spi_dir     : out std_logic;
    spi_dat     : in std_logic;
    spi_irqn    : out std_logic;
""", "")
sub("""    -- "Magic" port names that the gowin compiler connects to the on-chip SDRAM
    O_sdram_clk  : out std_logic;
    O_sdram_cke  : out std_logic;
    O_sdram_cs_n : out std_logic;            -- chip select
    O_sdram_cas_n : out std_logic;           -- columns address select
    O_sdram_ras_n : out std_logic;           -- row address select
    O_sdram_wen_n : out std_logic;           -- write enable
    IO_sdram_dq  : inout std_logic_vector(31 downto 0); -- 32 bit bidirectional data bus
    O_sdram_addr : out std_logic_vector(10 downto 0);  -- 11 bit multiplexed address bus
    O_sdram_ba   : out std_logic_vector(1 downto 0);     -- two banks
    O_sdram_dqm  : out std_logic_vector(3 downto 0);     -- 32/4
    -- spare / 2nd D9
    spare         : inout std_logic_vector(5 downto 0); -- JS1 Joystick D9
    -- MIDI
    midi_rx       : in std_logic;
    midi_tx       : out std_logic;
""", """    -- external SDRAM (MiSTer style 16 bit module)
    O_sdram_clk     : out std_logic;
    O_sdram_cs_n    : out std_logic; -- chip select
    O_sdram_cas_n   : out std_logic; -- columns address select
    O_sdram_ras_n   : out std_logic; -- row address select
    O_sdram_wen_n   : out std_logic; -- write enable
    IO_sdram_dq     : inout std_logic_vector(15 downto 0); -- 16 bit bidirectional data bus
    O_sdram_addr    : out std_logic_vector(12 downto 0); -- 13 bit multiplexed address bus
    O_sdram_ba      : out std_logic_vector(1 downto 0); -- two banks
    O_sdram_dqm     : out std_logic_vector(1 downto 0); -- 16/2
""")

# 3. former ports become internal signals with idle values
sub("attribute syn_preserve of spi_ext : signal is 1;\n",
    "attribute syn_preserve of spi_ext : signal is 1;\n"
    "-- Retrocade: no D9 ports, BL616 UART or MIDI pins\n"
    "signal uart_rx          : std_logic := '1';\n"
    "signal midi_rx          : std_logic := '1';\n"
    "signal midi_tx          : std_logic;\n")

# 4. SPI: the ESP32 companion is the only MCU; no external IEC on D9 pins
start = t.index("  bl616_mon_tx <= uart_rx; -- BL616 console debug output\n")
end = t.index("  drive_iec_clk  <= drive_iec_clk_o  and ext_iec_clk;\n")
t = t[:start] + """  -- Retrocade: the ESP32-S3 companion is the only MCU, always on the PMOD SPI
  spi_ext     <= '1';
  spi_io_din  <= pmod_companion_din;
  spi_io_ss   <= pmod_companion_ss;
  spi_io_clk  <= pmod_companion_clk;
  pmod_companion_dout <= spi_io_dout;
  pmod_companion_intn <= spi_intn;

  -- no external IEC drive (needs the D9 pins)
  ext_iec_clk  <= '1';
  ext_iec_data <= '1';

""" + t[end:]

# 5. SDRAM: 16 bit sdram.v instead of the GW2AR on-chip sdram8.v
sub("""dram_inst: entity work.sdram8
   port map(
    -- SDRAM side interface
    sd_clk    => O_sdram_clk,   -- sd clock
    sd_cke    => O_sdram_cke,   -- clock enable
""", """dram_inst: entity work.sdram
   port map(
    -- SDRAM side interface
    sd_clk    => O_sdram_clk,   -- sd clock
""")
sub("""    reset_n   => pll_locked,-- init signal after FPGA config to initialize RAM
    ready     => ram_ready,     -- ram is ready and has been initialized
""", """    init      => not pll_locked,-- init signal after FPGA config to initialize RAM
    ready     => ram_ready,     -- ram is ready and has been initialized
""")
sub("""    addr      => addr,          -- 25 bit word address
    ce        => cs,            -- cpu/chipset requests read/wrie
    we        => we             -- cpu/chipset requests write
  );
""", """    addr      => resize(addr, 25), -- 25 bit byte address (8MB used)
    ce        => cs,            -- cpu/chipset requests read/wrie
    we        => we             -- cpu/chipset requests write
  );
""")

# 6. PLL device
sub('            DEVICE => "GW2AR-18C",\n', '            DEVICE => "GW2A-18C",\n')

# 7. no LEDs, no D9 joysticks, no external drive pin
sub("leds_n <=  not leds;\n", "")
sub("joyDigital0 <= 7x\"00\" when (ext_iec_en = \"01\") or (osd_status = '1') else not('1' & io(5) & io(0) & io(3) & io(4) & io(1) & io(2));\n"
    "joyDigital1 <= 7x\"00\" when (ext_iec_en = \"10\") or (osd_status = '1') else not('1' & spare(5) & spare(0) & spare(3) & spare(4) & spare(1) & spare(2));\n",
    "joyDigital0 <= (others => '0'); -- Retrocade: no D9 ports\n"
    "joyDigital1 <= (others => '0');\n")
sub("db9_joy <= (others => '0') when ext_iec_en = \"01\" else not(io(5) & io(0) & io(2) & io(1) & io(4) & io(3));\n",
    "db9_joy <= (others => '0');\n")
sub("ext_drive_interface <= '1' when ext_iec_en /= \"00\" else '0';\n", "")

open(dst, "w", encoding="utf-8", newline="").write(t.replace("\n", nl))
print("ok", dst)
