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

enum GraphicsBackend: String, Codable, CaseIterable, Equatable {
    case dxmt = "dxmt"
    case molten3d = "molten3d"

    var displayName: String {
        switch self {
        case .dxmt: return "DXMT"
        case .molten3d: return "Molten3D"
        }
    }
}

enum TranslationBackend: String, Codable, CaseIterable, Equatable {
    case cross86 = "cross86"
    case fex = "fex"

    var displayName: String {
        switch self {
        case .cross86: return "cross86"
        case .fex: return "FEX"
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
    /// Graphics translation backend (switchable directly in Settings; defaults to DXMT)
    var graphicsBackend: GraphicsBackend = .dxmt
    /// Optional custom Molten3D backend directory (defaults to built-in runtime/lib/gfx-molten3d or backends/molten3d)
    var customMolten3DPath: String? = nil
    /// CPU translation backend (cross86 or FEX; defaults to cross86)
    var translationBackend: TranslationBackend = .cross86
    /// Optional custom FEX Wine runtime directory (otherwise auto-discovers sibling *-fex runtime or backends/runtime-fex)
    var customFEXRuntimePath: String? = nil
    var installedRuntimeVersion: String? = nil
    var runtimeUpdateBaseURL: String? = nil
    var isAnnouncementCollapsed: Bool = false
    /// Windows DPI scaling percentage for the official game launcher & installer (100, 125, 150, 175, 200)
    var launcherUIScalePercent: Int = 150
    var appliedLauncherUIScalePercent: Int? = nil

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
        graphicsBackend = try c.decodeIfPresent(GraphicsBackend.self, forKey: .graphicsBackend) ?? .dxmt
        customMolten3DPath = try c.decodeIfPresent(String.self, forKey: .customMolten3DPath)
        translationBackend = try c.decodeIfPresent(TranslationBackend.self, forKey: .translationBackend) ?? .cross86
        customFEXRuntimePath = try c.decodeIfPresent(String.self, forKey: .customFEXRuntimePath)
        installedRuntimeVersion = try c.decodeIfPresent(String.self, forKey: .installedRuntimeVersion)
        runtimeUpdateBaseURL = try c.decodeIfPresent(String.self, forKey: .runtimeUpdateBaseURL)
        isAnnouncementCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isAnnouncementCollapsed) ?? false
        let decodedScale = try c.decodeIfPresent(Int.self, forKey: .launcherUIScalePercent) ?? 150
        launcherUIScalePercent = [100, 125, 150, 175, 200].contains(decodedScale) ? decodedScale : 150
        appliedLauncherUIScalePercent = try c.decodeIfPresent(Int.self, forKey: .appliedLauncherUIScalePercent)
    }
}

/// High-level UI lifecycle phase
enum LauncherPhase: Equatable {
    case onboarding
    case installing(progress: Double, message: String)
    case ready
    case launching
    case running
    case stopping

    var isOnboardingVisible: Bool {
        switch self {
        case .onboarding, .installing:
            return true
        case .ready, .launching, .running, .stopping:
            return false
        }
    }

