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

                            // CPU Translation Backend Switcher (Developer Mode only until FEX stabilizes)
                            if manager.state.developerMode {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("转译后端切换（cross86 / FEX · 开发者）")
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(.white)
                                            Text(
                                                manager.isFEXAvailable
                                                    ? "已就绪：FEX（\(manager.fexRuntimeSummary ?? "Malt-Fex")），切换时自动同步 xtajit64/xtajit 并保留游戏数据"
                                                    : "未检测到本地 FEX 运行库，可点击「选择 FEX 目录」关联 runtime-val-wine-fex"
                                            )
                                            .font(.system(size: 11))
                                            .foregroundStyle(.white.opacity(0.58))
                                            .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer()
                                        if manager.state.customFEXRuntimePath != nil {
                                            Button("重置") {
                                                manager.clearCustomFEXRuntimeDirectory()
                                            }
                                            .buttonStyle(.plain)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.75))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(Color.white.opacity(0.08))
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                        }
                                        Button("选择 FEX 目录") {
                                            manager.chooseCustomFEXRuntimeDirectory()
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
                                        ForEach(TranslationBackend.allCases, id: \.self) { backend in
                                            let isSelected = manager.effectiveTranslationBackend == backend
                                            let isDisabled = (backend == .fex && !manager.isFEXAvailable)
                                            Button(action: { manager.setTranslationBackend(backend) }) {
                                                HStack(spacing: 6) {
                                                    Circle()
                                                        .fill(isSelected ? .white : (isDisabled ? Color.white.opacity(0.20) : Color.white.opacity(0.38)))
                                                        .frame(width: 6, height: 6)
                                                    Text(backend == .cross86 ? "cross86（默认）" : "FEX（Malt-Fex）")
                                                        .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                                                }
                                                .foregroundStyle(isSelected ? .white : (isDisabled ? .white.opacity(0.35) : .white.opacity(0.78)))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 6.5)
                                                .background(isSelected ? Color.valRed : Color.white.opacity(0.06))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 5)
                                                        .stroke(isSelected ? Color.valRed : Color.white.opacity(0.12), lineWidth: 1)
                                                )
                                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(isDisabled)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)

                                Divider().overlay(Color.white.opacity(0.08))
                            }

                            // Graphics Backend Switcher (DXMT / Molten3D — available to all users)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("渲染后端切换（DXMT / Molten3D）")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text(
                                            !manager.isHostMetal4Supported
                                                ? "当前 macOS 版本低于 26（不支持 Metal 4），已自动锁定默认 DXMT 以避免启动报错"
                                                : (manager.isMolten3DAvailable
                                                    ? "已就绪：Molten3D（\(manager.molten3DVersionSummary ?? "内置")），切换时自动备份与还原系统 DLL"
                                                    : "当前运行时未内置 Molten3D，可更新运行时或手动导入 .tzst / 目录")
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

                                HStack(spacing: 8) {
                                    ForEach(GraphicsBackend.allCases, id: \.self) { backend in
                                        let isSelected = manager.effectiveGraphicsBackend == backend
                                        let isDisabled = (backend == .molten3d && !manager.isMolten3DAvailable)
                                        Button(action: { manager.setGraphicsBackend(backend) }) {
                                            HStack(spacing: 6) {
                                                Circle()
                                                    .fill(isSelected ? .white : (isDisabled ? Color.white.opacity(0.20) : Color.white.opacity(0.38)))
                                                    .frame(width: 6, height: 6)
                                                Text(backend == .dxmt ? "DXMT（默认稳定）" : "Molten3D（实验）")
                                                    .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                                            }
                                            .foregroundStyle(isSelected ? .white : (isDisabled ? .white.opacity(0.35) : .white.opacity(0.78)))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6.5)
                                            .background(isSelected ? Color.valRed : Color.white.opacity(0.06))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 5)
                                                    .stroke(isSelected ? Color.valRed : Color.white.opacity(0.12), lineWidth: 1)
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isDisabled)
                                    }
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

                    // Section 2: macOS Permissions & Re-Authorization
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

                    // Section 3: Container Directories & Maintenance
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
                Text("所有配置保存在 ~/Library/Application Support/Val-Wine/config")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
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
        }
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
