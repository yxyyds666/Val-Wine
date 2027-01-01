import AppKit
import SwiftUI

// MARK: - Stage 1: Centered Version & Signature Check Overlay

struct VersionCheckOverlayView: View {
    @ObservedObject var manager: WineContainerManager

    private var allPassed: Bool {
        !manager.versionCheckSteps.isEmpty && manager.versionCheckSteps.allSatisfy { $0.status == .passed }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    if allPassed {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Color(hex: 0x34D399))
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.valRed)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("版本与运行库自检")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                        Text(allPassed ? "校验全部通过，正在展开启动自检抽屉..." : "云端同步与本地文件完整性核验中...")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.65))
                    }

                    Spacer()

                    Button(action: { manager.cancelVersionCheck() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.65))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("取消自检")
                }

                Divider().overlay(Color.white.opacity(0.10))

                VStack(spacing: 10) {
                    ForEach(manager.versionCheckSteps) { step in
                        HStack(alignment: .top, spacing: 10) {
                            stepIcon(for: step.status)
                                .frame(width: 18, height: 18)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(step.status == .pending ? 0.50 : 0.92))
                                Text(step.detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(stepDetailColor(for: step.status))
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(step.status == .running ? 0.06 : 0.03))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(stepBorderColor(for: step.status), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(20)
            .frame(width: 400)
            .background(
                ZStack {
                    Color(hex: 0x0B1119, alpha: 0.94)
                    Rectangle().fill(.ultraThinMaterial).opacity(0.26)
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(allPassed ? Color(hex: 0x34D399).opacity(0.55) : Color.white.opacity(0.15), lineWidth: 1)
            )
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(allPassed ? Color(hex: 0x34D399) : Color.valRed)
                    .frame(height: 2.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.55), radius: 28, x: 0, y: 12)
        }
    }

    @ViewBuilder
    private func stepIcon(for status: VersionCheckStepStatus) -> some View {
        switch status {
        case .pending:
            Circle()
                .stroke(Color.white.opacity(0.28), lineWidth: 1.5)
                .frame(width: 12, height: 12)
        case .running:
            ProgressView()
                .controlSize(.mini)
                .tint(Color.valRed)
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(hex: 0x34D399))
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(hex: 0xFF6B77))
        }
    }

    private func stepDetailColor(for status: VersionCheckStepStatus) -> Color {
        switch status {
        case .pending: return .white.opacity(0.42)
        case .running: return Color(hex: 0xFDE68A).opacity(0.88)
        case .passed: return Color(hex: 0xA7F3D0).opacity(0.85)
        case .failed: return Color(hex: 0xFF8A94)
        }
    }

    private func stepBorderColor(for status: VersionCheckStepStatus) -> Color {
        switch status {
        case .running: return Color.valRed.opacity(0.45)
        case .passed: return Color(hex: 0x34D399).opacity(0.24)
        case .failed: return Color(hex: 0xFF6B77).opacity(0.45)
        case .pending: return Color.white.opacity(0.06)
        }
    }
}

// MARK: - Stage 2: Top-Rising Launch Preflight Drawer above CTA Button

struct LaunchPreflightDrawerView: View {
    @ObservedObject var manager: WineContainerManager
    @State private var isCollapsed = false

    private var accentColor: Color {
        switch manager.preflightState {
        case .running, .repairing:
            return Color(hex: 0xF59E0B)
        case .completed(_, let warned, let failed, _):
            if failed > 0 { return Color(hex: 0xFF6B77) }
            if warned > 0 { return Color(hex: 0xFBBF24) }
            return Color(hex: 0x34D399)
        case .error:
            return Color(hex: 0xFF6B77)
        case .idle:
            return Color.white.opacity(0.45)
        }
    }

    private var summaryBadgeText: String {
        switch manager.preflightState {
        case .idle:
            return "待检测"
        case .running:
            return "检测中 \(manager.preflightItems.count)/17..."
        case .repairing:
            return "一键修复中..."
        case .completed(let passed, let warned, let failed, let ms):
            let sec = String(format: "%.2fs", Double(ms) / 1000.0)
            if failed > 0 {
                return "通过 \(passed) · 异常 \(failed) · \(sec)"
            }
            if warned > 0 {
                return "通过 \(passed) · 警告 \(warned) · \(sec)"
            }
            return "\(passed)/\(passed) 全部通过 · \(sec)"
        case .error:
            return "执行异常"
        }
    }

