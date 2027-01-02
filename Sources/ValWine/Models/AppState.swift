import Foundation
import SwiftUI

enum MacOSPermissionState: Equatable {
    case granted
    case denied
    case notDetermined
    case unknown

    var label: String {
        switch self {
        case .granted: return "已授权"
        case .denied: return "未开启"
        case .notDetermined: return "未申请"
        case .unknown: return "待检测"
        }
    }

    var foregroundColor: Color {
        switch self {
        case .granted: return Color(hex: 0x34D399)
        case .denied: return Color(hex: 0xFF8A94)
        case .notDetermined: return Color(hex: 0xFBBF24)
        case .unknown: return .white.opacity(0.65)
        }
    }

    var backgroundColor: Color {
        switch self {
        case .granted: return Color(hex: 0x34D399).opacity(0.16)
        case .denied: return Color.valRed.opacity(0.18)
        case .notDetermined: return Color(hex: 0xF59E0B).opacity(0.18)
        case .unknown: return Color.white.opacity(0.10)
        }
    }
}

enum TranslationEngine: String, Codable, CaseIterable, Equatable {
    case cross86 = "cross86"
    case fex = "fex"

    var displayName: String {
        switch self {
        case .cross86: return "Cross86"
        case .fex: return "FEX"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .cross86: return "默认 · ARM64EC JIT"
        case .fex: return "Malt-Fex · ARM64EC"
        }
    }
}

enum GraphicsBackend: String, Codable, CaseIterable, Equatable {
    case dxmt = "dxmt"
    case maltDxmt = "malt-dxmt"
    case molten3d = "molten3d"

    var displayName: String {
        switch self {
        case .dxmt: return "DXMT"
        case .maltDxmt: return "Malt-DXMT"
        case .molten3d: return "Molten3D"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .dxmt: return "原版 v0.81"
        case .maltDxmt: return "竞技低帧优化"
        case .molten3d: return "实验"
        }
    }
}

/// Persisted state stored at ~/Library/Application Support/Val-Wine/config/state.json
struct ContainerState: Codable, Equatable {
    var isInstalled: Bool = false
    /// Windows path (e.g. "C:/Program Files (x86)/ACLOS/aclos-launcher.exe") or macOS POSIX path
    var launcherPath: String? = nil
    var launcherDisplayName: String? = nil
    var force43Stretch: Bool = true
    var metalHUDEnabled: Bool = false
    var developerMode: Bool = false
    var containerInitialized: Bool = false
    var lastLaunchedAt: Date? = nil
    var customRuntimePath: String? = nil
    /// Local developer runtime directory (only active when developerMode == true; shares prefix & game data)
    var devRuntimePath: String? = nil
    /// Translation layer engine (Cross86 or FEX; FEX uses isolated runtime-val-wine-fex with its own ntdll.so)
    var translationEngine: TranslationEngine = .cross86
    /// Optional explicit FEX runtime directory (auto-discovers sibling runtime-val-wine-fex when nil)
    var fexRuntimePath: String? = nil
    /// Graphics translation backend (switchable directly in Settings; defaults to Malt-DXMT)
    var graphicsBackend: GraphicsBackend = .maltDxmt
    /// Prefer main-queue Direct-to-Display scanout on Malt-DXMT (Metal HUD Direct; false = R3 competitive mailbox)
    var maltDxmtDirectPresent: Bool = true
    /// Optional custom Molten3D backend directory (defaults to built-in runtime/lib/gfx-molten3d or backends/molten3d)
    var customMolten3DPath: String? = nil
    var installedRuntimeVersion: String? = nil
    var runtimeUpdateBaseURL: String? = nil
    var isAnnouncementCollapsed: Bool = false
    /// Windows DPI scaling percentage for the official game launcher & installer (100, 125, 150, 175, 200)
    var launcherUIScalePercent: Int = 150
    var appliedLauncherUIScalePercent: Int? = nil
    /// Explicit list of macOS CoreAudio device UIDs mounted into the container (nil = physical devices only)
    var allowedAudioDeviceUIDs: [String]? = nil

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isInstalled = try c.decodeIfPresent(Bool.self, forKey: .isInstalled) ?? false
        launcherPath = try c.decodeIfPresent(String.self, forKey: .launcherPath)
        launcherDisplayName = try c.decodeIfPresent(String.self, forKey: .launcherDisplayName)
        force43Stretch = try c.decodeIfPresent(Bool.self, forKey: .force43Stretch) ?? true
        metalHUDEnabled = try c.decodeIfPresent(Bool.self, forKey: .metalHUDEnabled) ?? false
        developerMode = try c.decodeIfPresent(Bool.self, forKey: .developerMode) ?? false
        containerInitialized = try c.decodeIfPresent(Bool.self, forKey: .containerInitialized) ?? false
        lastLaunchedAt = try c.decodeIfPresent(Date.self, forKey: .lastLaunchedAt)
        customRuntimePath = try c.decodeIfPresent(String.self, forKey: .customRuntimePath)
        devRuntimePath = try c.decodeIfPresent(String.self, forKey: .devRuntimePath)
        translationEngine = try c.decodeIfPresent(TranslationEngine.self, forKey: .translationEngine) ?? .cross86
        fexRuntimePath = try c.decodeIfPresent(String.self, forKey: .fexRuntimePath)
        graphicsBackend = try c.decodeIfPresent(GraphicsBackend.self, forKey: .graphicsBackend) ?? .maltDxmt
        maltDxmtDirectPresent = try c.decodeIfPresent(Bool.self, forKey: .maltDxmtDirectPresent) ?? true
        customMolten3DPath = try c.decodeIfPresent(String.self, forKey: .customMolten3DPath)
        installedRuntimeVersion = try c.decodeIfPresent(String.self, forKey: .installedRuntimeVersion)
        runtimeUpdateBaseURL = try c.decodeIfPresent(String.self, forKey: .runtimeUpdateBaseURL)
        isAnnouncementCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isAnnouncementCollapsed) ?? false
        let decodedScale = try c.decodeIfPresent(Int.self, forKey: .launcherUIScalePercent) ?? 150
        launcherUIScalePercent = [100, 125, 150, 175, 200].contains(decodedScale) ? decodedScale : 150
        appliedLauncherUIScalePercent = try c.decodeIfPresent(Int.self, forKey: .appliedLauncherUIScalePercent)
        allowedAudioDeviceUIDs = try c.decodeIfPresent([String].self, forKey: .allowedAudioDeviceUIDs)
    }
}

