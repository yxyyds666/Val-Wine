#!/usr/bin/env python3
"""
Val-Wine macOS 15 兼容补丁：把 winemac.so 对 NSGlassEffectView（macOS 26 新类）的强导入改为弱导入。
运行时在 macOS 15 上加载 winemac.drv 时不再因找不到该类而失败；macOS 26 上行为不变。
用法: python3 patch_winemac_macos15.py /path/to/winemac.so
"""
import struct, sys, subprocess

SYMBOL = "_OBJC_CLASS_$_NSGlassEffectView"

def patch(path):
    d = bytearray(open(path, 'rb').read())
    magic, cputype, cpusub, filetype, ncmds, sizeofcmds, flags, res = struct.unpack_from('<IIIIIIII', d, 0)
    assert magic == 0xfeedfacf and cputype == 0x0100000c, "只支持 arm64 Mach-O"
    off = 32
    fix = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', d, off)
        if cmd == 0x80000034:
            dataoff, datasize = struct.unpack_from('<II', d, off + 8)
            fix = (dataoff, datasize)
        off += cmdsize
    assert fix, "未找到 LC_DYLD_CHAINED_FIXUPS"
    b = fix[0]
    ver, starts_off, imports_off, symbols_off, imports_count, imports_fmt, symbols_fmt = struct.unpack_from('<IIIIIII', d, b)
    assert imports_fmt in (1, 2, 3), f"未处理的 imports_fmt={imports_fmt}"
    entry_size = 4 if imports_fmt in (1, 2) else 8
    changed = False
    for idx in range(imports_count):
        w, = struct.unpack_from('<I', d, b + imports_off + idx * entry_size)
        if imports_fmt == 2:  # DYLD_CHAINED_IMPORT_ADDEND
            pass
        weak = (w >> 8) & 1
        name_off = w >> 9 if imports_fmt != 2 else w >> 9
        ns = b + symbols_off + name_off
        ne = d.index(0, ns)
        name = d[ns:ne].decode('utf-8', 'replace')
        if name == SYMBOL:
            if weak:
                print(f"已经是弱导入，无需修改: idx={idx} name={name}")
                return True
            w |= (1 << 8)
            struct.pack_into('<I', d, b + imports_off + idx * entry_size, w)
            print(f"已把导入 {name} 改为弱导入 (import idx={idx})")
            changed = True
    if not changed:
        print("未找到目标符号")
        return False
    open(path, 'wb').write(d)
    print("已写回文件，开始重新 ad-hoc 签名...")
    subprocess.run(['codesign', '--force', '--sign', '-', path], check=True)
    print("签名完成")
    return True

if __name__ == '__main__':
    sys.exit(0 if patch(sys.argv[1]) else 1)
