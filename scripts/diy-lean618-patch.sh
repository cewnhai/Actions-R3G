#!/bin/bash
# 给 lean 闭源驱动 mt7603e + mt7612e 打 Linux 6.18 兼容补丁（就地改源码）
# 用法: 在 openwrt(lede) 源码根目录执行，或传根目录为 $1
# 背景与逐项依据见同目录 README.md。幂等：重复执行不重复改。
set -euo pipefail

ROOT="${1:-.}"
DRV="$ROOT/package/lean/mt/drivers"
[ -d "$DRV/mt7603e" ] && [ -d "$DRV/mt7612e" ] || { echo "ERROR: $DRV 下找不到 mt7603e/mt7612e，根目录不对？"; exit 1; }

# 每个驱动: 包名|ap Makefile|源码子目录
for spec in "mt7603e|mt7603_wifi_ap|mt7603_wifi" "mt7612e|mt76x2_ap|mt76x2"; do
  IFS='|' read -r pkg apdir srcdir <<<"$spec"
  base="$DRV/$pkg/src"
  mk="$base/$apdir/Makefile"
  src="$base/$srcdir"
  echo "== $pkg"

  # 1) 核心: EXTRA_CFLAGS 喂给现代 kbuild（-DLINUX 等全部宏都在里面）
  if grep -q 'ccflags-y += $(EXTRA_CFLAGS)' "$mk"; then
    echo "  [skip] ccflags-y 已有"
  else
    printf '\nccflags-y += $(EXTRA_CFLAGS)\n' >> "$mk"
    echo "  [ok] $apdir/Makefile 末尾加 ccflags-y += \$(EXTRA_CFLAGS)"
  fi
  grep -q 'ccflags-y += $(EXTRA_CFLAGS)' "$mk" || { echo "ERROR: $mk ccflags 校验失败"; exit 1; }

  # 2) asm/unaligned.h -> linux/unaligned.h
  sed -i 's|#include <asm/unaligned\.h>|#include <linux/unaligned.h>|' "$src/include/os/rt_linux.h"

  # 3) <stdarg.h> -> <linux/stdarg.h>
  for f in "$src/ap/ap_mlme.c" "$src/common/mlme.c"; do
    [ -f "$f" ] && sed -i 's|#include <stdarg\.h>|#include <linux/stdarg.h>|' "$f"
  done

  # 4) 删 mm_segment_t 声明（类型已删；set_fs 本体早已 #if 0）
  sed -i '/mm_segment_t/d' "$src/include/os/rt_linux.h" "$src/os/linux/rt_linux.c"

  # 5) PCI_DMA_* -> DMA_*
  sed -i 's/\bPCI_DMA_TODEVICE\b/DMA_TO_DEVICE/g; s/\bPCI_DMA_FROMDEVICE\b/DMA_FROM_DEVICE/g' \
    "$src/os/linux/rt_rbus_pci_util.c"

  # 5b) 旧 PCI DMA API -> DMA API（pci_*_consistent/map_single/unmap_single 内核已删，
  #     第四轮 run 49159525517 实锤 mt7603e 挂于此；mt7612e 同形态一并改）
  #     alloc/free 的 pPciDev 是 PPCI_DEV(struct pci_dev*)，map/unmap 的是 void* 需强转。
  #     rt_linux.h 里 PCI_ALLOC/FREE_CONSISTENT 宏（当前无调用点）同步改，防其他文件启用。
  python3 - "$src/os/linux/rt_rbus_pci_util.c" "$src/include/os/rt_linux.h" <<'PY'
