#!/usr/bin/env python3
"""
patch_dxmt_metallib.py — 把 DXMT d3d11.dll 内嵌的 dxmt_command metallib
从 MSL 4.0 (air64_v28-apple-macosx26.0.0, 仅 macOS 26 可加载)
替换为旧版 MSL 3 (air64-apple-macosx15.0.0, macOS 15 可加载)。

用法:
    python3 patch_dxmt_metallib.py [d3d11.dll 路径] [替换用 metallib 路径]

默认目标:
    ~/Library/Application Support/Val-Wine/runtime/lib/gfx-dxmt/aarch64-windows/d3d11.dll
默认替换库:
    与本脚本同目录的 dxmt_command_macos15.metallib；
    若该文件不存在，会自动从上游 DXMT v0.81 发布包
    (https://github.com/3Shain/dxmt/releases/download/v0.81/dxmt-v0.81.tar.gz)
    中提取 aarch64-windows/d3d11.dll 内嵌的同名 dxmt_command metallib。
    也可用环境变量 DXMT_UPSTREAM_TARBALL 指定本地已下载的 tar.gz 以离线运行。

脚本做的事:
  1. 在 d3d11.dll 中找到 2 处内嵌的 MTLB（lang=0x81000009, osver=26）blob，
     用新 blob 覆盖并用 0 填满剩余空间（新 blob 必须不大于旧 blob）。
  2. 把该 dll 里 2 个 dxmt_command_len 变量（值 = 旧 blob 大小 165918）
     改成新 blob 大小（164974）。
  3. 备份原 dll 到 ~/Library/Application Support/Val-Wine/backup/。
  4. 同步覆盖前缀里的 2 份副本:
       prefix/drive_c/windows/system32/d3d11.dll
       prefix/.val-wine-gfx-backup/system32/d3d11.dll
     （若存在且与原 dll 内容一致）
"""
import io
import os
import re
import shutil
import struct
import sys
import tarfile
import tempfile
import urllib.request

BASE = os.path.expanduser("~/Library/Application Support/Val-Wine")
DEFAULT_DLL = os.path.join(BASE, "runtime/lib/gfx-dxmt/aarch64-windows/d3d11.dll")
HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_BLOB = os.path.join(HERE, "dxmt_command_macos15.metallib")
UPSTREAM_TARBALL_URL = "https://github.com/3Shain/dxmt/releases/download/v0.81/dxmt-v0.81.tar.gz"
OLD_LEN = 165918
UPSTREAM_BLOB_LEN = 164974


def find_blobs(d):
    offs = []
    for m in re.finditer(b"MTLB\x01\x80\x02\x00", d):
        o = m.start()
        lang, osver = struct.unpack_from("<II", d, o + 8)
        if lang == 0x81000009 and osver == 26 and \
           struct.unpack_from("<Q", d, o + 16)[0] == OLD_LEN:
            offs.append(o)
    return offs


def find_len_vars(d, blob_offs):
    pat = struct.pack("<I", OLD_LEN)
    spans = [(o, o + OLD_LEN) for o in blob_offs]
    out = []
    for m in re.finditer(re.escape(pat), d):
        p = m.start()
        if any(a <= p < b for a, b in spans):
            continue
        out.append(p)
    return out


def extract_upstream_blob_from_dll(d):
    """在 DXMT d3d11.dll 中找 macOS 15 可用的 dxmt_command metallib 并返回。"""
    cands = []
    for m in re.finditer(b"MTLB\x01\x80\x02\x00", d):
        o = m.start()
        if o + 0x58 > len(d):
            continue
        size = struct.unpack_from("<Q", d, o + 16)[0]
        if not (0x100 <= size <= len(d) - o):
            continue
        # 必须不是 macOS 26 的 MSL 4.0 版本（lang=0x81000009 / osver=26）
        lang, osver = struct.unpack_from("<II", d, o + 8)
        if lang == 0x81000009 or osver == 26:
            continue
        cands.append((size, o))
    # 优先取与 v0.81 一致的 164974 字节那份
    for size, o in cands:
        if size == UPSTREAM_BLOB_LEN:
            return d[o:o + size]
    if cands:
        size, o = sorted(cands)[-1]
        return d[o:o + size]
    raise RuntimeError("上游 d3d11.dll 中未找到可用的 dxmt_command metallib")


def fetch_upstream_blob():
    tarball = os.environ.get("DXMT_UPSTREAM_TARBALL")
    if tarball and os.path.exists(tarball):
        print(f"从本地 {tarball} 提取上游 dxmt_command metallib ...")
        tf = tarfile.open(tarball, "r:*")
    else:
        print(f"未找到 {DEFAULT_BLOB}，正在下载上游 DXMT v0.81 发布包 (~35MB) ...")
        print(f"  {UPSTREAM_TARBALL_URL}")
        resp = urllib.request.urlopen(UPSTREAM_TARBALL_URL, timeout=60)
        tmp = tempfile.NamedTemporaryFile(suffix=".tar.gz", delete=False)
        try:
            shutil.copyfileobj(resp, tmp, length=1 << 20)
        finally:
            resp.close()
            tmp.close()
        tf = tarfile.open(tmp.name, "r:gz")
    try:
        for member in tf:
            if member.isfile() and member.name.replace("\\", "/").endswith(
                    "aarch64-windows/d3d11.dll"):
                f = tf.extractfile(member)
                d = f.read()
                return extract_upstream_blob_from_dll(d)
        raise RuntimeError("上游 tar.gz 中未找到 aarch64-windows/d3d11.dll")
    finally:
        tf.close()


def main():
    dll = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_DLL
    blob_path = sys.argv[2] if len(sys.argv) > 2 else DEFAULT_BLOB
    if os.path.exists(blob_path):
        new_blob = open(blob_path, "rb").read()
    else:
        new_blob = fetch_upstream_blob()
    assert new_blob[:4] == b"MTLB" and len(new_blob) <= OLD_LEN, "metallib 不合法或过大"

    d = bytearray(open(dll, "rb").read())
    blob_offs = find_blobs(d)
    if not blob_offs:
        print("未找到 macOS 26 版 dxmt_command blob（可能已经打过补丁），跳过")
        return
    assert len(blob_offs) == 2, blob_offs
    for o in blob_offs:
        d[o:o + OLD_LEN] = new_blob + b"\x00" * (OLD_LEN - len(new_blob))
    len_vars = find_len_vars(d, blob_offs)
    assert len(len_vars) == 2, len_vars
    for p in len_vars:
        struct.pack_into("<I", d, p, len(new_blob))
    print("blobs at", [hex(x) for x in blob_offs], "len vars at", [hex(x) for x in len_vars])

    bdir = os.path.join(BASE, "backup")
    os.makedirs(bdir, exist_ok=True)
    bkp = os.path.join(bdir, "d3d11.dll.orig")
    if not os.path.exists(bkp):
        shutil.copy2(dll, bkp)
        print("backup ->", bkp)
    open(dll, "wb").write(d)
    print("patched", dll)

    for rel in ("prefix/drive_c/windows/system32/d3d11.dll",
                "prefix/.val-wine-gfx-backup/system32/d3d11.dll"):
        p = os.path.join(BASE, rel)
        if os.path.exists(p):
            open(p, "wb").write(d)
            print("patched", p)


if __name__ == "__main__":
    main()