    var isRunningOrTransitioning: Bool {
        switch self {
        case .launching, .running, .stopping:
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

/// Canonical paths for the completely isolated Val-Wine container
struct ContainerPaths {
    static let officialDownloadURL = URL(string: "https://val.qq.com/download.html")!

    let isDemoSession: Bool
    let rootURL: URL
    let managedRuntimeURL: URL
    let backendsURL: URL
    let molten3DBackendURL: URL
    let fexRuntimeBackendURL: URL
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

    init(isDemoSession: Bool = false, fileManager: FileManager = .default) {
        self.isDemoSession = isDemoSession
        let appSupport = Self.appSupportBaseURL(fileManager: fileManager)
        let folderName = isDemoSession ? "Val-Wine-Demo" : "Val-Wine"
        self.rootURL = appSupport.appendingPathComponent(folderName, isDirectory: true)
        self.managedRuntimeURL = rootURL.appendingPathComponent("runtime", isDirectory: true)
        self.backendsURL = rootURL.appendingPathComponent("backends", isDirectory: true)
        self.molten3DBackendURL = backendsURL.appendingPathComponent("molten3d", isDirectory: true)
        self.fexRuntimeBackendURL = backendsURL.appendingPathComponent("runtime-fex", isDirectory: true)
        self.prefixURL = rootURL.appendingPathComponent("prefix", isDirectory: true)
        self.gamesURL = rootURL.appendingPathComponent("games", isDirectory: true)
        self.configURL = rootURL.appendingPathComponent("config", isDirectory: true)
        self.logsURL = rootURL.appendingPathComponent("logs", isDirectory: true)
        self.cacheURL = rootURL.appendingPathComponent("cache", isDirectory: true)
        self.dxmtCacheURL = cacheURL.appendingPathComponent("dxmt", isDirectory: true)
        self.downloadsCacheURL = cacheURL.appendingPathComponent("downloads", isDirectory: true)
        self.cross86ConfigURL = configURL.appendingPathComponent("cross86-config.json", isDirectory: false)
        self.dxmtConfigURL = configURL.appendingPathComponent("dxmt.conf", isDirectory: false)
        self.stateURL = configURL.appendingPathComponent("state.json", isDirectory: false)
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
    var molten3DDllPath: URL { libURL.appendingPathComponent("gfx-molten3d", isDirectory: true) }
    var vulkanICDURL: URL { rootURL.appendingPathComponent("share/vulkan/icd.d/MoltenVK_icd.json", isDirectory: false) }

    /// Detects whether this Wine runtime directory is configured for FEX translation
    var isFEXRuntime: Bool {
        let fm = FileManager.default
        let marker = rootURL.appendingPathComponent("translator.json", isDirectory: false)
        if let data = try? Data(contentsOf: marker),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = obj["translator"] as? String {
            return name.lowercased() == "fex"
        }
        let hasXtajitDll = fm.fileExists(atPath: libURL.appendingPathComponent("wine/aarch64-windows/xtajit64.dll").path)
        let hasCross86Unix = fm.fileExists(atPath: libURL.appendingPathComponent("wine/aarch64-unix/xtajit64.so").path)
        return hasXtajitDll && !hasCross86Unix
    }
}

enum RuntimeResolver {
    static func isValidRuntimeDirectory(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let wine = dir.appendingPathComponent("bin/wine", isDirectory: false)
        let wineserver = dir.appendingPathComponent("bin/wineserver", isDirectory: false)
        return fm.isExecutableFile(atPath: wine.path) && fm.isExecutableFile(atPath: wineserver.path)
    }

    static func resolveFEXRuntime(
        paths: ContainerPaths,
        baseRuntime: WineRuntimeInfo?,
        devRuntimePath: String? = nil,
        customFEXRuntimePath: String? = nil
    ) -> WineRuntimeInfo? {
        if let baseRuntime, baseRuntime.isFEXRuntime {
            return baseRuntime
        }

        var candidates: [(URL, String)] = []
        if let customFEXRuntimePath, !customFEXRuntimePath.isEmpty {
            candidates.append((URL(fileURLWithPath: customFEXRuntimePath, isDirectory: true), "自定义 FEX 运行库"))
        }
        if let base = baseRuntime?.rootURL {
            let parent = base.deletingLastPathComponent()
            let baseName = base.lastPathComponent
            if !baseName.hasSuffix("-fex") {
                candidates.append((parent.appendingPathComponent("\(baseName)-fex", isDirectory: true), "\(baseRuntime?.sourceLabel ?? "运行库") · FEX"))
            }
            candidates.append((parent.appendingPathComponent("runtime-val-wine-fex", isDirectory: true), "本地 FEX 运行库"))
        }
        if let devRuntimePath, !devRuntimePath.isEmpty {
            let devURL = URL(fileURLWithPath: devRuntimePath, isDirectory: true)
            let parent = devURL.deletingLastPathComponent()
            let devName = devURL.lastPathComponent
            if !devName.hasSuffix("-fex") {
                candidates.append((parent.appendingPathComponent("\(devName)-fex", isDirectory: true), "本地开发运行库 · FEX"))
            }
            candidates.append((parent.appendingPathComponent("runtime-val-wine-fex", isDirectory: true), "本地开发运行库 · FEX"))
        }
        candidates.append((paths.fexRuntimeBackendURL, "托管 FEX 运行库"))

        for (dir, label) in candidates {
            if isValidRuntimeDirectory(dir) {
                let info = WineRuntimeInfo(
                    rootURL: dir,
                    wineExecutable: dir.appendingPathComponent("bin/wine", isDirectory: false),
                    wineserverExecutable: dir.appendingPathComponent("bin/wineserver", isDirectory: false),
                    sourceLabel: label
                )
                if info.isFEXRuntime {
                    return info
                }
            }
        }
        return nil
    }

    static func resolve(
        paths: ContainerPaths,
        customPath: String? = nil,
        devRuntimePath: String? = nil,
        preferDevRuntime: Bool = false,
        translationBackend: TranslationBackend = .cross86,
        customFEXRuntimePath: String? = nil
    ) -> WineRuntimeInfo? {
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

        var resolvedBase: WineRuntimeInfo? = nil
        for (dir, label) in candidates {
            if isValidRuntimeDirectory(dir) {
                resolvedBase = WineRuntimeInfo(
                    rootURL: dir,
                    wineExecutable: dir.appendingPathComponent("bin/wine", isDirectory: false),
                    wineserverExecutable: dir.appendingPathComponent("bin/wineserver", isDirectory: false),
                    sourceLabel: label
                )
                break
            }
        }

        if translationBackend == .fex,
           let fexRuntime = resolveFEXRuntime(
               paths: paths,
               baseRuntime: resolvedBase,
               devRuntimePath: preferDevRuntime ? devRuntimePath : nil,
               customFEXRuntimePath: customFEXRuntimePath
           ) {
            return fexRuntime
        }

        return resolvedBase
    }
}