import sys
util, hdr = sys.argv[1], sys.argv[2]
s = open(util).read()
s = s.replace('pci_alloc_consistent(pPciDev,', 'dma_alloc_coherent(&pPciDev->dev,')
# dma_alloc_coherent 比旧 pci_alloc_consistent 多一个 gfp 参数（第五轮实锤 too few arguments）
s = s.replace('sizeof(char)*Length, &DmaAddr);', 'sizeof(char)*Length, &DmaAddr, GFP_KERNEL);')
s = s.replace('pci_free_consistent(pPciDev,', 'dma_free_coherent(&pPciDev->dev,')
s = s.replace('pci_map_single(pPciDev,', 'dma_map_single(&((struct pci_dev *)pPciDev)->dev,')
s = s.replace('pci_unmap_single(pPciDev,', 'dma_unmap_single(&((struct pci_dev *)pPciDev)->dev,')
open(util, 'w').write(s)
s = open(hdr).read()
s = s.replace('pci_alloc_consistent(_pci_dev,', 'dma_alloc_coherent(&(_pci_dev)->dev,')
s = s.replace('pci_free_consistent(_pci_dev,', 'dma_free_coherent(&(_pci_dev)->dev,')
if '#include <linux/dma-mapping.h>' not in s:
    assert '#include <linux/pci.h>' in s, 'rt_linux.h 找不到 linux/pci.h，无法插入 dma-mapping.h'
    s = s.replace('#include <linux/pci.h>', '#include <linux/pci.h>\n#include <linux/dma-mapping.h>', 1)
open(hdr, 'w').write(s)
PY
  # 校验: 四个 dma_ 调用点齐全（alloc/free 各 2、map/unmap 各 1）
  [ "$(grep -c 'dma_alloc_coherent(&pPciDev->dev,' "$src/os/linux/rt_rbus_pci_util.c")" = 2 ] &&
  [ "$(grep -c 'dma_free_coherent(&pPciDev->dev,' "$src/os/linux/rt_rbus_pci_util.c")" = 2 ] &&
  [ "$(grep -c 'dma_map_single(&((struct pci_dev \*)pPciDev)->dev,' "$src/os/linux/rt_rbus_pci_util.c")" = 1 ] &&
  [ "$(grep -c 'dma_unmap_single(&((struct pci_dev \*)pPciDev)->dev,' "$src/os/linux/rt_rbus_pci_util.c")" = 1 ] &&
  grep -q '#include <linux/dma-mapping.h>' "$src/include/os/rt_linux.h" ||
    { echo "ERROR: $pkg DMA API 改动校验失败（调用点数量对不上）"; exit 1; }

  # 6) del_timer_sync -> timer_delete_sync（6.15 起）
  sed -i 's/\bdel_timer_sync\b/timer_delete_sync/g' "$src/os/linux/rt_linux.c"

  # 7) f_op->write 直调 -> kernel_write（mt7612 dump 函数；mt7603 无此形态，sed 无命中即无-op）
  python3 - "$src/os/linux/rt_linux.c" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s = s.replace('if (file_w->f_op && file_w->f_op->write)', 'if (file_w->f_op)')
s = re.sub(r'file_w->f_op->write\(file_w,', 'kernel_write(file_w,', s)
open(p, 'w').write(s)
PY

  # 8) 预先修（当前默认配置不编译这些路径，防开关被打开时再挂一轮）:
  #    netif_rx_ni 已删 -> netif_rx（mt7603 sniffer，SNIFFER_SUPPORT 默认关/未定义）
  #    class_create 两参 -> 一参（6.4 起；mt7612 rbus，RT_CFG80211_SUPPORT 默认关）
  #    access_ok 三参 -> 两参（ap_ioctl INF_AR9 守卫、ap_cfg NEIGHBORING_AP_STAT 守卫，均默认关）
  [ -f "$src/sniffer/sniffer_radiotap.c" ] &&
    sed -i 's/\bnetif_rx_ni(/netif_rx(/g' "$src/sniffer/sniffer_radiotap.c"
  [ -f "$src/os/linux/rbus_main_dev.c" ] &&
    sed -i 's/class_create(THIS_MODULE, /class_create(/g' "$src/os/linux/rbus_main_dev.c"
  for f in "$src/os/linux/ap_ioctl.c" "$src/ap/ap_cfg.c"; do
    [ -f "$f" ] && sed -i 's/access_ok(VERIFY_READ, /access_ok(/g; s/access_ok(VERIFY_WRITE, /access_ok(/g' "$f"
  done

  # 校验: 已知坏形态不应残留（#if 0 里的 set_fs 除外，不查）
  # 注意: RTMP_PCI_DMA_* 是驱动自有宏、osfd->f_op->write 在 <4.1 版本守卫内，都不是残留；
  #       linux_pci_map_single 是驱动自有函数名，\b 不会误伤
  if grep -rnE 'asm/unaligned\.h|mm_segment_t|\bPCI_DMA_(TO|FROM)DEVICE\b|del_timer_sync|file_w->f_op->write|pci_alloc_consistent|pci_free_consistent|\bpci_map_single\(|\bpci_unmap_single\(' \
       "$src/include/os/rt_linux.h" "$src/os/linux/rt_linux.c" "$src/os/linux/rt_rbus_pci_util.c"; then
    echo "ERROR: $pkg 仍有未处理的旧 API 残留（见上）"; exit 1
  fi
  for f in "$src/sniffer/sniffer_radiotap.c" "$src/os/linux/rbus_main_dev.c" \
           "$src/os/linux/ap_ioctl.c" "$src/ap/ap_cfg.c"; do
    if [ -f "$f" ] && grep -nE 'netif_rx_ni\(|class_create\(THIS_MODULE,|access_ok\(VERIFY_(READ|WRITE),' "$f"; then
      echo "ERROR: $pkg $f 仍有未处理的旧 API 残留（见上）"; exit 1
    fi
  done
  echo "  [ok] $pkg 补丁完成"
