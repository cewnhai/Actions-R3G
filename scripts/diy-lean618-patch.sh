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

  # 校验: 已知坏形态不应残留（#if 0 里的 set_fs 除外，不查）
  # 注意: RTMP_PCI_DMA_* 是驱动自有宏、osfd->f_op->write 在 <4.1 版本守卫内，都不是残留
  if grep -rnE 'asm/unaligned\.h|mm_segment_t|\bPCI_DMA_(TO|FROM)DEVICE\b|del_timer_sync|file_w->f_op->write' \
       "$src/include/os/rt_linux.h" "$src/os/linux/rt_linux.c" "$src/os/linux/rt_rbus_pci_util.c"; then
    echo "ERROR: $pkg 仍有未处理的旧 API 残留（见上）"; exit 1
  fi
  echo "  [ok] $pkg 补丁完成"
done

echo "全部完成。下一步编译若再挂，看日志里第一个 error 的文件/接口，属未覆盖层（见 README 第 3 节末）。"
