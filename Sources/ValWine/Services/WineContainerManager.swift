import AVFoundation
import AppKit
import Darwin
import Foundation
import IOKit.hid
import UniformTypeIdentifiers

@MainActor
final class WineContainerManager: ObservableObject {
    @Published var state: ContainerState
    @Published var phase: LauncherPhase = .onboarding
    @Published var elapsedSeconds: Int = 0
    @Published var statusBannerMessage: String? = nil
    @Published var errorMessage: String? = nil
    @Published var runtimeInfo: WineRuntimeInfo? = nil
    @Published var needsManualLauncherPick: Bool = false

    // MARK: - Cloud Runtime & Launcher Updater State
    @Published var localRuntimeVersion: String? = nil
    @Published var latestManifest: RuntimeManifest? = nil
    @Published var isCheckingUpdate: Bool = false
    @Published var isUpdatingRuntime: Bool = false
    @Published var updateProgress: RuntimeUpdateProgress? = nil
    @Published var updateErrorMessage: String? = nil
    @Published var isUpdatingLauncher: Bool = false
    @Published var launcherUpdateProgress: Double = 0
    @Published var launcherUpdateStatus: String? = nil
    @Published var launcherUpdateError: String? = nil
    @Published var showUpdateSheet: Bool = false
    @Published var showSettingsSheet: Bool = false
    @Published var showCommunitySheet: Bool = false
    @Published var showHardwareSheet: Bool = false
    @Published var hardwareReport: HardwarePassthroughReport? = nil
    @Published var isSyncingHardwareRegistry: Bool = false

    // MARK: - Two-Stage Pre-Launch Version Check & PE Preflight Drawer State
    @Published var versionCheckSteps: [VersionCheckStep] = []
    @Published var preflightItems: [PreflightCheckItem] = []
    @Published var preflightState: PreflightRunState = .idle

    // MARK: - macOS Permissions & Demo Mode State
    @Published var microphonePermissionState: MacOSPermissionState = .unknown
    @Published var inputMonitoringPermissionState: MacOSPermissionState = .unknown
    @Published var isStageManagerEnabled: Bool = false
    @Published var permissionStatusMessage: String? = nil
    @Published var demoModeNextLaunchArmed: Bool = false
    @Published var hostAudioDevices: [HostAudioDevice] = []
    @Published var audioStatusMessage: String? = nil

    // MARK: - External Storage & Migration State
    @Published private(set) var paths: ContainerPaths
    @Published var isExternalStorageMissing: Bool = false
    @Published var missingExternalPath: String? = nil
    @Published var currentVolumeInspection: VolumeInspection? = nil
    @Published var storageUsage: StorageUsageSummary? = nil
    @Published var isLoadingStorageUsage: Bool = false
    @Published var isMigratingStorage: Bool = false
    @Published var storageMigrationProgress: StorageMigrationProgress? = nil
    @Published var storageStatusMessage: String? = nil
    @Published var storageErrorMessage: String? = nil
    @Published var deleteOldStorageAfterMigration: Bool = true

    private let runtimeUpdater = RuntimeUpdater()
    private nonisolated let exitIsDemo: Bool

    private var timer: Timer?
    private var launchStartedAt: Date?
    private var activeProcess: Process?
    private var launchTask: Task<Void, Never>?
    private var preflightTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var launcherUpdateTask: Task<Void, Never>?
    private var storageMigrationTask: Task<Void, Never>?
    private var installerProcess: Process?
    private var manualInstallFinished: Bool = false

    init() {
        let enterDemo = DemoModePreferences.consumeNextLaunchDemoFlag()
        if enterDemo {
            // Wipe ONLY the isolated demo sandbox so recording starts cleanly from 0 (never touches real Val-Wine/)
            let demoRoot = ContainerPaths.demoRootURL()
            try? FileManager.default.removeItem(at: demoRoot)
        }
        let resolvedPaths = ContainerPaths(isDemoSession: enterDemo)
        self.paths = resolvedPaths
        self.exitIsDemo = enterDemo
        self.demoModeNextLaunchArmed = DemoModePreferences.isNextLaunchDemoArmed

        if !resolvedPaths.isStorageAccessible {
            self.state = ContainerState()
            self.isExternalStorageMissing = true
            self.missingExternalPath = resolvedPaths.activeExternalPath
            self.phase = .ready
            self.errorMessage = "外置存储未连接：\(resolvedPaths.activeExternalPath ?? "")，请插好硬盘后点击「重新检测」"
            refreshMacOSPermissionStates()
            return
        }

        let loaded = Self.loadState(from: resolvedPaths.stateURL)
        self.state = loaded
        self.currentVolumeInspection = StorageMigrationManager.inspectVolume(
            for: resolvedPaths.isCustomGames ? resolvedPaths.gamesURL : resolvedPaths.rootURL
        )
        _ = RuntimeResolver.materializeManagedFexRuntimeIfNeeded(paths: resolvedPaths)
        self.runtimeInfo = RuntimeResolver.resolve(
            paths: resolvedPaths,
            customPath: loaded.customRuntimePath,
            devRuntimePath: loaded.devRuntimePath,
            preferDevRuntime: loaded.developerMode,
            translationEngine: loaded.translationEngine,
            fexRuntimePath: loaded.fexRuntimePath
        )
        self.localRuntimeVersion = RuntimeUpdater.readLocalVersion(paths: resolvedPaths)?.version ?? loaded.installedRuntimeVersion
        refreshInitialPhase()
        refreshMacOSPermissionStates()
        Task { [weak self] in
            await self?.checkForRuntimeUpdates(silent: true)
        }
    }

    var isRunningInDemoSession: Bool {
        paths.isDemoSession
    }

    var isUsingDevRuntime: Bool {
        state.developerMode && runtimeInfo?.sourceLabel.hasPrefix("本地开发运行库") == true
    }

    var resolvedFexRuntime: WineRuntimeInfo? {
        RuntimeResolver.resolveFexRuntime(
            paths: paths,
            fexRuntimePath: state.fexRuntimePath,
            devRuntimePath: state.devRuntimePath,
            preferDevRuntime: state.developerMode
        )
    }

    var isFexAvailable: Bool {
        resolvedFexRuntime != nil
    }

    var effectiveTranslationEngine: TranslationEngine {
        if state.translationEngine == .fex && isFexAvailable {
            return .fex
        }
        return .cross86
    }

    private func resolveActiveRuntime() -> WineRuntimeInfo? {
        RuntimeResolver.resolve(
            paths: paths,
            customPath: state.customRuntimePath,
            devRuntimePath: state.devRuntimePath,
            preferDevRuntime: state.developerMode,
            translationEngine: state.translationEngine,
            fexRuntimePath: state.fexRuntimePath
        )
    }

    var hasDemoCacheOnDisk: Bool {
        FileManager.default.fileExists(atPath: ContainerPaths.demoRootURL().path)
    }

    var currentLauncherVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var hasLauncherUpdate: Bool {
        guard let latest = latestManifest?.launcherLatest, !latest.version.isEmpty else { return false }
        return VersionComparator.isOlder(currentLauncherVersion, than: latest.version)
    }

    var isLauncherForceUpdateRequired: Bool {
        guard let minVer = latestManifest?.launcherLatest?.minRequiredVersion, !minVer.isEmpty else { return false }
        return VersionComparator.isOlder(currentLauncherVersion, than: minVer)
    }

    var hasRuntimeUpdate: Bool {
        guard let latest = latestManifest else { return false }
        if !RuntimeUpdater.hasUsableManagedRuntime(paths: paths) {
            return true
        }
        return VersionComparator.isOlder(localRuntimeVersion, than: latest.version)
    }

    var isForceUpdateRequired: Bool {
        if isLauncherForceUpdateRequired { return true }
        guard let minVer = latestManifest?.minRequiredVersion, !minVer.isEmpty else { return false }
        if runtimeInfo == nil { return true }
        return VersionComparator.isOlder(localRuntimeVersion, than: minVer)
    }

    var hasAnyUpdate: Bool {
        hasLauncherUpdate || hasRuntimeUpdate
    }