    private var groupedItems: [(group: String, items: [PreflightCheckItem])] {
        var order: [String] = []
        var map: [String: [PreflightCheckItem]] = [:]
        for item in manager.preflightItems {
            if map[item.group] == nil {
                order.append(item.group)
                map[item.group] = []
            }
            map[item.group]?.append(item)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Drawer Header
            HStack(spacing: 8) {
                if manager.preflightState.isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(accentColor)
                        .frame(width: 15, height: 15)
                } else {
                    Image(systemName: headerIconName)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(accentColor)
                }

                Text("启动自检")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)

                Text(summaryBadgeText)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(accentColor.opacity(0.14))
                    .overlay(
                        Capsule().stroke(accentColor.opacity(0.42), lineWidth: 0.8)
                    )
                    .clipShape(Capsule())

                Spacer(minLength: 4)

                Button(action: { manager.rerunPreflightCheck() }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(manager.preflightState.isBusy ? 0.30 : 0.78))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .disabled(manager.preflightState.isBusy)
                .help("重新运行环境自检")

                Button(action: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        isCollapsed.toggle()
                    }
                }) {
                    Image(systemName: isCollapsed ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.76))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help(isCollapsed ? "展开自检明细" : "折叠自检明细")

                Button(action: { manager.dismissPreflightDrawer() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.68))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("收起抽屉并返回开始游戏")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if !isCollapsed {
                Divider().overlay(Color.white.opacity(0.10))

                // Drawer Body
                Group {
                    if case .error(let errMsg) = manager.preflightState {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Color(hex: 0xFF6B77))
                                .padding(.top, 1)
                            Text(errMsg)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color(hex: 0xFFB4BC))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                    } else if manager.preflightItems.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(accentColor)
                            Text(manager.preflightState == .repairing
                                 ? "正在同步容器系统库、刷新硬件档案与证书并重检..."
                                 : "正在容器内运行 valwine_preflight.exe 核验环境...")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.76))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(groupedItems, id: \.group) { section in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(section.group)
                                            .font(.system(size: 10.5, weight: .bold))
                                            .tracking(0.6)
                                            .foregroundStyle(.white.opacity(0.52))
                                            .padding(.horizontal, 2)

                                        ForEach(section.items) { item in
                                            HStack(alignment: .top, spacing: 8) {
                                                Image(systemName: item.status.systemImage)
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .foregroundStyle(item.status.accentColor)
                                                    .padding(.top, 2)

                                                VStack(alignment: .leading, spacing: 1.5) {
                                                    Text(item.title)
                                                        .font(.system(size: 11.5, weight: .semibold))
                                                        .foregroundStyle(.white.opacity(0.92))
                                                    Text(item.detail)
                                                        .font(.system(size: 10.5, design: .monospaced))
                                                        .foregroundStyle(item.status == .fail ? Color(hex: 0xFFB4BC) : .white.opacity(0.62))
                                                        .lineLimit(2)
                                                        .textSelection(.enabled)
                                                }
                                                Spacer(minLength: 0)
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 6)
                                            .background(item.status == .fail ? Color.valRed.opacity(0.14) : Color.white.opacity(0.035))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 5)
                                                    .stroke(item.status == .fail ? Color.valRed.opacity(0.45) : Color.white.opacity(0.06), lineWidth: 0.8)
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                        }
                        .frame(maxHeight: 270)
                    }
                }

                Divider().overlay(Color.white.opacity(0.10))

                // Drawer Footer
                drawerFooter
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
            }
        }
        .frame(width: 432)
        .background(
            ZStack {
                Color(hex: 0x0B1119, alpha: 0.94)
                Rectangle().fill(.ultraThinMaterial).opacity(0.28)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(accentColor.opacity(0.45), lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(accentColor)
                .frame(width: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.50), radius: 22, x: 0, y: 8)
    }

    private var headerIconName: String {
        switch manager.preflightState {
        case .completed(_, let warned, let failed, _):
            if failed > 0 { return "xmark.shield.fill" }
            if warned > 0 { return "exclamationmark.shield.fill" }
            return "checkmark.shield.fill"
        case .error:
            return "xmark.shield.fill"
        default:
            return "shield.lefthalf.filled"
        }
    }

    @ViewBuilder
    private var drawerFooter: some View {
        if manager.preflightState.hasFailure {
            HStack(spacing: 10) {
                Button(action: { manager.repairAndRerunPreflight() }) {
                    HStack(spacing: 5) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("一键修复并重检")
                            .font(.system(size: 11.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(Color.valRed)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .onHover { h in if h { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }

                Spacer()

                Button(action: { manager.launchGameIgnoringPreflightFailure() }) {
                    Text("忽略异常仍启动")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .underline()
                }
                .buttonStyle(.plain)
                .onHover { h in if h { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }
            }
        } else if manager.preflightState.isAllPassed {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(hex: 0x34D399))
                Text("容器与运行环境全部正常 · 点击下方「启动游戏」立即进入")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0xA7F3D0).opacity(0.92))
                Spacer()
            }
        } else {
            HStack(spacing: 6) {
                Text("正在执行容器内 PE 环境全项诊断...")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                Spacer()
            }
        }
    }
}
