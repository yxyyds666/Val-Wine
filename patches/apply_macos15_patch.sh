#!/usr/bin/env bash
# 让 Val-Wine 运行时 Vw 1.0.x 在 macOS 15（及以下）可用的补丁脚本
# 作用：把 winemac.so 对 macOS 26 新类 NSGlassEffectView 的强导入改成弱导入，并重新 ad-hoc 签名
# 用法: ./patches/apply_macos15_patch.sh [运行时目录]
set -euo pipefail
RUNTIME="${1:-$HOME/Library/Application Support/Val-Wine/runtime}"
WINEMAC="$RUNTIME/lib/wine/aarch64-unix/winemac.so"
BACKUP_DIR="$(dirname "$RUNTIME")/backup"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [[ ! -f "$WINEMAC" ]]; then
  echo "找不到 $WINEMAC，请确认运行时已下载" >&2
  exit 1
fi
if LC_ALL=C grep -q "NSGlassEffectView" "$WINEMAC"; then
  mkdir -p "$BACKUP_DIR"
  if [[ ! -f "$BACKUP_DIR/winemac.so.orig" ]]; then
    cp "$WINEMAC" "$BACKUP_DIR/winemac.so.orig"
    echo "已备份原始文件到 $BACKUP_DIR/winemac.so.orig"
  fi
  python3 "$SCRIPT_DIR/patch_winemac_macos15.py" "$WINEMAC"
else
  echo "当前 winemac.so 无 NSGlassEffectView 依赖，无需打补丁"
fi
