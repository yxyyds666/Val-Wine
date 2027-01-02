# macOS 15 兼容补丁说明

Val-Wine 云端运行时 Vw 1.0.0 ~ 1.0.3 是在 macOS 26 下编译的，其中
`runtime/lib/wine/aarch64-unix/winemac.so`（负责创建窗口的图形驱动）是强导入
`OBJC_CLASS_$_NSGlassEffectView`（macOS 26 才有的 AppKit 类），
且 `minos 26.0`。在 macOS 14 / 15 上 `winemac.drv` 初始化失败，导致
`nodrv_CreateWindow / The graphics driver is missing`，容器无法弹出任何窗口，
安装包、游戏启动器都无法运行。

## 补丁做了什么

`patch_winemac_macos15.py` 解析 Mach-O 的 `LC_DYLD_CHAINED_FIXUPS` 导入表，
把 `_OBJC_CLASS_$_NSGlassEffectView` 的导入标志从强导入改为弱导入（weak_import），
然后 `codesign --force --sign -` 重新 ad-hoc 签名。

- macOS 15：类不存在 → 绑定为 nil，加载成功；程序里 `wantsFallbackMaterial`
  判断会让窗口走 `NSVisualEffectView` 降级分支（原版就是为低系统准备的 fallback），
  玻璃效果分支不会被调用。
- macOS 26：类存在 → 照常绑定，行为不变。

## 使用

```bash
./patches/apply_macos15_patch.sh
```

或指定运行时目录：`./patches/apply_macos15_patch.sh /path/to/runtime`

注意：在启动器里点击「检查运行时更新 / 修复运行时」重新拉取文件后，
winemac.so 会被云端原版覆盖，需要重新执行一次本脚本。
原始文件备份位于 `~/Library/Application Support/Val-Wine/backup/`。

---

# DXMT 着色器库（metallib）macOS 15 兼容补丁

## 问题

`AclosGameProxy.exe`（登录器后台代理）一启动就退出，日志里有：

```
err: Failed to create internal command library: Error Domain=MTLLibraryErrorDomain
     Code=1 "This library is using language version 4.0 which is not supported on this OS."
```

原因：云端的 `runtime/lib/gfx-dxmt/aarch64-windows/d3d11.dll` 是在 macOS 26 SDK
下编译的，里面内嵌了两份 `dxmt_command` metallib（`MTLB` 容器，
`lang=0x81000009 / osver=26`，内部 AIR 位码 `air64_v28-apple-macosx26.0.0`、
`!air.language_version = Metal 4.0.0`），macOS 15 的 Metal 框架直接拒绝加载，
DXMT 在 `InternalCommandLibrary` 构造里 `abort()`。

## 修复方法

用上游 DXMT v0.81 发布包中 `aarch64-windows/d3d11.dll` 内嵌的同名 `dxmt_command`
metallib 替换（`air64-apple-macosx15.0.0`、`metalfe-32023.368`，39 个 kernel 函数
名与云端版完全一致，大小 164974 字节 < 原 165918 字节），并把 dll .data 里两个
`dxmt_command_len` 变量同步改成 164974。macOS 15.7.5 实测 `newLibraryWithData`
加载成功（39 个函数）。

- `patch_dxmt_metallib.py`：打补丁脚本。若同目录没有预置的
  `dxmt_command_macos15.metallib`，脚本会自动从上游 DXMT v0.81 发布包
  （`https://github.com/3Shain/dxmt/releases/download/v0.81/dxmt-v0.81.tar.gz`，
  约 35MB）中提取替换用 metallib（不会提交二进制到仓库；离线环境可用
  `DXMT_UPSTREAM_TARBALL=/path/to/dxmt-v0.81.tar.gz` 指定本地包）。
  脚本会自动备份原 dll 到 `backup/d3d11.dll.orig`，并同时覆盖
  `prefix/drive_c/windows/system32/` 和 `prefix/.val-wine-gfx-backup/system32/` 里的副本。

## 使用

```bash
python3 patches/patch_dxmt_metallib.py
```

同样地，「修复运行时」后 `d3d11.dll` 会被覆盖回原版，需要重新执行本脚本。
（或者在 Val-Wine 启动器的图形后端里切到其他后端时，若它从
`.val-wine-gfx-backup` 恢复文件，本脚本也已一并处理过那份备份。）

补充：另一个图形后端 Molten3D 的 `Molten3D-metal.so` 也是 macOS 26 构建，
在 15.7.5 上会因 `-[AGXG13XDevice queryTimestampFrequency]: unrecognized selector`
崩溃，所以请保持 `graphicsBackend = dxmt`。