/// High-level UI lifecycle phase
enum LauncherPhase: Equatable {
    case onboarding
    case installing(progress: Double, message: String)
    case ready
    case checkingVersion
    case preflight
    case launching
    case running
    case stopping

    var isOnboardingVisible: Bool {
        switch self {
        case .onboarding, .installing:
            return true
        case .ready, .checkingVersion, .preflight, .launching, .running, .stopping:
            return false
        }
    }

    var isRunningOrTransitioning: Bool {
        switch self {
        case .checkingVersion, .launching, .running, .stopping:
            return true
        default:
            return false
        }
    }
}

/// Persisted UserDefaults flags for one-shot tutorial recording Demo Mode
enum DemoModePreferences {
    private static let nextLaunchDemoKey = "ValWine.demoModeNextLaunch"

    static var isNextLaunchDemoArmed: Bool {
        get { UserDefaults.standard.bool(forKey: nextLaunchDemoKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: nextLaunchDemoKey)
            UserDefaults.standard.synchronize()
        }
    }

    /// Consumes the one-shot flag at startup so the launch after recording automatically returns to normal container.
    static func consumeNextLaunchDemoFlag() -> Bool {
        let armed = UserDefaults.standard.bool(forKey: nextLaunchDemoKey)
        if armed {
            UserDefaults.standard.set(false, forKey: nextLaunchDemoKey)
            UserDefaults.standard.synchronize()
        }
        return armed
    }
}

/// Persisted external storage routing (kept at fixed local AppSupport so the launcher can locate moved containers)
enum StorageLocationMode: String, Equatable {
    case localDefault
    case externalFullContainer
    case externalGamesOnly

    var displayName: String {
        switch self {
        case .localDefault: return "本机默认位置"
        case .externalFullContainer: return "外置整套容器"
        case .externalGamesOnly: return "外置游戏库 (D: 盘)"
        }
    }
}

struct StorageLocationConfig: Codable, Equatable {
    /// Custom root directory for the entire Val-Wine container (Mode 1: APFS/HFS+ required)
    var customRootPath: String? = nil
    /// Custom directory for games/ (D: drive only, Mode 2: APFS/HFS+/ExFAT supported)
    var customGamesPath: String? = nil