done

# DIAG 2026-12-22: mt7612e open-path printk checkpoints.
# ifconfig rai0 up reboots whole router, no panic log; last
# R3GDBG line on serial/dmesg = crash step. Anchors verified
# against lede master mt7612e src 2026-12-22; missing anchor
# fails build loudly. Remove after diagnosis.
python3 - "$DRV/mt7612e/src/mt76x2" <<'PY'
import sys
base = sys.argv[1]
jobs = [
 ("os/linux/rt_main_dev.c", [
   ("int rt28xx_open(VOID *dev)\n{",
    'int rt28xx_open(VOID *dev)\n{\n\tprintk(KERN_ERR "R3GDBG 1 open entry\\n");'),
   ("\tRtmpOSIRQRequest(net_dev);",
    '\tprintk(KERN_ERR "R3GDBG 2 before IRQ request\\n");\n\tRtmpOSIRQRequest(net_dev);\n\tprintk(KERN_ERR "R3GDBG 3 after IRQ request\\n");'),
   ("\tif (rt28xx_init(pAd, mac, hostname) == FALSE)",
    '\tprintk(KERN_ERR "R3GDBG 4 before rt28xx_init\\n");\n\tif (rt28xx_init(pAd, mac, hostname) == FALSE)'),
 ]),
 ("common/rtmp_init.c", [
   ('DBGPRINT(RT_DEBUG_TRACE, ("--> NICReadEEPROMParameters\\n"));',
    'printk(KERN_ERR "R3GDBG 5 EEPROM read start\\n");\n\tDBGPRINT(RT_DEBUG_TRACE, ("--> NICReadEEPROMParameters\\n"));'),
   ('DBGPRINT(RT_DEBUG_TRACE, ("<-- NICReadEEPROMParameters\\n"));',
    'printk(KERN_ERR "R3GDBG 6 EEPROM read done\\n");\n\tDBGPRINT(RT_DEBUG_TRACE, ("<-- NICReadEEPROMParameters\\n"));'),
   ("\t\t\t\tAPStartUp(pAd);",
    '\t\t\t\tprintk(KERN_ERR "R3GDBG 7 before APStartUp\\n");\n\t\t\t\tAPStartUp(pAd);\n\t\t\t\tprintk(KERN_ERR "R3GDBG 8 after APStartUp\\n");'),
 ]),
 ("ap/ap.c", [
   ('DBGPRINT(RT_DEBUG_TRACE, ("===> APStartUp\\n"));',
    'printk(KERN_ERR "R3GDBG 7b APStartUp entry\\n");\n\tDBGPRINT(RT_DEBUG_TRACE, ("===> APStartUp\\n"));'),
 ]),
]
for rel, subs in jobs:
    p = f"{base}/{rel}"
    s = open(p).read()
    if "R3GDBG" in s:
        print(f"  [skip] {rel} checkpoints already present"); continue
    for old, new in subs:
        assert s.count(old) == 1, f"anchor not unique/found in {rel}: {old[:60]!r} count={s.count(old)}"
        s = s.replace(old, new)
    open(p, "w").write(s)
    print(f"  [ok] {rel} checkpoints injected")
