import CryptoKit
import Foundation

// MARK: - Cloud Manifest Models (dl.yuxi0625.top)

struct RuntimeManifest: Codable, Equatable {
    struct ArchiveInfo: Codable, Equatable {
        let url: String
        let sha256: String
        let size: Int64
    }

    struct FilesManifestRef: Codable, Equatable {
        let url: String
        let sha256: String
    }

    struct LauncherLatestInfo: Codable, Equatable {
        let version: String
        let releaseURL: String
        let archiveURL: String?
        let sha256: String?
        let size: Int64?
        let changelog: String?
        let minRequiredVersion: String?
    }

    struct AnnouncementInfo: Codable, Equatable {
        let title: String
        let date: String?
        let content: String
    }

    let schemaVersion: Int
    let version: String
    let minRequiredVersion: String?
    let publishedAt: String?
    let changelog: String
    let fullArchive: ArchiveInfo
    let filesManifest: FilesManifestRef?
    let hotUpdateMaxFiles: Int?
    let hotUpdateMaxBytes: Int64?
    let launcherLatest: LauncherLatestInfo?
    let announcement: AnnouncementInfo?
}

struct RuntimeFilesManifest: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let path: String
        let sha256: String?
        let size: Int64?
        let mode: Int?
        let object: String?
        let compressedSize: Int64?
        let symlink: String?
    }

    let version: String
    let files: [Entry]
}

struct LocalRuntimeVersion: Codable, Equatable {
    let version: String
    let installedAt: String
    let updateMode: String
}

enum RuntimeUpdateMode: String {
    case fullInstall = "首次全量安装"
    case fullUpdate = "全量更新"
    case hotUpdate = "文件级热更新"
}

struct RuntimeUpdateProgress: Equatable {
    let mode: RuntimeUpdateMode
    let fraction: Double
    let title: String
    let detail: String
}

enum RuntimeUpdaterError: LocalizedError {
    case invalidURL(String)
    case httpError(Int, String)
    case downloadFailed(file: String, attempts: Int, reason: String)
    case invalidManifest(String)
    case checksumMismatch(file: String, expected: String, actual: String)
    case unsafePath(String)
    case extractionFailed(String)
    case verificationFailed(String)
    case unsupportedInstallLocation(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case let .invalidURL(url):
            return "无效的云端地址：\(url)"
        case let .httpError(code, url):
            return "云端请求失败（HTTP \(code)）：\(url)"
        case let .downloadFailed(file, attempts, reason):
            return "下载 \(file) 失败（已自动重试 \(attempts) 次）：\(reason)"
        case let .invalidManifest(msg):
            return "版本清单格式异常：\(msg)"
        case let .checksumMismatch(file, expected, actual):
            return "文件完整性校验失败（\(file)）：期望 \(expected.prefix(12))...，实际 \(actual.prefix(12))..."
        case let .unsafePath(path):
            return "检测到不安全的相对路径，已拒绝写入：\(path)"
        case let .extractionFailed(msg):
            return "解压失败：\(msg)"
        case let .verificationFailed(msg):
            return "完整性与签名自检失败：\(msg)"
        case let .unsupportedInstallLocation(msg):
            return msg
        case .cancelled:
            return "已取消更新"
        }
    }
}

// MARK: - SemVer / Dot-Separated Version Comparison

enum VersionComparator {
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = parseSegments(lhs)
        let b = parseSegments(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }

    static func isOlder(_ lhs: String?, than rhs: String) -> Bool {
        guard let lhs, !lhs.isEmpty else { return true }
        return compare(lhs, rhs) == .orderedAscending
    }

    private static func parseSegments(_ raw: String) -> [Int] {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let mainPart = cleaned.split(separator: "-", maxSplits: 1).first.map(String.init) ?? cleaned
        return mainPart.split(separator: ".").map { Int($0) ?? 0 }
    }
}

// MARK: - Runtime Updater Engine (Full .tar.xz + Cross-Version File-Level Hot Update)

final class RuntimeUpdater: @unchecked Sendable {
    static let defaultBaseURL = "https://dl.yuxi0625.top"