    var mode: StorageLocationMode {
        if let root = customRootPath, !root.isEmpty {
            return .externalFullContainer
        }
        if let games = customGamesPath, !games.isEmpty {
            return .externalGamesOnly
        }
        return .localDefault
    }

    var activeExternalPath: String? {
        if let root = customRootPath, !root.isEmpty { return root }
        if let games = customGamesPath, !games.isEmpty { return games }
        return nil
    }
}

enum StorageLocationStore {
    private static let customRootDefaultsKey = "ValWine.storage.customRootPath"
    private static let customGamesDefaultsKey = "ValWine.storage.customGamesPath"

    static func defaultRootURL(fileManager: FileManager = .default) -> URL {
        ContainerPaths.appSupportBaseURL(fileManager: fileManager)
            .appendingPathComponent("Val-Wine", isDirectory: true)
    }

    static func pointerFileURL(fileManager: FileManager = .default) -> URL {
        defaultRootURL(fileManager: fileManager)
            .appendingPathComponent("storage.json", isDirectory: false)
    }

    static func load(fileManager: FileManager = .default) -> StorageLocationConfig {
        let pointerURL = pointerFileURL(fileManager: fileManager)
        if let data = try? Data(contentsOf: pointerURL),
           let decoded = try? JSONDecoder().decode(StorageLocationConfig.self, from: data) {
            return normalized(decoded)
        }
        let ud = UserDefaults.standard
        let root = ud.string(forKey: customRootDefaultsKey)
        let games = ud.string(forKey: customGamesDefaultsKey)
        return normalized(StorageLocationConfig(customRootPath: root, customGamesPath: games))
    }

    static func save(_ config: StorageLocationConfig, fileManager: FileManager = .default) {
        let clean = normalized(config)
        let ud = UserDefaults.standard
        if let r = clean.customRootPath {
            ud.set(r, forKey: customRootDefaultsKey)
        } else {
            ud.removeObject(forKey: customRootDefaultsKey)
        }
        if let g = clean.customGamesPath {
            ud.set(g, forKey: customGamesDefaultsKey)
        } else {
            ud.removeObject(forKey: customGamesDefaultsKey)
        }
        ud.synchronize()

        let baseDir = defaultRootURL(fileManager: fileManager)
        let pointerURL = pointerFileURL(fileManager: fileManager)
        try? fileManager.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(clean) {
            try? data.write(to: pointerURL, options: .atomic)
        }
    }

    private static func normalized(_ raw: StorageLocationConfig) -> StorageLocationConfig {
        let defRoot = defaultRootURL().standardizedFileURL.path
        let defGames = defaultRootURL().appendingPathComponent("games", isDirectory: true).standardizedFileURL.path

        if let r = raw.customRootPath?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            let std = URL(fileURLWithPath: r, isDirectory: true).standardizedFileURL.path
            if std != defRoot {
                return StorageLocationConfig(customRootPath: std, customGamesPath: nil)
            }
        }
        if let g = raw.customGamesPath?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty {
            let std = URL(fileURLWithPath: g, isDirectory: true).standardizedFileURL.path
            if std != defGames {
                return StorageLocationConfig(customRootPath: nil, customGamesPath: std)
            }
        }
        return StorageLocationConfig()
    }

    /// Checks whether a configured external path is truly mounted and accessible.
    /// For /Volumes/<Vol>/..., verifies <Vol> is a real mounted volume (distinct st_dev from "/")
    /// so we NEVER accidentally create a fake stub directory under /Volumes/ when unplugged.
    static func isPathAccessibleOnMountedVolume(_ path: String, fileManager: FileManager = .default) -> Bool {
        let stdPath = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        if stdPath.hasPrefix("/Volumes/") {
            let rest = stdPath.dropFirst("/Volumes/".count)
            guard let volName = rest.split(separator: "/").first, !volName.isEmpty else {
                return false
            }
            let mountPoint = "/Volumes/\(volName)"
            var rootStat = stat()
            var volStat = stat()
            guard stat("/", &rootStat) == 0,
                  stat(mountPoint, &volStat) == 0,
                  volStat.st_dev != rootStat.st_dev else {
                return false
            }
        }
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: stdPath, isDirectory: &isDir) && isDir.boolValue
    }
}

/// Canonical paths for the completely isolated Val-Wine container
struct ContainerPaths {
    static let officialDownloadURL = URL(string: "https://val.qq.com/download.html")!

