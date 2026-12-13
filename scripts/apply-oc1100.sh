#!/bin/bash
# Run inside the ImmortalWrt tree (1100MHz job only, before compile).
# Adds a kernel patch that overclocks MT7621 880MHz -> 1100MHz.
#
# How it works (verified against ImmortalWrt openwrt-24.10, kernel 6.6):
# - Clock code lives in mainline drivers/clk/ralink/clk-mt7621.c
#   (mt7621_cpu_recalc_rate), not the old arch/mips/ralink/mt7621.c.
# - cpu_clk = ((fbdiv + 1) * xtal_clk) >> prediv_tbl[prediv] / ffiv * ffrac
#   R3G stock: xtal 40MHz, prediv 1 (>>1), fbdiv 43 -> 44*40/2 = 880MHz.
# - Writing CPU PLL (MEMC 0x648) low bits to 0x362 sets fbdiv=54:
#   55*40/2 = 1100MHz. Same value used by Padavan
#   CONFIG_FIRMWARE_MT7621_OC="0x362" and old OpenWrt OC patches.
# - The patch only fires when stock values are exactly as expected
#   (xtal 40MHz, prediv 1, fbdiv 43); otherwise it leaves the PLL alone,
#   so a different board/bootloader cannot be pushed to a wrong frequency.
# - recalc_rate then reads back fbdiv=54, so LuCI/kernel report 1100MHz.
set -e

PATCH_DIR="target/linux/ramips/patches-6.6"
PATCH_FILE="$PATCH_DIR/999-mt7621-oc-1100mhz.patch"

grep -q '^KERNEL_PATCHVER:=6.6' target/linux/ramips/Makefile || {
  echo "ERROR: ramips KERNEL_PATCHVER is not 6.6, OC patch not verified for this kernel" >&2
  exit 1
}
test -d "$PATCH_DIR" || { echo "ERROR: $PATCH_DIR not found" >&2; exit 1; }
test ! -e "$PATCH_FILE" || { echo "ERROR: $PATCH_FILE already exists" >&2; exit 1; }

python3 - "$PATCH_FILE" <<'PYEOF'
import sys

t = "\t"
lines = [
    "From: Actions-R3G <r3g@local>",
    "Subject: [PATCH] clk: ralink: mt7621: overclock CPU to 1100MHz",
    "",
    "Rewrite CPU PLL fbdiv 43 -> 54 (0x362) in mt7621_cpu_recalc_rate,",
    "only when stock clock setup is xtal=40MHz, prediv=1, fbdiv=43",
    "(880MHz), giving 55*40/2 = 1100MHz. Readback reports 1100MHz.",
    "---",
    " drivers/clk/ralink/clk-mt7621.c | 13 +++++++++++++",
    " 1 file changed, 13 insertions(+)",
    "",
    "--- a/drivers/clk/ralink/clk-mt7621.c",
    "+++ b/drivers/clk/ralink/clk-mt7621.c",
    "@@ -265,6 +265,19 @@ static unsigned long mt7621_cpu_recalc_rate(struct clk_hw *hw,",
    " " + t + t + "break;",
    " " + t + "case 1:",
    " " + t + t + "regmap_read(memc, MEMC_REG_CPU_PLL, &pll);",
    "+" + t + t + "/* R3G OC: 880MHz -> 1100MHz, only from exact stock setup */",
    "+" + t + t + "if (xtal_clk == 40000000 &&",
    "+" + t + t + "    FIELD_GET(CPU_PLL_PREDIV_MASK, pll) == 1 &&",
    "+" + t + t + "    FIELD_GET(CPU_PLL_FBDIV_MASK, pll) == 43) {",
    "+" + t + t + t + "u32 oc_pll = (pll & ~0x7ff) | 0x362;",
    "+" + t + t + t + "volatile int i;",
    "+",
    "+" + t + t + t + "regmap_write(memc, MEMC_REG_CPU_PLL, oc_pll);",
    "+" + t + t + t + "for (i = 0; i < 1024; i++)",
    "+" + t + t + t + t + ";",
    "+" + t + t + t + "regmap_read(memc, MEMC_REG_CPU_PLL, &pll);",
    "+" + t + t + t + "pr_info(\"mt7621: CPU overclocked to 1100MHz\\n\");",
    "+" + t + t + "}",
    " " + t + t + "fbdiv = FIELD_GET(CPU_PLL_FBDIV_MASK, pll);",
    " " + t + t + "prediv = FIELD_GET(CPU_PLL_PREDIV_MASK, pll);",
    " " + t + t + "cpu_clk = ((fbdiv + 1) * xtal_clk) >> prediv_tbl[prediv];",
    "",
]
with open(sys.argv[1], "w") as f:
    f.write("\n".join(lines))
PYEOF

test -s "$PATCH_FILE"
grep -q '0x362' "$PATCH_FILE"
grep -q 'mt7621_cpu_recalc_rate' "$PATCH_FILE"
echo "OC patch installed: $PATCH_FILE"
cat "$PATCH_FILE"