PY
grep -rq 'R3GDBG 8' "$DRV/mt7612e/src/mt76x2/common/rtmp_init.c" || { echo "ERROR: R3GDBG checkpoints missing"; exit 1; }
echo "R3GDBG checkpoints injected (mt7612e open path)"

# FIX 2026-12-25: mt7612e shared-IRQ handler.
# rt2860_interrupt unconditionally returned IRQ_HANDLED even
# when the interrupt was not ours (IntSource==0): on a shared
# line that hides spurious interrupts from the kernel and the
# 5G up path reboots the whole router with no log (suspected
# IRQ storm / watchdog). RTMPHandleInterrupt already reads and
# write-1-clears INT_SOURCE_CSR, so make it report whether the
# interrupt was ours instead of reading the register twice in
# the handler (a second read in rt_pci_rbus.c would also need
# RTMP_ADAPTER/CSRBaseAddress, not visible there). Handler
# returns IRQ_NONE when IntSource==0. Also pci_intx(pci_dev,1)
# before request_irq so INTx is not left masked by firmware.
# Anchors verified against lede master mt7612e src 2026-12-25.
python3 - "$DRV/mt7612e/src/mt76x2" <<'PY'
import sys
base = sys.argv[1]
jobs = [
 ("os/linux/rt_rbus_pci_drv.c", [
   ("VOID RTMPHandleInterrupt(VOID *pAdSrc)",
    "int RTMPHandleInterrupt(VOID *pAdSrc)"),
   ("\tif (IntSource == 0x0)\n\t\tpAd->fake_int_counter++;",
    "\tif (IntSource == 0x0)\n\t{\n\t\tpAd->fake_int_counter++;\n\t\treturn 0; /* not our interrupt */\n\t}"),
   ("\t\tRTMP_SET_FLAG(pAd, (fRTMP_ADAPTER_NIC_NOT_EXIST | fRTMP_ADAPTER_HALT_IN_PROGRESS));\n\t\treturn;",
    "\t\tRTMP_SET_FLAG(pAd, (fRTMP_ADAPTER_NIC_NOT_EXIST | fRTMP_ADAPTER_HALT_IN_PROGRESS));\n\t\treturn 1;"),
   ("\treturn;\n}\n\n\n/*\n========================================================================\nRoutine Description:\n    PCI command kernel thread.",
    "\treturn 1;\n}\n\n\n/*\n========================================================================\nRoutine Description:\n    PCI command kernel thread."),
 ]),
 ("include/rt_os_net.h", [
   ("VOID (*RTMPHandleInterrupt)(VOID *pAd);",
    "int (*RTMPHandleInterrupt)(VOID *pAd);"),
   ("VOID RTMPHandleInterrupt(VOID *pAd);",
    "int RTMPHandleInterrupt(VOID *pAd);"),
 ]),
 ("os/linux/rt_pci_rbus.c", [
   ("\tRTMPHandleInterrupt(pAd);",
    "\tif (!RTMPHandleInterrupt(pAd))\n\t\treturn IRQ_NONE;"),
 ]),
 ("os/linux/rt_main_dev.c", [
   ("\t\tRTMP_DRIVER_PCI_MSI_ENABLE(pAd, &pci_dev);",
    "\t\tRTMP_DRIVER_PCI_MSI_ENABLE(pAd, &pci_dev);\n\t\tpci_intx(pci_dev, 1);"),
 ]),
]
for rel, subs in jobs:
    p = f"{base}/{rel}"
    s = open(p).read()
    if "not our interrupt" in s or "pci_intx(pci_dev, 1)" in s or "int RTMPHandleInterrupt" in s or "int (*RTMPHandleInterrupt)" in s or "return IRQ_NONE" in s:
        print(f"  [skip] {rel} IRQ fix already present"); continue
    for old, new in subs:
        assert s.count(old) == 1, f"anchor not unique/found in {rel}: {old[:60]!r} count={s.count(old)}"
        s = s.replace(old, new)
    open(p, "w").write(s)
    print(f"  [ok] {rel} IRQ fix injected")