    let isDemoSession: Bool
    let storageMode: StorageLocationMode
    let activeExternalPath: String?
    let rootURL: URL
    let managedRuntimeURL: URL
    let backendsURL: URL
    let molten3DBackendURL: URL
    let prefixURL: URL
    let gamesURL: URL
    let configURL: URL
    let logsURL: URL
    let cacheURL: URL
    let dxmtCacheURL: URL
    let downloadsCacheURL: URL
    let cross86ConfigURL: URL
    let dxmtConfigURL: URL
    let stateURL: URL

    static func appSupportBaseURL(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    static func demoRootURL(fileManager: FileManager = .default) -> URL {
        appSupportBaseURL(fileManager: fileManager).appendingPathComponent("Val-Wine-Demo", isDirectory: true)
    }

    init(
        isDemoSession: Bool = false,
        storageConfig: StorageLocationConfig? = nil,
        fileManager: FileManager = .default
    ) {
        self.isDemoSession = isDemoSession
        let appSupport = Self.appSupportBaseURL(fileManager: fileManager)
        let defaultRoot = appSupport.appendingPathComponent(isDemoSession ? "Val-Wine-Demo" : "Val-Wine", isDirectory: true)

        if isDemoSession {
            self.storageMode = .localDefault
            self.activeExternalPath = nil
            self.rootURL = defaultRoot
            self.gamesURL = defaultRoot.appendingPathComponent("games", isDirectory: true)
        } else {
            let cfg = storageConfig ?? StorageLocationStore.load(fileManager: fileManager)
            self.storageMode = cfg.mode
            self.activeExternalPath = cfg.activeExternalPath
            switch cfg.mode {
            case .externalFullContainer:
                let customRoot = URL(fileURLWithPath: cfg.customRootPath!, isDirectory: true)
                self.rootURL = customRoot
                self.gamesURL = customRoot.appendingPathComponent("games", isDirectory: true)
            case .externalGamesOnly:
                self.rootURL = defaultRoot
                self.gamesURL = URL(fileURLWithPath: cfg.customGamesPath!, isDirectory: true)
            case .localDefault:
                self.rootURL = defaultRoot
                self.gamesURL = defaultRoot.appendingPathComponent("games", isDirectory: true)
            }
        }

        self.managedRuntimeURL = rootURL.appendingPathComponent("runtime", isDirectory: true)
        self.backendsURL = rootURL.appendingPathComponent("backends", isDirectory: true)
        self.molten3DBackendURL = backendsURL.appendingPathComponent("molten3d", isDirectory: true)
        self.prefixURL = rootURL.appendingPathComponent("prefix", isDirectory: true)
        self.configURL = rootURL.appendingPathComponent("config", isDirectory: true)
        self.logsURL = rootURL.appendingPathComponent("logs", isDirectory: true)
        self.cacheURL = rootURL.appendingPathComponent("cache", isDirectory: true)
        self.dxmtCacheURL = cacheURL.appendingPathComponent("dxmt", isDirectory: true)
        self.downloadsCacheURL = cacheURL.appendingPathComponent("downloads", isDirectory: true)
        self.cross86ConfigURL = configURL.appendingPathComponent("cross86-config.json", isDirectory: false)
        self.dxmtConfigURL = configURL.appendingPathComponent("dxmt.conf", isDirectory: false)
        self.stateURL = configURL.appendingPathComponent("state.json", isDirectory: false)
    }

    var isCustomRoot: Bool {
        storageMode == .externalFullContainer
    }

    var isCustomGames: Bool {
        storageMode == .externalGamesOnly
    }

    var isStorageAccessible: Bool {
        guard !isDemoSession, let ext = activeExternalPath else { return true }
        return StorageLocationStore.isPathAccessibleOnMountedVolume(ext)
    }

    var managedFexRuntimeURL: URL {
        rootURL.appendingPathComponent("runtime-fex", isDirectory: true)
    }

    var runtimeVersionURL: URL {
        managedRuntimeURL.appendingPathComponent("version.json", isDirectory: false)
    }

    var driveCURL: URL {
        prefixURL.appendingPathComponent("drive_c", isDirectory: true)
    }

    var dosdevicesURL: URL {
        prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
    }

    var userRegURL: URL {
        prefixURL.appendingPathComponent("user.reg", isDirectory: false)
    }

    var systemRegURL: URL {
        prefixURL.appendingPathComponent("system.reg", isDirectory: false)
    }
}

/// Locates the embedded or developer-configured ARM64EC Wine runtime without modifying it
struct WineRuntimeInfo: Equatable {
    let rootURL: URL
    let wineExecutable: URL
    let wineserverExecutable: URL
    let sourceLabel: String

