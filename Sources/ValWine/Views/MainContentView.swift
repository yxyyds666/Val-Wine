import AppKit
import SwiftUI

struct MainContentView: View {
    @ObservedObject var manager: WineContainerManager
    @State private var pulseDot = false
    @State private var isCtaHovered = false

    private var isRunning: Bool {
        manager.phase == .running || manager.phase == .stopping
    }

    private var isBusy: Bool {
        manager.phase == .checkingVersion
            || (manager.phase == .preflight && manager.preflightState.isBusy)
            || manager.phase == .launching
            || manager.phase == .stopping
            || manager.isExternalStorageMissing
            || manager.isMigratingStorage
    }

    var body: some View {
        ZStack {
            // 1. Background Window Configuration (native traffic lights top-left, empty top-right)
            WindowConfigurator()
                .frame(width: 0, height: 0)

            // 2. Full-bleed poster background + Style C diagonal dark mask
            PosterBackgroundView()

            // 3. Ready / Running Content (Style C right hero + bottom bar)
            if !manager.phase.isOnboardingVisible {
                readyAndRunningLayer
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // 4. First-launch Onboarding Overlay
            if manager.phase.isOnboardingVisible {
                OnboardingCardView(manager: manager)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            // 5. Stage 1 Version & Signature Self-Check Overlay
            if manager.phase == .checkingVersion {
                VersionCheckOverlayView(manager: manager)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .frame(minWidth: 900, idealWidth: 960, minHeight: 540, idealHeight: 580)
        .animation(.easeInOut(duration: 0.28), value: manager.phase.isOnboardingVisible)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: manager.phase)
        .sheet(isPresented: $manager.showUpdateSheet) {
            RuntimeUpdateSheetView(manager: manager)
                .interactiveDismissDisabled(manager.isUpdatingRuntime || manager.isUpdatingLauncher || manager.isForceUpdateRequired)
        }
        .sheet(isPresented: $manager.showSettingsSheet) {
            SettingsSheetView(manager: manager)
                .interactiveDismissDisabled(manager.isMigratingStorage)
        }
        .sheet(isPresented: $manager.showCommunitySheet) {
            CommunityGroupSheetView(manager: manager)
        }
        .sheet(isPresented: $manager.showHardwareSheet) {
            HardwarePassthroughSheetView(manager: manager)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) {
                pulseDot = true
            }
        }
    }

    // MARK: - Style C Ready & Running Layer

    private var readyAndRunningLayer: some View {
        ZStack {
            // Right middle-upper hero block (Style C signature)
            VStack(alignment: .trailing, spacing: 0) {
                Spacer()
                    .frame(height: 118)

                HStack {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 10) {
                        Text("NATIVE ARM64EC · INDEPENDENT CONTAINER")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(2.4)
                            .foregroundStyle(Color.valRed)

                        Text("无畏契约")
                            .font(.system(size: 42, weight: .black))
                            .tracking(1.5)
                            .foregroundStyle(.white)

                        Text(heroSubtitle)
                            .font(.system(size: 12.5))
                            .lineSpacing(6)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.white.opacity(0.64))
                    }
                    .frame(width: 340, alignment: .trailing)
                }
                .padding(.trailing, 36)
                .opacity(manager.phase == .preflight ? 0.14 : 1.0)
                .animation(.easeInOut(duration: 0.24), value: manager.phase == .preflight)

                Spacer()
            }

            // Bottom main bar: Brand + Status on left, Preflight Drawer + Timer + Double-frame CTA on right
            VStack(spacing: 0) {
                Spacer()

                HStack(alignment: .bottom, spacing: 20) {
                    // Bottom-left brand & container status indicator
                    VStack(alignment: .leading, spacing: 7) {
                        Text("VAL-WINE")
                            .font(.system(size: 34, weight: .heavy))
                            .tracking(3.0)
                            .foregroundStyle(.white)

                        HStack(spacing: 8) {
                            statusIndicatorDot

                            Text(statusLineText)
                                .font(.system(size: 12))
                                .foregroundStyle(manager.errorMessage != nil ? Color(hex: 0xFF8A94) : .white.opacity(0.70))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        if manager.isExternalStorageMissing {
                            HStack(spacing: 8) {
                                Image(systemName: "externaldrive.badge.xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0xFF8A94))
                                Text("外置存储未连接：\(manager.missingExternalPath ?? "")")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color(hex: 0xFFB4BC))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Button("重新检测") {
                                    manager.recheckExternalStorageMount()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.valRed)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                Button("切回本地") {
                                    manager.fallbackToLocalDefaultStorage()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.84))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                            .padding(.top, 2)
                        } else if manager.isStageManagerEnabled && manager.errorMessage == nil {
                            HStack(spacing: 5) {
                                Image(systemName: "squares.leading.rectangle")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color(hex: 0xFBBF24))
                                Text("检测到台前调度已开启（已启用弹窗跟随兼容，如登录框异常可在控制中心临时关闭）")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Color(hex: 0xFDE68A).opacity(0.82))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                    }

                    Spacer()

                    // Bottom-right drawer (rises smoothly above CTA during .preflight) + timer + Style C CTA
                    VStack(alignment: .trailing, spacing: 12) {
                        if manager.phase == .preflight {
                            LaunchPreflightDrawerView(manager: manager)
                                .transition(
                                    .asymmetric(
                                        insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .move(edge: .bottom).combined(with: .opacity)
                                    )
                                )
                        }

                        HStack(alignment: .center, spacing: 14) {
                            if isRunning {
                                Text(manager.formattedElapsedTime)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.74))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.black.opacity(0.38))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .transition(.opacity)
                            }

                            tacticalCtaButton
                        }
                    }
                }
                .padding(.horizontal, 34)
                .padding(.bottom, 30)
            }