PY
grep -q 'return IRQ_NONE' "$DRV/mt7612e/src/mt76x2/os/linux/rt_pci_rbus.c" &&
grep -q 'pci_intx(pci_dev, 1)' "$DRV/mt7612e/src/mt76x2/os/linux/rt_main_dev.c" ||
  { echo "ERROR: mt7612e IRQ fix missing"; exit 1; }
echo "mt7612e IRQ handler fix injected (IRQ_NONE + pci_intx)"

# FIX 2026-12-26: mt7612e 5G up fortify panic (pstore-captured).
# rt28xx_open->rt28xx_init->RTMPReadParametersHook->
# RTMPSetProfileParameters->RTMPSetCountryCode: CountryCode is
# UCHAR[3], filled with 2 chars + ' ' at [2], no NUL room, then
# strlen(CountryCode) reads a 4th byte -> __fortify_strlen panic
# on 6.18 (fortify on), whole-router reboot on ifconfig rai0 up.
# 5.10 pin survived: no fortify check. mt7603e same code but
# CountryCode[4] there, [3] stays NUL from zeroed adapter.
# dat value is fine (CountryCode=TW, 2 chars by design).
# Fix: widen both fields to [4] (matches mt7603e), explicit NUL
# at [3], and drop the strlen for a first-byte check. This also
# makes every %s print of CountryCode (cmm_info/ap_cfg) safe.
# Anchors verified against lede master mt7612e src 2026-12-26.
python3 - "$DRV/mt7612e/src/mt76x2" <<'PY'
import sys
base = sys.argv[1]
jobs = [
 ("include/rtmp.h", [
   ("\tUCHAR CountryCode[3];", "\tUCHAR CountryCode[4]; /* was [3]: no NUL room, strlen fortify panic */"),
   ("\tUCHAR StaOriCountryCode[3];", "\tUCHAR StaOriCountryCode[4];"),
 ]),
 ("common/cmm_profile.c", [
   ("\tpAd->CommonCfg.CountryCode[2] = ' ';\n#ifdef CONFIG_STA_SUPPORT",
    "\tpAd->CommonCfg.CountryCode[2] = ' ';\n\tpAd->CommonCfg.CountryCode[3] = '\\0';\n#ifdef CONFIG_STA_SUPPORT"),
   ("\tif (strlen((PSTRING) pAd->CommonCfg.CountryCode) != 0)",
    "\tif (pAd->CommonCfg.CountryCode[0] != '\\0')"),
 ]),
]
for rel, subs in jobs:
    p = f"{base}/{rel}"
    s = open(p).read()
    if "CountryCode[4]" in s or "CountryCode[3] = " in s:
        print(f"  [skip] {rel} CountryCode fix already present"); continue
    for old, new in subs:
        assert s.count(old) == 1, f"anchor not unique/found in {rel}: {old[:60]!r} count={s.count(old)}"
        s = s.replace(old, new)
    open(p, "w").write(s)
    print(f"  [ok] {rel} CountryCode fix injected")
PY
grep -q 'UCHAR CountryCode\[4\]' "$DRV/mt7612e/src/mt76x2/include/rtmp.h" &&
grep -q "CountryCode\[3\] = " "$DRV/mt7612e/src/mt76x2/common/cmm_profile.c" &&
! grep -q 'strlen((PSTRING) pAd->CommonCfg.CountryCode)' "$DRV/mt7612e/src/mt76x2/common/cmm_profile.c" ||
  { echo "ERROR: mt7612e CountryCode fortify fix missing"; exit 1; }
echo "mt7612e CountryCode fortify fix injected ([4] + NUL + no strlen)"

echo "全部完成。下一步编译若再挂，看日志里第一个 error 的文件/接口，属未覆盖层（见 README 第 3 节末）。"