    var libURL: URL { rootURL.appendingPathComponent("lib", isDirectory: true) }
    var dxmtDllPath: URL { libURL.appendingPathComponent("gfx-dxmt", isDirectory: true) }
    var officialDxmtDllPath: URL { libURL.appendingPathComponent("gfx-dxmt-official", isDirectory: true) }
    var maltDxmtDllPath: URL {
        let dedicated = libURL.appendingPathComponent("gfx-malt-dxmt", isDirectory: true)
        if FileManager.default.fileExists(atPath: dedicated.appendingPathComponent("aarch64-windows/d3d11.dll").path) {
            return dedicated
        }
        return dxmtDllPath
    }
    func activeDxmtDirectory(for backend: GraphicsBackend) -> URL {
        switch backend {
        case .dxmt:
            if FileManager.default.fileExists(atPath: officialDxmtDllPath.appendingPathComponent("aarch64-windows/d3d11.dll").path) {
                return officialDxmtDllPath
            }
            return maltDxmtDllPath
        case .maltDxmt, .molten3d:
            return maltDxmtDllPath
        }
    }
    var molten3DDllPath: URL { libURL.appendingPathComponent("gfx-molten3d", isDirectory: true) }
    var vulkanICDURL: URL { rootURL.appendingPathComponent("share/vulkan/icd.d/MoltenVK_icd.json", isDirectory: false) }
    var preflightExecutable: URL { rootURL.appendingPathComponent("share/val-wine/valwine_preflight.exe", isDirectory: false) }
}

enum RuntimeResolver {
    static func isValidRuntimeDirectory(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let wine = dir.appendingPathComponent("bin/wine", isDirectory: false)
        let wineserver = dir.appendingPathComponent("bin/wineserver", isDirectory: false)
        return fm.isExecutableFile(atPath: wine.path) && fm.isExecutableFile(atPath: wineserver.path)
    }

    /// Strict validation ensuring a FEX runtime directory ships FEX translator DLLs (never Cross86 ntdll.so)
    static func isValidFexRuntimeDirectory(_ dir: URL) -> Bool {
        guard isValidRuntimeDirectory(dir) else { return false }
        let fm = FileManager.default
        let xtajit64 = dir.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll", isDirectory: false)
        guard fm.fileExists(atPath: xtajit64.path) else { return false }
        let markerURL = dir.appendingPathComponent("translator.json", isDirectory: false)
        if let data = try? Data(contentsOf: markerURL),
           let text = String(data: data, encoding: .utf8)?.lowercased(),
           text.contains("fex") {
            return true
        }
        let cross86Svc = dir.appendingPathComponent("lib/wine/aarch64-windows/cross86-cache-service.exe", isDirectory: false)
        let xtajit32 = dir.appendingPathComponent("lib/wine/aarch64-windows/xtajit.dll", isDirectory: false)
        return !fm.fileExists(atPath: cross86Svc.path) && fm.fileExists(atPath: xtajit32.path)
    }

    /// Materialize ~/Library/Application Support/Val-Wine/runtime-fex from the embedded
    /// runtime/lib/translator-fex bundle using APFS CoW cloning so every cloud update
    /// automatically ships both Cross86 and FEX with near-zero extra disk usage.
    @discardableResult
    static func materializeManagedFexRuntimeIfNeeded(paths: ContainerPaths) -> Bool {
        guard !paths.isDemoSession else { return false }
        let fm = FileManager.default
        let baseRT = paths.managedRuntimeURL
        let bundleDir = baseRT.appendingPathComponent("lib/translator-fex", isDirectory: true)
        let fexNtdll = bundleDir.appendingPathComponent("aarch64-unix/ntdll.so")
        let fexJit64 = bundleDir.appendingPathComponent("aarch64-windows/xtajit64.dll")
        let fexJit32 = bundleDir.appendingPathComponent("aarch64-windows/xtajit.dll")

        guard isValidRuntimeDirectory(baseRT),
              fm.fileExists(atPath: fexNtdll.path),
              fm.fileExists(atPath: fexJit64.path),
              fm.fileExists(atPath: fexJit32.path) else {
            return false
        }

        func fileSig(_ url: URL) -> String {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return "missing" }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(size):\(Int64(mtime))"
        }

