#!/bin/bash
# Run inside the ImmortalWrt tree before feeds update.
# Third-party packages: OpenClash + OpenList2 only.
set -e
cd package

sparse_pkg() {
  # $1 repo, $2 branch, $3 subdir in repo, $4 dest dir
  git clone --depth 1 -b "$2" --single-branch --filter=blob:none --sparse "$1" "$4.tmp"
  (cd "$4.tmp" && git sparse-checkout set "$3")
  mv "$4.tmp/$3" "$4"
  rm -rf "$4.tmp"
}

sparse_pkg https://github.com/vernesong/OpenClash master luci-app-openclash luci-app-openclash

# sbwml README: clone into package/openlist
git clone --depth 1 https://github.com/sbwml/luci-app-openlist2.git openlist
test -f openlist/openlist2/Makefile
test -f openlist/luci-app-openlist2/Makefile
echo "=== openlist2 Makefile (check for lite/tags options) ==="
grep -nE 'GO_PKG|TAGS|lite|PKG_VERSION' openlist/openlist2/Makefile || true
