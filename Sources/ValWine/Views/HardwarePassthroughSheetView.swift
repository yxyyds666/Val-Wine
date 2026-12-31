import AppKit
import SwiftUI

struct HardwarePassthroughSheetView: View {
    @ObservedObject var manager: WineContainerManager
    @State private var privacyMaskEnabled: Bool = false
    @State private var copiedFeedback: Bool = false

    private var report: HardwarePassthroughReport? {
        manager.hardwareReport
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider().background(Color.white.opacity(0.08))

            ScrollView {
                if let r = report {
                    VStack(alignment: .leading, spacing: 16) {
                        overviewBanner(r)
                        hostHardwareSection(r)
                        derivedIdentitySection(r)
                        consistencySection(r)
                    }
                    .padding(20)
                } else {
                    VStack(spacing: 12) {
                        ProgressView().tint(Color.valRed)
                        Text("正在读取本机真实硬件与 Wine 容器映射…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, minHeight: 320)
                }
            }

            Divider().background(Color.white.opacity(0.08))

            footerBar
        }
        .frame(width: 720, height: 600)
        .background(Color(hex: 0x0B1018))
        .onAppear {
            manager.refreshHardwarePassthroughReport()
        }
        .onChange(of: manager.state.developerMode) { _, enabled in
            if !enabled {
                manager.showHardwareSheet = false
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text("DEVELOPER ONLY · ONE-MACHINE-ONE-CODE")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1.6)
                        .foregroundStyle(Color(hex: 0xF59E0B))
                    Text("仅开发者模式可见")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xFDE68A))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(hex: 0xF59E0B).opacity(0.18))
                        .clipShape(Capsule())
                }

                Text("真实硬件透传与一机一码档案")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
            }

            Spacer()

            Toggle(isOn: $privacyMaskEnabled) {
                HStack(spacing: 4) {
                    Image(systemName: privacyMaskEnabled ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 11))
                    Text("录屏脱敏")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.82))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            Button(action: { manager.showHardwareSheet = false }) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.70))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    // MARK: - Overview Banner

    private func overviewBanner(_ r: HardwarePassthroughReport) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(r.allAligned ? Color(hex: 0x34D399) : Color(hex: 0xF59E0B))
                .frame(width: 10, height: 10)
                .shadow(color: (r.allAligned ? Color(hex: 0x34D399) : Color(hex: 0xF59E0B)).opacity(0.8), radius: 5)

            VStack(alignment: .leading, spacing: 3) {
                Text(r.allAligned
                     ? "全栈真实硬件透传已对齐（\(r.alignedCount)/\(r.checks.count) 项一致）"
                     : "检测到 \(r.checks.count - r.alignedCount) 项容器注册表尚未同步到最新一机一码")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text("以本机真实 IOPlatformUUID 为唯一种子，跨 ntdll / mountmgr / wineboot / iphlpapi / advapi32 统一翻译，拒绝撞车写死码。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.62))
            }

            Spacer()

            if !r.allAligned {
                Button(action: { Task { await manager.resyncHardwareRegistry() } }) {
                    HStack(spacing: 5) {
                        if manager.isSyncingHardwareRegistry {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11, weight: .bold))
                        }
                        Text(manager.isSyncingHardwareRegistry ? "同步中…" : "同步容器注册表")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.valRed)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(manager.isSyncingHardwareRegistry || manager.phase == .running)
            }
        }
        .padding(14)
        .background(
            (r.allAligned ? Color(hex: 0x10B981) : Color(hex: 0xF59E0B)).opacity(0.10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke((r.allAligned ? Color(hex: 0x34D399) : Color(hex: 0xF59E0B)).opacity(0.32), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Section 1: Host Real Mac Hardware

    private func hostHardwareSection(_ r: HardwarePassthroughReport) -> some View {
        cardContainer(title: "1. 宿主机真实 Mac 硬件（透传源）", icon: "cpu.fill") {
            infoRow("处理器 (CPU)", value: "\(r.cpuBrand)（\(r.physicalCores) 物理核 / \(r.logicalCores) 线程）")
            infoRow("图形处理器 (Metal GPU)", value: String(format: "%@ · %@ · 推荐显存 %.1f GB", r.gpuName, r.gpuVendorHex, r.gpuRecommendedVRAMGB))
            infoRow("统一内存", value: String(format: "%.0f GB Unified Memory", r.totalMemoryGB))
            infoRow("机型 / 主板代号", value: "\(r.macModel) · Board: \(r.boardTarget)")
            infoRow("固件 / ROM 版本", value: r.biosVersion)
            infoRow("主机序列号", value: HardwarePassthroughInspector.maskSensitive(r.platformSerial, masked: privacyMaskEnabled), mono: true)
            infoRow("平台 UUID (一机一码种子)", value: HardwarePassthroughInspector.maskSensitive(r.platformUUID, masked: privacyMaskEnabled), mono: true)
            infoRow("活跃物理网卡 MAC", value: "\(r.activeInterfaceName) · \(HardwarePassthroughInspector.maskSensitive(r.activeHostMAC, masked: privacyMaskEnabled))", mono: true)

            Divider().background(Color.white.opacity(0.06)).padding(.vertical, 2)

            HStack(alignment: .top, spacing: 10) {
                Text("HID 鼠标直通")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.58))
                    .frame(width: 170, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    if r.hidMice.isEmpty {
                        Text("未枚举到外接 HID 鼠标（或尚未授予“输入监控”权限；触控板仍正常可用）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(hex: 0xFBBF24))
                    } else {
                        ForEach(r.hidMice) { m in
                            Text(String(format: "• %@ [%@] (VID:%04X PID:%04X)", m.name, m.transport, m.vendorID, m.productID))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                }
                Spacer()
            }
        }
    }

    // MARK: - Section 2: Wine One-Machine-One-Code Translation

    private func derivedIdentitySection(_ r: HardwarePassthroughReport) -> some View {
        cardContainer(title: "2. Wine 兼容层翻译后的一机一码档案", icon: "shield.lefthalf.filled.badge.checkmark") {
            infoRow("硬盘型号 (NVMe)", value: r.diskModel)
            infoRow("硬盘统一序列号 (4 接口同源)", value: HardwarePassthroughInspector.maskSensitive(r.diskSerial, masked: privacyMaskEnabled), mono: true)
            infoRow("NTFS 卷序列号 (VBR)", value: HardwarePassthroughInspector.maskSensitive(r.ntfsVolumeSerial, masked: privacyMaskEnabled), mono: true)
            infoRow("GPT 磁盘 GUID", value: HardwarePassthroughInspector.maskSensitive(r.diskGUID, masked: privacyMaskEnabled), mono: true)
            infoRow("GPT 分区 1 (ESP) GUID", value: HardwarePassthroughInspector.maskSensitive(r.part1GUID, masked: privacyMaskEnabled), mono: true)
            infoRow("GPT 分区 3 (Windows) GUID", value: HardwarePassthroughInspector.maskSensitive(r.part3GUID, masked: privacyMaskEnabled), mono: true)
            infoRow("UEFI BootIdentifier / BCD", value: HardwarePassthroughInspector.maskSensitive(r.bootIdentifier, masked: privacyMaskEnabled), mono: true)
            infoRow("硬件配置档 HwProfileGuid", value: HardwarePassthroughInspector.maskSensitive(r.hwProfileGUID, masked: privacyMaskEnabled), mono: true)
            infoRow("SendARP 一机一码兜底 MAC", value: HardwarePassthroughInspector.maskSensitive(r.fallbackMAC, masked: privacyMaskEnabled), mono: true)
            if !r.regMachineGUID.isEmpty {
                infoRow("容器 MachineGuid", value: HardwarePassthroughInspector.maskSensitive(r.regMachineGUID, masked: privacyMaskEnabled), mono: true)
            }
        }
    }

    // MARK: - Section 3: Consistency Audit

    private func consistencySection(_ r: HardwarePassthroughReport) -> some View {
        cardContainer(title: "3. 跨模块与容器注册表一致性自检", icon: "checkmark.seal.fill") {
            ForEach(r.checks) { item in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: item.isAligned ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(item.isAligned ? Color(hex: 0x34D399) : Color(hex: 0xF59E0B))
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Text("预期: \(HardwarePassthroughInspector.maskSensitive(item.expected, masked: privacyMaskEnabled))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                        Text("实际: \(HardwarePassthroughInspector.maskSensitive(item.actual, masked: privacyMaskEnabled))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(item.isAligned ? Color(hex: 0x86EFAC) : Color(hex: 0xFDE68A))
                    }
                    Spacer()
                }
                .padding(.vertical, 3)
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button(action: { manager.refreshHardwarePassthroughReport() }) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                    Text("刷新检测")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.86))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)

            Button(action: { Task { await manager.resyncHardwareRegistry() } }) {
                HStack(spacing: 5) {
                    if manager.isSyncingHardwareRegistry {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(manager.isSyncingHardwareRegistry ? "正在同步…" : "一键刷新容器硬件注册表")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(manager.isSyncingHardwareRegistry || manager.phase == .running)

            if let r = report {
                Button(action: { copySanitizedSummary(r) }) {
                    HStack(spacing: 5) {
                        Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text(copiedFeedback ? "已复制脱敏报告" : "复制脱敏摘要")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(copiedFeedback ? Color(hex: 0x34D399) : .white.opacity(0.86))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Button(action: { manager.showHardwareSheet = false }) {
                Text("关闭")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Color.valRed)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Helpers

    private func cardContainer<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.valRed)
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
            .padding(.bottom, 4)

            content()
        }
        .padding(14)
        .background(Color.white.opacity(0.035))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func infoRow(_ label: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.58))
                .frame(width: 170, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                .foregroundStyle(.white.opacity(0.92))
                .textSelection(.enabled)
            Spacer()
        }
    }

    private func copySanitizedSummary(_ r: HardwarePassthroughReport) {
        let lines = [
            "Val-Wine Real Hardware Passthrough (Sanitized)",
            "CPU: \(r.cpuBrand) (\(r.physicalCores)C/\(r.logicalCores)T)",
            "GPU: \(r.gpuName) [\(r.gpuVendorHex)]",
            "Model: \(r.macModel) / Board: \(r.boardTarget) / BIOS: \(r.biosVersion)",
            "DiskSerial: \(HardwarePassthroughInspector.maskSensitive(r.diskSerial, masked: true))",
            "BootID: \(HardwarePassthroughInspector.maskSensitive(r.bootIdentifier, masked: true))",
            "HwProfile: \(HardwarePassthroughInspector.maskSensitive(r.hwProfileGUID, masked: true))",
            "HID Mice: \(r.hidMice.map(\.name).joined(separator: ", "))",
            "Consistency: \(r.alignedCount)/\(r.checks.count) aligned"
        ].joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines, forType: .string)
        copiedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            copiedFeedback = false
        }
    }
}