        let versionText = ((try? String(contentsOf: paths.runtimeVersionURL, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceStamp = [
            "v3",
            versionText,
            fileSig(fexNtdll),
            fileSig(fexJit64),
            fileSig(fexJit32),
            fileSig(bundleDir.appendingPathComponent("translator.json")),
            fileSig(baseRT.appendingPathComponent("lib/wine/aarch64-windows/ntoskrnl.exe")),
            fileSig(baseRT.appendingPathComponent("lib/wine/aarch64-windows/services.exe")),
            fileSig(baseRT.appendingPathComponent("lib/wine/aarch64-unix/win32u.so")),
            fileSig(baseRT.appendingPathComponent("lib/gfx-malt-dxmt/aarch64-unix/winemetal.so")),
            fileSig(baseRT.appendingPathComponent("lib/gfx-molten3d/manifest.json")),
            fileSig(baseRT.appendingPathComponent("lib/gfx-molten3d/backend/ProjectA-metal.so"))
        ].joined(separator: "|")

        let dstRT = paths.managedFexRuntimeURL
        let stampURL = dstRT.appendingPathComponent(".fex-source-stamp")
        if isValidFexRuntimeDirectory(dstRT),
           let existingStamp = try? String(contentsOf: stampURL, encoding: .utf8),
           existingStamp == sourceStamp {
            return true
        }

        let staging = paths.rootURL.appendingPathComponent(".runtime-fex-staging-\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: staging)

        // Prefer APFS copy-on-write clone (/bin/cp -cR) for near-instant, near-zero-space materialization
        let cp = Process()
        cp.executableURL = URL(fileURLWithPath: "/bin/cp")
        cp.arguments = ["-cR", baseRT.path, staging.path]
        cp.standardOutput = FileHandle.nullDevice
        cp.standardError = FileHandle.nullDevice
        var cloned = false
        if (try? cp.run()) != nil {
            cp.waitUntilExit()
            cloned = (cp.terminationStatus == 0)
        }
        if !cloned {
            try? fm.removeItem(at: staging)
            do {
                try fm.copyItem(at: baseRT, to: staging)
            } catch {
                try? fm.removeItem(at: staging)
                return false
            }
        }

        do {
            // Overlay FEX translator files (always unlink destination first for Apple Silicon AMFI vnode safety)
            let dstNtdll = staging.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")
            let dstJit64 = staging.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll")
            let dstJit32 = staging.appendingPathComponent("lib/wine/aarch64-windows/xtajit.dll")
            for (src, dst) in [(fexNtdll, dstNtdll), (fexJit64, dstJit64), (fexJit32, dstJit32)] {
                try? fm.removeItem(at: dst)
                try fm.copyItem(at: src, to: dst)
            }

            let srcMarker = bundleDir.appendingPathComponent("translator.json")
            let dstMarker = staging.appendingPathComponent("translator.json")
            try? fm.removeItem(at: dstMarker)
            if fm.fileExists(atPath: srcMarker.path) {
                try fm.copyItem(at: srcMarker, to: dstMarker)
            } else {
                try "{\"engine\":\"fex\",\"name\":\"Malt-Fex\"}\n".write(to: dstMarker, atomically: true, encoding: .utf8)
            }

            // Strip Cross86-only binaries and nested bundle inside runtime-fex
            try? fm.removeItem(at: staging.appendingPathComponent("lib/wine/aarch64-windows/cross86-cache-service.exe"))
            try? fm.removeItem(at: staging.appendingPathComponent("lib/wine/aarch64-unix/xtajit64.so"))
            try? fm.removeItem(at: staging.appendingPathComponent("lib/translator-fex"))

            try sourceStamp.write(to: staging.appendingPathComponent(".fex-source-stamp"), atomically: true, encoding: .utf8)

            guard isValidFexRuntimeDirectory(staging) else {
                try? fm.removeItem(at: staging)
                return false
            }

            if fm.fileExists(atPath: dstRT.path) {
                try fm.removeItem(at: dstRT)
            }
            try fm.moveItem(at: staging, to: dstRT)
            return true
        } catch {
            try? fm.removeItem(at: staging)
            return false
        }
    }

    static func resolveFexRuntime(
        paths: ContainerPaths,
        fexRuntimePath: String? = nil,
        devRuntimePath: String? = nil,
        preferDevRuntime: Bool = false
    ) -> WineRuntimeInfo? {
        guard !paths.isDemoSession else { return nil }
        var candidates: [(URL, String)] = []

        if let envPath = ProcessInfo.processInfo.environment["VAL_WINE_FEX_RUNTIME"], !envPath.isEmpty {
            candidates.append((URL(fileURLWithPath: envPath, isDirectory: true), "环境变量 FEX 运行库"))
        }
        if let fexRuntimePath, !fexRuntimePath.isEmpty {
            candidates.append((URL(fileURLWithPath: fexRuntimePath, isDirectory: true), "本地 FEX 运行库"))
        }
        if preferDevRuntime, let devRuntimePath, !devRuntimePath.isEmpty {
            let devURL = URL(fileURLWithPath: devRuntimePath, isDirectory: true)
            let sibling = devURL.deletingLastPathComponent().appendingPathComponent("runtime-val-wine-fex", isDirectory: true)
            candidates.append((sibling, "本地开发运行库 (FEX)"))
        }
        candidates.append((paths.managedFexRuntimeURL, "云端托管 FEX 运行库"))
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append((resourceURL.appendingPathComponent("runtime-fex", isDirectory: true), "内置 FEX 运行库"))
        }

        for (dir, label) in candidates {
            if isValidFexRuntimeDirectory(dir) {
                return WineRuntimeInfo(
                    rootURL: dir,
                    wineExecutable: dir.appendingPathComponent("bin/wine", isDirectory: false),
                    wineserverExecutable: dir.appendingPathComponent("bin/wineserver", isDirectory: false),
                    sourceLabel: label
                )
            }
        }
        return nil
    }

    static func resolve(
        paths: ContainerPaths,
        customPath: String? = nil,
        devRuntimePath: String? = nil,
        preferDevRuntime: Bool = false,
        translationEngine: TranslationEngine = .cross86,
        fexRuntimePath: String? = nil
    ) -> WineRuntimeInfo? {
        if translationEngine == .fex,
           let fexRT = resolveFexRuntime(
               paths: paths,
               fexRuntimePath: fexRuntimePath,
               devRuntimePath: devRuntimePath,
               preferDevRuntime: preferDevRuntime
           ) {
            return fexRT
        }

        var candidates: [(URL, String)] = []

        if paths.isDemoSession {
            // Demo recording mode strictly resolves only the isolated demo runtime so onboarding starts cleanly from 0
            candidates.append((paths.managedRuntimeURL, "演示模式云端运行时"))
        } else {
            // 1. Explicit developer/user environment override
            if let envPath = ProcessInfo.processInfo.environment["VAL_WINE_RUNTIME"], !envPath.isEmpty {
                candidates.append((URL(fileURLWithPath: envPath, isDirectory: true), "环境变量 VAL_WINE_RUNTIME"))
            }

            // 2. Local developer runtime (only active when Developer Mode is enabled; shares user prefix & game data)
            if preferDevRuntime, let devRuntimePath, !devRuntimePath.isEmpty {
                candidates.append((URL(fileURLWithPath: devRuntimePath, isDirectory: true), "本地开发运行库"))
            }

            // 3. Persisted custom runtime path
            if let customPath, !customPath.isEmpty {
                candidates.append((URL(fileURLWithPath: customPath, isDirectory: true), "自定义运行时"))
            }

            // 4. Managed cloud-updated runtime in ~/Library/Application Support/Val-Wine/runtime (primary)
            candidates.append((paths.managedRuntimeURL, "云端托管运行时"))

            // 5. Optional offline embedded runtime inside Val-Wine.app/Contents/Resources/runtime
            if let resourceURL = Bundle.main.resourceURL {
                candidates.append((resourceURL.appendingPathComponent("runtime", isDirectory: true), "内置运行时"))
            }
        }

        for (dir, label) in candidates {
            if isValidRuntimeDirectory(dir) {
                return WineRuntimeInfo(
                    rootURL: dir,
                    wineExecutable: dir.appendingPathComponent("bin/wine", isDirectory: false),
                    wineserverExecutable: dir.appendingPathComponent("bin/wineserver", isDirectory: false),
                    sourceLabel: label
                )
            }
        }

        return nil
    }
}