    private let session: URLSession
    private let downloadHub: SharedDownloadSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Val-Wine-Launcher/1.0",
            "Cache-Control": "no-cache"
        ]
        self.session = URLSession(configuration: cfg)
        self.downloadHub = SharedDownloadSession()
    }

    // MARK: - Local Version Helpers

    static func readLocalVersion(paths: ContainerPaths) -> LocalRuntimeVersion? {
        guard let data = try? Data(contentsOf: paths.runtimeVersionURL),
              let decoded = try? JSONDecoder().decode(LocalRuntimeVersion.self, from: data) else {
            return nil
        }
        return decoded
    }

    static func hasUsableManagedRuntime(paths: ContainerPaths) -> Bool {
        let fm = FileManager.default
        let wine = paths.managedRuntimeURL.appendingPathComponent("bin/wine")
        let wineserver = paths.managedRuntimeURL.appendingPathComponent("bin/wineserver")
        return fm.isExecutableFile(atPath: wine.path) && fm.isExecutableFile(atPath: wineserver.path)
    }

    // MARK: - Fetch Cloud Manifest

    func fetchManifest(baseURLString: String? = nil) async throws -> RuntimeManifest {
        let base = Self.normalizedBaseURL(baseURLString)
        guard let url = URL(string: "\(base)/manifest.json") else {
            throw RuntimeUpdaterError.invalidURL("\(base)/manifest.json")
        }
        let data = try await fetchData(from: url)
        do {
            let manifest = try JSONDecoder().decode(RuntimeManifest.self, from: data)
            guard manifest.schemaVersion >= 1, !manifest.version.isEmpty, !manifest.fullArchive.url.isEmpty else {
                throw RuntimeUpdaterError.invalidManifest("缺少必要版本号或全量包地址")
            }
            return manifest
        } catch let err as RuntimeUpdaterError {
            throw err
        } catch {
            throw RuntimeUpdaterError.invalidManifest(error.localizedDescription)
        }
    }

    // MARK: - Smart Update Entry (Auto Full vs Cross-Version File-Level Hot Update)

    func installOrUpdate(
        manifest: RuntimeManifest,
        paths: ContainerPaths,
        baseURLString: String? = nil,
        onProgress: @escaping @Sendable (RuntimeUpdateProgress) -> Void
    ) async throws -> RuntimeUpdateMode {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.rootURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.downloadsCacheURL, withIntermediateDirectories: true)

        let base = Self.normalizedBaseURL(baseURLString)
        let hasManagedRuntime = Self.hasUsableManagedRuntime(paths: paths)

        // Attempt file-level hot update whenever a managed runtime already exists and cloud provides files.json
        if hasManagedRuntime, let filesRef = manifest.filesManifest {
            onProgress(RuntimeUpdateProgress(
                mode: .hotUpdate,
                fraction: 0.04,
                title: "正在拉取文件校验清单...",
                detail: "比对本地运行时与云端 Vw \(manifest.version) 的差异"
            ))

            if let filesManifest = try? await fetchFilesManifest(ref: filesRef, baseURL: base) {
                let diff = try computeDelta(
                    localRuntimeDir: paths.managedRuntimeURL,
                    remoteManifest: filesManifest,
                    onProgress: onProgress
                )

                let maxFiles = manifest.hotUpdateMaxFiles ?? 160
                let maxBytes = manifest.hotUpdateMaxBytes ?? min(140 * 1024 * 1024, max(20 * 1024 * 1024, manifest.fullArchive.size * 60 / 100))

                if diff.changedFiles.count <= maxFiles && diff.totalDownloadBytes <= maxBytes {
                    try await performHotUpdate(
                        manifest: manifest,
                        filesManifest: filesManifest,
                        diff: diff,
                        paths: paths,
                        baseURL: base,
                        onProgress: onProgress
                    )
                    return .hotUpdate
                }
            }
        }

        let mode: RuntimeUpdateMode = hasManagedRuntime ? .fullUpdate : .fullInstall
        try await performFullArchiveInstall(
            manifest: manifest,
            mode: mode,
            paths: paths,
            baseURL: base,
            onProgress: onProgress
        )
        return mode
    }

    // MARK: - File-Level Hot Update Implementation

    private struct RuntimeDelta {
        let changedFiles: [RuntimeFilesManifest.Entry]
        let changedSymlinks: [RuntimeFilesManifest.Entry]
        let removedRelativePaths: [String]
        let totalDownloadBytes: Int64
    }

    private func fetchFilesManifest(ref: RuntimeManifest.FilesManifestRef, baseURL: String) async throws -> RuntimeFilesManifest {
        let resolvedURL = try Self.resolveURL(ref.url, baseURL: baseURL)
        let data = try await fetchData(from: resolvedURL)
        let actualHash = Self.sha256Hex(of: data)
        if !ref.sha256.isEmpty && actualHash.lowercased() != ref.sha256.lowercased() {
            throw RuntimeUpdaterError.checksumMismatch(file: "files.json", expected: ref.sha256, actual: actualHash)
        }
        return try JSONDecoder().decode(RuntimeFilesManifest.self, from: data)
    }

    private func computeDelta(
        localRuntimeDir: URL,
        remoteManifest: RuntimeFilesManifest,
        onProgress: @escaping @Sendable (RuntimeUpdateProgress) -> Void
    ) throws -> RuntimeDelta {
        let fm = FileManager.default
        var remotePathSet = Set<String>()
        var changedFiles: [RuntimeFilesManifest.Entry] = []
        var changedSymlinks: [RuntimeFilesManifest.Entry] = []
        var totalDownloadBytes: Int64 = 0

        let totalCount = max(1, remoteManifest.files.count)
        for (idx, entry) in remoteManifest.files.enumerated() {
            try Task.checkCancellation()
            let relPath = try Self.validateRelativePath(entry.path)
            remotePathSet.insert(relPath)

            if idx % 200 == 0 {
                let frac = 0.05 + 0.10 * (Double(idx) / Double(totalCount))
                onProgress(RuntimeUpdateProgress(
                    mode: .hotUpdate,
                    fraction: frac,
                    title: "正在校验本地文件哈希...",
                    detail: "已比对 \(idx)/\(remoteManifest.files.count) 个文件"
                ))
            }

            let localURL = localRuntimeDir.appendingPathComponent(relPath)
            if let symlinkTarget = entry.symlink {
                let currentTarget = try? fm.destinationOfSymbolicLink(atPath: localURL.path)
                if currentTarget != symlinkTarget {
                    changedSymlinks.append(entry)
                }
                continue
            }

            guard let expectedHash = entry.sha256?.lowercased(), !expectedHash.isEmpty else {
                continue
            }

            var needsDownload = true
            if let attrs = try? fm.attributesOfItem(atPath: localURL.path),
               attrs[.type] as? FileAttributeType == .typeRegular {
                let localSize = (attrs[.size] as? NSNumber)?.int64Value
                if entry.size == nil || localSize == entry.size {
                    if let actualHash = try? Self.sha256Hex(ofFileAt: localURL),
                       actualHash.lowercased() == expectedHash {
                        needsDownload = false
                    }
                }
            }

            if needsDownload {
                changedFiles.append(entry)
                totalDownloadBytes += entry.compressedSize ?? entry.size ?? 0
            }
        }

        // Collect local files no longer present in remote manifest (excluding launcher metadata files)
        let ignoredLocalFiles: Set<String> = ["version.json", ".runtime-files.json"]
        var removed: [String] = []
        if let enumerator = fm.enumerator(
            at: localRuntimeDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) {
            let rootPath = localRuntimeDir.standardizedFileURL.path
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true || values?.isSymbolicLink == true else { continue }
                let fullPath = fileURL.standardizedFileURL.path
                guard fullPath.hasPrefix(rootPath + "/") else { continue }
                let rel = String(fullPath.dropFirst(rootPath.count + 1))
                if ignoredLocalFiles.contains(rel) { continue }
                if !remotePathSet.contains(rel) {
                    removed.append(rel)
                }
            }
        }

        return RuntimeDelta(
            changedFiles: changedFiles,
            changedSymlinks: changedSymlinks,
            removedRelativePaths: removed,
            totalDownloadBytes: totalDownloadBytes
        )
    }

    private func performHotUpdate(
        manifest: RuntimeManifest,
        filesManifest: RuntimeFilesManifest,
        diff: RuntimeDelta,
        paths: ContainerPaths,
        baseURL: String,
        onProgress: @escaping @Sendable (RuntimeUpdateProgress) -> Void
    ) async throws {
        let fm = FileManager.default
        let stagingDir = paths.downloadsCacheURL.appendingPathComponent("hotfix-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let totalFiles = diff.changedFiles.count
        let totalBytesText = Self.formatBytes(diff.totalDownloadBytes)

        if totalFiles > 0 {
            onProgress(RuntimeUpdateProgress(
                mode: .hotUpdate,
                fraction: 0.16,
                title: "正在热更新 \(totalFiles) 个变动文件（共 \(totalBytesText)）...",
                detail: "并发下载并逐一校验 SHA-256"
            ))

            // Bounded-concurrency download loop (3 concurrent streams over shared HTTP/2 session)
            let maxConcurrency = 3
            let completed = LockedCounter()
            try await withThrowingTaskGroup(of: Void.self) { group in
                var nextIdx = 0

                func addOne(_ entry: RuntimeFilesManifest.Entry) {
                    group.addTask { [self] in
                        try Task.checkCancellation()
                        let relPath = try Self.validateRelativePath(entry.path)
                        guard let expectedHash = entry.sha256?.lowercased(), !expectedHash.isEmpty else {
                            throw RuntimeUpdaterError.invalidManifest("文件缺少 sha256: \(relPath)")
                        }
                        let objRel = entry.object ?? "objects/\(expectedHash).gz"
                        let objURL = try Self.resolveURL(objRel, baseURL: baseURL)

                        let gzFile = stagingDir.appendingPathComponent("dl-\(UUID().uuidString).gz")
                        let outFile = stagingDir.appendingPathComponent("files").appendingPathComponent(relPath)
                        try FileManager.default.createDirectory(at: outFile.deletingLastPathComponent(), withIntermediateDirectories: true)

                        try await self.downloadFile(from: objURL, to: gzFile, label: relPath, onByteProgress: nil)
                        defer { try? FileManager.default.removeItem(at: gzFile) }

                        if objRel.hasSuffix(".gz") {
                            try Self.gunzipFile(from: gzFile, to: outFile)
                        } else {
                            try FileManager.default.moveItem(at: gzFile, to: outFile)
                        }

                        let actualHash = try Self.sha256Hex(ofFileAt: outFile)
                        guard actualHash.lowercased() == expectedHash else {
                            throw RuntimeUpdaterError.checksumMismatch(file: relPath, expected: expectedHash, actual: actualHash)
                        }

                        let done = completed.increment()
                        let frac = 0.16 + 0.68 * (Double(done) / Double(max(1, totalFiles)))
                        onProgress(RuntimeUpdateProgress(
                            mode: .hotUpdate,
                            fraction: frac,
                            title: "正在热更新变动文件 (\(done)/\(totalFiles))",
                            detail: "\(relPath) · SHA-256 校验通过"
                        ))
                    }
                }

                while nextIdx < min(maxConcurrency, diff.changedFiles.count) {
                    addOne(diff.changedFiles[nextIdx])
                    nextIdx += 1
                }
                while try await group.next() != nil {
                    if nextIdx < diff.changedFiles.count {
                        addOne(diff.changedFiles[nextIdx])
                        nextIdx += 1
                    }
                }
            }
        }

        // All files downloaded & SHA-256 verified — now apply atomically into managedRuntimeURL
        onProgress(RuntimeUpdateProgress(
            mode: .hotUpdate,
            fraction: 0.88,
            title: "正在安全写入变动文件...",
            detail: "替换 \(diff.changedFiles.count) 个文件，清理 \(diff.removedRelativePaths.count) 个旧文件"
        ))

        let stagedFilesRoot = stagingDir.appendingPathComponent("files", isDirectory: true)
        for entry in diff.changedFiles {
            let relPath = try Self.validateRelativePath(entry.path)
            let src = stagedFilesRoot.appendingPathComponent(relPath)
            let dst = paths.managedRuntimeURL.appendingPathComponent(relPath)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dst.path) || (try? fm.attributesOfItem(atPath: dst.path)) != nil {
                try fm.removeItem(at: dst)
            }
            try fm.moveItem(at: src, to: dst)
            if let mode = entry.mode {
                try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: dst.path)
            }
        }

        for entry in diff.changedSymlinks {
            guard let target = entry.symlink else { continue }
            let relPath = try Self.validateRelativePath(entry.path)
            let dst = paths.managedRuntimeURL.appendingPathComponent(relPath)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dst.path) || (try? fm.attributesOfItem(atPath: dst.path)) != nil {
                try? fm.removeItem(at: dst)
            }
            try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: target)
        }

        for relPath in diff.removedRelativePaths {
            let dst = paths.managedRuntimeURL.appendingPathComponent(relPath)
            try? fm.removeItem(at: dst)
        }

        try verifyInstalledRuntime(at: paths.managedRuntimeURL)
        try writeLocalMetadata(version: manifest.version, mode: .hotUpdate, filesManifest: filesManifest, paths: paths)

        onProgress(RuntimeUpdateProgress(
            mode: .hotUpdate,
            fraction: 0.95,
            title: "热更新文件写入完成",
            detail: "准备同步容器系统库..."
        ))
    }

    // MARK: - Full Archive (.tar.xz) Download & Atomic Swap

    private func performFullArchiveInstall(
        manifest: RuntimeManifest,
        mode: RuntimeUpdateMode,
        paths: ContainerPaths,
        baseURL: String,
        onProgress: @escaping @Sendable (RuntimeUpdateProgress) -> Void
    ) async throws {
        let fm = FileManager.default
        let archiveURL = try Self.resolveURL(manifest.fullArchive.url, baseURL: baseURL)
        let localArchive = paths.downloadsCacheURL.appendingPathComponent("runtime-\(manifest.version).tar.xz")
        try? fm.removeItem(at: localArchive)
        defer { try? fm.removeItem(at: localArchive) }

        let expectedTotal = manifest.fullArchive.size
        onProgress(RuntimeUpdateProgress(
            mode: mode,
            fraction: 0.05,
            title: "正在下载 Val-Wine 运行时 Vw \(manifest.version)...",
            detail: "全量压缩包（\(Self.formatBytes(expectedTotal))）"
        ))

        let startTime = Date()
        try await downloadFile(from: archiveURL, to: localArchive) { written, total in
            let denom = total > 0 ? total : max(1, expectedTotal)
            let ratio = min(1.0, Double(written) / Double(denom))
            let elapsed = max(0.2, Date().timeIntervalSince(startTime))
            let speed = Double(written) / elapsed
            let detail = "\(Self.formatBytes(written)) / \(Self.formatBytes(denom)) · \(Self.formatBytes(Int64(speed)))/s"
            onProgress(RuntimeUpdateProgress(
                mode: mode,
                fraction: 0.05 + 0.65 * ratio,
                title: "正在下载运行时 Vw \(manifest.version)...",
                detail: detail
            ))
        }

        onProgress(RuntimeUpdateProgress(
            mode: mode,
            fraction: 0.72,
            title: "正在校验全量包完整性 (SHA-256)...",
            detail: localArchive.lastPathComponent
        ))
        let actualHash = try Self.sha256Hex(ofFileAt: localArchive)
        if !manifest.fullArchive.sha256.isEmpty && actualHash.lowercased() != manifest.fullArchive.sha256.lowercased() {
            throw RuntimeUpdaterError.checksumMismatch(
                file: localArchive.lastPathComponent,
                expected: manifest.fullArchive.sha256,
                actual: actualHash
            )
        }

        onProgress(RuntimeUpdateProgress(
            mode: mode,
            fraction: 0.78,
            title: "正在解压运行时压缩包...",
            detail: "使用 macOS 原生 tar 解压到临时目录"
        ))

        let stagingRoot = paths.rootURL.appendingPathComponent("runtime.staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        var cleanupStaging = true
        defer {
            if cleanupStaging {
                try? fm.removeItem(at: stagingRoot)
            }
        }

        try Self.extractTarArchive(archive: localArchive, destination: stagingRoot)

        // Support both flat archive (bin/wine at root) and single top-level folder archive (runtime/bin/wine)
        let candidateRuntimeDir: URL
        if fm.isExecutableFile(atPath: stagingRoot.appendingPathComponent("bin/wine").path) {
            candidateRuntimeDir = stagingRoot
        } else if let subdirs = try? fm.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]),
                  let nested = subdirs.first(where: { fm.isExecutableFile(atPath: $0.appendingPathComponent("bin/wine").path) }) {
            candidateRuntimeDir = nested
        } else {
            throw RuntimeUpdaterError.verificationFailed("解压后未找到可执行文件 bin/wine")
        }

        try verifyInstalledRuntime(at: candidateRuntimeDir)

        onProgress(RuntimeUpdateProgress(
            mode: mode,
            fraction: 0.90,
            title: "正在原子切换运行时目录...",
            detail: "保留您的游戏本体与容器配置"
        ))

        let targetDir = paths.managedRuntimeURL
        let backupDir = paths.rootURL.appendingPathComponent("runtime.backup-\(UUID().uuidString)", isDirectory: true)
        var movedOldToBackup = false

        do {
            if fm.fileExists(atPath: targetDir.path) {
                try fm.moveItem(at: targetDir, to: backupDir)
                movedOldToBackup = true
            }
            try fm.moveItem(at: candidateRuntimeDir, to: targetDir)
            if candidateRuntimeDir == stagingRoot {
                cleanupStaging = false
            }
            if movedOldToBackup {
                try? fm.removeItem(at: backupDir)
            }
        } catch {
            // Roll back immediately if atomic swap fails
            if movedOldToBackup && !fm.fileExists(atPath: targetDir.path) {
                try? fm.moveItem(at: backupDir, to: targetDir)
            }
            throw error
        }

        // Fetch files.json if available to seed local metadata for future hot updates
        var filesManifest: RuntimeFilesManifest? = nil
        if let filesRef = manifest.filesManifest {
            filesManifest = try? await fetchFilesManifest(ref: filesRef, baseURL: baseURL)
        }
        try writeLocalMetadata(version: manifest.version, mode: mode, filesManifest: filesManifest, paths: paths)

        onProgress(RuntimeUpdateProgress(
            mode: mode,
            fraction: 0.95,
            title: "运行时 Vw \(manifest.version) 解压就绪",
            detail: "准备同步容器系统库..."
        ))
    }

    // MARK: - Launcher App Self-Update (Download ZIP -> SHA-256 -> ditto -> codesign verify -> Atomic Swap & Relaunch)

    func downloadAndStageLauncherUpdate(
        info: RuntimeManifest.LauncherLatestInfo,
        paths: ContainerPaths,
        baseURLString: String? = nil,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard currentAppURL.pathExtension.lowercased() == "app" else {
            throw RuntimeUpdaterError.unsupportedInstallLocation("当前不是从 .app 应用包运行，请从 GitHub Releases 手动下载新版 Val-Wine.app。")
        }
        if currentAppURL.path.hasPrefix("/Volumes/") {
            throw RuntimeUpdaterError.unsupportedInstallLocation("当前正从 DMG 镜像直接运行，请先将 Val-Wine.app 拖入「应用程序」文件夹后再执行自动更新。")
        }
        let parentDir = currentAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw RuntimeUpdaterError.unsupportedInstallLocation("没有写入权限替换 \(currentAppURL.path)，请手动下载新版覆盖安装。")
        }

        guard let rawArchive = info.archiveURL, !rawArchive.isEmpty else {
            throw RuntimeUpdaterError.invalidManifest("云端清单未提供启动器直链，请点击右侧链接前往 GitHub Releases 下载。")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: paths.downloadsCacheURL, withIntermediateDirectories: true)

        let base = Self.normalizedBaseURL(baseURLString)
        let archiveURL = try Self.resolveURL(rawArchive, baseURL: base)
        let localZip = paths.downloadsCacheURL.appendingPathComponent("Val-Wine-launcher-\(info.version).zip")
        try? fm.removeItem(at: localZip)
        defer { try? fm.removeItem(at: localZip) }

        let expectedSize = info.size ?? 0
        onProgress(0.05, "正在下载启动器 L \(info.version)...")
        let startTime = Date()
        try await downloadFile(from: archiveURL, to: localZip) { written, total in
            let denom = total > 0 ? total : max(1, expectedSize)
            let ratio = min(1.0, Double(written) / Double(denom))
            let elapsed = max(0.2, Date().timeIntervalSince(startTime))
            let speed = Double(written) / elapsed
            onProgress(0.05 + 0.65 * ratio, "\(Self.formatBytes(written)) / \(Self.formatBytes(denom)) · \(Self.formatBytes(Int64(speed)))/s")
        }

        onProgress(0.75, "正在校验启动器压缩包 SHA-256...")
        if let expectedHash = info.sha256, !expectedHash.isEmpty {
            let actualHash = try Self.sha256Hex(ofFileAt: localZip)
            guard actualHash.lowercased() == expectedHash.lowercased() else {
                throw RuntimeUpdaterError.checksumMismatch(file: localZip.lastPathComponent, expected: expectedHash, actual: actualHash)
            }
        }

        onProgress(0.82, "正在解压新版 Val-Wine.app（保留完整代码签名）...")
        let stagingDir = paths.downloadsCacheURL.appendingPathComponent("launcher-stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let dittoProc = Process()
        dittoProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        dittoProc.arguments = ["-x", "-k", localZip.path, stagingDir.path]
        let errPipe = Pipe()
        dittoProc.standardOutput = FileHandle.nullDevice
        dittoProc.standardError = errPipe
        try dittoProc.run()
        dittoProc.waitUntilExit()
        guard dittoProc.terminationStatus == 0 else {
            try? fm.removeItem(at: stagingDir)
            let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "ditto 解压失败"
            throw RuntimeUpdaterError.extractionFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        guard let stagedApp = Self.findAppBundle(in: stagingDir),
              fm.isExecutableFile(atPath: stagedApp.appendingPathComponent("Contents/MacOS/Val-Wine").path) else {
            try? fm.removeItem(at: stagingDir)
            throw RuntimeUpdaterError.verificationFailed("压缩包内未找到有效的 Val-Wine.app")
        }

        // Remove any quarantine attribute before verifying signature
        let xattrProc = Process()
        xattrProc.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattrProc.arguments = ["-dr", "com.apple.quarantine", stagedApp.path]
        xattrProc.standardOutput = FileHandle.nullDevice
        xattrProc.standardError = FileHandle.nullDevice
        try? xattrProc.run()
        xattrProc.waitUntilExit()

        onProgress(0.92, "正在校验新版应用代码签名...")
        let verifyProc = Process()
        verifyProc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verifyProc.arguments = ["--verify", "--deep", "--strict", stagedApp.path]
        let verifyErr = Pipe()
        verifyProc.standardOutput = FileHandle.nullDevice
        verifyProc.standardError = verifyErr
        try verifyProc.run()
        verifyProc.waitUntilExit()
        guard verifyProc.terminationStatus == 0 else {
            try? fm.removeItem(at: stagingDir)
            let msg = String(data: verifyErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "codesign 校验未通过"
            throw RuntimeUpdaterError.verificationFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        onProgress(1.0, "校验通过，正在原子替换并重启 Val-Wine L \(info.version)...")
        return stagedApp
    }

    static func scheduleAtomicSelfReplaceAndRelaunch(stagedApp: URL, targetApp: URL) throws {
        let stagingParent = stagedApp.deletingLastPathComponent()
        let helperScript = FileManager.default.temporaryDirectory
            .appendingPathComponent("valwine-selfupdate-\(UUID().uuidString).sh")
        let pid = ProcessInfo.processInfo.processIdentifier

        func shQuote(_ s: String) -> String {
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        let script = """
        #!/bin/bash
        set -euo pipefail
        OLD_PID=\(pid)
        TARGET=\(shQuote(targetApp.path))
        STAGED=\(shQuote(stagedApp.path))
        STAGE_DIR=\(shQuote(stagingParent.path))
        BACKUP="${TARGET}.old-\(UUID().uuidString)"

        # Wait up to 3s for old process to exit cleanly, then force terminate so no zombie/duplicate remains
        for _ in $(seq 1 30); do
            if ! kill -0 "$OLD_PID" 2>/dev/null; then
                break
            fi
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

        if [ -e "$TARGET" ]; then
            mv "$TARGET" "$BACKUP"
        fi
        if mv "$STAGED" "$TARGET"; then
            rm -rf "$BACKUP" "$STAGE_DIR"
            /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
            sleep 0.2
            /usr/bin/open "$TARGET"
        else
            if [ -e "$BACKUP" ] && [ ! -e "$TARGET" ]; then
                mv "$BACKUP" "$TARGET" || true
            fi
            rm -rf "$STAGE_DIR"
        fi
        rm -f "$0"
        """

        try script.write(to: helperScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperScript.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [helperScript.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private static func findAppBundle(in dir: URL) -> URL? {
        let direct = dir.appendingPathComponent("Val-Wine.app")
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return items.first(where: { $0.pathExtension.lowercased() == "app" })
    }

    // MARK: - Verification & Metadata

    private func verifyInstalledRuntime(at dir: URL) throws {
        let fm = FileManager.default
        let wine = dir.appendingPathComponent("bin/wine")
        let wineserver = dir.appendingPathComponent("bin/wineserver")
        guard fm.isExecutableFile(atPath: wine.path) else {
            throw RuntimeUpdaterError.verificationFailed("缺少可执行文件 bin/wine")
        }
        guard fm.isExecutableFile(atPath: wineserver.path) else {
            throw RuntimeUpdaterError.verificationFailed("缺少可执行文件 bin/wineserver")
        }
    }

    private func writeLocalMetadata(
        version: String,
        mode: RuntimeUpdateMode,
        filesManifest: RuntimeFilesManifest?,
        paths: ContainerPaths
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let iso = ISO8601DateFormatter().string(from: Date())
        let meta = LocalRuntimeVersion(version: version, installedAt: iso, updateMode: mode.rawValue)
        let metaData = try encoder.encode(meta)
        try metaData.write(to: paths.runtimeVersionURL, options: .atomic)

        if let filesManifest {
            let filesData = try encoder.encode(filesManifest)
            let filesCacheURL = paths.managedRuntimeURL.appendingPathComponent(".runtime-files.json")
            try? filesData.write(to: filesCacheURL, options: .atomic)
        }
    }

    // MARK: - Networking & Archive Helpers

    private static func isRetryableNetworkError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if case RuntimeUpdaterError.cancelled = error { return false }
        if case let RuntimeUpdaterError.httpError(code, _) = error {
            return code == 429 || (500...599).contains(code)
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorCannotFindHost,
                 NSURLErrorDNSLookupFailed,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorResourceUnavailable,
                 NSURLErrorSecureConnectionFailed:
                return true
            default:
                return false
            }
        }
        return false
    }

    private func fetchData(from url: URL, maxAttempts: Int = 3) async throws -> Data {
        var lastError: Error?
        for attempt in 1...max(1, maxAttempts) {
            try Task.checkCancellation()
            do {
                var req = URLRequest(url: url)
                req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                req.timeoutInterval = 60
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw RuntimeUpdaterError.httpError(http.statusCode, url.absoluteString)
                }
                return data
            } catch {
                lastError = error
                if attempt < maxAttempts && Self.isRetryableNetworkError(error) {
                    let delayNs = UInt64(1 << (attempt - 1)) * 1_000_000_000
                    try await Task.sleep(nanoseconds: delayNs)
                    continue
                }
                throw error
            }
        }
        throw lastError ?? RuntimeUpdaterError.invalidURL(url.absoluteString)
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        label: String? = nil,
        maxAttempts: Int = 3,
        onByteProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws {
        let displayName = label ?? destination.lastPathComponent
        var lastError: Error?

        for attempt in 1...max(1, maxAttempts) {
            try Task.checkCancellation()
            do {
                let tempURL = try await downloadHub.download(from: url, onProgress: onByteProgress)
                let fm = FileManager.default
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destination.path) {
                    try fm.removeItem(at: destination)
                }
                try fm.moveItem(at: tempURL, to: destination)
                return
            } catch {
                lastError = error
                if attempt < maxAttempts && Self.isRetryableNetworkError(error) {
                    let delayNs = UInt64(1 << (attempt - 1)) * 1_000_000_000
                    try await Task.sleep(nanoseconds: delayNs)
                    continue
                }
                if case RuntimeUpdaterError.cancelled = error { throw error }
                if error is CancellationError { throw RuntimeUpdaterError.cancelled }
                if maxAttempts > 1 && Self.isRetryableNetworkError(error) {
                    throw RuntimeUpdaterError.downloadFailed(
                        file: displayName,
                        attempts: attempt,
                        reason: error.localizedDescription
                    )
                }
                throw error
            }
        }
        throw lastError ?? RuntimeUpdaterError.downloadFailed(file: displayName, attempts: maxAttempts, reason: "未知网络错误")
    }

    private static func extractTarArchive(archive: URL, destination: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-xJf", archive.path, "-C", destination.path]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "未知错误"
            throw RuntimeUpdaterError.extractionFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func gunzipFile(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            try fm.removeItem(at: dst)
        }
        fm.createFile(atPath: dst.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: dst)
        defer { try? outHandle.close() }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        proc.arguments = ["-c", src.path]
        let errPipe = Pipe()
        proc.standardOutput = outHandle
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "gunzip 失败"
            throw RuntimeUpdaterError.extractionFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func validateRelativePath(_ raw: String) throws -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.isEmpty,
              !normalized.hasPrefix("/"),
              !normalized.contains("\0") else {
            throw RuntimeUpdaterError.unsafePath(raw)
        }
        let parts = normalized.split(separator: "/")
        for part in parts {
            if part == "." || part == ".." {
                throw RuntimeUpdaterError.unsafePath(raw)
            }
        }
        return parts.joined(separator: "/")
    }

    static func normalizedBaseURL(_ raw: String?) -> String {
        let str = (raw?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultBaseURL
        return str.hasSuffix("/") ? String(str.dropLast()) : str
    }

    static func resolveURL(_ raw: String, baseURL: String) throws -> URL {
        if raw.hasPrefix("https://") || raw.hasPrefix("http://") {
            guard let u = URL(string: raw) else { throw RuntimeUpdaterError.invalidURL(raw) }
            return u
        }
        let trimmed = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        let joined = "\(baseURL)/\(trimmed)"
        guard let u = URL(string: joined) else { throw RuntimeUpdaterError.invalidURL(joined) }
        return u
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

// MARK: - Thread-Safe Counter & Download Delegate

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

private final class SharedDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private final class Entry {
        let onProgress: (@Sendable (Int64, Int64) -> Void)?
        var continuation: CheckedContinuation<URL, Error>?
        weak var task: URLSessionDownloadTask?
        var resumed = false

        init(onProgress: (@Sendable (Int64, Int64) -> Void)?) {
            self.onProgress = onProgress
        }
    }

    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.httpAdditionalHeaders = ["User-Agent": "Val-Wine-Launcher/1.0"]
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    func download(from url: URL, onProgress: (@Sendable (Int64, Int64) -> Void)?) async throws -> URL {
        let entry = Entry(onProgress: onProgress)
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.timeoutInterval = 60
        let task = session.downloadTask(with: req)
        let taskId = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                entry.continuation = continuation
                entry.task = task
                entries[taskId] = entry
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(taskId: Int, with result: Result<URL, Error>) {
        lock.lock()
        guard let entry = entries.removeValue(forKey: taskId), !entry.resumed else {
            lock.unlock()
            return
        }
        entry.resumed = true
        let cont = entry.continuation
        entry.continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let cb = entries[downloadTask.taskIdentifier]?.onProgress
        lock.unlock()
        cb?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let taskId = downloadTask.taskIdentifier
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(taskId: taskId, with: .failure(RuntimeUpdaterError.httpError(http.statusCode, downloadTask.originalRequest?.url?.absoluteString ?? "")))
            return
        }
        let preserved = FileManager.default.temporaryDirectory.appendingPathComponent("valwine-dl-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: preserved)
            finish(taskId: taskId, with: .success(preserved))
        } catch {
            finish(taskId: taskId, with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let taskId = task.taskIdentifier
        if (error as NSError).code == NSURLErrorCancelled {
            finish(taskId: taskId, with: .failure(RuntimeUpdaterError.cancelled))
        } else {
            finish(taskId: taskId, with: .failure(error))
        }
    }
}