            // Left-edge collapsible announcement dock (Style C glass card)
            leftAnnouncementDock

            // Top bar: Top-left Settings pill (clear of macOS traffic lights) + Top-right Version & Developer pills
            VStack {
                HStack(spacing: 8) {
                    Button(action: {
                        manager.refreshMacOSPermissionStates()
                        manager.showSettingsSheet = true
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text("设置")
                                .font(.system(size: 11.5, weight: .semibold))
                                .tracking(0.5)
                        }
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.38))
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("打开容器设置与 macOS 权限重新授权")
                    .onHover { hovering in
                        if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                    }

                    Button(action: { manager.showCommunitySheet = true }) {
                        HStack(spacing: 5) {
                            Image(systemName: "bubble.left.and.bubble.right.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.valRed)
                            Text("进入交流群")
                                .font(.system(size: 11.5, weight: .semibold))
                                .tracking(0.4)
                        }
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.38))
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("加入 Val-Wine 交流群（QQ 群号 752982713）")
                    .onHover { hovering in
                        if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                    }

                    Spacer()

                    Button(action: {
                        if manager.latestManifest != nil {
                            manager.showUpdateSheet = true
                        } else {
                            Task { await manager.checkForRuntimeUpdates(silent: false) }
                        }
                    }) {
                        HStack(spacing: 6) {
                            if manager.isCheckingUpdate || manager.isUpdatingRuntime || manager.isUpdatingLauncher {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Circle()
                                    .fill(manager.hasAnyUpdate ? Color.valRed : Color(hex: 0x34D399))
                                    .frame(width: 7, height: 7)
                                    .shadow(color: (manager.hasAnyUpdate ? Color.valRed : Color(hex: 0x34D399)).opacity(0.8), radius: 4)
                            }

                            Text(runtimeBadgeLabel)
                                .font(.system(size: 11.5, weight: .semibold))
                                .tracking(0.4)
                        }
                        .foregroundStyle(manager.hasAnyUpdate ? Color(hex: 0xFFB4BC) : .white.opacity(0.82))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(manager.hasAnyUpdate ? Color.valRed.opacity(0.20) : Color.black.opacity(0.38))
                        .overlay(
                            Capsule()
                                .stroke(
                                    manager.hasAnyUpdate ? Color.valRed.opacity(0.75) : Color.white.opacity(0.16),
                                    lineWidth: 1
                                )
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("检查或热更新 Val-Wine 运行时（dl.yuxi0625.top）")
                    .onHover { hovering in
                        if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                    }

                    if manager.state.developerMode {
                        Button(action: {
                            manager.refreshHardwarePassthroughReport()
                            manager.showHardwareSheet = true
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "cpu.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0x34D399))
                                Text("硬件透传")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.42))
                            .overlay(
                                Capsule()
                                    .stroke(Color(hex: 0x34D399).opacity(0.42), lineWidth: 1)
                            )
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("查看本机真实硬件透传与一机一码档案（仅开发者模式可见）")
                        .onHover { hovering in
                            if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                        }
                        .transition(.opacity.combined(with: .move(edge: .trailing)))

                        Button(action: { manager.openLogsDirectory() }) {
                            HStack(spacing: 5) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("日志")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.86))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.42))
                            .overlay(
                                Capsule()
                                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
                            )
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("打开诊断日志目录")
                        .onHover { hovering in
                            if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                        }
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }

                    Button(action: {
                        manager.refreshMacOSPermissionStates()
                        manager.refreshHostAudioDevices()
                        manager.showSettingsSheet = true
                    }) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(
                                    manager.effectiveGraphicsBackend == .molten3d
                                        ? Color(hex: 0x38BDF8)
                                        : (manager.effectiveGraphicsBackend == .dxmt ? Color(hex: 0xA78BFA) : Color(hex: 0x34D399))
                                )
                                .frame(width: 6, height: 6)
                            Text("\(manager.effectiveTranslationEngine.displayName) · \(manager.effectiveGraphicsBackend.displayName)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .tracking(0.4)
                        }
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.38))
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("当前环境：\(manager.effectiveTranslationEngine.displayName) · \(manager.effectiveGraphicsBackend.displayName)（点击打开设置切换）")
                    .onHover { hovering in
                        if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                    }

                    Button(action: { manager.toggleDeveloperMode() }) {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(manager.state.developerMode ? Color(hex: 0xF59E0B) : Color.white.opacity(0.35))
                                .frame(width: 7, height: 7)
                                .shadow(color: manager.state.developerMode ? Color(hex: 0xF59E0B).opacity(0.85) : .clear, radius: 5)

                            Text(manager.state.developerMode
                                 ? (manager.isUsingDevRuntime ? "开发版运行库 · 开" : "开发者模式 · 开")
                                 : "开发者模式")
                                .font(.system(size: 11.5, weight: .semibold))
                                .tracking(0.6)
                        }
                        .foregroundStyle(manager.state.developerMode ? Color(hex: 0xFDE68A) : .white.opacity(0.76))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(manager.state.developerMode ? Color(hex: 0xF59E0B).opacity(0.18) : Color.black.opacity(0.38))
                        .overlay(
                            Capsule()
                                .stroke(
                                    manager.state.developerMode ? Color(hex: 0xF59E0B).opacity(0.72) : Color.white.opacity(0.16),
                                    lineWidth: 1
                                )
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(manager.state.developerMode
                          ? (manager.isUsingDevRuntime
                             ? "当前：开发版运行库（\(manager.runtimeInfo?.rootURL.lastPathComponent ?? "") · \(manager.effectiveGraphicsBackend.displayName)，共享游戏数据 + 诊断日志）"
                             : "当前：开发者模式（\(manager.effectiveGraphicsBackend.displayName) + 诊断日志）")
                          : "当前：用户版云端运行库（\(manager.effectiveGraphicsBackend.displayName) · WINEDEBUG=-all）")
                    .onHover { hovering in
                        if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                    }
                }
                .padding(.top, 18)
                .padding(.leading, 84)
                .padding(.trailing, 24)
                .animation(.easeInOut(duration: 0.2), value: manager.state.developerMode)

                Spacer()
            }
        }
    }

    // MARK: - Left-Edge Collapsible Announcement Dock

    private var leftAnnouncementDock: some View {
        let ann = manager.activeAnnouncement
        let collapsed = manager.state.isAnnouncementCollapsed

        return VStack {
            Spacer().frame(height: 82)

            HStack(alignment: .center, spacing: 0) {
                if collapsed {
                    // Compact flush-left expand handle with small right arrow
                    Button(action: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            manager.toggleAnnouncementCollapsed()
                        }
                    }) {
                        HStack(spacing: 4) {
                            Rectangle()
                                .fill(Color.valRed)
                                .frame(width: 3, height: 42)

                            VStack(spacing: 4) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(Color.valRed)
                                Text("公\n告")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .lineSpacing(1)
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 10)
                        }
                        .background(
                            ZStack {
                                Color(hex: 0x0B1119, alpha: 0.84)
                                Rectangle().fill(.ultraThinMaterial).opacity(0.30)
                            }
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        )
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 8,
                                topTrailingRadius: 8
                            )
                        )
                        .shadow(color: .black.opacity(0.35), radius: 12, x: 2, y: 4)
                    }
                    .buttonStyle(.plain)
                    .help("展开公告栏")
                    .onHover { hovering in
                        if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                } else {
                    // Expanded flush-left Style C announcement card + collapse arrow button
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "megaphone.fill")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(Color.valRed)

                                Text(ann.title)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                if let date = ann.date, !date.isEmpty {
                                    Text(date)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.48))
                                }
                            }

                            Divider().overlay(Color.white.opacity(0.10))

                            ScrollView {
                                Text(ann.content)
                                    .font(.system(size: 11.5))
                                    .lineSpacing(4)
                                    .foregroundStyle(.white.opacity(0.76))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 158)
                        }
                        .padding(.leading, 16)
                        .padding(.trailing, 12)
                        .padding(.vertical, 13)
                        .frame(width: 266)
                        .background(
                            ZStack {
                                Color(hex: 0x0B1119, alpha: 0.84)
                                Rectangle().fill(.ultraThinMaterial).opacity(0.32)
                            }
                        )
                        .overlay(
                            Rectangle()
                                .stroke(Color.white.opacity(0.11), lineWidth: 1)
                        )
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(Color.valRed)
                                .frame(width: 3)
                        }

                        // Small collapse arrow handle attached to right edge of card
                        Button(action: {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                manager.toggleAnnouncementCollapsed()
                            }
                        }) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.82))
                                .frame(width: 22, height: 52)
                                .background(Color(hex: 0x0B1119, alpha: 0.88))
                                .overlay(
                                    Rectangle()
                                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                                )
                                .clipShape(
                                    UnevenRoundedRectangle(
                                        topLeadingRadius: 0,
                                        bottomLeadingRadius: 0,
                                        bottomTrailingRadius: 7,
                                        topTrailingRadius: 7
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help("收起公告栏")
                        .onHover { hovering in
                            if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                        }
                    }
                    .shadow(color: .black.opacity(0.38), radius: 18, x: 4, y: 8)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }

                Spacer()
            }

            Spacer()
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: collapsed)
    }

    private var heroSubtitle: String {
        var tags: [String] = ["Apple Silicon Metal"]
        if manager.state.force43Stretch { tags.append("4:3 拉伸") }
        if manager.state.metalHUDEnabled { tags.append("Metal HUD") }
        if manager.state.developerMode { tags.append("开发者日志") }
        let tagLine = tags.joined(separator: " · ")

        if isRunning {
            return "独立容器运行中 · \(tagLine)\n点击右下角按钮将安全关闭并清场"
        } else {
            return "独立容器已就绪 · \(tagLine)\n点击右下角按钮直接拉起官方启动器"
        }
    }

    private var statusLineText: String {
        if let err = manager.errorMessage {
            return err
        }
        if let banner = manager.statusBannerMessage {
            return banner
        }
        switch manager.phase {
        case .checkingVersion:
            return "正在同步云端清单并自检运行库完整性..."
        case .preflight:
            if manager.preflightState.isBusy {
                return "正在容器内运行启动自检程序..."
            } else if manager.preflightState.hasFailure {
                return "启动自检发现异常项，请查看上方抽屉明细或一键修复"
            } else {
                return "启动自检全部通过 · 点击右下角「启动游戏」立即进入"
            }
        case .launching:
            return "正在拉起独立容器与官方启动器..."
        case .running:
            return "运行中 · 官方启动器 / 游戏进程活跃（点击右侧安全关闭）"
        case .stopping:
            return "正在执行 wineserver -k 安全关闭并清理容器进程..."
        default:
            if manager.runtimeInfo == nil {
                return "独立容器已配置 · 未检测到 ARM64EC Wine 运行时"
            }
            if let name = manager.state.launcherDisplayName {
                return "独立容器已就绪 · \(name)"
            }
            return "独立容器已就绪 · 点击右下角「开始游戏」进行云端同步与自检"
        }
    }

    private var statusIndicatorDot: some View {
        let isActiveRed = manager.phase == .running || manager.phase == .checkingVersion || manager.phase == .launching || manager.phase == .stopping
        let dotColor: Color = isActiveRed ? Color.valRed : Color(hex: 0x34D399)

        return Circle()
            .fill(dotColor)
            .frame(width: 8, height: 8)
            .shadow(color: dotColor.opacity(0.85), radius: 6)
            .scaleEffect(isActiveRed && pulseDot ? 1.28 : 1.0)
            .opacity(isActiveRed && pulseDot ? 0.55 : 1.0)
    }

    /// Style C Double-Frame Tactical CTA Button (`▶ 启动游戏` <-> `■ 关闭游戏`)
    private var tacticalCtaButton: some View {
        let fillColor: Color = {
            if isRunning {
                return isCtaHovered ? Color.valRed.opacity(0.24) : Color(hex: 0x161D27)
            } else {
                return isCtaHovered ? Color.valRedHover : Color.valRed
            }
        }()

        let outerBorderColor: Color = {
            if isRunning {
                return Color.valRed.opacity(isCtaHovered ? 0.95 : 0.72)
            } else {
                return isCtaHovered ? Color.valRed : Color.white.opacity(0.32)
            }
        }()

        let foregroundColor: Color = {
            if isRunning {
                return isCtaHovered ? .white : Color(hex: 0xFF6B77)
            } else {
                return .white
            }
        }()

        return Button(action: { manager.toggleGame() }) {
            HStack(spacing: 10) {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Text(isRunning ? "■" : "▶")
                        .font(.system(size: isRunning ? 13 : 14, weight: .bold))
                }

                Text(ctaLabel)
                    .font(.system(size: 16, weight: .bold))
                    .tracking(2.0)
            }
            .foregroundStyle(foregroundColor)
            .frame(minWidth: 210, minHeight: 58, maxHeight: 58)
            .padding(.horizontal, 16)
            .background(fillColor)
            // Subtle inner highlight
            .overlay(
                Rectangle()
                    .stroke(Color.white.opacity(isRunning ? 0.08 : 0.14), lineWidth: 1)
            )
            // Style C outer offset frame (4pt gap)
            .padding(5)
            .overlay(
                Rectangle()
                    .stroke(outerBorderColor, lineWidth: 1)
            )
            .shadow(
                color: isRunning ? .black.opacity(0.35) : Color.valRed.opacity(isCtaHovered ? 0.45 : 0.25),
                radius: isCtaHovered ? 20 : 12,
                x: 0,
                y: 6
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .offset(y: isCtaHovered && !isBusy ? -2 : 0)
        .animation(.easeOut(duration: 0.18), value: isCtaHovered)
        .onHover { hovering in
            isCtaHovered = hovering
            if hovering && !isBusy {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
    }

    private var runtimeBadgeLabel: String {
        if manager.isUpdatingLauncher {
            return "更新启动器 \(Int(manager.launcherUpdateProgress * 100))%"
        }
        if manager.isUpdatingRuntime, let p = manager.updateProgress {
            return "更新运行时 \(Int(p.fraction * 100))%"
        }
        if manager.isCheckingUpdate {
            return "检查更新..."
        }
        if let launcher = manager.latestManifest?.launcherLatest, manager.hasLauncherUpdate {
            return manager.isLauncherForceUpdateRequired ? "必须更新 L \(launcher.version)" : "启动器可更新 L \(launcher.version)"
        }
        if let latest = manager.latestManifest, manager.hasRuntimeUpdate {
            return manager.isForceUpdateRequired ? "必须更新 Vw \(latest.version)" : "运行时可更新 Vw \(latest.version)"
        }
        if let local = manager.localRuntimeVersion, !local.isEmpty {
            return "L \(manager.currentLauncherVersion) · Vw \(local)"
        }
        return "L \(manager.currentLauncherVersion)"
    }

    private var ctaLabel: String {
        if manager.isExternalStorageMissing {
            return "外置盘未连接"
        }
        if manager.isMigratingStorage {
            return "正在迁移中"
        }
        switch manager.phase {
        case .checkingVersion:
            return "版本自检中"
        case .preflight:
            return manager.preflightState.hasFailure ? "重新自检" : "启动游戏"
        case .launching:
            return "正在启动"
        case .stopping:
            return "正在关闭"
        case .running:
            return "关闭游戏"
        default:
            return manager.isForceUpdateRequired ? "更新运行时" : "开始游戏"
        }
    }
}

// MARK: - Transparent Full-Size macOS Window Configurator

private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(window: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(window: nsView.window)
        }
    }

    private func configure(window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(red: 10.0 / 255.0, green: 16.0 / 255.0, blue: 23.0 / 255.0, alpha: 1.0)
        window.isOpaque = true
    }
}
