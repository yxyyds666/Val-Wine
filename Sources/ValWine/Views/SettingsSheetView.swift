import AppKit
import SwiftUI

struct SettingsSheetView: View {
    @ObservedObject var manager: WineContainerManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("VAL-WINE · SYSTEM & CONTAINER")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(1.8)
                        .foregroundStyle(Color.valRed)

                    Text("设置与系统权限")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                }

                Spacer()

                Text("启动器 L \(manager.currentLauncherVersion)\(manager.localRuntimeVersion.map { " · 运行时 Vw \($0)" } ?? "")")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.60))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.06))
                    .clipShape(Capsule())

                Button(action: { manager.showSettingsSheet = false }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.68))
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(manager.isMigratingStorage)
            }
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Section 1: Container Toggles & Launcher UI DPI Scale
                    sectionCard(title: "容器与显示选项", icon: "slider.horizontal.3") {
                        VStack(spacing: 10) {
                            // Windows Launcher UI Scale (DPI) selector
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("瓦启动器界面大小（Windows DPI 缩放）")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text("解决 Retina 高分屏下官方启动器与安装向导过小问题（不影响游戏内渲染分辨率，下次启动生效）")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.white.opacity(0.58))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    Text("\(WineContainerManager.dpiValue(forScalePercent: manager.state.launcherUIScalePercent)) DPI")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color(hex: 0xFF8A94))
                                }

                                HStack(spacing: 6) {
                                    ForEach(WineContainerManager.supportedLauncherUIScales, id: \.self) { pct in
                                        let isSelected = manager.state.launcherUIScalePercent == pct
                                        Button(action: { manager.setLauncherUIScalePercent(pct) }) {
                                            Text(pct == 150 ? "\(pct)% 推荐" : "\(pct)%")
                                                .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                                                .foregroundStyle(isSelected ? .white : .white.opacity(0.74))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 6)
                                                .background(isSelected ? Color.valRed : Color.white.opacity(0.06))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 5)
                                                        .stroke(isSelected ? Color.valRed : Color.white.opacity(0.12), lineWidth: 1)
                                                )
                                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            Divider().overlay(Color.white.opacity(0.08))

                            settingToggleRow(
                                title: "4:3 拉伸模式 (WINE_FORCE_4_3)",
                                subtitle: "无边框全屏自动拉伸，下次启动游戏生效",
                                isOn: Binding(
                                    get: { manager.state.force43Stretch },
                                    set: { _ in manager.toggleForce43Stretch() }
                                )
                            )

                            Divider().overlay(Color.white.opacity(0.08))

                            settingToggleRow(
                                title: "Metal HUD 性能监控",
                                subtitle: "在游戏右上角显示帧率与帧耗时监控",
                                isOn: Binding(
                                    get: { manager.state.metalHUDEnabled },
                                    set: { _ in manager.toggleMetalHUD() }
                                )
                            )

                            Divider().overlay(Color.white.opacity(0.08))

                            translationEngineRow

                            Divider().overlay(Color.white.opacity(0.08))

                            // Graphics Backend Switcher (DXMT / Malt-DXMT / Molten3D — available to all users)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("渲染后端切换（DXMT / Malt-DXMT / Molten3D）")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text(
                                            !manager.isHostMetal4Supported
                                                ? "当前 macOS 版本低于 26（不支持 Metal 4），已自动锁定默认 DXMT 以避免启动报错"
                                                : (manager.isMolten3DAvailable
                                                    ? "已就绪：Molten3D（\(manager.molten3DVersionSummary ?? "内置")），切换时自动备份与还原系统 DLL"
                                                    : "当前运行时未内置 Molten3D，可更新运行时或手动导入 .zip / .tzst / 目录")
                                        )
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.58))
                                        .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    if manager.state.customMolten3DPath != nil {
                                        Button("重置") {
                                            manager.clearCustomMolten3DPath()
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.75))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(Color.white.opacity(0.08))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                    Button("自定义导入") {
                                        manager.chooseOrImportMolten3DBackend()
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.white.opacity(0.12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                }

                                graphicsBackendButtons

                                if manager.effectiveGraphicsBackend == .maltDxmt {
                                    settingToggleRow(
                                        title: "Malt-DXMT 优先屏幕直出（Direct）",
                                        subtitle: "开启后主线程直出屏幕（Metal HUD 显示 Direct，全屏原生分辨率下绕过桌面合成）；关闭则使用 R3 异步 Mailbox 竞技队列",
                                        isOn: Binding(
                                            get: { manager.state.maltDxmtDirectPresent },
                                            set: { _ in manager.toggleMaltDxmtDirectPresent() }
                                        )
                                    )
                                    .padding(.top, 4)
                                }
                            }
                            .padding(.vertical, 2)

                            Divider().overlay(Color.white.opacity(0.08))

                            settingToggleRow(
                                title: "开发者模式（开发运行库 + 诊断日志）",
                                subtitle: manager.isUsingDevRuntime
                                    ? "当前已切换至本地开发运行库（共享现有游戏数据）并抓取诊断日志"
                                    : "开启后可使用本地开发运行库并抓取详细诊断日志，绝不影响游戏数据",
                                isOn: Binding(
                                    get: { manager.state.developerMode },
                                    set: { _ in manager.toggleDeveloperMode() }
                                )
                            )

                            if manager.state.developerMode {
                                Divider().overlay(Color.white.opacity(0.08))

                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("本地开发运行库（仅开发者模式生效）")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text(manager.state.devRuntimePath ?? "未配置（沿用云端运行库）")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.55))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    if manager.state.devRuntimePath != nil {
                                        Button("清除") {
                                            manager.clearDevRuntimeDirectory()
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.75))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.white.opacity(0.08))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                    Button("选择目录") {
                                        manager.chooseDevRuntimeDirectory()
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.valRed.opacity(0.85))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }

                    // Section 2: Host Audio Device Selection
                    audioDevicesSection

                    // Section 3: macOS Permissions & Re-Authorization
                    sectionCard(title: "macOS 系统权限与重新授权", icon: "hand.raised.fill") {
                        VStack(spacing: 10) {
                            permissionRow(
                                title: "麦克风权限（游戏内语音）",
                                detail: "用于队伍与小队语音通话；更新版本后若语音无声可点击重新授权",
                                status: manager.microphonePermissionState,
                                onReauthorize: {
                                    Task { await manager.reauthorizeMicrophonePermission() }
                                },
                                onOpenSettings: {
                                    manager.openSystemMicrophonePrivacySettings()
                                }
                            )

                            Divider().overlay(Color.white.opacity(0.08))

                            permissionRow(
                                title: "输入监控权限（原生高回报率鼠标）",
                                detail: "用于低延迟原始鼠标输入采集；重新签名后需在系统设置中勾选允许",
                                status: manager.inputMonitoringPermissionState,
                                onReauthorize: {
                                    manager.reauthorizeInputMonitoringPermission()
                                },
                                onOpenSettings: {
                                    manager.openSystemInputMonitoringPrivacySettings()
                                }
                            )

                            if manager.isStageManagerEnabled {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "squares.leading.rectangle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(hex: 0xFBBF24))
                                        .padding(.top, 1)
                                    Text("检测到系统已开启「台前调度」（Stage Manager）：运行时已启用登录弹窗跟随兼容，如仍遇到输入框分离或窗口跳动，可在控制中心临时关闭台前调度。")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(hex: 0xFDE68A).opacity(0.88))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color(hex: 0xF59E0B).opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .stroke(Color(hex: 0xF59E0B).opacity(0.28), lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                            }

                            if let permNote = manager.permissionStatusMessage {
                                HStack(spacing: 6) {
                                    Image(systemName: "info.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(hex: 0x38BDF8))
                                    Text(permNote)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.76))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 2)
                            }

                            HStack(spacing: 8) {
                                actionButton(title: "刷新权限状态", icon: "arrow.clockwise", accent: false) {
                                    manager.refreshMacOSPermissionStates()
                                }
                                actionButton(title: "全部重置并重新授权", icon: "arrow.triangle.2.circlepath", accent: true) {
                                    Task { await manager.reauthorizeAllPermissions() }
                                }
                                Spacer()
                            }
                            .padding(.top, 2)
                        }
                    }

                    // Section 3: External Storage Location & Migration (Issue #1)
                    if !manager.isRunningInDemoSession {
                        storageLocationSection
                    }

                    // Section 4: Container Directories & Maintenance
                    sectionCard(title: "容器目录与维护", icon: "shippingbox.fill") {
                        VStack(spacing: 10) {
                            HStack(spacing: 8) {
                                actionButton(title: "打开容器目录", icon: "folder", accent: false) {
                                    manager.openPrefixDirectory()
                                }
                                actionButton(title: "打开配置目录", icon: "gearshape", accent: false) {
                                    manager.openConfigDirectory()
                                }
                                actionButton(title: "打开日志目录", icon: "doc.text", accent: false) {
                                    manager.openLogsDirectory()
                                }
                                Spacer()
                            }

                            Divider().overlay(Color.white.opacity(0.08))

                            HStack(spacing: 8) {
                                actionButton(title: "检查云端更新", icon: "icloud.and.arrow.down", accent: false) {
                                    manager.showSettingsSheet = false
                                    Task { await manager.checkForRuntimeUpdates(silent: false) }
                                }
                                actionButton(title: "指定启动器 .exe...", icon: "doc.badge.gearshape", accent: false) {
                                    manager.showSettingsSheet = false
                                    manager.pickExistingLauncherViaPanel()
                                }
                                actionButton(title: "重新安装引导", icon: "arrow.counterclockwise", accent: false) {
                                    manager.showSettingsSheet = false
                                    manager.rerunOnboarding()
                                }
                                Spacer()
                            }

                            HStack(spacing: 8) {
                                actionButton(title: "一键强制清理容器残留进程", icon: "xmark.octagon", accent: true) {
                                    manager.forceCleanContainerProcesses()
                                }
                                Spacer()
                            }
                        }
                    }

                    // Section 4: Tutorial Recording Demo Mode (Isolated Val-Wine-Demo Sandbox)
                    sectionCard(title: "教程录制 · 演示模式", icon: "video.fill") {
                        VStack(alignment: .leading, spacing: 10) {
                            if manager.isRunningInDemoSession {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(Color(hex: 0xF59E0B))
                                        .frame(width: 7, height: 7)
                                    Text("当前正处于演示模式会话（独立临时目录 Val-Wine-Demo，原有容器与游戏完好保留）")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Color(hex: 0xFDE68A))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(hex: 0xF59E0B).opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                            }

                            settingToggleRow(
                                title: "下次启动从 0 开始演示安装",
                                subtitle: "开启后下次打开自动清空独立临时目录 Val-Wine-Demo，从下载云端运行时起完整重走一遍流程（绝不删原容器和游戏）",
                                isOn: Binding(
                                    get: { manager.demoModeNextLaunchArmed },
                                    set: { manager.setDemoModeNextLaunch($0) }
                                )
                            )

                            HStack(spacing: 8) {
                                if manager.isRunningInDemoSession {
                                    actionButton(title: "清空并从 0 重新录制", icon: "arrow.counterclockwise", accent: true) {
                                        manager.restartIntoFreshDemoMode()
                                    }
                                    actionButton(title: "退出演示并恢复原容器", icon: "arrow.uturn.backward", accent: false) {
                                        manager.exitDemoModeAndRestoreNormalContainer()
                                    }
                                } else {
                                    actionButton(title: "立即重启进入演示模式", icon: "play.circle.fill", accent: true) {
                                        manager.restartIntoFreshDemoMode()
                                    }
                                    if manager.hasDemoCacheOnDisk {
                                        actionButton(title: "清理演示临时缓存", icon: "trash", accent: false) {
                                            manager.clearDemoCacheDirectory()
                                        }
                                    }
                                }
                                Spacer()
                            }
                        }
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxHeight: 420)

            HStack {
                Text("当前配置目录：\(manager.paths.configURL.path)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(action: { manager.showSettingsSheet = false }) {
                    Text("完成")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 7)
                        .background(Color.valRed)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .disabled(manager.isMigratingStorage)
            }
            .padding(.top, 14)
        }
        .padding(24)
        .frame(width: 580)
        .background(Color(hex: 0x0D141F))
        .overlay(
            Rectangle()
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.valRed)
                .frame(width: 3)
        }
        .onAppear {
            manager.refreshMacOSPermissionStates()
            manager.refreshStorageUsage()
        }
    }

    @ViewBuilder
    private var storageLocationSection: some View {
        sectionCard(title: "存储位置与外置硬盘迁移", icon: "externaldrive.fill") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Text(manager.paths.storageMode.displayName)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(manager.isExternalStorageMissing ? Color(hex: 0xFF8A94) : Color(hex: 0x34D399))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background((manager.isExternalStorageMissing ? Color.valRed : Color(hex: 0x34D399)).opacity(0.16))
                        .clipShape(Capsule())

                    if let vol = manager.currentVolumeInspection {
                        Text("\(vol.volumeName) · \(vol.formatDisplayName)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.74))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Capsule())
                    }

                    Spacer()

                    if let usage = manager.storageUsage {
                        Text("总计 \(StorageMigrationManager.formatBytes(usage.totalBytes))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.80))
                    } else if manager.isLoadingStorageUsage {
                        ProgressView().controlSize(.mini)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(manager.paths.isCustomGames
                         ? "游戏库 (D: 盘)：\(manager.paths.gamesURL.path)"
                         : "容器根目录：\(manager.paths.rootURL.path)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let usage = manager.storageUsage {
                        Text("游戏本体 \(StorageMigrationManager.formatBytes(usage.gamesBytes)) · 容器系统 \(StorageMigrationManager.formatBytes(usage.prefixBytes)) · 运行时 \(StorageMigrationManager.formatBytes(usage.runtimeBytes))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.52))
                    }
                }

                if manager.isExternalStorageMissing {
                    HStack(spacing: 8) {
                        actionButton(title: "重新检测外置盘", icon: "arrow.clockwise", accent: true) {
                            manager.recheckExternalStorageMount()
                        }
                        actionButton(title: "切回本机默认目录", icon: "internaldrive", accent: false) {
                            manager.fallbackToLocalDefaultStorage()
                        }
                        Spacer()
                    }
                } else if manager.isMigratingStorage, let prog = manager.storageMigrationProgress {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(prog.phaseTitle)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text("\(Int(prog.fraction * 100))%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color.valRed)
                        }
                        ProgressView(value: prog.fraction, total: 1.0)
                            .tint(Color.valRed)
                        HStack {
                            Text(prog.detail)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.60))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("取消迁移") {
                                manager.cancelStorageMigration()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(hex: 0xFF8A94))
                        }
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Toggle(isOn: $manager.deleteOldStorageAfterMigration) {
                        Text("迁移校验通过后自动删除旧目录释放空间（取消勾选则保留原备份）")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.70))
                    }
                    .toggleStyle(.checkbox)

                    if let usage = manager.storageUsage,
                       usage.gamesBytes < 500_000_000,
                       usage.prefixBytes > 5_000_000_000 {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(hex: 0x38BDF8))
                                .padding(.top, 1)
                            Text("检测到当前游戏本体安装在容器系统盘（C: 盘，约 \(StorageMigrationManager.formatBytes(usage.prefixBytes))），如需释放这部分空间请点击下方「迁移整套容器 (APFS)」。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.76))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color(hex: 0x38BDF8).opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }

                    Text("整套迁移（约省 100% 空间）需要外置 APFS 盘；手头是 ExFAT 移动硬盘可直接用「仅迁移游戏库 D: 盘」（无需格式化，可省约 90% 空间）。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.52))
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        actionButton(title: "迁移整套容器 (APFS)", icon: "externaldrive.badge.plus", accent: true) {
                            manager.chooseAndMigrateStorage(mode: .fullContainer)
                        }
                        actionButton(title: "仅迁游戏库 D: (支持 ExFAT)", icon: "gamecontroller.fill", accent: false) {
                            manager.chooseAndMigrateStorage(mode: .gamesOnly)
                        }
                        Spacer()
                    }

                    HStack(spacing: 8) {
                        actionButton(title: "关联已有外置目录", icon: "link", accent: false) {
                            manager.chooseAndAttachExistingExternalStorage()
                        }
                        if manager.paths.storageMode != .localDefault {
                            actionButton(title: "迁回本机默认位置", icon: "internaldrive.fill", accent: false) {
                                manager.migrateBackToLocalDefault()
                            }
                        }
                        Spacer()
                    }
                }

                if let okMsg = manager.storageStatusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0x34D399))
                        Text(okMsg)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.80))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let errMsg = manager.storageErrorMessage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0xFF8A94))
                            .padding(.top, 1)
                        Text(errMsg)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0xFFB4BC))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var translationEngineRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("翻译层引擎（Cross86 / FEX）")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(
                        manager.isFexAvailable
                            ? "已就绪：FEX（\(manager.resolvedFexRuntime?.sourceLabel ?? "FEX")），切换时自动同步独立运行库与转译组件，共享游戏数据"
                            : "未检测到 FEX 运行库，请先升级至最新云端运行时，或点击右侧「选择目录」指定本地目录"
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if manager.state.fexRuntimePath != nil {
                    Button("清除") {
                        manager.clearFexRuntimeDirectory()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                Button("选择目录") {
                    manager.chooseFexRuntimeDirectory()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            HStack(spacing: 8) {
                ForEach(TranslationEngine.allCases, id: \.self) { engine in
                    translationEngineButton(engine)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func translationEngineButton(_ engine: TranslationEngine) -> some View {
        let isSelected = manager.effectiveTranslationEngine == engine
        let isDisabled = (engine == .fex && !manager.isFexAvailable)
        Button(action: { manager.setTranslationEngine(engine) }) {
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isSelected ? .white : (isDisabled ? Color.white.opacity(0.20) : Color.white.opacity(0.38)))
                        .frame(width: 6, height: 6)
                    Text(engine.displayName)
                        .font(.system(size: 11.5, weight: isSelected ? .bold : .semibold))
                }
                Text(engine.shortSubtitle)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isSelected ? .white.opacity(0.88) : (isDisabled ? .white.opacity(0.26) : .white.opacity(0.52)))
            }
            .foregroundStyle(isSelected ? .white : (isDisabled ? .white.opacity(0.35) : .white.opacity(0.82)))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(isSelected ? Color.valRed : Color.white.opacity(0.06))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? Color.valRed : Color.white.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    @ViewBuilder
    private var graphicsBackendButtons: some View {
        HStack(spacing: 8) {
            ForEach(GraphicsBackend.allCases, id: \.self) { backend in
                graphicsBackendButton(backend)
            }
        }
    }

    @ViewBuilder
    private func graphicsBackendButton(_ backend: GraphicsBackend) -> some View {
        let isSelected = manager.effectiveGraphicsBackend == backend
        let isDisabled = (backend == .molten3d && !manager.isMolten3DAvailable)
            || (backend == .dxmt && !manager.isOfficialDXMTAvailable)
        Button(action: { manager.setGraphicsBackend(backend) }) {
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isSelected ? .white : (isDisabled ? Color.white.opacity(0.20) : Color.white.opacity(0.38)))
                        .frame(width: 6, height: 6)
                    Text(backend.displayName)
                        .font(.system(size: 11.5, weight: isSelected ? .bold : .semibold))
                }
                Text(backend.shortSubtitle)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isSelected ? .white.opacity(0.88) : (isDisabled ? .white.opacity(0.26) : .white.opacity(0.52)))
            }
            .foregroundStyle(isSelected ? .white : (isDisabled ? .white.opacity(0.35) : .white.opacity(0.82)))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(isSelected ? Color.valRed : Color.white.opacity(0.06))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? Color.valRed : Color.white.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    @ViewBuilder
    private var audioDevicesSection: some View {
        sectionCard(title: "音频设备挂载自选（过滤虚拟/远控声卡）", icon: "speaker.wave.2.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text("仅勾选需要挂载进容器的物理扬声器/耳机与麦克风；取消勾选可屏蔽虚拟与远控声卡并清理容器内旧设备缓存（下次启动生效）。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.60))
                    .fixedSize(horizontal: false, vertical: true)

                if manager.hostAudioDevices.isEmpty {
                    Text("暂未检测到音频设备，点击下方「刷新设备」重新扫描。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(manager.hostAudioDevices) { dev in
                            audioDeviceRow(dev)
                        }
                    }
                }

                if let audioNote = manager.audioStatusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0x34D399))
                        Text(audioNote)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 8) {
                    actionButton(title: "刷新设备", icon: "arrow.clockwise", accent: false) {
                        manager.refreshHostAudioDevices()
                    }
                    actionButton(title: "仅选物理设备", icon: "hifispeaker.fill", accent: false) {
                        manager.selectPhysicalAudioDevicesOnly()
                    }
                    actionButton(title: "清理未选缓存", icon: "trash.fill", accent: false) {
                        manager.cleanUnselectedAudioCache()
                    }
                    Spacer()
                }
            }
        }
        .onAppear {
            manager.refreshHostAudioDevices()
        }
    }

    @ViewBuilder
    private func audioDeviceRow(_ dev: HostAudioDevice) -> some View {
        let isOn = manager.isAudioDeviceAllowed(dev.uid)
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { _ in manager.toggleAudioDevice(dev.uid) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(dev.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isOn ? .white : .white.opacity(0.50))
                        .lineLimit(1)
                    ForEach(dev.roleBadges, id: \.self) { badge in
                        let isVirt = badge == "虚拟/远控"
                        Text(badge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isVirt ? Color(hex: 0xFBBF24) : .white.opacity(0.75))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(isVirt ? Color(hex: 0xF59E0B).opacity(0.18) : Color.white.opacity(0.09))
                            .clipShape(Capsule())
                    }
                }
                Text(dev.uid)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(isOn ? 0.06 : 0.025))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.white.opacity(isOn ? 0.14 : 0.06), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func sectionCard<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.valRed)
                Text(title)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
            }

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.white.opacity(0.09), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func settingToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Color.valRed)
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        status: MacOSPermissionState,
        onReauthorize: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)

                    Text(status.label)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(status.foregroundColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(status.backgroundColor)
                        .clipShape(Capsule())
                }
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            HStack(spacing: 6) {
                Button(action: onReauthorize) {
                    Text("重新授权")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.valRed.opacity(0.88))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)

                Button(action: onOpenSettings) {
                    Text("系统设置 ↗")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func actionButton(title: String, icon: String, accent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(accent ? Color(hex: 0xFFB4BC) : .white.opacity(0.84))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(accent ? Color.valRed.opacity(0.18) : Color.white.opacity(0.07))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(accent ? Color.valRed.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }
}