    var activeAnnouncement: RuntimeManifest.AnnouncementInfo {
        if let cloud = latestManifest?.announcement, !cloud.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return cloud
        }
        return RuntimeManifest.AnnouncementInfo(
            title: "Val-Wine 使用公告",
            date: "L \(currentLauncherVersion)",
            content: """
            • 支持云端运行环境自动下载与文件级热更新，更新全程保留已下载的游戏本体与个人配置。
            • 点击左上角「设置」可调整 4:3 拉伸、Metal HUD、打开容器目录，或一键重新授权麦克风与输入监控权限。
            • 更新启动器后如遇语音无声或高回报率鼠标未生效，请前往「设置 -> macOS 系统权限」点击重新授权。
            """
        )
    }

    func toggleAnnouncementCollapsed() {
        state.isAnnouncementCollapsed.toggle()
        saveState()
    }

    // MARK: - Formatted Timer

    var formattedElapsedTime: String {
        let h = elapsedSeconds / 3600
        let m = (elapsedSeconds % 3600) / 60
        let s = elapsedSeconds % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    // MARK: - State Persistence & Initial Detection

    private static func loadState(from url: URL) -> ContainerState {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ContainerState.self, from: data) else {
            return ContainerState()
        }
        return decoded
    }

    func saveState() {
        guard !isExternalStorageMissing else { return }
        do {
            try FileManager.default.createDirectory(at: paths.configURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: paths.stateURL, options: .atomic)
        } catch {
            errorMessage = "保存配置失败：\(error.localizedDescription)"
        }
    }

    func refreshInitialPhase() {
        runtimeInfo = resolveActiveRuntime()

        // Guard against legacy or accidental binding to an installer binary (e.g. VALORANT_CN_installer_*.exe)
        if let savedPath = state.launcherPath, launcherExists(savedPath) {
            if !looksLikeInstallerExecutable(savedPath) {
                state.isInstalled = true
                phase = .ready
                return
            }
            // Auto-heal: if previously bound to an installer, try to discover the real installed launcher automatically
            if let found = scanForInstalledLauncher() {
                state.isInstalled = true
                state.launcherPath = found.launchTarget
                state.launcherDisplayName = found.displayName
                saveState()
                statusBannerMessage = "已自动将误绑定的安装包纠正为启动器：\(found.displayName)"
                phase = .ready
                return
            }
            // Otherwise clear invalid installer binding so user can install cleanly
            state.launcherPath = nil
            state.launcherDisplayName = nil
            state.isInstalled = false
            saveState()
            errorMessage = "检测到之前绑定的是官方安装包而非已安装的启动器，请拖入安装包完成安装或在设置中指定 aclos-launcher.exe / 无畏契约登录器.exe。"
            phase = .onboarding
            return
        }

        // Auto-discover if prefix already contains a launcher
        if let found = scanForInstalledLauncher() {
            state.isInstalled = true
            state.launcherPath = found.launchTarget
            state.launcherDisplayName = found.displayName
            saveState()
            phase = .ready
        } else {
            state.isInstalled = false
            phase = .onboarding
        }
    }

    // MARK: - Container Directory & Config Bootstrapping

    func ensureIndependentContainerLayout() throws {
        let fm = FileManager.default
        // Note: Do NOT pre-create prefix/ or prefix/drive_c/windows/ before wineboot -u,
        // otherwise wineboot skips early system32 setup and services.exe fails with error 267,
        // leaving MountMgr/RpcSs/PlugPlay unregistered in system.reg.
        for dir in [paths.rootURL, paths.gamesURL, paths.configURL, paths.logsURL, paths.cacheURL, paths.dxmtCacheURL] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: paths.gamesURL.appendingPathComponent("VALORANT", isDirectory: true), withIntermediateDirectories: true)

        // Independent cross86-config.json (auto-migrate legacy invalid schema or unsafe Relaxed default TSO)
        let needWriteCross86: Bool = {
            guard fm.fileExists(atPath: paths.cross86ConfigURL.path),
                  let existing = try? String(contentsOf: paths.cross86ConfigURL, encoding: .utf8) else {
                return true
            }
            return existing.contains("hideHypervisor")
                || existing.contains("enableSharedCodeCache")
                || existing.contains("\"tso_mode\": \"Relaxed\"")
        }()
        if needWriteCross86 {
            let cross86JSON = """
            {
              "version": 1,
              "defaults": {
                "translation": {
                  "tso_mode": "AcqRel",
                  "vector_tso_mode": "Relaxed",
                  "x87_precision": "Double"
                },
                "shared_code_cache": true
              },
              "profiles": [
                {
                  "name": "aclos-proxy-compat",
                  "match": {
                    "executable": "AclosGameProxy.exe"
                  },
                  "options": {
                    "preset": "compat"
                  }
                },
                {
                  "name": "valorant-game-acqrel",
                  "match": {
                    "executable": "VALORANT-Win64-Shipping.exe"
                  },
                  "options": {
                    "translation": {
                      "tso_mode": "AcqRel",
                      "vector_tso_mode": "Relaxed",
                      "x87_precision": "Double"
                    },
                    "shared_code_cache": true
                  }
                }
              ]
            }
            """
            try cross86JSON.write(to: paths.cross86ConfigURL, atomically: true, encoding: .utf8)
        }

        // Independent dxmt.conf (Malt-DXMT R3 with Direct-to-Display scanout defaults)
        let needWriteDXMT: Bool = {
            guard fm.fileExists(atPath: paths.dxmtConfigURL.path),
                  let existing = try? String(contentsOf: paths.dxmtConfigURL, encoding: .utf8) else {
                return true
            }
            return !existing.contains("d3d11.maxFeatureLevel")
                || !existing.contains("dxmt.maximumDrawableCount")
                || existing.contains("dxgi.framebufferOnly = True")
        }()
        if needWriteDXMT {
            let presentMode = state.maltDxmtDirectPresent ? "legacy" : "competitive"
            let dxmtConf = """
            # Val-Wine Independent Malt-DXMT R3 Configuration
            d3d11.maxFeatureLevel = 11_1
            dxmt.presentMode = \(presentMode)
            dxmt.maximumDrawableCount = 3
            dxgi.syncInterval = 0
            d3d11.preferredMaxFrameRate = 0
            dxmt.mailboxLateSelect = True
            dxmt.mailboxConvertRGBA = True
            dxgi.framebufferOnly = False
            """
            try dxmtConf.write(to: paths.dxmtConfigURL, atomically: true, encoding: .utf8)
        }

        healLegacyContainerRegistriesIfNeeded()
        saveState()
    }

    /// Clean up legacy registry entries in existing containers (unblock msmpeg2vdec for tutorial/media playback
    /// and unwrap recursively nested audio device names in system.reg).
    private func healLegacyContainerRegistriesIfNeeded() {
        let fm = FileManager.default

        let userRegURL = paths.prefixURL.appendingPathComponent("user.reg")
        if fm.fileExists(atPath: userRegURL.path),
           let raw = Self.readRegistryText(at: userRegURL),
           raw.contains("\"msmpeg2vdec\"=\"\"") {
            var cleaned = raw.replacingOccurrences(of: "\"msmpeg2vdec\"=\"\"\r\n", with: "")
            cleaned = cleaned.replacingOccurrences(of: "\"msmpeg2vdec\"=\"\"\n", with: "")
            if cleaned != raw {
                try? cleaned.write(to: userRegURL, atomically: true, encoding: .utf8)
            }
        }

        if fm.fileExists(atPath: paths.systemRegURL.path),
           let raw = Self.readRegistryText(at: paths.systemRegURL),
           raw.contains("Speakers (Speakers (") || raw.contains("Microphone (Microphone (") {
            var cleaned = raw
            for word in ["Speakers", "Microphone"] {
                if let regex = try? NSRegularExpression(pattern: "\(word) \\(\(word) \\(([^\"\\n]*)\\)\\)(?=\")") {
                    for _ in 0..<24 {
                        let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                        let next = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "\(word) ($1)")
                        if next == cleaned { break }
                        cleaned = next
                    }
                }
            }
            if cleaned != raw {
                try? cleaned.write(to: paths.systemRegURL, atomically: true, encoding: .utf8)
            }
        }

        // Clean up legacy Wine AeDebug winedbg auto-debugger (matches standard Windows 11 and prevents
        // CUI winedbg/conhost black terminal flashes stealing focus during background exception recovery)
        if fm.fileExists(atPath: paths.systemRegURL.path),
           let raw = Self.readRegistryText(at: paths.systemRegURL),
           raw.contains("\"Debugger\"=\"winedbg --auto %ld %ld\"") {
            var lines = raw.components(separatedBy: "\n")
            var inAeDebug = false
            var changed = false
            for i in lines.indices {
                let trimmed = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("[") {
                    inAeDebug = trimmed.contains("Windows NT\\\\CurrentVersion\\\\AeDebug]")
                } else if inAeDebug {
                    if trimmed == "\"Auto\"=\"1\"" {
                        lines[i] = lines[i].replacingOccurrences(of: "\"Auto\"=\"1\"", with: "\"Auto\"=\"0\"")
                        changed = true
                    } else if trimmed == "\"Debugger\"=\"winedbg --auto %ld %ld\"" {
                        lines[i] = lines[i].replacingOccurrences(of: "\"Debugger\"=\"winedbg --auto %ld %ld\"", with: "\"Debugger\"=\"\"")
                        changed = true
                    }
                }
            }
            if changed {
                let updated = lines.joined(separator: "\n")
                try? updated.write(to: paths.systemRegURL, atomically: true, encoding: .utf8)
            }
        }

        // Clean unchecked/virtual audio device cache entries & stale Wine Mono uninstall entries
        let devices = AudioDeviceManager.listHostAudioDevices()
        let allowedSet = Set(effectiveAllowedAudioUIDs(using: devices))
        AudioDeviceManager.cleanDisallowedAudioAndLegacyRegistry(
            prefixURL: paths.prefixURL,
            allowedUIDs: allowedSet,
            allDevices: devices
        )
    }

    /// Build clean, isolated Wine environment dictionary for our independent container
    private func buildWineEnvironment(runtime: WineRuntimeInfo) -> [String: String] {
        var env = ProcessInfo.processInfo.environment

        // Strip proxy variables that interfere with Tencent / Riot auth & anti-cheat
        let strippedKeys = [
            "http_proxy", "https_proxy", "all_proxy", "no_proxy",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
            "npm_config_https_proxy", "NPM_CONFIG_HTTPS_PROXY",
            "npm_config_no_proxy", "NPM_CONFIG_NO_PROXY"
        ]
        for key in strippedKeys {
            env.removeValue(forKey: key)
        }

        env["WINEPREFIX"] = paths.prefixURL.path
        env["WINEDEBUG"] = state.developerMode
            ? "+timestamp,-all,err+all,warn+ntoskrnl,warn+service,err+mmdevapi,err+coreaudio,-unwind,-virtual"
            : "-all"
        env["WINEDLLOVERRIDES"] = "winegstreamer,nvngx="
        if effectiveTranslationEngine == .fex {
            env.removeValue(forKey: "CROSS86_CONFIG")
            env["FEX_HIDEHYPERVISORBIT"] = "1"
            env["FEX_X87REDUCEDPRECISION"] = "1"
        } else {
            env["CROSS86_CONFIG"] = "C:\\windows\\cross86-config.json"
            env.removeValue(forKey: "FEX_HIDEHYPERVISORBIT")
            env.removeValue(forKey: "FEX_X87REDUCEDPRECISION")
        }
        env["DYLD_FALLBACK_LIBRARY_PATH"] = runtime.libURL.path
        env["VK_ICD_FILENAMES"] = runtime.vulkanICDURL.path
        env["VK_DRIVER_FILES"] = runtime.vulkanICDURL.path
        env["MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"] = "1"
        env["MVK_CONFIG_LOG_LEVEL"] = "1"
        env["MTL_HUD_ENABLED"] = state.metalHUDEnabled ? "1" : "0"
        env["FINEWINE_METAL_HUD_GAME_ONLY"] = "1"
        env["FINEWINE_METALFX_AUTO"] = "0"
        env["FINEWINE_RAW_MOUSE"] = "1"
        env["WINEMAC_RAW_SOURCE"] = "hid"
        env["WINEMAC_RAW_SOURCE_REQUEST_PERMISSION"] = "1"
        env["WINE_FORCE_4_3"] = state.force43Stretch ? "1" : "0"
        env.removeValue(forKey: "VALWINE_CLICK_TRACE")

        let allowedAudio = effectiveAllowedAudioUIDs()
        env["VALWINE_AUDIO_ALLOW_UIDS"] = allowedAudio.isEmpty ? "__NONE__" : allowedAudio.joined(separator: "\n")

        if effectiveGraphicsBackend == .molten3d, let m3dURL = resolvedMolten3DURL {
            let m3dWineDir = Self.molten3DWine64Dir(in: m3dURL).path
            let fallbackDxmt = runtime.maltDxmtDllPath
            if FileManager.default.fileExists(atPath: fallbackDxmt.path) {
                env["WINEDLLPATH"] = "\(m3dWineDir):\(fallbackDxmt.path)"
            } else {
                env["WINEDLLPATH"] = m3dWineDir
            }
            env["WINEDLLOVERRIDES"] = "d3d9,d3d11,d3d12,dxgi,dxil,nvapi64=n,b;winegstreamer,nvngx="
            if let m3dVulkanLib = Self.molten3DVulkanLibPath(in: m3dURL) {
                env["WINE_SONAME_LIBVULKAN"] = m3dVulkanLib
            }
            if let m3dVulkanICD = Self.molten3DVulkanICDPath(in: m3dURL) {
                env["VK_ICD_FILENAMES"] = m3dVulkanICD
                env["VK_DRIVER_FILES"] = m3dVulkanICD
            }
            env["MT3D_BACKEND_DIR"] = Self.molten3DBackendDir(in: m3dURL).path
            env["MT3D_BACKEND"] = "metal"
            env["MT3D_LOG_PATH"] = paths.logsURL.path
            env.removeValue(forKey: "MT3DDEBUG")
            env.removeValue(forKey: "DXMT_CONFIG")
            env.removeValue(forKey: "DXMT_CONFIG_FILE")
            env.removeValue(forKey: "DXMT_SHADER_CACHE_PATH")
            env.removeValue(forKey: "DXMT_LOG_LEVEL")
        } else if effectiveGraphicsBackend == .dxmt {
            let officialDir = runtime.activeDxmtDirectory(for: .dxmt)
            if FileManager.default.fileExists(atPath: officialDir.path) {
                env["WINEDLLPATH"] = officialDir.path
            }
            env["DXMT_SHADER_CACHE_PATH"] = paths.dxmtCacheURL.path
            env["DXMT_LOG_LEVEL"] = "info"
            env["DXMT_CONFIG"] = "dxgi.syncInterval=0;d3d11.preferredMaxFrameRate=0"
            env.removeValue(forKey: "DXMT_CONFIG_FILE")
        } else {
            let maltDir = runtime.activeDxmtDirectory(for: .maltDxmt)
            if FileManager.default.fileExists(atPath: maltDir.path) {
                env["WINEDLLPATH"] = maltDir.path
            }
            env["DXMT_CONFIG_FILE"] = paths.dxmtConfigURL.path
            env["DXMT_SHADER_CACHE_PATH"] = paths.dxmtCacheURL.path
            env["DXMT_LOG_LEVEL"] = "info"
            if state.maltDxmtDirectPresent {
                env["DXMT_CONFIG"] = "dxgi.uncapPresent=True;dxmt.presentMode=legacy;dxmt.maximumDrawableCount=3;dxgi.syncInterval=0;d3d11.preferredMaxFrameRate=0;dxgi.framebufferOnly=False"
            } else {
                env["DXMT_CONFIG"] = "dxgi.uncapPresent=True;dxmt.presentMode=competitive;dxmt.maximumDrawableCount=3;dxgi.syncInterval=0;d3d11.preferredMaxFrameRate=0;dxgi.framebufferOnly=False"
            }
        }

        return env
    }

    private func createSessionLogFile(prefix: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(prefix)-\(formatter.string(from: Date())).log"
        let url = paths.logsURL.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: paths.logsURL, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return url
    }

    // MARK: - Container Initialization (wineboot + CJK fonts + overrides)

    /// Read a Wine registry file safely without failing on non-UTF-8 bytes
    private static func readRegistryText(at url: URL) -> String? {
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            return utf8
        }
        return try? String(contentsOf: url, encoding: .isoLatin1)
    }

    /// Verify that the Wine prefix completed full wine.inf service registration (MountMgr, etc.)
    private func isPrefixHealthy() -> Bool {
        let fm = FileManager.default
        let system32 = paths.driveCURL.appendingPathComponent("windows/system32", isDirectory: true)
        guard fm.fileExists(atPath: paths.systemRegURL.path),
              fm.fileExists(atPath: system32.path),
              let regContent = Self.readRegistryText(at: paths.systemRegURL) else {
            return false
        }
        return regContent.contains("Services\\\\MountMgr")
    }

    private func initializePrefixIfNeeded(runtime: WineRuntimeInfo, logURL: URL) async throws {
        let fm = FileManager.default
        let env = buildWineEnvironment(runtime: runtime)

        // 1. Run clean wineboot -u if prefix is missing or incomplete (e.g. missing MountMgr service).
        // Never pre-create prefix/drive_c/windows before wineboot -u!
        if !isPrefixHealthy() {
            phase = .installing(progress: 0.22, message: "正在完整初始化独立 Wine 容器与系统盘符服务...")
            if fm.fileExists(atPath: paths.prefixURL.path) {
                Self.killContainerProcessesSync(runtime: runtime, prefixPath: paths.prefixURL.path)
                // Preserve non-empty existing prefix as a timestamped backup rather than destructively deleting it
                let df = DateFormatter()
                df.dateFormat = "yyyyMMdd-HHmmss"
                let backupURL = paths.rootURL.appendingPathComponent("prefix.backup-\(df.string(from: Date()))", isDirectory: true)
                if (try? fm.moveItem(at: paths.prefixURL, to: backupURL)) == nil {
                    try? fm.removeItem(at: paths.prefixURL)
                }
            }
            state.containerInitialized = false

            var bootEnv = env
            bootEnv.removeValue(forKey: "CROSS86_CONFIG")
            let baseOverrides = bootEnv["WINEDLLOVERRIDES"] ?? ""
            bootEnv["WINEDLLOVERRIDES"] = baseOverrides.isEmpty ? "mscoree,mshtml=" : "\(baseOverrides);mscoree,mshtml="
            try await runProcessAndWait(
                executable: runtime.wineExecutable,
                arguments: ["wineboot", "-u"],
                environment: bootEnv,
                logURL: logURL,
                workingDirectory: paths.rootURL
            )
            // Wait for wineserver to flush registry files completely
            _ = try? await runProcessAndWait(
                executable: runtime.wineserverExecutable,
                arguments: ["-w"],
                environment: bootEnv,
                logURL: logURL,
                workingDirectory: paths.rootURL
            )
        }

        // 2. Copy cross86-config.json AFTER wineboot -u finishes creating C:\windows
        let windowsDir = paths.driveCURL.appendingPathComponent("windows", isDirectory: true)
        try fm.createDirectory(at: windowsDir, withIntermediateDirectories: true)
        let prefixCross86 = windowsDir.appendingPathComponent("cross86-config.json")
        if fm.fileExists(atPath: prefixCross86.path) {
            try? fm.removeItem(at: prefixCross86)
        }
        try fm.copyItem(at: paths.cross86ConfigURL, to: prefixCross86)

        // 3. Ensure managed D: game drive mapping (d: -> ../../games) always exists
        try ensureGameDriveMapping()

        // 4. Configure Chinese font mapping, managed drive types & known override exclusions
        if !state.containerInitialized || !areCoreFontsAndBaselineApplied() {
            phase = .installing(progress: 0.48, message: "正在配置独立游戏盘 D:、TrueType 字体与安全基线...")
            try configureFontsAndOverrides(runtime: runtime, env: env, logURL: logURL)
            try await importRuntimeRootCertIfPresent(runtime: runtime, env: env, logURL: logURL)
            state.containerInitialized = true
            saveState()
        } else {
            // Re-apply managed drive type registry idempotently for existing prefixes
            try applyManagedDrivesRegistry(runtime: runtime, env: env, logURL: logURL)
            try? await importRuntimeRootCertIfPresent(runtime: runtime, env: env, logURL: logURL)
        }

        // 5. Flush and restart wineserver so mountmgr.sys picks up updated D: symlink & Software\Wine\Drives
        _ = try? await runProcessAndWait(
            executable: runtime.wineserverExecutable,
            arguments: ["-k"],
            environment: env,
            logURL: logURL,
            workingDirectory: paths.rootURL
        )
    }

    private func ensureGameDriveMapping() throws {
        guard !isExternalStorageMissing else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: paths.gamesURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.gamesURL.appendingPathComponent("VALORANT", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.dosdevicesURL, withIntermediateDirectories: true)

        let expectedTarget = paths.isCustomGames
            ? paths.gamesURL.standardizedFileURL.path
            : "../../games"
        let driveD = paths.dosdevicesURL.appendingPathComponent("d:")
        if fm.fileExists(atPath: driveD.path) || (try? fm.attributesOfItem(atPath: driveD.path)) != nil {
            let currentTarget = try? fm.destinationOfSymbolicLink(atPath: driveD.path)
            if currentTarget != expectedTarget {
                try? fm.removeItem(at: driveD)
                try fm.createSymbolicLink(atPath: driveD.path, withDestinationPath: expectedTarget)
            }
        } else {
            try fm.createSymbolicLink(atPath: driveD.path, withDestinationPath: expectedTarget)
        }
    }

    private func applyManagedDrivesRegistry(runtime: WineRuntimeInfo, env: [String: String], logURL: URL) throws {
        let regContent = """
        Windows Registry Editor Version 5.00\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Wine\\Drives]\r\n\
        "c:"="hd"\r\n\
        "d:"="hd"\r\n\
        "z:"="network"\r\n
        """
        let tmpReg = paths.configURL.appendingPathComponent("drives.reg")
        var utf16Data = Data([0xFF, 0xFE])
        if let body = regContent.data(using: .utf16LittleEndian) {
            utf16Data.append(body)
        }
        try utf16Data.write(to: tmpReg, options: .atomic)
        let proc = Process()
        proc.executableURL = runtime.wineExecutable
        proc.arguments = ["regedit", "/S", tmpReg.path]
        proc.environment = env
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            proc.standardOutput = handle
            proc.standardError = handle
        }
        try proc.run()
        proc.waitUntilExit()
    }

    /// Verify that standard TrueType fonts, SecureBoot state, Mac Driver, and cross86 cache service are in place
    private func areCoreFontsAndBaselineApplied() -> Bool {
        let fm = FileManager.default
        let fontCandidates = ["tahoma.ttf", "arial.ttf", "msyh.ttc"].map {
            paths.driveCURL.appendingPathComponent("windows/Fonts/\($0)")
        }
        let hasAnyCoreFont = fontCandidates.contains { fm.fileExists(atPath: $0.path) }
        let cacheSvc = paths.driveCURL.appendingPathComponent("windows/system32/cross86-cache-service.exe")
        let cacheSvcReady = (effectiveTranslationEngine == .fex) || fm.fileExists(atPath: cacheSvc.path)
        guard hasAnyCoreFont,
              cacheSvcReady,
              let sysReg = Self.readRegistryText(at: paths.systemRegURL),
              let usrReg = Self.readRegistryText(at: paths.userRegURL) else {
            return false
        }
        return sysReg.contains("\"Tahoma (TrueType)\"")
            && sysReg.contains("\"UEFISecureBootEnabled\"=dword:00000001")
            && usrReg.contains("Software\\\\Wine\\\\Mac Driver")
    }

    private func syncCacheServiceBinary(runtime: WineRuntimeInfo) {
        let fm = FileManager.default
        let dstCacheSvc = paths.driveCURL.appendingPathComponent("windows/system32/cross86-cache-service.exe")
        if effectiveTranslationEngine == .fex {
            try? fm.removeItem(at: dstCacheSvc)
            return
        }
        let rtCacheSvc = runtime.rootURL.appendingPathComponent("lib/wine/aarch64-windows/cross86-cache-service.exe")
        guard fm.fileExists(atPath: rtCacheSvc.path) else { return }
        let srcSize = (try? fm.attributesOfItem(atPath: rtCacheSvc.path)[.size] as? NSNumber)?.int64Value
        let dstSize = (try? fm.attributesOfItem(atPath: dstCacheSvc.path)[.size] as? NSNumber)?.int64Value
        if !fm.fileExists(atPath: dstCacheSvc.path) || srcSize != dstSize {
            try? fm.removeItem(at: dstCacheSvc)
            try? fm.copyItem(at: rtCacheSvc, to: dstCacheSvc)
        }
    }

    private func configureFontsAndOverrides(runtime: WineRuntimeInfo, env: [String: String], logURL: URL) throws {
        let fm = FileManager.default
        let fontsDir = paths.driveCURL.appendingPathComponent("windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)

        // 1. Copy/update cross86-cache-service.exe from runtime into prefix system32 if available
        syncCacheServiceBinary(runtime: runtime)

        // 2. Physically copy macOS CJK & standard Latin TrueType fonts into drive_c/windows/Fonts
        // (NOT symlinks, because win32u/freetype.c filters out paths resolving into /System/Library/Fonts/).
        let systemCJKCandidates: [(path: String, fontName: String, destName: String)] = [
            ("/System/Library/Fonts/STHeiti Medium.ttc", "Heiti SC", "msyh.ttc"),
            ("/System/Library/Fonts/STHeiti Light.ttc", "Heiti SC", "msyh.ttc"),
            ("/System/Library/Fonts/Supplemental/Songti.ttc", "Songti SC", "simsun.ttc")
        ]

        var linkedFontFile = "msyh.ttc"
        var linkedFontFace = "Heiti SC"
        var copiedMainCJK = false

        for candidate in systemCJKCandidates where fm.fileExists(atPath: candidate.path) {
            if candidate.destName == "msyh.ttc" && copiedMainCJK { continue }
            let dest = fontsDir.appendingPathComponent(candidate.destName)
            if let attrs = try? fm.attributesOfItem(atPath: dest.path),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                try? fm.removeItem(at: dest)
            }
            if !fm.fileExists(atPath: dest.path) {
                try? fm.copyItem(atPath: candidate.path, toPath: dest.path)
            }
            if candidate.destName == "msyh.ttc" {
                linkedFontFile = candidate.destName
                linkedFontFace = candidate.fontName
                copiedMainCJK = true
            }
        }

        let latinFontCopies: [(src: String, destName: String)] = [
            ("/System/Library/Fonts/Supplemental/Tahoma.ttf", "tahoma.ttf"),
            ("/System/Library/Fonts/Supplemental/Tahoma Bold.ttf", "tahomabd.ttf"),
            ("/System/Library/Fonts/Supplemental/Arial.ttf", "arial.ttf"),
            ("/System/Library/Fonts/Supplemental/Arial Bold.ttf", "arialbd.ttf"),
            ("/System/Library/Fonts/Supplemental/Times New Roman.ttf", "times.ttf"),
            ("/System/Library/Fonts/Supplemental/Courier New.ttf", "cour.ttf"),
            ("/System/Library/Fonts/Supplemental/Microsoft Sans Serif.ttf", "micross.ttf")
        ]
        for font in latinFontCopies where fm.fileExists(atPath: font.src) {
            let dest = fontsDir.appendingPathComponent(font.destName)
            if let attrs = try? fm.attributesOfItem(atPath: dest.path),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                try? fm.removeItem(at: dest)
            }
            if !fm.fileExists(atPath: dest.path) {
                try? fm.copyItem(atPath: font.src, toPath: dest.path)
            }
        }

        // 3. Write UTF-16LE with BOM so Wine regedit parses hex(7) REG_MULTI_SZ cleanly (no double-NUL).
        // Register TrueType fonts in HKLM\...\Fonts so DirectWrite (Chromium/Electron) never sees 0 fonts!
        // Note: Do NOT put Tahoma or Microsoft Sans Serif in FontSubstitutes (Wine drops SystemLink).
        let linkHex = utf16RegMultiSZ(["\(linkedFontFile),\(linkedFontFace)"])
        let dpiHex = Self.logPixelsHex(forScalePercent: state.launcherUIScalePercent)
        let regContent = """
        Windows Registry Editor Version 5.00\r\n\r\n\
        [HKEY_CURRENT_USER\\Control Panel\\Desktop]\r\n\
        "LogPixels"=dword:\(dpiHex)\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Hardware Profiles\\Current\\Software\\Fonts]\r\n\
        "LogPixels"=dword:\(dpiHex)\r\n\r\n\
        [HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]\r\n\
        "winegstreamer"=""\r\n\
        "msmpeg2vdec"=-\r\n\
        "nvngx"=""\r\n\r\n\
        [HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\VALORANT-Win64-Shipping.exe\\DllOverrides]\r\n\
        "*cross_core64"=""\r\n\
        "cross_core64"=""\r\n\
        "nvngx"=""\r\n\r\n\
        [HKEY_CURRENT_USER\\Software\\Wine\\Fonts]\r\n\
        "Codepages"="936,936"\r\n\r\n\
        [HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver]\r\n\
        "AllowSetGamma"=dword:00000000\r\n\
        "CursorClippingLocksWindows"="n"\r\n\
        "GrabFullscreen"="y"\r\n\
        "RetinaMode"="Y"\r\n\
        "WindowsFloatWhenInactive"="none"\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Wine\\Drives]\r\n\
        "c:"="hd"\r\n\
        "d:"="hd"\r\n\
        "z:"="network"\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion\\AeDebug]\r\n\
        "Auto"="0"\r\n\
        "Debugger"=""\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Wow6432Node\\Microsoft\\Windows NT\\CurrentVersion\\AeDebug]\r\n\
        "Auto"="0"\r\n\
        "Debugger"=""\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Control\\SecureBoot\\State]\r\n\
        "UEFISecureBootEnabled"=dword:00000001\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion]\r\n\
        "CurrentBuild"="22631"\r\n\
        "CurrentBuildNumber"="22631"\r\n\
        "DisplayVersion"="23H2"\r\n\
        "ProductName"="Windows 11 Pro"\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion\\Fonts]\r\n\
        "Arial (TrueType)"="arial.ttf"\r\n\
        "Arial Bold (TrueType)"="arialbd.ttf"\r\n\
        "Courier New (TrueType)"="cour.ttf"\r\n\
        "Microsoft Sans Serif (TrueType)"="micross.ttf"\r\n\
        "Microsoft YaHei & Microsoft YaHei UI (TrueType)"="msyh.ttc"\r\n\
        "SimSun & NSimSun (TrueType)"="simsun.ttc"\r\n\
        "Tahoma (TrueType)"="tahoma.ttf"\r\n\
        "Tahoma Bold (TrueType)"="tahomabd.ttf"\r\n\
        "Times New Roman (TrueType)"="times.ttf"\r\n\
        "Segoe UI (TrueType)"="arial.ttf"\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontSubstitutes]\r\n\
        "MS Shell Dlg"="\(linkedFontFace)"\r\n\
        "MS Shell Dlg 2"="\(linkedFontFace)"\r\n\
        "Microsoft YaHei"="\(linkedFontFace)"\r\n\
        "Microsoft YaHei UI"="\(linkedFontFace)"\r\n\
        "SimSun"="\(linkedFontFace)"\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontLink\\SystemLink]\r\n\
        "Tahoma"=hex(7):\(linkHex)\r\n\
        "Microsoft Sans Serif"=hex(7):\(linkHex)\r\n\
        "Segoe UI"=hex(7):\(linkHex)\r\n\
        "Arial"=hex(7):\(linkHex)\r\n
        """

        let tmpReg = paths.configURL.appendingPathComponent("init-container.reg")
        var utf16Data = Data([0xFF, 0xFE]) // UTF-16LE BOM
        if let body = regContent.data(using: .utf16LittleEndian) {
            utf16Data.append(body)
        }
        try utf16Data.write(to: tmpReg, options: .atomic)

        let proc = Process()
        proc.executableURL = runtime.wineExecutable
        proc.arguments = ["regedit", "/S", tmpReg.path]
        proc.environment = env
        proc.currentDirectoryURL = paths.driveCURL
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            proc.standardOutput = handle
            proc.standardError = handle
        }
        try proc.run()
        proc.waitUntilExit()
        state.appliedLauncherUIScalePercent = state.launcherUIScalePercent
        saveState()
    }

    static let supportedLauncherUIScales: [Int] = [100, 125, 150, 175, 200]

    static func dpiValue(forScalePercent percent: Int) -> Int {
        let clamped = max(100, min(200, percent))
        return Int((96.0 * Double(clamped) / 100.0).rounded())
    }

    static func logPixelsHex(forScalePercent percent: Int) -> String {
        String(format: "%08x", dpiValue(forScalePercent: percent))
    }

    /// Apply Wine LogPixels DPI into container registry only when scale changed (zero overhead on normal launches)
    private func applyLauncherDPIIfNeeded(runtime: WineRuntimeInfo, env: [String: String], logURL: URL) async throws {
        guard state.appliedLauncherUIScalePercent != state.launcherUIScalePercent else { return }
        let dpiHex = Self.logPixelsHex(forScalePercent: state.launcherUIScalePercent)
        let regContent = """
        Windows Registry Editor Version 5.00\r\n\r\n\
        [HKEY_CURRENT_USER\\Control Panel\\Desktop]\r\n\
        "LogPixels"=dword:\(dpiHex)\r\n\r\n\
        [HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Hardware Profiles\\Current\\Software\\Fonts]\r\n\
        "LogPixels"=dword:\(dpiHex)\r\n
        """
        let tmpReg = paths.configURL.appendingPathComponent("dpi-scale.reg")
        var utf16Data = Data([0xFF, 0xFE])
        if let body = regContent.data(using: .utf16LittleEndian) {
            utf16Data.append(body)
        }
        try utf16Data.write(to: tmpReg, options: .atomic)

        var regEnv = env
        regEnv["WINEDEBUG"] = "-all"
        try await runProcessAndWait(
            executable: runtime.wineExecutable,
            arguments: ["regedit", "/S", tmpReg.path],
            environment: regEnv,
            logURL: logURL,
            workingDirectory: paths.driveCURL
        )
        _ = try? await runProcessAndWait(
            executable: runtime.wineserverExecutable,
            arguments: ["-w"],
            environment: regEnv,
            logURL: logURL,
            workingDirectory: paths.rootURL
        )
        state.appliedLauncherUIScalePercent = state.launcherUIScalePercent
        saveState()
    }

    /// Encode REG_MULTI_SZ hex bytes for Wine regedit import
    private func utf16RegMultiSZ(_ strings: [String]) -> String {
        var bytes: [UInt8] = []
        for s in strings {
            for unit in s.utf16 {
                bytes.append(UInt8(unit & 0xFF))
                bytes.append(UInt8((unit >> 8) & 0xFF))
            }
            bytes.append(0)
            bytes.append(0)
        }
        bytes.append(0)
        bytes.append(0)
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ",")
    }

    // MARK: - Onboarding: Drag & Drop Installer / Existing Launcher Selection

    func openOfficialDownloadPage() {
        NSWorkspace.shared.open(ContainerPaths.officialDownloadURL)
    }

    func installFromDroppedExecutable(_ fileURL: URL) {
        errorMessage = nil
        needsManualLauncherPick = false
        guard !isExternalStorageMissing else {
            errorMessage = "外置存储未连接：\(missingExternalPath ?? "")，请插好硬盘后再安装。"
            return
        }
        guard !isMigratingStorage else {
            errorMessage = "正在迁移存储位置，请等待迁移完成后再安装。"
            return
        }

        let ext = fileURL.pathExtension.lowercased()
        guard ext == "exe" || ext == "msi" else {
            errorMessage = "请拖入 Windows 安装包（.exe 或 .msi），当前文件为 .\(ext.isEmpty ? "未知" : ext)"
            return
        }

        runtimeInfo = resolveActiveRuntime()
        guard let runtime = runtimeInfo else {
            errorMessage = "未检测到 ARM64EC Wine 运行时。请将 runtime 放入 Val-Wine.app/Contents/Resources/runtime 或设置 VAL_WINE_RUNTIME。"
            return
        }

        manualInstallFinished = false
        installTask?.cancel()
        installTask = Task {
            do {
                phase = .installing(progress: 0.1, message: "正在创建独立容器目录 \(paths.rootURL.path) ...")
                try ensureIndependentContainerLayout()

                let logURL = createSessionLogFile(prefix: "install")
                try await initializePrefixIfNeeded(runtime: runtime, logURL: logURL)

                phase = .installing(progress: 0.72, message: "正在拉起官方安装向导 \(fileURL.lastPathComponent)，完成后请关闭安装窗口...")

                // Copy installer into C:\users\Public\Downloads so it runs from C: instead of Z:\Users\...
                let fm = FileManager.default
                let stagingDir = paths.driveCURL.appendingPathComponent("users/Public/Downloads", isDirectory: true)
                try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                let stagedURL = stagingDir.appendingPathComponent(fileURL.lastPathComponent)
                if fm.fileExists(atPath: stagedURL.path) {
                    try? fm.removeItem(at: stagedURL)
                }
                try fm.copyItem(at: fileURL, to: stagedURL)
                let winInstallerPath = "C:\\users\\Public\\Downloads\\\(fileURL.lastPathComponent)"

                var installEnv = buildWineEnvironment(runtime: runtime)
                installEnv["WINEDEBUG"] = "-all,err+all,-unwind,-virtual"
                // Pass standard NSIS default install dir (/D=D:\VALORANT) mapped to ~/Library/Application Support/Val-Wine/games/VALORANT
                let args: [String] = ext == "msi"
                    ? ["msiexec", "/i", winInstallerPath]
                    : [winInstallerPath, "/D=D:\\VALORANT"]

                try await runInstallerProcess(
                    executable: runtime.wineExecutable,
                    arguments: args,
                    environment: installEnv,
                    logURL: logURL
                )

                // Clean up temporary installer copy after installation wizard exits
                try? fm.removeItem(at: stagedURL)

                guard !manualInstallFinished && !Task.isCancelled else { return }
                phase = .installing(progress: 0.92, message: "正在扫描独立容器内已安装的官方启动器...")
                completeInstallScan(fallbackDroppedFile: fileURL)
            } catch {
                guard !manualInstallFinished && !Task.isCancelled else { return }
                phase = .onboarding
                errorMessage = "安装过程出错：\(error.localizedDescription)"
            }
        }
    }

    /// Allow user to manually finish waiting and scan if installer spawned a detached child
    func finishInstallerAndScanNow() {
        manualInstallFinished = true
        installTask?.cancel()
        installTask = nil
        installerProcess?.terminate()
        installerProcess = nil
        completeInstallScan(fallbackDroppedFile: nil)
    }

    private func completeInstallScan(fallbackDroppedFile: URL?) {
        if let found = scanForInstalledLauncher() {
            state.isInstalled = true
            state.launcherPath = found.launchTarget
            state.launcherDisplayName = found.displayName
            saveState()
            needsManualLauncherPick = false
            statusBannerMessage = "已自动识别启动器：\(found.displayName)"
            phase = .ready
        } else {
            // Do not blindly assume an installer.exe is the launcher, let user pick
            needsManualLauncherPick = true
            phase = .onboarding
            if let fallback = fallbackDroppedFile {
                errorMessage = "安装向导已结束，但在容器默认目录未自动发现已知启动器（刚刚运行了 \(fallback.lastPathComponent)）。请点击下方「选择已有启动器」手动指定启动器 .exe。"
            } else {
                errorMessage = "未自动发现已知启动器，请点击下方「选择已有启动器」手动指定启动器 .exe 或目录。"
            }
        }
    }

    /// Pick an installer .exe via NSOpenPanel
    func pickInstallerViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择《无畏契约》Windows 官方安装包 (.exe)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["exe", "msi"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url {
            installFromDroppedExecutable(url)
        }
    }

    /// Pick an already-installed launcher .exe or folder (inside prefix or anywhere on disk)
    func pickExistingLauncherViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择已安装的官方启动器 (.exe) 或启动器所在目录"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if FileManager.default.fileExists(atPath: paths.driveCURL.path) {
            panel.directoryURL = paths.driveCURL
        }
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }

        errorMessage = nil
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: selectedURL.path, isDirectory: &isDir)

        let resolvedTarget: (launchTarget: String, displayName: String)?
        if isDir.boolValue {
            resolvedTarget = scanDirectoryForLauncher(selectedURL)
        } else if selectedURL.pathExtension.lowercased() == "exe" {
            if looksLikeInstallerExecutable(selectedURL.lastPathComponent) {
                if let existing = scanForInstalledLauncher() {
                    resolvedTarget = existing
                    statusBannerMessage = "您选中的是官方安装包，已自动改绑容器内已安装的 \(existing.displayName)"
                } else {
                    errorMessage = "您选中的是官方安装包（\(selectedURL.lastPathComponent)），不是已安装的启动器。请将安装包拖入引导区完成安装，或选中已安装目录中的 aclos-launcher.exe / 无畏契约登录器.exe。"
                    return
                }
            } else {
                let winTarget = windowsPathIfInsidePrefix(selectedURL) ?? selectedURL.path
                resolvedTarget = (winTarget, selectedURL.lastPathComponent)
            }
        } else {
            errorMessage = "请选择 .exe 启动器文件或包含启动器的目录。"
            return
        }

        guard let target = resolvedTarget else {
            errorMessage = "在所选目录中未找到已知启动器可执行文件，请直接选中具体的 .exe 文件。"
            return
        }

        Task {
            do {
                try ensureIndependentContainerLayout()
                if let runtime = self.resolveActiveRuntime() {
                    runtimeInfo = runtime
                    if !isPrefixHealthy() || !state.containerInitialized {
                        phase = .installing(progress: 0.35, message: "正在初始化独立容器环境与配置...")
                        let logURL = createSessionLogFile(prefix: "init")
                        try await initializePrefixIfNeeded(runtime: runtime, logURL: logURL)
                    }
                }
                state.isInstalled = true
                state.launcherPath = target.launchTarget
                state.launcherDisplayName = target.displayName
                saveState()
                needsManualLauncherPick = false
                statusBannerMessage = "已绑定启动器：\(target.displayName)"
                phase = .ready
            } catch {
                phase = .onboarding
                errorMessage = "初始化独立容器失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Launcher Auto-Discovery

    private func looksLikeInstallerExecutable(_ target: String) -> Bool {
        let normalized = target.replacingOccurrences(of: "\\", with: "/")
        let filename = (normalized as NSString).lastPathComponent.lowercased()
        guard !filename.isEmpty else { return false }
        let knownGoodLaunchers = [
            "aclos-launcher.exe",
            "无畏契约登录器.exe",
            "wegame.exe",
            "riotclientservices.exe",
            "valorantlauncher.exe"
        ]
        if knownGoodLaunchers.contains(filename) {
            return false
        }
        let installerTokens = [
            "installer", "_setup", "setup_", "-setup", "setup.", "setup64", "setup32", "安装包", "安装程序"
        ]
        return installerTokens.contains { filename.contains($0) }
    }

    private func scanForInstalledLauncher() -> (launchTarget: String, displayName: String)? {
        let driveC = paths.driveCURL
        let driveD = paths.gamesURL
        let fm = FileManager.default

        // Priority exact paths inside independent C: prefix
        if fm.fileExists(atPath: driveC.path) {
            let exactDriveCCandidates: [(rel: String, label: String)] = [
                ("Program Files (x86)/ACLOS/aclos-launcher.exe", "ACLOS 无畏契约启动器"),
                ("Program Files/ACLOS/aclos-launcher.exe", "ACLOS 无畏契约启动器"),
                ("Program Files (x86)/Tencent Games/VALORANT/无畏契约登录器.exe", "无畏契约登录器"),
                ("Program Files (x86)/Tencent Games/VALORANT/live/无畏契约登录器.exe", "无畏契约登录器"),
                ("Program Files/Tencent Games/VALORANT/无畏契约登录器.exe", "无畏契约登录器"),
                ("Program Files (x86)/WeGame/wegame.exe", "WeGame 启动器"),
                ("Program Files/WeGame/wegame.exe", "WeGame 启动器"),
                ("WeGame/wegame.exe", "WeGame 启动器"),
                ("Riot Games/Riot Client/RiotClientServices.exe", "Riot Client")
            ]

            for candidate in exactDriveCCandidates {
                let full = driveC.appendingPathComponent(candidate.rel)
                if fm.fileExists(atPath: full.path) {
                    return ("C:/\(candidate.rel)", candidate.label)
                }
            }
        }

        // Priority exact paths inside managed D: games root
        if fm.fileExists(atPath: driveD.path) {
            let exactDriveDCandidates: [(rel: String, label: String)] = [
                ("ACLOS/aclos-launcher.exe", "ACLOS 无畏契约启动器"),
                ("VALORANT/无畏契约登录器.exe", "无畏契约登录器"),
                ("VALORANT/live/无畏契约登录器.exe", "无畏契约登录器"),
                ("无畏契约/无畏契约登录器.exe", "无畏契约登录器"),
                ("WeGame/wegame.exe", "WeGame 启动器"),
                ("Riot Games/Riot Client/RiotClientServices.exe", "Riot Client")
            ]
            for candidate in exactDriveDCandidates {
                let full = driveD.appendingPathComponent(candidate.rel)
                if fm.fileExists(atPath: full.path) {
                    return ("D:/\(candidate.rel)", candidate.label)
                }
            }
        }

        // Fast shallow scan skipping heavy game asset trees (Engine/Content/Paks/Plugins)
        let searchRoots = [
            driveC.appendingPathComponent("Program Files (x86)"),
            driveC.appendingPathComponent("Program Files"),
            driveD,
            driveC.appendingPathComponent("Riot Games"),
            driveC.appendingPathComponent("WeGame"),
            driveC.appendingPathComponent("Tencent")
        ]
        for root in searchRoots where fm.fileExists(atPath: root.path) {
            if let found = scanDirectoryForLauncher(root) {
                return found
            }
        }
        return nil
    }

    private func scanDirectoryForLauncher(_ directory: URL) -> (launchTarget: String, displayName: String)? {
        let preferredNames = [
            "aclos-launcher.exe",
            "无畏契约登录器.exe",
            "wegame.exe",
            "riotclientservices.exe",
            "valorantlauncher.exe"
        ]
        let skippedFolders: Set<String> = [
            "content", "paks", "engine", "plugins", "saved", "logs",
            "cache", "shaders", "movies", "locales", "webcache", "gpucache"
        ]
        let fm = FileManager.default
        let baseDepth = directory.standardizedFileURL.pathComponents.count
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var matchedByPriority: [Int: URL] = [:]
        var scanned = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey])
            let lower = fileURL.lastPathComponent.lowercased()
            if values?.isDirectory == true {
                let depth = fileURL.standardizedFileURL.pathComponents.count - baseDepth
                if depth >= 5 || skippedFolders.contains(lower) {
                    enumerator.skipDescendants()
                }
                continue
            }

            scanned += 1
            if scanned > 6000 { break }
            if looksLikeInstallerExecutable(lower) { continue }
            if let idx = preferredNames.firstIndex(of: lower) {
                if matchedByPriority[idx] == nil {
                    matchedByPriority[idx] = fileURL
                }
                if idx == 0 { break }
            }
        }

        for idx in 0..<preferredNames.count {
            if let url = matchedByPriority[idx] {
                let target = windowsPathIfInsidePrefix(url) ?? url.path
                return (target, url.lastPathComponent)
            }
        }
        return nil
    }

    private func windowsPathIfInsidePrefix(_ url: URL) -> String? {
        let candidate = url.standardizedFileURL.path
        let prefixDriveC = paths.driveCURL.standardizedFileURL.path
        if candidate.hasPrefix(prefixDriveC + "/") {
            let relative = String(candidate.dropFirst(prefixDriveC.count + 1))
            return "C:/\(relative)"
        }
        let managedGames = paths.gamesURL.standardizedFileURL.path
        if candidate.hasPrefix(managedGames + "/") {
            let relative = String(candidate.dropFirst(managedGames.count + 1))
            return "D:/\(relative)"
        }
        return nil
    }

    private func launcherExists(_ target: String) -> Bool {
        guard let hostURL = hostURLForTarget(target) else { return false }
        return FileManager.default.fileExists(atPath: hostURL.path)
    }

    private func hostURLForTarget(_ target: String) -> URL? {
        let lower = target.lowercased()
        if lower.hasPrefix("c:/") || lower.hasPrefix("c:\\") {
            let rel = String(target.dropFirst(3)).replacingOccurrences(of: "\\", with: "/")
            return paths.driveCURL.appendingPathComponent(rel)
        }
        if lower.hasPrefix("d:/") || lower.hasPrefix("d:\\") {
            let rel = String(target.dropFirst(3)).replacingOccurrences(of: "\\", with: "/")
            return paths.gamesURL.appendingPathComponent(rel)
        }
        return URL(fileURLWithPath: target)
    }

    private func hostDirectoryForTarget(_ target: String) -> URL {
        if let url = hostURLForTarget(target) {
            let dir = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: dir.path) {
                return dir
            }
        }
        return paths.driveCURL
    }

    // MARK: - Launch & Stop Game

    func toggleGame() {
        guard !isExternalStorageMissing else {
            errorMessage = "外置存储未连接：\(missingExternalPath ?? "")，请先插好硬盘并点击「重新检测」"
            return
        }
        guard !isMigratingStorage else {
            statusBannerMessage = "正在迁移存储位置，请等待迁移完成..."
            return
        }
        switch phase {
        case .ready:
            preLaunchCheckAndStartGame()
        case .preflight:
            if preflightState.isAllPassed {
                preflightTask?.cancel()
                preflightTask = nil
                startGame()
            } else if preflightState.hasFailure {
                rerunPreflightCheck()
            }
        case .running, .launching:
            stopGame()
        default:
            break
        }
    }

    func cancelVersionCheck() {
        launchTask?.cancel()
        launchTask = nil
        versionCheckSteps = []
        if phase == .checkingVersion {
            phase = .ready
            statusBannerMessage = nil
        }
    }

    func dismissPreflightDrawer() {
        preflightTask?.cancel()
        preflightTask = nil
        preflightItems = []
        preflightState = .idle
        if phase == .preflight {
            phase = .ready
            statusBannerMessage = nil
        }
    }

    func rerunPreflightCheck() {
        guard phase == .preflight || phase == .ready else { return }
        phase = .preflight
        runPreflightCheck()
    }

    func launchGameIgnoringPreflightFailure() {
        preflightTask?.cancel()
        preflightTask = nil
        preflightState = .idle
        startGame()
    }

    func repairAndRerunPreflight() {
        guard !preflightState.isBusy else { return }
        runtimeInfo = resolveActiveRuntime()
        guard let activeRuntime = runtimeInfo else {
            preflightState = .error("未找到可用运行时目录，请先在右上角检查更新或重新安装运行时。")
            return
        }

        preflightTask?.cancel()
        preflightItems = []
        preflightState = .repairing
        statusBannerMessage = "正在同步容器库、补齐根证书并刷新硬件档案..."

        preflightTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.syncPrefixAfterRuntimeUpdate(runtime: activeRuntime, resetHardwareRegistry: false)
                guard !Task.isCancelled, self.phase == .preflight else { return }
                self.statusBannerMessage = "容器修复完成，正在重新执行启动自检..."
                self.runPreflightCheck()
            } catch {
                guard !Task.isCancelled, self.phase == .preflight else { return }
                self.preflightState = .error("自动修复失败：\(error.localizedDescription)")
                self.statusBannerMessage = "容器自动修复失败"
            }
        }
    }

    private func updateVersionStep(id: String, status: VersionCheckStepStatus, detail: String) {
        if let idx = versionCheckSteps.firstIndex(where: { $0.id == id }) {
            versionCheckSteps[idx].status = status
            versionCheckSteps[idx].detail = detail
        }
    }

    /// Stage 1: Cloud sync + version & signature check overlay.
    /// On pass, transitions smoothly to Stage 2 (.preflight), changing the CTA to "启动游戏"
    /// and expanding the top "启动自检" drawer running valwine_preflight.exe.
    private func preLaunchCheckAndStartGame() {
        errorMessage = nil
        statusBannerMessage = "正在执行云端同步与版本自检..."
        versionCheckSteps = [
            VersionCheckStep(id: "cloud", title: "云端清单同步与版本核对", detail: "正在连接云端核对启动器与运行时版本...", status: .running),
            VersionCheckStep(id: "integrity", title: "运行库与容器文件校验", detail: "等待版本核对完成...", status: .pending),
            VersionCheckStep(id: "preflight_bin", title: "启动自检组件就绪确认", detail: "等待文件校验完成...", status: .pending)
        ]
        phase = .checkingVersion

        launchTask?.cancel()
        launchTask = Task { [weak self] in
            guard let self else { return }

            // Refresh local version & active runtime before checking cloud
            self.localRuntimeVersion = RuntimeUpdater.readLocalVersion(paths: self.paths)?.version ?? self.state.installedRuntimeVersion
            self.runtimeInfo = self.resolveActiveRuntime()

            // Skip blocking on cloud runtime version when user intentionally runs a local dev runtime in Developer Mode
            let usingLocalDevRuntime = self.isUsingDevRuntime

            do {
                let manifest = try await self.runtimeUpdater.fetchManifest(baseURLString: self.state.runtimeUpdateBaseURL)
                guard !Task.isCancelled, self.phase == .checkingVersion else { return }
                self.latestManifest = manifest
                self.localRuntimeVersion = RuntimeUpdater.readLocalVersion(paths: self.paths)?.version ?? self.state.installedRuntimeVersion
                self.runtimeInfo = self.resolveActiveRuntime()

                let needLauncherUpdate = self.hasLauncherUpdate
                let needRuntimeUpdate = !usingLocalDevRuntime && self.hasRuntimeUpdate

                if needLauncherUpdate || needRuntimeUpdate {
                    if needLauncherUpdate, let lVer = manifest.launcherLatest?.version {
                        self.updateVersionStep(id: "cloud", status: .failed, detail: "发现新版启动器 L \(lVer)，需先更新")
                        self.statusBannerMessage = "检测到新版启动器 L \(lVer)，请先完成更新"
                    } else {
                        self.updateVersionStep(id: "cloud", status: .failed, detail: "发现新版运行时 Vw \(manifest.version)，需先更新")
                        self.statusBannerMessage = "检测到新版运行时 Vw \(manifest.version)，请先完成更新"
                    }
                    self.phase = .ready
                    self.showUpdateSheet = true
                    return
                }

                let rtDesc = usingLocalDevRuntime
                    ? "本地开发运行库"
                    : "Vw \(self.localRuntimeVersion ?? manifest.version)"
                self.updateVersionStep(id: "cloud", status: .passed, detail: "已是最新：启动器 L \(self.currentLauncherVersion) · \(rtDesc)")
            } catch {
                guard !Task.isCancelled, self.phase == .checkingVersion else { return }
                // Offline / timeout fallback: if local runtime is usable, don't block launching
                if self.runtimeInfo == nil {
                    self.updateVersionStep(id: "cloud", status: .failed, detail: "云端同步失败且未找到本地运行时")
                    self.phase = .ready
                    self.errorMessage = "版本自检失败且未找到本地运行时：\(error.localizedDescription)"
                    self.showUpdateSheet = true
                    return
                }
                self.updateVersionStep(id: "cloud", status: .passed, detail: "云端请求超时，使用本地版本继续核验")
                self.statusBannerMessage = "云端版本检查超时，使用当前本地版本继续自检"
            }

            guard !Task.isCancelled, self.phase == .checkingVersion else { return }

            // Stage 1.2: Verify PE signatures across all runtime & container libraries (auto-healing stale prefix copies)
            if let activeRuntime = self.runtimeInfo {
                self.updateVersionStep(id: "integrity", status: .running, detail: "正在核验运行库与容器内全部系统文件...")
                self.statusBannerMessage = "正在校验全部运行库文件完整性与签名..."
                let backend = self.effectiveGraphicsBackend
                let sigReport = await Task.detached(priority: .userInitiated) { [paths = self.paths] in
                    PESignatureVerifier.verifyAndHeal(runtime: activeRuntime, paths: paths, graphicsBackend: backend)
                }.value
                guard !Task.isCancelled, self.phase == .checkingVersion else { return }

                if !sigReport.isHealthy {
                    self.updateVersionStep(id: "integrity", status: .failed, detail: "发现 \(sigReport.totalUnsigned) 个文件缺少完整签名")
                    self.phase = .ready
                    let detail = "启动前库文件校验发现 \(sigReport.totalUnsigned) 个文件缺少完整签名（\(sigReport.sampleUnsignedNames) 等），请点击下方「重新校验 / 修复运行时」升级完整全签运行库。"
                    self.statusBannerMessage = "签名自检未通过（缺签 \(sigReport.totalUnsigned) 个库），请先修复运行时"
                    self.updateErrorMessage = detail
                    self.showUpdateSheet = true
                    return
                }

                if sigReport.repairedPrefixCount > 0 {
                    self.updateVersionStep(id: "integrity", status: .passed, detail: "全部 \(sigReport.checkedRuntimeCount) 个库通过（已自动修复 \(sigReport.repairedPrefixCount) 个容器库）")
                } else {
                    self.updateVersionStep(id: "integrity", status: .passed, detail: "全部 \(sigReport.checkedRuntimeCount) 个运行库与容器文件完整通过")
                }

                // Stage 1.3: Confirm preflight PE binary presence
                self.updateVersionStep(id: "preflight_bin", status: .running, detail: "正在定位容器自检程序...")
                let hasPreflightExe = FileManager.default.fileExists(atPath: activeRuntime.preflightExecutable.path)
                if hasPreflightExe {
                    self.updateVersionStep(id: "preflight_bin", status: .passed, detail: "已就绪：\(activeRuntime.preflightExecutable.lastPathComponent)")
                } else {
                    self.updateVersionStep(id: "preflight_bin", status: .passed, detail: "当前运行库未包含独立自检程序，将直接进入启动")
                }

                try? await Task.sleep(nanoseconds: 420_000_000)
                guard !Task.isCancelled, self.phase == .checkingVersion else { return }

                if hasPreflightExe {
                    self.phase = .preflight
                    self.runPreflightCheck()
                } else {
                    self.startGame()
                }
            } else {
                self.phase = .ready
                self.errorMessage = "未检测到可用运行库，请先在右上角下载云端运行时"
                self.showUpdateSheet = true
            }
        }
    }

    /// Stage 2: Runs valwine_preflight.exe inside the active Wine container and streams results into the drawer.
    private func runPreflightCheck() {
        runtimeInfo = resolveActiveRuntime()
        guard let activeRuntime = runtimeInfo else {
            preflightState = .error("未检测到可用运行时，请先检查更新或安装运行时。")
            return
        }

        preflightTask?.cancel()
        preflightItems = []
        preflightState = .running
        statusBannerMessage = "正在展开启动自检并扫描容器运行环境..."

        let env = buildWineEnvironment(runtime: activeRuntime)
        preflightTask = Task { [weak self] in
            guard let self else { return }
            do {
                try self.ensureIndependentContainerLayout()
                self.syncGraphicsBackendIntoPrefix()
                self.syncTranslationBackendIntoPrefix(runtime: activeRuntime)
                let summary = try await PreflightRunner.run(
                    runtime: activeRuntime,
                    environment: env,
                    timeoutSeconds: 20.0
                ) { [weak self] item in
                    Task { @MainActor [weak self] in
                        guard let self, self.phase == .preflight else { return }
                        if let idx = self.preflightItems.firstIndex(where: { $0.id == item.id }) {
                            self.preflightItems[idx] = item
                        } else {
                            self.preflightItems.append(item)
                        }
                    }
                }
                guard !Task.isCancelled, self.phase == .preflight else { return }
                self.preflightState = .completed(
                    passed: summary.passed,
                    warned: summary.warned,
                    failed: summary.failed,
                    elapsedMs: summary.elapsedMs
                )
                if summary.failed == 0 {
                    let sec = String(format: "%.2f", Double(summary.elapsedMs) / 1000.0)
                    self.statusBannerMessage = "启动自检全部通过（\(summary.passed) 项 · \(sec)s），点击「启动游戏」立即进入"
                } else {
                    self.statusBannerMessage = "启动自检发现 \(summary.failed) 项异常，请查看上方抽屉明细或点击一键修复"
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.phase == .preflight else { return }
                self.preflightState = .error(error.localizedDescription)
                self.statusBannerMessage = "启动自检执行异常，可点击一键修复或重检"
            }
        }
    }

    // MARK: - Cloud Runtime Check, Full Install & File-Level Hot Update

    func checkForRuntimeUpdates(silent: Bool) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        if !silent {
            updateErrorMessage = nil
        }
        defer { isCheckingUpdate = false }

        do {
            let manifest = try await runtimeUpdater.fetchManifest(baseURLString: state.runtimeUpdateBaseURL)
            latestManifest = manifest
            localRuntimeVersion = RuntimeUpdater.readLocalVersion(paths: paths)?.version ?? state.installedRuntimeVersion
            runtimeInfo = resolveActiveRuntime()

            if isForceUpdateRequired {
                statusBannerMessage = isLauncherForceUpdateRequired
                    ? "发现必须升级的新版启动器 L \(manifest.launcherLatest?.version ?? "")"
                    : "发现必须升级的运行时 Vw \(manifest.version)"
                showUpdateSheet = true
            } else if hasLauncherUpdate {
                statusBannerMessage = "发现新版启动器 L \(manifest.launcherLatest?.version ?? "")"
                showUpdateSheet = true
            } else if hasRuntimeUpdate {
                statusBannerMessage = "发现云端新版运行时 Vw \(manifest.version)"
                if !silent {
                    showUpdateSheet = true
                } else if runtimeInfo != nil {
                    // Auto-prompt once on startup when an update is available
                    showUpdateSheet = true
                }
            } else if !silent {
                statusBannerMessage = "启动器 L \(currentLauncherVersion) 与运行时 Vw \(manifest.version) 均已是最新版本"
                showUpdateSheet = true
            }
        } catch {
            if !silent {
                updateErrorMessage = "检查更新失败：\(error.localizedDescription)"
                showUpdateSheet = true
            }
        }
    }

    func startRuntimeUpdate() {
        guard !isUpdatingRuntime else { return }
        guard !isExternalStorageMissing else {
            updateErrorMessage = "外置存储未连接：\(missingExternalPath ?? "")，请插好硬盘后再更新运行时。"
            return
        }
        guard !isMigratingStorage else {
            updateErrorMessage = "正在迁移存储位置，请等待迁移完成后再更新运行时。"
            return
        }
        guard !phase.isRunningOrTransitioning else {
            updateErrorMessage = "请先关闭正在运行的游戏或官方启动器，再更新运行时。"
            return
        }

        updateErrorMessage = nil
        isUpdatingRuntime = true

        updateTask?.cancel()
        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                let manifest: RuntimeManifest
                if let cached = self.latestManifest {
                    manifest = cached
                } else {
                    self.updateProgress = RuntimeUpdateProgress(
                        mode: RuntimeUpdater.hasUsableManagedRuntime(paths: self.paths) ? .hotUpdate : .fullInstall,
                        fraction: 0.02,
                        title: "正在拉取云端版本清单...",
                        detail: RuntimeUpdater.normalizedBaseURL(self.state.runtimeUpdateBaseURL)
                    )
                    manifest = try await self.runtimeUpdater.fetchManifest(baseURLString: self.state.runtimeUpdateBaseURL)
                    self.latestManifest = manifest
                }

                let mode = try await self.runtimeUpdater.installOrUpdate(
                    manifest: manifest,
                    paths: self.paths,
                    baseURLString: self.state.runtimeUpdateBaseURL
                ) { [weak self] prog in
                    Task { @MainActor [weak self] in
                        self?.updateProgress = prog
                    }
                }

                // Materialize managed FEX runtime via APFS CoW clone if embedded inside updated runtime
                let updatedPaths = self.paths
                await Task.detached(priority: .userInitiated) {
                    _ = RuntimeResolver.materializeManagedFexRuntimeIfNeeded(paths: updatedPaths)
                }.value

                // Refresh resolved runtime & state metadata
                self.runtimeInfo = self.resolveActiveRuntime()
                self.localRuntimeVersion = manifest.version
                self.state.installedRuntimeVersion = manifest.version
                self.saveState()

                // Synchronize existing container system DLLs & public root certificate without touching user games
                if let runtime = self.runtimeInfo, self.isPrefixHealthy() {
                    self.updateProgress = RuntimeUpdateProgress(
                        mode: mode,
                        fraction: 0.96,
                        title: "正在同步容器系统库与公钥证书...",
                        detail: "保留游戏本体与用户配置"
                    )
                    try await self.syncPrefixAfterRuntimeUpdate(runtime: runtime, resetHardwareRegistry: mode == .fullInstall)
                }

                self.updateProgress = RuntimeUpdateProgress(
                    mode: mode,
                    fraction: 1.0,
                    title: "运行时 Vw \(manifest.version) 已就绪",
                    detail: "\(mode.rawValue)完成"
                )
                self.isUpdatingRuntime = false
                self.statusBannerMessage = "已完成\(mode.rawValue)：Val-Wine 运行时 Vw \(manifest.version)"
                self.errorMessage = nil
                self.showUpdateSheet = false
            } catch RuntimeUpdaterError.cancelled {
                self.isUpdatingRuntime = false
                self.updateProgress = nil
                self.updateErrorMessage = "已取消本次更新"
            } catch {
                self.isUpdatingRuntime = false
                self.updateErrorMessage = error.localizedDescription
            }
        }
    }

    func cancelRuntimeUpdate() {
        updateTask?.cancel()
        updateTask = nil
        isUpdatingRuntime = false
        updateProgress = nil
    }

    func startLauncherSelfUpdate() {
        guard !isUpdatingLauncher, !isUpdatingRuntime else { return }
        guard !phase.isRunningOrTransitioning else {
            launcherUpdateError = "请先关闭正在运行的游戏或官方启动器，再更新启动器本体。"
            return
        }
        guard let info = latestManifest?.launcherLatest else {
            launcherUpdateError = "未获取到新版启动器信息，请先点击「重新检查」。"
            return
        }

        launcherUpdateError = nil
        launcherUpdateProgress = 0.02
        launcherUpdateStatus = "准备下载启动器 L \(info.version)..."
        isUpdatingLauncher = true

        launcherUpdateTask?.cancel()
        launcherUpdateTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stagedApp = try await self.runtimeUpdater.downloadAndStageLauncherUpdate(
                    info: info,
                    paths: self.paths,
                    baseURLString: self.state.runtimeUpdateBaseURL
                ) { [weak self] frac, status in
                    Task { @MainActor [weak self] in
                        self?.launcherUpdateProgress = frac
                        self?.launcherUpdateStatus = status
                    }
                }

                let targetApp = Bundle.main.bundleURL.standardizedFileURL
                self.prepareCleanHandOffBeforeExit()
                try RuntimeUpdater.scheduleAtomicSelfReplaceAndRelaunch(stagedApp: stagedApp, targetApp: targetApp)
                self.exitImmediatelyForRelaunch()
            } catch RuntimeUpdaterError.cancelled {
                self.isUpdatingLauncher = false
                self.launcherUpdateStatus = nil
                self.launcherUpdateError = "已取消启动器更新"
            } catch {
                self.isUpdatingLauncher = false
                self.launcherUpdateStatus = nil
                self.launcherUpdateError = error.localizedDescription
            }
        }
    }

    func cancelLauncherUpdate() {
        launcherUpdateTask?.cancel()
        launcherUpdateTask = nil
        isUpdatingLauncher = false
        launcherUpdateStatus = nil
    }

    /// Sync updated runtime DLLs/EXEs/drivers into an existing prefix & import public root cert (never touches games/)
    private func syncPrefixAfterRuntimeUpdate(runtime: WineRuntimeInfo, resetHardwareRegistry: Bool = false) async throws {
        let prefixPath = paths.prefixURL.path
        await Task.detached {
            Self.killContainerProcessesSync(runtime: runtime, prefixPath: prefixPath)
        }.value

        let fm = FileManager.default
        let syncExts: Set<String> = ["dll", "exe", "sys", "drv", "cpl", "ocx", "acm", "ax"]
        let archMappings: [(srcSubdir: String, dstSubdir: String, driversDstSubdir: String)] = [
            ("lib/wine/aarch64-windows", "windows/system32", "windows/system32/drivers"),
            ("lib/wine/i386-windows", "windows/syswow64", "windows/syswow64/drivers")
        ]

        var syncedCount = 0
        var createdCount = 0
        var failedCount = 0

        for mapping in archMappings {
            let srcDir = runtime.rootURL.appendingPathComponent(mapping.srcSubdir, isDirectory: true)
            let dstDir = paths.driveCURL.appendingPathComponent(mapping.dstSubdir, isDirectory: true)
            let drvDstDir = paths.driveCURL.appendingPathComponent(mapping.driversDstSubdir, isDirectory: true)
            try? fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: drvDstDir, withIntermediateDirectories: true)
            guard let items = try? fm.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                continue
            }
            for srcFile in items {
                let name = srcFile.lastPathComponent
                let ext = srcFile.pathExtension.lowercased()
                guard syncExts.contains(ext) else { continue }
                if let vals = try? srcFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                   vals.isSymbolicLink == true || vals.isRegularFile != true {
                    continue
                }
                let primaryDst = (ext == "sys")
                    ? drvDstDir.appendingPathComponent(name)
                    : dstDir.appendingPathComponent(name)
                let targets: [URL] = {
                    // For i386 .sys files, keep syswow64/<name> updated too if legacy copy exists
                    if ext == "sys" && mapping.dstSubdir == "windows/syswow64" {
                        let legacy = dstDir.appendingPathComponent(name)
                        if fm.fileExists(atPath: legacy.path) {
                            return [primaryDst, legacy]
                        }
                    }
                    return [primaryDst]
                }()
                for dst in targets {
                    let existed = fm.fileExists(atPath: dst.path)
                    do {
                        if existed { try fm.removeItem(at: dst) }
                        try fm.copyItem(at: srcFile, to: dst)
                        syncedCount += 1
                        if !existed { createdCount += 1 }
                    } catch {
                        failedCount += 1
                    }
                }
            }
        }

        // Also sync active DXMT / Malt-DXMT DLLs into prefix when not using Molten3D
        if effectiveGraphicsBackend != .molten3d {
            let activeDxmtDir = runtime.activeDxmtDirectory(for: effectiveGraphicsBackend)
            let dxmtMappings: [(String, String)] = [
                ("aarch64-windows", "windows/system32"),
                ("i386-windows", "windows/syswow64")
            ]
            for (sub, winSub) in dxmtMappings {
                let srcDir = activeDxmtDir.appendingPathComponent(sub, isDirectory: true)
                let dstDir = paths.driveCURL.appendingPathComponent(winSub, isDirectory: true)
                guard let items = try? fm.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
                for srcFile in items where srcFile.pathExtension.lowercased() == "dll" {
                    let dst = dstDir.appendingPathComponent(srcFile.lastPathComponent)
                    try? fm.removeItem(at: dst)
                    if (try? fm.copyItem(at: srcFile, to: dst)) != nil {
                        syncedCount += 1
                    }
                }
            }
        }

        // Remove any stale backup file from older experimental builds
        try? fm.removeItem(at: paths.driveCURL.appendingPathComponent("windows/system32/xtajit64.dll.fex.bak"))

        syncCacheServiceBinary(runtime: runtime)

        let logURL = createSessionLogFile(prefix: "runtime-sync")
        let summaryLine = "[Val-Wine] runtime-sync full-copy synced=\(syncedCount) created=\(createdCount) failed=\(failedCount)\n"
        try? Data(summaryLine.utf8).write(to: logURL)
        var syncEnv = buildWineEnvironment(runtime: runtime)
        syncEnv["WINEDEBUG"] = "-all"

        // Only reset hardware/baseline registry on full-archive reinstall (never on incremental hot-updates),
        // and preserve MachineGuid stability (wineboot -u writes deterministic per-Mac MachineGuid & Control\SystemInformation).
        if resetHardwareRegistry {
            let resetKeys: [String] = [
                "HKLM\\BCD00000000",
                "HKLM\\System\\CurrentControlSet\\Control\\SystemInformation",
                "HKLM\\System\\CurrentControlSet\\Services\\Disk\\Enum",
                "HKLM\\System\\CurrentControlSet\\Control\\IDConfigDB\\Hardware Profiles\\0001",
                "HKLM\\System\\CurrentControlSet\\Enum\\DISPLAY",
                "HKLM\\System\\CurrentControlSet\\Control\\Video"
            ]
            for regKey in resetKeys {
                _ = try? await runProcessAndWait(
                    executable: runtime.wineExecutable,
                    arguments: ["reg", "delete", regKey, "/f"],
                    environment: syncEnv,
                    logURL: logURL,
                    workingDirectory: paths.rootURL
                )
            }
            if let h = openAppendFileHandle(for: logURL) {
                h.write(Data("[Val-Wine] hardware/baseline registry reset completed (game, user data & MachineGuid preserved)\n".utf8))
                try? h.close()
            }
        }

        // Regenerate fresh hardware/BCD/SMBIOS/Disk keys with the newly updated wineboot.exe
        var bootEnv = syncEnv
        bootEnv.removeValue(forKey: "CROSS86_CONFIG")
        let baseOverrides = bootEnv["WINEDLLOVERRIDES"] ?? ""
        bootEnv["WINEDLLOVERRIDES"] = baseOverrides.isEmpty ? "mscoree,mshtml=" : "\(baseOverrides);mscoree,mshtml="
        try? await runProcessAndWait(
            executable: runtime.wineExecutable,
            arguments: ["wineboot", "-u"],
            environment: bootEnv,
            logURL: logURL,
            workingDirectory: paths.rootURL
        )

        // Re-apply baseline fonts, Mac driver, SecureBoot, audio & root certificate cleanly
        try? configureFontsAndOverrides(runtime: runtime, env: syncEnv, logURL: logURL)
        try await importRuntimeRootCertIfPresent(runtime: runtime, env: syncEnv, logURL: logURL)
        state.appliedLauncherUIScalePercent = nil
        saveState()

        _ = try? await runProcessAndWait(
            executable: runtime.wineserverExecutable,
            arguments: ["-w"],
            environment: bootEnv,
            logURL: logURL,
            workingDirectory: paths.rootURL
        )
        _ = try? await runProcessAndWait(
            executable: runtime.wineserverExecutable,
            arguments: ["-k"],
            environment: bootEnv,
            logURL: logURL,
            workingDirectory: paths.rootURL
        )
    }

    /// Import public CA certificate bundled inside the runtime (no private keys ever distributed)
    private func importRuntimeRootCertIfPresent(runtime: WineRuntimeInfo, env: [String: String], logURL: URL) async throws {
        let fm = FileManager.default
        let certDir = runtime.rootURL.appendingPathComponent("share/val-wine", isDirectory: true)
        let certTool = certDir.appendingPathComponent("yuxi_cert_tool.exe")
        let certDer = certDir.appendingPathComponent("yuxi-root-ca.der")
        guard fm.fileExists(atPath: certTool.path), fm.fileExists(atPath: certDer.path) else {
            return
        }

        let tempDir = paths.driveCURL.appendingPathComponent("windows/Temp", isDirectory: true)
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tmpTool = tempDir.appendingPathComponent("valwine_cert_tool.exe")
        let tmpDer = tempDir.appendingPathComponent("valwine_root_ca.der")
        try? fm.removeItem(at: tmpTool)
        try? fm.removeItem(at: tmpDer)
        try fm.copyItem(at: certTool, to: tmpTool)
        try fm.copyItem(at: certDer, to: tmpDer)
        defer {
            try? fm.removeItem(at: tmpTool)
            try? fm.removeItem(at: tmpDer)
        }

        try? await runProcessAndWait(
            executable: runtime.wineExecutable,
            arguments: ["C:\\windows\\Temp\\valwine_cert_tool.exe", "--install", "C:\\windows\\Temp\\valwine_root_ca.der"],
            environment: env,
            logURL: logURL,
            workingDirectory: paths.driveCURL
        )
    }

    func startGame() {
        errorMessage = nil
        statusBannerMessage = nil

        runtimeInfo = resolveActiveRuntime()
        guard let runtime = runtimeInfo else {
            errorMessage = "未找到 ARM64EC Wine 运行时（请放置于 App Bundle 的 Resources/runtime 或设置 VAL_WINE_RUNTIME）"
            return
        }

        var target: String
        if let saved = state.launcherPath, launcherExists(saved), !looksLikeInstallerExecutable(saved) {
            target = saved
        } else if let found = scanForInstalledLauncher() {
            state.isInstalled = true
            state.launcherPath = found.launchTarget
            state.launcherDisplayName = found.displayName
            saveState()
            target = found.launchTarget
            statusBannerMessage = "已自动纠正并绑定启动器：\(found.displayName)"
        } else {
            errorMessage = "未找到已安装的官方启动器（请勿绑定安装包 .exe），请重新引导安装或在「设置 -> 指定启动器 .exe」中选中 aclos-launcher.exe 或 无畏契约登录器.exe。"
            phase = .onboarding
            return
        }

        phase = .launching

        launchTask?.cancel()
        launchTask = Task {
            do {
                try ensureIndependentContainerLayout()
                try ensureGameDriveMapping()
                let logURL = createSessionLogFile(prefix: "Val-Wine")

                if !isPrefixHealthy() || !state.containerInitialized {
                    try await initializePrefixIfNeeded(runtime: runtime, logURL: logURL)
                } else if !areCoreFontsAndBaselineApplied() {
                    // Hot-patch existing healthy container with TrueType fonts, SecureBoot, Mac Driver & cache service
                    let patchEnv = buildWineEnvironment(runtime: runtime)
                    try configureFontsAndOverrides(runtime: runtime, env: patchEnv, logURL: logURL)
                    _ = try? await runProcessAndWait(
                        executable: runtime.wineserverExecutable,
                        arguments: ["-k"],
                        environment: patchEnv,
                        logURL: logURL,
                        workingDirectory: paths.rootURL
                    )
                } else {
                    syncCacheServiceBinary(runtime: runtime)
                }
                guard !Task.isCancelled, phase == .launching else { return }

                // Clear any stale lingering processes in this independent container (prevents ACLOS error 183 singleton bounce)
                await Task.detached { [prefixPath = paths.prefixURL.path] in
                    Self.killContainerProcessesSync(runtime: runtime, prefixPath: prefixPath)
                }.value
                guard !Task.isCancelled, phase == .launching else { return }

                // Ensure macOS TCC Microphone permission prompt is triggered under Val-Wine.app so game voice capture works
                await ensureMicrophonePermission()

                // Pre-launch hygiene strictly inside our independent prefix
                performPreLaunchHygiene()

                // Apply or restore graphics & translation backend DLLs cleanly without touching game data
                syncGraphicsBackendIntoPrefix()
                syncTranslationBackendIntoPrefix(runtime: runtime)

                let env = buildWineEnvironment(runtime: runtime)

                // Sync Wine LogPixels DPI if user adjusted launcher UI scale in Settings
                try? await applyLauncherDPIIfNeeded(runtime: runtime, env: env, logURL: logURL)
                guard !Task.isCancelled, phase == .launching else { return }

                if effectiveTranslationEngine == .cross86 {
                    // Sync cross86-config.json before launch
                    let prefixCross86 = paths.driveCURL.appendingPathComponent("windows/cross86-config.json")
                    try? FileManager.default.removeItem(at: prefixCross86)
                    try? FileManager.default.copyItem(at: paths.cross86ConfigURL, to: prefixCross86)

                    // Start cross86 shared code cache service if present in independent prefix
                    let cacheServiceExe = paths.driveCURL.appendingPathComponent("windows/system32/cross86-cache-service.exe")
                    if FileManager.default.fileExists(atPath: cacheServiceExe.path) {
                        let userName = NSUserName()
                        let cacheDir = paths.driveCURL.appendingPathComponent("users/\(userName)/AppData/Local/cross86/cache", isDirectory: true)
                        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                        let cacheProc = Process()
                        cacheProc.executableURL = runtime.wineExecutable
                        cacheProc.arguments = [
                            "C:\\windows\\system32\\cross86-cache-service.exe",
                            "--cache-dir",
                            "C:\\users\\\(userName)\\AppData\\Local\\cross86\\cache"
                        ]
                        cacheProc.environment = env
                        cacheProc.currentDirectoryURL = paths.driveCURL
                        if let h = openAppendFileHandle(for: logURL) {
                            cacheProc.standardOutput = h
                            cacheProc.standardError = h
                        }
                        try? cacheProc.run()
                        try? await Task.sleep(nanoseconds: 600_000_000)
                    }
                }
                guard !Task.isCancelled, phase == .launching else { return }

                // Launch the official launcher inside independent container from its own directory
                let proc = Process()
                proc.executableURL = runtime.wineExecutable
                proc.arguments = [target]
                proc.environment = env
                proc.currentDirectoryURL = hostDirectoryForTarget(target)
                if let logHandle = openAppendFileHandle(for: logURL) {
                    proc.standardOutput = logHandle
                    proc.standardError = logHandle
                }
                try proc.run()

                activeProcess = proc
                state.lastLaunchedAt = Date()
                saveState()
                startTimer()
                phase = .running

                // Monitor both initial process and wineserver -w so detached child login/game stays tracked
                monitorTask?.cancel()
                let wineserverExec = runtime.wineserverExecutable
                let sessionLogPath = logURL.path
                let backendTag = "\(effectiveTranslationEngine.rawValue)/\(effectiveGraphicsBackend.displayName)"
                monitorTask = Task { [weak self] in
                    await Task.detached {
                        proc.waitUntilExit()
                        let exitLine = "[Val-Wine] primary process exited status=\(proc.terminationStatus) reason=\(proc.terminationReason.rawValue) backend=\(backendTag)\n"
                        if let h = FileHandle(forWritingAtPath: sessionLogPath) {
                            h.seekToEndOfFile()
                            h.write(Data(exitLine.utf8))
                            try? h.close()
                        }

                        // Stage B: wait until all processes inside this independent WINEPREFIX exit
                        let wsWait = Process()
                        wsWait.executableURL = wineserverExec
                        wsWait.arguments = ["-w"]
                        wsWait.environment = env
                        wsWait.standardOutput = FileHandle.nullDevice
                        wsWait.standardError = FileHandle.nullDevice
                        try? wsWait.run()
                        wsWait.waitUntilExit()
                        let wsLine = "[Val-Wine] wineserver -w exited status=\(wsWait.terminationStatus)\n"
                        if let h = FileHandle(forWritingAtPath: sessionLogPath) {
                            h.seekToEndOfFile()
                            h.write(Data(wsLine.utf8))
                            try? h.close()
                        }
                    }.value

                    guard !Task.isCancelled, let self else { return }
                    if self.phase == .running || self.phase == .launching {
                        self.stopTimer()
                        self.activeProcess = nil
                        self.phase = .ready
                        self.statusBannerMessage = "游戏进程已全部退出，容器已安全回到就绪态"
                    }
                }
            } catch {
                stopTimer()
                phase = .ready
                errorMessage = "启动失败：\(error.localizedDescription)"
            }
        }
    }

    func stopGame() {
        guard phase == .running || phase == .launching else { return }
        phase = .stopping
        launchTask?.cancel()
        launchTask = nil
        monitorTask?.cancel()
        monitorTask = nil

        let runtime = runtimeInfo ?? resolveActiveRuntime()
        let prefixPath = paths.prefixURL.path
        let procToStop = activeProcess
        activeProcess = nil

        Task { [weak self] in
            await Task.detached {
                procToStop?.terminate()
                Self.killContainerProcessesSync(runtime: runtime, prefixPath: prefixPath)
            }.value

            guard let self else { return }
            self.stopTimer()
            if self.phase == .stopping {
                self.phase = .ready
                self.statusBannerMessage = "已安全关闭游戏并清理独立容器进程"
            }
        }
    }

    /// Force cleanup triggered from macOS menu bar or app termination
    func forceCleanContainerProcesses() {
        launchTask?.cancel()
        launchTask = nil
        monitorTask?.cancel()
        monitorTask = nil
        activeProcess?.terminate()
        activeProcess = nil
        stopTimer()

        let runtime = runtimeInfo ?? resolveActiveRuntime()
        let prefixPath = paths.prefixURL.path

        Task { [weak self] in
            await Task.detached {
                Self.killContainerProcessesSync(runtime: runtime, prefixPath: prefixPath)
            }.value
            guard let self else { return }
            if self.state.isInstalled {
                self.phase = .ready
            }
            self.statusBannerMessage = "已完成独立容器残留进程强制清理"
        }
    }

    /// Synchronous cleanup for applicationWillTerminate
    nonisolated func cleanupOnAppExitSync() {
        let exitPaths = ContainerPaths(isDemoSession: exitIsDemo)
        guard exitPaths.isStorageAccessible else { return }
        let loaded = Self.loadStateSync(from: exitPaths.stateURL)
        let runtime = RuntimeResolver.resolve(
            paths: exitPaths,
            customPath: loaded.customRuntimePath,
            devRuntimePath: loaded.devRuntimePath,
            preferDevRuntime: loaded.developerMode,
            translationEngine: loaded.translationEngine,
            fexRuntimePath: loaded.fexRuntimePath
        )
        Self.killContainerProcessesSync(runtime: runtime, prefixPath: exitPaths.prefixURL.path)
    }

    nonisolated private static func loadStateSync(from url: URL) -> ContainerState {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ContainerState.self, from: data) else {
            return ContainerState()
        }
        return decoded
    }

    nonisolated private static func killContainerProcessesSync(runtime: WineRuntimeInfo?, prefixPath: String) {
        // 1. Graceful + forceful wineserver -k scoped strictly to this WINEPREFIX
        if let runtime {
            let killProc = Process()
            killProc.executableURL = runtime.wineserverExecutable
            killProc.arguments = ["-k"]
            var env = ProcessInfo.processInfo.environment
            env["WINEPREFIX"] = prefixPath
            killProc.environment = env
            killProc.standardOutput = FileHandle.nullDevice
            killProc.standardError = FileHandle.nullDevice
            try? killProc.run()
            killProc.waitUntilExit()
        }

        // 2. Scoped cleanup of lingering Wine/Val-Wine child processes referencing our independent prefix
        let awkEscapedPrefix = prefixPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "'\\''")
        let cmd = """
        PIDS=$(ps -axo pid=,command= | awk -v pat='\(awkEscapedPrefix)' '
            index($0, pat) > 0 && ($0 ~ /wine|wineserver|winedevice|cross86|ACLOS|VALORANT|AclosGameProxy|TASLogin|SGuard|AntiCheatExpert/) { print $1 }
        ' | grep -vwE "^($$|$PPID|\(ProcessInfo.processInfo.processIdentifier))$" || true)
        if [ -n "$PIDS" ]; then
            kill -TERM $PIDS 2>/dev/null || true
            sleep 0.4
            kill -9 $PIDS 2>/dev/null || true
        fi
        """
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/bash")
        sh.arguments = ["-c", cmd]
        sh.standardOutput = FileHandle.nullDevice
        sh.standardError = FileHandle.nullDevice
        try? sh.run()
        sh.waitUntilExit()
    }

    /// Prompt macOS Microphone permission once when status is notDetermined so child Wine audio capture inherits TCC grant
    private func ensureMicrophonePermission() async {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            _ = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
        refreshMacOSPermissionStates()
    }

    func refreshMacOSPermissionStates() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphonePermissionState = .granted
        case .denied, .restricted:
            microphonePermissionState = .denied
        case .notDetermined:
            microphonePermissionState = .notDetermined
        @unknown default:
            microphonePermissionState = .unknown
        }

        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted:
            inputMonitoringPermissionState = .granted
        case kIOHIDAccessTypeDenied:
            inputMonitoringPermissionState = .denied
        default:
            inputMonitoringPermissionState = .unknown
        }

        let wmDefaults = UserDefaults(suiteName: "com.apple.WindowManager")
        isStageManagerEnabled = wmDefaults?.bool(forKey: "GloballyEnabled") ?? false
    }

    private func runTCCReset(service: String) {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.valwine.launcher"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        proc.arguments = ["reset", service, bundleID]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }

    func reauthorizeMicrophonePermission() async {
        permissionStatusMessage = "正在重置旧麦克风授权记录并重新申请权限..."
        await Task.detached { [self] in
            await MainActor.run {
                self.runTCCReset(service: "Microphone")
            }
        }.value

        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                continuation.resume(returning: ok)
            }
        }
        refreshMacOSPermissionStates()
        if granted {
            permissionStatusMessage = "麦克风权限已重新授权成功（下次启动游戏即可正常语音）"
        } else {
            permissionStatusMessage = "未弹出或未允许授权，已为您跳转系统设置，请手动开启 Val-Wine 麦克风开关"
            openSystemMicrophonePrivacySettings()
        }
    }

    func reauthorizeInputMonitoringPermission() {
        runTCCReset(service: "ListenEvent")
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        refreshMacOSPermissionStates()
        if granted {
            permissionStatusMessage = "输入监控权限已授权成功"
        } else {
            permissionStatusMessage = "已重置并触发输入监控权限申请，请在打开的系统设置中勾选 Val-Wine 后重启启动器"
            openSystemInputMonitoringPrivacySettings()
        }
    }

    func reauthorizeAllPermissions() async {
        await reauthorizeMicrophonePermission()
        reauthorizeInputMonitoringPermission()
    }

    func openSystemMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func openSystemInputMonitoringPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Tutorial Demo Mode Controls (Isolated Val-Wine-Demo Sandbox)

    func setDemoModeNextLaunch(_ enabled: Bool) {
        DemoModePreferences.isNextLaunchDemoArmed = enabled
        demoModeNextLaunchArmed = enabled
        statusBannerMessage = enabled
            ? "已开启演示模式：下次启动将从 0 开始完整安装流程（原容器与游戏绝不受影响）"
            : "已关闭下次启动演示模式"
    }

    func restartIntoFreshDemoMode() {
        guard !phase.isRunningOrTransitioning else {
            errorMessage = "请先关闭正在运行的游戏，再重启进入演示模式。"
            return
        }
        DemoModePreferences.isNextLaunchDemoArmed = true
        demoModeNextLaunchArmed = true
        relaunchSelfApp()
    }

    func exitDemoModeAndRestoreNormalContainer() {
        guard !phase.isRunningOrTransitioning else {
            errorMessage = "请先关闭正在运行的游戏，再退出演示模式。"
            return
        }
        DemoModePreferences.isNextLaunchDemoArmed = false
        demoModeNextLaunchArmed = false
        relaunchSelfApp()
    }

    func clearDemoCacheDirectory() {
        guard !isRunningInDemoSession else {
            restartIntoFreshDemoMode()
            return
        }
        let demoRoot = ContainerPaths.demoRootURL()
        try? FileManager.default.removeItem(at: demoRoot)
        objectWillChange.send()
        statusBannerMessage = "已清理演示模式临时目录（Val-Wine-Demo）"
    }

    private func prepareCleanHandOffBeforeExit() {
        showUpdateSheet = false
        showSettingsSheet = false
        showCommunitySheet = false
        showHardwareSheet = false
        launchTask?.cancel()
        monitorTask?.cancel()
        installTask?.cancel()
        updateTask?.cancel()
        saveState()
        UserDefaults.standard.synchronize()
        for window in NSApp.windows {
            window.orderOut(nil)
        }
    }

    private func exitImmediatelyForRelaunch() -> Never {
        Darwin.exit(0)
    }

    private func relaunchSelfApp() {
        prepareCleanHandOffBeforeExit()

        let bundlePath = Bundle.main.bundleURL.standardizedFileURL.path
        let escaped = "'" + bundlePath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let pid = ProcessInfo.processInfo.processIdentifier
        let helperScript = FileManager.default.temporaryDirectory
            .appendingPathComponent("valwine-relaunch-\(UUID().uuidString).sh")
        let script = """
        #!/bin/bash
        OLD_PID=\(pid)
        TARGET=\(escaped)

        for _ in $(seq 1 30); do
            if ! kill -0 "$OLD_PID" 2>/dev/null; then break; fi
            sleep 0.1
        done
        if kill -0 "$OLD_PID" 2>/dev/null; then
            kill -TERM "$OLD_PID" 2>/dev/null || true
            sleep 0.5
        fi
        if kill -0 "$OLD_PID" 2>/dev/null; then
            kill -9 "$OLD_PID" 2>/dev/null || true
            sleep 0.3
        fi

        sleep 0.2
        /usr/bin/open "$TARGET"
        rm -f "$0"
        """
        do {
            try script.write(to: helperScript, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperScript.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/bash")
            proc.arguments = [helperScript.path]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
        } catch {
            errorMessage = "重启启动器失败：\(error.localizedDescription)"
            return
        }
        exitImmediatelyForRelaunch()
    }

    /// Clean stale Electron singleton locks inside the independent prefix only (prevents ACLOS error 183 bounce)
    private func performPreLaunchHygiene() {
        let fm = FileManager.default
        let usersDir = paths.driveCURL.appendingPathComponent("users")
        if let users = try? fm.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: nil) {
            for user in users {
                let aclosDir = user.appendingPathComponent("AppData/Roaming/ACLOS")
                if let entries = try? fm.contentsOfDirectory(at: aclosDir, includingPropertiesForKeys: nil) {
                    for item in entries where item.lastPathComponent.hasPrefix("Singleton") {
                        try? fm.removeItem(at: item)
                    }
                }
            }
        }
    }

    // MARK: - Menu Actions

    func toggleForce43Stretch() {
        state.force43Stretch.toggle()
        saveState()
        statusBannerMessage = state.force43Stretch ? "已开启 4:3 拉伸模式（下次启动生效）" : "已关闭 4:3 拉伸模式（下次启动生效）"
    }

    func toggleMetalHUD() {
        state.metalHUDEnabled.toggle()
        saveState()
        statusBannerMessage = state.metalHUDEnabled ? "已开启 Metal HUD 监控（下次启动生效）" : "已关闭 Metal HUD 监控（下次启动生效）"
    }

    func toggleDeveloperMode() {
        guard !phase.isRunningOrTransitioning else {
            statusBannerMessage = "请先关闭正在运行的游戏，再切换开发者模式与运行库。"
            return
        }
        state.developerMode.toggle()
        runtimeInfo = resolveActiveRuntime()
        saveState()
        syncGraphicsBackendIntoPrefix()
        if let active = runtimeInfo {
            syncTranslationBackendIntoPrefix(runtime: active)
            let backend = effectiveGraphicsBackend
            let paths = self.paths
            Task.detached(priority: .userInitiated) {
                _ = PESignatureVerifier.verifyAndHeal(runtime: active, paths: paths, graphicsBackend: backend)
            }
        }
        if state.developerMode {
            let backendTag = effectiveGraphicsBackend.displayName
            if isUsingDevRuntime, let devName = runtimeInfo?.rootURL.lastPathComponent {
                statusBannerMessage = "已切至开发版运行库（\(devName) · \(backendTag)，共享游戏数据）并开启诊断日志"
            } else {
                statusBannerMessage = "已开启开发者模式（\(backendTag)）：下次启动开启诊断日志"
            }
        } else {
            statusBannerMessage = "已切回用户版云端运行库（\(effectiveGraphicsBackend.displayName)，共享游戏数据）：下次启动静默运行"
        }
    }

    func setTranslationEngine(_ engine: TranslationEngine) {
        guard !phase.isRunningOrTransitioning else {
            statusBannerMessage = "请先关闭正在运行的游戏，再切换翻译层引擎。"
            return
        }
        if engine == .fex && !isFexAvailable {
            _ = RuntimeResolver.materializeManagedFexRuntimeIfNeeded(paths: paths)
        }
        if engine == .fex && !isFexAvailable {
            statusBannerMessage = "未检测到 FEX 运行库目录，请更新运行时至最新版本或点击「选择目录」指定 FEX 运行库。"
            return
        }
        state.translationEngine = engine
        runtimeInfo = resolveActiveRuntime()
        saveState()
        syncGraphicsBackendIntoPrefix()
        if let active = runtimeInfo {
            syncTranslationBackendIntoPrefix(runtime: active)
            let backend = effectiveGraphicsBackend
            let paths = self.paths
            Task.detached(priority: .userInitiated) {
                _ = PESignatureVerifier.verifyAndHeal(runtime: active, paths: paths, graphicsBackend: backend)
            }
        }
        if engine == .fex {
            let dirName = runtimeInfo?.rootURL.lastPathComponent ?? "runtime-val-wine-fex"
            statusBannerMessage = "已切换翻译层至 FEX（\(dirName) · \(effectiveGraphicsBackend.displayName)），共享游戏数据，下次启动生效"
        } else {
            statusBannerMessage = "已切换翻译层回 Cross86（\(effectiveGraphicsBackend.displayName)），并同步缓存服务，下次启动生效"
        }
    }

    func chooseFexRuntimeDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择 FEX 运行库目录（包含 bin/wine 与 FEX 转译库）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        guard RuntimeResolver.isValidFexRuntimeDirectory(dir) else {
            statusBannerMessage = "所选目录不是有效的 FEX 运行库（缺少 bin/wine、xtajit64.dll 或混有 Cross86 文件）。"
            return
        }
        state.fexRuntimePath = dir.path
        runtimeInfo = resolveActiveRuntime()
        saveState()
        syncGraphicsBackendIntoPrefix()
        if let active = runtimeInfo {
            syncTranslationBackendIntoPrefix(runtime: active)
        }
        objectWillChange.send()
        statusBannerMessage = "已设置 FEX 运行库：\(dir.lastPathComponent)"
    }

    func clearFexRuntimeDirectory() {
        state.fexRuntimePath = nil
        if state.translationEngine == .fex && !isFexAvailable {
            state.translationEngine = .cross86
        }
        runtimeInfo = resolveActiveRuntime()
        saveState()
        syncGraphicsBackendIntoPrefix()
        if let active = runtimeInfo {
            syncTranslationBackendIntoPrefix(runtime: active)
        }
        objectWillChange.send()
        statusBannerMessage = "已清除自定义 FEX 运行库路径"
    }

    /// Atomically ensure prefix system32/xtajit64.dll, xtajit.dll, and cross86-cache-service.exe
    /// match the active translation engine (Cross86 or FEX) without ever mixing their binaries.
    private func syncTranslationBackendIntoPrefix(runtime: WineRuntimeInfo) {
        let fm = FileManager.default
        let system32 = paths.driveCURL.appendingPathComponent("windows/system32", isDirectory: true)
        guard fm.fileExists(atPath: system32.path) else { return }

        let srcDir = runtime.libURL.appendingPathComponent("wine/aarch64-windows", isDirectory: true)
        let filesToSync: [String] = (effectiveTranslationEngine == .fex)
            ? ["xtajit64.dll", "xtajit.dll"]
            : ["xtajit64.dll", "xtajit.dll", "cross86-cache-service.exe"]

        for name in filesToSync {
            let src = srcDir.appendingPathComponent(name)
            let dst = system32.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            if !fm.fileExists(atPath: dst.path) || !fm.contentsEqual(atPath: dst.path, andPath: src.path) {
                let tmpURL = system32.appendingPathComponent(".\(name).valwine-tmp-\(UUID().uuidString)")
                try? fm.removeItem(at: tmpURL)
                do {
                    try fm.copyItem(at: src, to: tmpURL)
                    if fm.fileExists(atPath: dst.path) {
                        _ = try fm.replaceItemAt(dst, withItemAt: tmpURL, backupItemName: nil, options: [])
                    } else {
                        try fm.moveItem(at: tmpURL, to: dst)
                    }
                } catch {
                    try? fm.removeItem(at: tmpURL)
                }
            }
        }

        if effectiveTranslationEngine == .fex {
            try? fm.removeItem(at: system32.appendingPathComponent("cross86-cache-service.exe"))
        }
    }

    // MARK: - Graphics Backend Switching (DXMT / Molten3D)

    private static let molten3DSystem32Files: [String] = [
        "d3d9.dll", "d3d11.dll", "d3d12.dll", "d3d12.dll.so", "dxgi.dll", "dxil.dll",
        "libc++.dll", "libLLVM-21.dll", "libunwind.dll", "libwinpthread-1.dll", "nvapi64.dll"
    ]

    private static let molten3DSyswow64Files: [String] = [
        "d3d9.dll", "d3d11.dll", "dxgi.dll", "libc++.dll", "libunwind.dll", "libwinpthread-1.dll"
    ]

    private static func molten3DWine64Dir(in dir: URL) -> URL {
        let fm = FileManager.default
        let wineDir = dir.appendingPathComponent("wine", isDirectory: true)
        if fm.fileExists(atPath: wineDir.appendingPathComponent("d3d11.dll").path) {
            return wineDir
        }
        return dir.appendingPathComponent("win64", isDirectory: true)
    }

    private static func molten3DWine32Dir(in dir: URL) -> URL {
        let fm = FileManager.default
        let wowDir = dir.appendingPathComponent("wine-wow64", isDirectory: true)
        if fm.fileExists(atPath: wowDir.path) {
            return wowDir
        }
        return dir.appendingPathComponent("win32", isDirectory: true)
    }

    private static func molten3DBackendDir(in dir: URL) -> URL {
        let fm = FileManager.default
        let backendDir = dir.appendingPathComponent("backend", isDirectory: true)
        if fm.fileExists(atPath: backendDir.appendingPathComponent("ProjectA-metal.so").path)
            || fm.fileExists(atPath: backendDir.appendingPathComponent("Molten3D-metal.so").path) {
            return backendDir
        }
        return dir.appendingPathComponent("native", isDirectory: true)
    }

    private static func molten3DVulkanLibPath(in dir: URL) -> String? {
        let fm = FileManager.default
        let candidates = [
            "backend/libProjectAVulkan.dylib",
            "native/libProjectAVulkan.dylib",
            "vulkan/libMolten3DVulkan.dylib"
        ]
        for rel in candidates {
            let p = dir.appendingPathComponent(rel).path
            if fm.fileExists(atPath: p) { return p }
        }
        return nil
    }

    private static func molten3DVulkanICDPath(in dir: URL) -> String? {
        let fm = FileManager.default
        let candidates = [
            "backend/ProjectA_icd.json",
            "native/ProjectA_icd.json",
            "vulkan/Molten3D_icd.json"
        ]
        for rel in candidates {
            let p = dir.appendingPathComponent(rel).path
            if fm.fileExists(atPath: p) { return p }
        }
        return nil
    }

    var resolvedMolten3DURL: URL? {
        let activeRuntime = runtimeInfo ?? resolveActiveRuntime()
        let candidates: [URL] = [
            state.customMolten3DPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) },
            activeRuntime?.molten3DDllPath,
            paths.molten3DBackendURL
        ].compactMap { $0 }

        for dir in candidates {
            if Self.isValidMolten3DDirectory(dir) {
                return dir
            }
        }
        return nil
    }

    var isHostMetal4Supported: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    }

    var isOfficialDXMTAvailable: Bool {
        guard let active = runtimeInfo ?? resolveActiveRuntime() else { return false }
        return FileManager.default.fileExists(
            atPath: active.officialDxmtDllPath.appendingPathComponent("aarch64-windows/d3d11.dll").path
        )
    }

    var isMolten3DAvailable: Bool {
        isHostMetal4Supported && resolvedMolten3DURL != nil
    }

    var effectiveGraphicsBackend: GraphicsBackend {
        switch state.graphicsBackend {
        case .molten3d:
            return isMolten3DAvailable ? .molten3d : .maltDxmt
        case .dxmt:
            return isOfficialDXMTAvailable ? .dxmt : .maltDxmt
        case .maltDxmt:
            return .maltDxmt
        }
    }

    // MARK: - Host Audio Device Selection & Cache Cleanup

    func refreshHostAudioDevices() {
        hostAudioDevices = AudioDeviceManager.listHostAudioDevices()
    }

    func effectiveAllowedAudioUIDs(using devices: [HostAudioDevice]? = nil) -> [String] {
        let list = devices ?? (hostAudioDevices.isEmpty ? AudioDeviceManager.listHostAudioDevices() : hostAudioDevices)
        if let explicit = state.allowedAudioDeviceUIDs {
            return explicit
        }
        return AudioDeviceManager.defaultPhysicalUIDs(from: list)
    }

    func isAudioDeviceAllowed(_ uid: String) -> Bool {
        effectiveAllowedAudioUIDs().contains(uid)
    }

    func toggleAudioDevice(_ uid: String) {
        if hostAudioDevices.isEmpty {
            refreshHostAudioDevices()
        }
        var current = effectiveAllowedAudioUIDs()
        if let idx = current.firstIndex(of: uid) {
            current.remove(at: idx)
        } else {
            current.append(uid)
        }
        state.allowedAudioDeviceUIDs = current
        saveState()
        let (_, sysRemoved) = AudioDeviceManager.cleanDisallowedAudioAndLegacyRegistry(
            prefixURL: paths.prefixURL,
            allowedUIDs: Set(current),
            allDevices: hostAudioDevices
        )
        audioStatusMessage = sysRemoved > 0
            ? "已更新挂载声卡列表，并同步清理 \(sysRemoved) 条未勾选设备缓存（下次启动生效）"
            : "已更新挂载声卡列表（下次启动生效）"
    }

    func selectPhysicalAudioDevicesOnly() {
        refreshHostAudioDevices()
        let physical = AudioDeviceManager.defaultPhysicalUIDs(from: hostAudioDevices)
        state.allowedAudioDeviceUIDs = physical
        saveState()
        let (uRemoved, sRemoved) = AudioDeviceManager.cleanDisallowedAudioAndLegacyRegistry(
            prefixURL: paths.prefixURL,
            allowedUIDs: Set(physical),
            allDevices: hostAudioDevices
        )
        audioStatusMessage = "已重置为仅挂载 \(physical.count) 个物理音频设备，清理了 \(uRemoved + sRemoved) 条虚拟/残留缓存"
    }

    func cleanUnselectedAudioCache() {
        refreshHostAudioDevices()
        let allowed = Set(effectiveAllowedAudioUIDs())
        let (uRemoved, sRemoved) = AudioDeviceManager.cleanDisallowedAudioAndLegacyRegistry(
            prefixURL: paths.prefixURL,
            allowedUIDs: allowed,
            allDevices: hostAudioDevices
        )
        if uRemoved + sRemoved > 0 {
            audioStatusMessage = "已清理 \(uRemoved + sRemoved) 条未勾选音频与旧缓存条目"
        } else {
            audioStatusMessage = "容器音频缓存已干净，无需额外清理"
        }
    }

    var molten3DVersionSummary: String? {
        guard let dir = resolvedMolten3DURL else { return nil }
        let manifestURL = dir.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = obj["name"] as? String, !name.isEmpty {
            return name
        }
        let backendDir = Self.molten3DBackendDir(in: dir)
        if FileManager.default.fileExists(atPath: backendDir.appendingPathComponent("ProjectA-metal.so").path) {
            return "ProjectA (Molten3D)"
        }
        return dir.lastPathComponent
    }

    private static func isValidMolten3DDirectory(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let wine64 = molten3DWine64Dir(in: dir)
        let backend = molten3DBackendDir(in: dir)
        let hasFrontend = fm.fileExists(atPath: wine64.appendingPathComponent("d3d11.dll").path)
            && fm.fileExists(atPath: wine64.appendingPathComponent("dxgi.dll").path)
        let hasBridge = fm.fileExists(atPath: wine64.appendingPathComponent("d3d12.dll.so").path)
            || fm.fileExists(atPath: backend.appendingPathComponent("d3d12.dll.so").path)
        let hasMetalBackend = fm.fileExists(atPath: backend.appendingPathComponent("ProjectA-metal.so").path)
            || fm.fileExists(atPath: backend.appendingPathComponent("Molten3D-metal.so").path)
        return hasFrontend && hasBridge && hasMetalBackend
    }

    func toggleMaltDxmtDirectPresent() {
        state.maltDxmtDirectPresent.toggle()
        saveState()
        let presentMode = state.maltDxmtDirectPresent ? "legacy" : "competitive"
        let dxmtConf = """
        # Val-Wine Independent Malt-DXMT R3 Configuration
        d3d11.maxFeatureLevel = 11_1
        dxmt.presentMode = \(presentMode)
        dxmt.maximumDrawableCount = 3
        dxgi.syncInterval = 0
        d3d11.preferredMaxFrameRate = 0
        dxmt.mailboxLateSelect = True
        dxmt.mailboxConvertRGBA = True
        dxgi.framebufferOnly = False
        """
        try? dxmtConf.write(to: paths.dxmtConfigURL, atomically: true, encoding: .utf8)
        statusBannerMessage = state.maltDxmtDirectPresent
            ? "Malt-DXMT 已设为「优先屏幕直出 (Direct)」，降低桌面合成延迟（下次启动生效）"
            : "Malt-DXMT 已切至「R3 竞技 Mailbox 模式」，强化无锁高帧输出（下次启动生效）"
    }

    func setGraphicsBackend(_ backend: GraphicsBackend) {
        guard !phase.isRunningOrTransitioning else {
            statusBannerMessage = "请先关闭正在运行的游戏，再切换渲染后端。"
            return
        }
        if backend == .molten3d && !isHostMetal4Supported {
            statusBannerMessage = "Molten3D 渲染后端需要 macOS 26 及以上系统（Metal 4），当前系统请使用默认 DXMT。"
            return
        }
        if backend == .molten3d && !isMolten3DAvailable {
            statusBannerMessage = "当前运行时未内置 Molten3D 后端，请先升级运行时或点击「自定义导入」。"
            return
        }
        if backend == .dxmt && !isOfficialDXMTAvailable {
            statusBannerMessage = "当前运行时未内置原版 DXMT v0.81，请切换开发版运行库或更新运行时。"
            return
        }
        state.graphicsBackend = backend
        saveState()
        syncGraphicsBackendIntoPrefix()
        switch backend {
        case .molten3d:
            statusBannerMessage = "已切换渲染后端至 Molten3D（\(molten3DVersionSummary ?? "内置后端")），下次启动生效"
        case .dxmt:
            statusBannerMessage = "已切换渲染后端至原版 DXMT（v0.81）并同步系统 DLL，下次启动生效"
        case .maltDxmt:
            statusBannerMessage = "已切换渲染后端至 Malt-DXMT（竞技低帧优化版）并同步系统 DLL，下次启动生效"
        }
    }

    func chooseOrImportMolten3DBackend() {
        guard !phase.isRunningOrTransitioning else {
            statusBannerMessage = "请先关闭正在运行的游戏，再导入渲染后端。"
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择 Molten3D 后端目录、.zip 或 .tzst 压缩包"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let selected = panel.url else { return }

        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDir)

        if isDir.boolValue {
            if Self.isValidMolten3DDirectory(selected) {
                state.customMolten3DPath = selected.path
                saveState()
                objectWillChange.send()
                statusBannerMessage = "已关联 Molten3D 目录：\(selected.lastPathComponent)"
            } else {
                statusBannerMessage = "所选目录不是有效的 Molten3D 后端（缺少 d3d11.dll 或 ProjectA-metal.so / Molten3D-metal.so）"
            }
            return
        }

        let lower = selected.lastPathComponent.lowercased()
        let isZip = lower.hasSuffix(".zip")
        let isTzst = lower.hasSuffix(".tzst") || lower.hasSuffix(".tar.zst")
        guard isZip || isTzst else {
            statusBannerMessage = "请选择 Molten3D 目录、.zip 或 .tzst / .tar.zst 压缩包。"
            return
        }

        let fm = FileManager.default
        let staging = paths.cacheURL.appendingPathComponent("molten3d-import-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let proc = Process()
            if isZip {
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                proc.arguments = ["-q", selected.path, "-d", staging.path]
            } else {
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                proc.arguments = ["--zstd", "-xf", selected.path, "-C", staging.path]
            }
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                try? fm.removeItem(at: staging)
                statusBannerMessage = "解压 Molten3D 压缩包失败（退出码 \(proc.terminationStatus)）。"
                return
            }

            let sourceRoot: URL
            if Self.isValidMolten3DDirectory(staging) {
                sourceRoot = staging
            } else if let nested = (try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil))?.first(where: { Self.isValidMolten3DDirectory($0) }) {
                sourceRoot = nested
            } else {
                try? fm.removeItem(at: staging)
                statusBannerMessage = "压缩包内未找到有效的 Molten3D 后端结构。"
                return
            }

            // Supplement missing LLVM/C++ runtime libraries from built-in Molten3D if importing a bare Rendering-Layers archive
            if let builtInM3D = (runtimeInfo ?? resolveActiveRuntime())?.molten3DDllPath,
               fm.fileExists(atPath: builtInM3D.path) {
                let targetWin64 = Self.molten3DWine64Dir(in: sourceRoot)
                let targetWin32 = Self.molten3DWine32Dir(in: sourceRoot)
                let targetBackend = Self.molten3DBackendDir(in: sourceRoot)
                for f in ["libc++.dll", "libLLVM-21.dll", "libunwind.dll", "libwinpthread-1.dll"] {
                    let src = builtInM3D.appendingPathComponent("wine/\(f)")
                    let dst = targetWin64.appendingPathComponent(f)
                    if fm.fileExists(atPath: src.path) && !fm.fileExists(atPath: dst.path) {
                        try? fm.copyItem(at: src, to: dst)
                    }
                }
                for f in ["libc++.dll", "libunwind.dll", "libwinpthread-1.dll"] {
                    let src = builtInM3D.appendingPathComponent("wine-wow64/\(f)")
                    let dst = targetWin32.appendingPathComponent(f)
                    if fm.fileExists(atPath: src.path) && !fm.fileExists(atPath: dst.path) {
                        try? fm.copyItem(at: src, to: dst)
                    }
                }
                let srcLLVM = builtInM3D.appendingPathComponent("backend/libLLVM.dylib")
                let dstLLVM = targetBackend.appendingPathComponent("libLLVM.dylib")
                if fm.fileExists(atPath: srcLLVM.path) && !fm.fileExists(atPath: dstLLVM.path) {
                    try? fm.copyItem(at: srcLLVM, to: dstLLVM)
                }
            }

            try fm.createDirectory(at: paths.backendsURL, withIntermediateDirectories: true)
            if fm.fileExists(atPath: paths.molten3DBackendURL.path) {
                try fm.removeItem(at: paths.molten3DBackendURL)
            }
            try fm.moveItem(at: sourceRoot, to: paths.molten3DBackendURL)
            try? fm.removeItem(at: staging)

            state.customMolten3DPath = paths.molten3DBackendURL.path
            saveState()
            objectWillChange.send()
            statusBannerMessage = "已导入 Molten3D 后端（\(molten3DVersionSummary ?? "molten3d")），可在下方切换启用"
        } catch {
            try? fm.removeItem(at: staging)
            statusBannerMessage = "导入 Molten3D 失败：\(error.localizedDescription)"
        }
    }

    func clearCustomMolten3DPath() {
        state.customMolten3DPath = nil
        if !isMolten3DAvailable && state.graphicsBackend == .molten3d {
            state.graphicsBackend = .maltDxmt
        }
        saveState()
        syncGraphicsBackendIntoPrefix()
        objectWillChange.send()
        statusBannerMessage = "已恢复默认 Molten3D 后端路径"
    }

    /// Safely link Molten3D DLLs into system32/syswow64 with full backup, or cleanly restore DXMT originals.
    private func syncGraphicsBackendIntoPrefix() {
        let fm = FileManager.default
        let system32 = paths.driveCURL.appendingPathComponent("windows/system32", isDirectory: true)
        let syswow64 = paths.driveCURL.appendingPathComponent("windows/syswow64", isDirectory: true)
        guard fm.fileExists(atPath: system32.path) else { return }

        let backupRoot = paths.prefixURL.appendingPathComponent(".val-wine-gfx-backup", isDirectory: true)
        let backupSys32 = backupRoot.appendingPathComponent("system32", isDirectory: true)
        let backupWow64 = backupRoot.appendingPathComponent("syswow64", isDirectory: true)

        func isSymlink(_ url: URL) -> Bool {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let type = attrs[.type] as? FileAttributeType else { return false }
            return type == .typeSymbolicLink
        }

        func restoreDir(targetDir: URL, backupDir: URL, files: [String]) {
            for name in files {
                let dst = targetDir.appendingPathComponent(name)
                let bak = backupDir.appendingPathComponent(name)
                if isSymlink(dst) {
                    try? fm.removeItem(at: dst)
                }
                if fm.fileExists(atPath: bak.path) && !fm.fileExists(atPath: dst.path) {
                    try? fm.copyItem(at: bak, to: dst)
                }
            }
        }

        func linkDir(srcDir: URL, targetDir: URL, backupDir: URL, files: [String]) {
            guard fm.fileExists(atPath: targetDir.path) else { return }
            try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            for name in files {
                let src = srcDir.appendingPathComponent(name)
                guard fm.fileExists(atPath: src.path) else { continue }
                let dst = targetDir.appendingPathComponent(name)
                let bak = backupDir.appendingPathComponent(name)

                if isSymlink(dst) {
                    try? fm.removeItem(at: dst)
                } else if fm.fileExists(atPath: dst.path) {
                    if !fm.fileExists(atPath: bak.path) {
                        try? fm.copyItem(at: dst, to: bak)
                    }
                    try? fm.removeItem(at: dst)
                }
                try? fm.createSymbolicLink(atPath: dst.path, withDestinationPath: src.path)
            }
        }

        if effectiveGraphicsBackend == .molten3d, let m3dURL = resolvedMolten3DURL {
            linkDir(
                srcDir: Self.molten3DWine64Dir(in: m3dURL),
                targetDir: system32,
                backupDir: backupSys32,
                files: Self.molten3DSystem32Files
            )
            linkDir(
                srcDir: Self.molten3DWine32Dir(in: m3dURL),
                targetDir: syswow64,
                backupDir: backupWow64,
                files: Self.molten3DSyswow64Files
            )
        } else {
            restoreDir(targetDir: system32, backupDir: backupSys32, files: Self.molten3DSystem32Files)
            restoreDir(targetDir: syswow64, backupDir: backupWow64, files: Self.molten3DSyswow64Files)
            // Keep prefix DXMT / Malt-DXMT & winemetal DLLs aligned with the currently active backend & runtime
            if let active = runtimeInfo ?? resolveActiveRuntime() {
                let activeDxmtDir = active.activeDxmtDirectory(for: effectiveGraphicsBackend)
                let dxmtSyncPairs: [(URL, URL)] = [
                    (activeDxmtDir.appendingPathComponent("aarch64-windows", isDirectory: true), system32),
                    (activeDxmtDir.appendingPathComponent("i386-windows", isDirectory: true), syswow64)
                ]
                for (srcDir, dstDir) in dxmtSyncPairs {
                    guard fm.fileExists(atPath: dstDir.path),
                          let items = try? fm.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
                    for srcFile in items where srcFile.pathExtension.lowercased() == "dll" {
                        let dst = dstDir.appendingPathComponent(srcFile.lastPathComponent)
                        if isSymlink(dst) || !fm.contentsEqual(atPath: dst.path, andPath: srcFile.path) {
                            let tmpURL = dstDir.appendingPathComponent(".\(srcFile.lastPathComponent).valwine-tmp-\(UUID().uuidString)")
                            try? fm.removeItem(at: tmpURL)
                            do {
                                try fm.copyItem(at: srcFile, to: tmpURL)
                                if fm.fileExists(atPath: dst.path) || isSymlink(dst) {
                                    _ = try fm.replaceItemAt(dst, withItemAt: tmpURL, backupItemName: nil, options: [])
                                } else {
                                    try fm.moveItem(at: tmpURL, to: dst)
                                }
                            } catch {
                                try? fm.removeItem(at: tmpURL)
                            }
                        }
                    }
                }
                // Fallback winemetal.dll sync from runtime/lib/wine if backend dir didn't ship its own
                if !fm.fileExists(atPath: activeDxmtDir.appendingPathComponent("aarch64-windows/winemetal.dll").path) {
                    let metalPairs: [(URL, URL)] = [
                        (active.libURL.appendingPathComponent("wine/aarch64-windows/winemetal.dll"), system32.appendingPathComponent("winemetal.dll")),
                        (active.libURL.appendingPathComponent("wine/i386-windows/winemetal.dll"), syswow64.appendingPathComponent("winemetal.dll"))
                    ]
                    for (src, dst) in metalPairs where fm.fileExists(atPath: src.path) {
                        if !fm.contentsEqual(atPath: dst.path, andPath: src.path) {
                            try? fm.removeItem(at: dst)
                            try? fm.copyItem(at: src, to: dst)
                        }
                    }
                }
            }
        }
    }

    func chooseDevRuntimeDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择本地开发 Wine 运行库目录（包含 bin/wine）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let wine = dir.appendingPathComponent("bin/wine", isDirectory: false)
        let server = dir.appendingPathComponent("bin/wineserver", isDirectory: false)
        guard FileManager.default.isExecutableFile(atPath: wine.path),
              FileManager.default.isExecutableFile(atPath: server.path) else {
            statusBannerMessage = "所选目录不是有效的 Wine 运行库（缺少 bin/wine 或 bin/wineserver）"
            return
        }
        state.devRuntimePath = dir.path
        runtimeInfo = resolveActiveRuntime()
        saveState()
        syncGraphicsBackendIntoPrefix()
        if let active = runtimeInfo {
            syncTranslationBackendIntoPrefix(runtime: active)
            let backend = effectiveGraphicsBackend
            let paths = self.paths
            Task.detached(priority: .userInitiated) {
                _ = PESignatureVerifier.verifyAndHeal(runtime: active, paths: paths, graphicsBackend: backend)
            }
        }
        statusBannerMessage = state.developerMode
            ? "已切换开发版运行库至：\(dir.lastPathComponent)（共享现有游戏数据）"
            : "已保存本地开发运行库：\(dir.lastPathComponent)（开启开发者模式后自动生效）"
    }

    func clearDevRuntimeDirectory() {
        state.devRuntimePath = nil
        runtimeInfo = resolveActiveRuntime()
        saveState()
        syncGraphicsBackendIntoPrefix()
        if let active = runtimeInfo {
            syncTranslationBackendIntoPrefix(runtime: active)
            let backend = effectiveGraphicsBackend
            let paths = self.paths
            Task.detached(priority: .userInitiated) {
                _ = PESignatureVerifier.verifyAndHeal(runtime: active, paths: paths, graphicsBackend: backend)
            }
        }
        statusBannerMessage = "已清除本地开发运行库配置，将始终使用云端托管运行库"
    }

    func setLauncherUIScalePercent(_ percent: Int) {
        guard Self.supportedLauncherUIScales.contains(percent) else { return }
        state.launcherUIScalePercent = percent
        saveState()
        let dpi = Self.dpiValue(forScalePercent: percent)
        statusBannerMessage = "已将瓦启动器 UI 缩放设为 \(percent)%（\(dpi) DPI，下次启动生效）"
    }

    func openPrefixDirectory() {
        guard !isExternalStorageMissing else {
            statusBannerMessage = "外置存储未连接，无法打开容器目录"
            return
        }
        try? ensureIndependentContainerLayout()
        NSWorkspace.shared.open(paths.prefixURL)
    }

    func openConfigDirectory() {
        guard !isExternalStorageMissing else {
            statusBannerMessage = "外置存储未连接，无法打开配置目录"
            return
        }
        try? ensureIndependentContainerLayout()
        NSWorkspace.shared.open(paths.configURL)
    }

    func openLogsDirectory() {
        guard !isExternalStorageMissing else {
            statusBannerMessage = "外置存储未连接，无法打开日志目录"
            return
        }
        try? ensureIndependentContainerLayout()
        NSWorkspace.shared.open(paths.logsURL)
    }

    // MARK: - External Storage Location, Migration & Attach (Issue #1)

    func refreshStorageUsage() {
        guard !isExternalStorageMissing else {
            storageUsage = nil
            currentVolumeInspection = nil
            return
        }
        let currentPaths = self.paths
        currentVolumeInspection = StorageMigrationManager.inspectVolume(
            for: currentPaths.isCustomGames ? currentPaths.gamesURL : currentPaths.rootURL
        )
        guard !isLoadingStorageUsage else { return }
        isLoadingStorageUsage = true
        Task.detached(priority: .utility) {
            let summary = StorageMigrationManager.computeUsageSummary(paths: currentPaths)
            await MainActor.run { [weak self] in
                self?.storageUsage = summary
                self?.isLoadingStorageUsage = false
            }
        }
    }

    func recheckExternalStorageMount() {
        let resolved = ContainerPaths(isDemoSession: paths.isDemoSession)
        if resolved.isStorageAccessible {
            rebindStoragePaths(resolved, oldPaths: nil, banner: "已重新检测到外置存储：\(resolved.activeExternalPath ?? resolved.rootURL.path)")
        } else {
            isExternalStorageMissing = true
            missingExternalPath = resolved.activeExternalPath
            errorMessage = "仍未检测到外置存储：\(resolved.activeExternalPath ?? "")，请确认硬盘已插稳并在访达中可见"
        }
    }

    func fallbackToLocalDefaultStorage() {
        guard !isMigratingStorage, !phase.isRunningOrTransitioning else { return }
        StorageLocationStore.save(StorageLocationConfig())
        let localPaths = ContainerPaths(isDemoSession: paths.isDemoSession)
        rebindStoragePaths(localPaths, oldPaths: nil, banner: "已切回本机默认存储目录：\(localPaths.rootURL.path)")
    }

    func chooseAndMigrateStorage(mode: StorageMigrationMode) {
        guard !isRunningInDemoSession else {
            storageErrorMessage = "演示模式下不支持迁移存储位置，请先退出演示模式。"
            return
        }
        guard !isMigratingStorage, !isUpdatingRuntime, !isUpdatingLauncher else {
            storageErrorMessage = "当前已有迁移或更新任务在运行，请等待完成。"
            return
        }
        guard !phase.isRunningOrTransitioning else {
            storageErrorMessage = "请先关闭正在运行的游戏或官方启动器，再迁移存储位置。"
            return
        }
        guard !isExternalStorageMissing else {
            storageErrorMessage = "当前外置存储未连接，无法执行迁移；请先插好硬盘或切回本地目录。"
            return
        }

        let panel = NSOpenPanel()
        panel.title = mode == .fullContainer
            ? "选择外置 APFS 硬盘上的目标文件夹（将在其中创建 Val-Wine 目录）"
            : "选择外置盘目标文件夹（将在其中创建 Val-Wine-Games，支持 APFS / ExFAT）"
        panel.prompt = "选择迁移位置"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        if FileManager.default.fileExists(atPath: volumesURL.path) {
            panel.directoryURL = volumesURL
        }
        guard panel.runModal() == .OK, let pickedParent = panel.url else { return }

        let targetDir = StorageMigrationManager.resolveTargetDirectory(parentURL: pickedParent, mode: mode)
        startStorageMigration(to: targetDir, mode: mode)
    }

    func migrateBackToLocalDefault() {
        guard !isRunningInDemoSession else { return }
        guard paths.storageMode != .localDefault else {
            storageStatusMessage = "当前已经在本机默认位置，无需迁回。"
            return
        }
        guard !isMigratingStorage, !isUpdatingRuntime, !isUpdatingLauncher, !phase.isRunningOrTransitioning else {
            storageErrorMessage = "请先关闭游戏并等待更新结束后再迁回本地。"
            return
        }
        guard !isExternalStorageMissing else {
            storageErrorMessage = "外置存储未连接，无法复制迁回；若仅需直接切回本地目录请点击「切回本地默认目录」。"
            return
        }

        let mode: StorageMigrationMode = paths.isCustomGames ? .gamesOnly : .fullContainer
        let targetDir = (mode == .gamesOnly)
            ? StorageLocationStore.defaultRootURL().appendingPathComponent("games", isDirectory: true)
            : StorageLocationStore.defaultRootURL()
        startStorageMigration(to: targetDir, mode: mode)
    }

    func chooseAndAttachExistingExternalStorage() {
        guard !isRunningInDemoSession else {
            storageErrorMessage = "演示模式下不支持关联外置目录。"
            return
        }
        guard !isMigratingStorage, !isUpdatingRuntime, !phase.isRunningOrTransitioning else {
            storageErrorMessage = "请先关闭游戏或等待当前任务完成。"
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择外置盘中已有的 Val-Wine 容器目录或游戏库目录（免拷贝直接关联）"
        panel.prompt = "直接关联"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        if FileManager.default.fileExists(atPath: volumesURL.path) {
            panel.directoryURL = volumesURL
        }
        guard panel.runModal() == .OK, let picked = panel.url else { return }

        storageErrorMessage = nil
        storageStatusMessage = nil
        do {
            let inspection = try StorageMigrationManager.inspectExistingDirectory(at: picked)
            let oldPaths = self.paths
            let newCfg: StorageLocationConfig = (inspection.detectedMode == .fullContainer)
                ? StorageLocationConfig(customRootPath: inspection.targetURL.path, customGamesPath: nil)
                : StorageLocationConfig(customRootPath: nil, customGamesPath: inspection.targetURL.path)
            StorageLocationStore.save(newCfg)
            let updatedPaths = ContainerPaths(isDemoSession: false, storageConfig: newCfg)
            rebindStoragePaths(updatedPaths, oldPaths: oldPaths, banner: "已直接关联外置目录：\(inspection.summaryText)")
            storageStatusMessage = "\(inspection.summaryText)，已切换至 \(inspection.targetURL.path)"
        } catch {
            storageErrorMessage = error.localizedDescription
        }
    }

    func cancelStorageMigration() {
        storageMigrationTask?.cancel()
        storageMigrationTask = nil
    }

    private func startStorageMigration(to targetURL: URL, mode: StorageMigrationMode) {
        storageErrorMessage = nil
        storageStatusMessage = nil
        isMigratingStorage = true
        storageMigrationProgress = StorageMigrationProgress(
            fraction: 0.01,
            phaseTitle: "正在安全关闭容器进程并校验目标磁盘...",
            detail: targetURL.path,
            copiedBytes: 0,
            totalBytes: 0
        )

        let oldPaths = self.paths
        let activeRuntime = self.runtimeInfo
        let deleteOld = self.deleteOldStorageAfterMigration

        storageMigrationTask?.cancel()
        storageMigrationTask = Task { [weak self] in
            guard let self else { return }
            // 1. Cleanly stop any stray Wine processes before touching files
            await Task.detached {
                Self.killContainerProcessesSync(runtime: activeRuntime, prefixPath: oldPaths.prefixURL.path)
            }.value

            do {
                let newCfg = try await StorageMigrationManager.migrate(
                    currentPaths: oldPaths,
                    targetURL: targetURL,
                    mode: mode,
                    deleteSourceAfterSuccess: deleteOld
                ) { [weak self] prog in
                    Task { @MainActor [weak self] in
                        self?.storageMigrationProgress = prog
                    }
                }

                let newPaths = ContainerPaths(isDemoSession: false, storageConfig: newCfg)
                self.rebindStoragePaths(
                    newPaths,
                    oldPaths: oldPaths,
                    banner: "已完成\(mode.displayName)：\(targetURL.path)"
                )
                self.isMigratingStorage = false
                self.storageMigrationProgress = nil
                self.storageStatusMessage = deleteOld
                    ? "迁移完成并已自动清理旧目录，当前使用：\(targetURL.path)"
                    : "迁移完成（已保留原目录备份），当前使用：\(targetURL.path)"
            } catch {
                self.isMigratingStorage = false
                self.storageMigrationProgress = nil
                self.storageErrorMessage = error.localizedDescription
            }
        }
    }

    private func rebindStoragePaths(_ newPaths: ContainerPaths, oldPaths: ContainerPaths?, banner: String) {
        self.paths = newPaths
        self.isExternalStorageMissing = !newPaths.isStorageAccessible
        self.missingExternalPath = isExternalStorageMissing ? newPaths.activeExternalPath : nil
        self.errorMessage = nil

        guard !isExternalStorageMissing else { return }

        var loaded = Self.loadState(from: newPaths.stateURL)
        if let oldPaths, let lp = loaded.launcherPath {
            let oldRootPrefix = oldPaths.rootURL.standardizedFileURL.path + "/"
            let oldGamesPrefix = oldPaths.gamesURL.standardizedFileURL.path + "/"
            if lp.hasPrefix(oldGamesPrefix) {
                let rel = String(lp.dropFirst(oldGamesPrefix.count))
                loaded.launcherPath = "D:/\(rel)"
            } else if lp.hasPrefix(oldRootPrefix) {
                let rel = String(lp.dropFirst(oldRootPrefix.count))
                loaded.launcherPath = newPaths.rootURL.appendingPathComponent(rel).path
            }
        }
        self.state = loaded
        saveState()

        _ = RuntimeResolver.materializeManagedFexRuntimeIfNeeded(paths: newPaths)
        self.runtimeInfo = resolveActiveRuntime()
        self.localRuntimeVersion = RuntimeUpdater.readLocalVersion(paths: newPaths)?.version ?? loaded.installedRuntimeVersion
        try? ensureGameDriveMapping()
        syncGraphicsBackendIntoPrefix()
        if let rt = runtimeInfo {
            syncTranslationBackendIntoPrefix(runtime: rt)
        }
        refreshInitialPhase()
        refreshStorageUsage()
        statusBannerMessage = banner
    }

    func refreshHardwarePassthroughReport() {
        guard state.developerMode else {
            showHardwareSheet = false
            return
        }
        let prefixURL = paths.prefixURL
        Task.detached(priority: .userInitiated) {
            let report = HardwarePassthroughInspector.collect(prefixURL: prefixURL)
            await MainActor.run { [weak self] in
                self?.hardwareReport = report
            }
        }
    }

    func resyncHardwareRegistry() async {
        guard state.developerMode, !isSyncingHardwareRegistry, phase != .running else { return }
        guard let runtime = runtimeInfo else { return }
        isSyncingHardwareRegistry = true
        defer { isSyncingHardwareRegistry = false }

        let wineURL = runtime.wineExecutable
        let wineserverURL = runtime.wineserverExecutable
        var env = buildWineEnvironment(runtime: runtime)
        env["WINEDEBUG"] = "-all"

        await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = wineURL
            p.arguments = ["wineboot", "-u"]
            p.environment = env
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try? p.run()
            p.waitUntilExit()

            let waitProc = Process()
            waitProc.executableURL = wineserverURL
            waitProc.arguments = ["-w"]
            waitProc.environment = env
            waitProc.standardOutput = Pipe()
            waitProc.standardError = Pipe()
            try? waitProc.run()
            waitProc.waitUntilExit()
        }.value

        refreshHardwarePassthroughReport()
        statusBannerMessage = "已同步本机真实硬件与一机一码注册表"
    }

    func rerunOnboarding() {
        if phase.isRunningOrTransitioning {
            stopGame()
        }
        errorMessage = nil
        needsManualLauncherPick = false
        phase = .onboarding
    }

    // MARK: - Timer & Process Helpers

    private func startTimer() {
        stopTimer()
        launchStartedAt = Date()
        elapsedSeconds = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.launchStartedAt else { return }
                self.elapsedSeconds = max(0, Int(Date().timeIntervalSince(start)))
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        launchStartedAt = nil
        elapsedSeconds = 0
    }

    private func openAppendFileHandle(for url: URL) -> FileHandle? {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func runProcessAndWait(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        logURL: URL,
        workingDirectory: URL? = nil
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let proc = Process()
            proc.executableURL = executable
            proc.arguments = arguments
            proc.environment = environment
            let fallbackDir = FileManager.default.fileExists(atPath: paths.driveCURL.path) ? paths.driveCURL : paths.rootURL
            proc.currentDirectoryURL = workingDirectory ?? fallbackDir
            if let handle = try? FileHandle(forWritingTo: logURL) {
                handle.seekToEndOfFile()
                proc.standardOutput = handle
                proc.standardError = handle
            }
            proc.terminationHandler = { _ in
                continuation.resume()
            }
            do {
                try proc.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private func runInstallerProcess(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        logURL: URL
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let proc = Process()
            proc.executableURL = executable
            proc.arguments = arguments
            proc.environment = environment
            proc.currentDirectoryURL = paths.driveCURL
            if let handle = try? FileHandle(forWritingTo: logURL) {
                handle.seekToEndOfFile()
                proc.standardOutput = handle
                proc.standardError = handle
            }
            self.installerProcess = proc
            proc.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    self?.installerProcess = nil
                }
                continuation.resume()
            }
            do {
                try proc.run()
            } catch {
                self.installerProcess = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
