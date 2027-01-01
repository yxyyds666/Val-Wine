import Darwin
import Foundation

enum StorageMigrationMode: String, CaseIterable, Equatable, Sendable {
    case fullContainer
    case gamesOnly

    var displayName: String {
        switch self {
        case .fullContainer: return "整套容器迁移"
        case .gamesOnly: return "仅迁移游戏库 (D: 盘)"
        }
    }
}

struct VolumeInspection: Equatable, Sendable {
    let mountPoint: String
    let volumeName: String
    let fsType: String
    let formatDisplayName: String
    let isCaseSensitive: Bool
    let isReadOnly: Bool
    let supportsSymlinks: Bool
    let isExternal: Bool
    let availableBytes: Int64

    var canHostFullContainer: Bool {
        !isReadOnly && supportsSymlinks && (fsType == "apfs" || fsType == "hfs") && !isCaseSensitive
    }

    var canHostGamesOnly: Bool {
        !isReadOnly && (fsType == "apfs" || fsType == "hfs" || fsType == "exfat") && !isCaseSensitive
    }

    func blockingReason(for mode: StorageMigrationMode) -> String? {
        if isReadOnly {
            return "目标磁盘「\(volumeName)」当前为只读（\(formatDisplayName)），无法写入数据。若是 NTFS 盘请格式化为 APFS 或 ExFAT。"
        }
        if isCaseSensitive {
            return "目标磁盘「\(volumeName)」是区分大小写的 \(formatDisplayName)，可能导致 Windows 游戏路径冲突，请使用不区分大小写的 APFS。"
        }
        switch mode {
        case .fullContainer:
            if !canHostFullContainer {
                if fsType == "exfat" || fsType == "msdos" {
                    return "目标磁盘「\(volumeName)」格式为 \(formatDisplayName)，不支持 Wine 系统盘所需的符号链接。可改用「仅迁移游戏库 (D: 盘)」（无需格式化，可省约 90% 空间），或在磁盘工具格式化为 APFS（不区分大小写）。"
                }
                return "目标磁盘「\(volumeName)」格式为 \(formatDisplayName)，不支持整套容器迁移，请使用不区分大小写的 APFS 或 Mac OS 扩展（日志式）分区。"
            }
            return nil
        case .gamesOnly:
            if !canHostGamesOnly {
                if fsType == "msdos" {
                    return "目标磁盘「\(volumeName)」格式为 FAT32，不支持大于 4GB 的游戏单文件，请格式化为 APFS 或 ExFAT。"
                }
                return "目标磁盘「\(volumeName)」格式为 \(formatDisplayName)，暂不支持作为游戏库存储盘，请使用 APFS、HFS+ 或 ExFAT。"
            }
            return nil
        }
    }
}

struct StorageUsageSummary: Equatable, Sendable {
    let prefixBytes: Int64
    let gamesBytes: Int64
    let runtimeBytes: Int64
    let otherBytes: Int64

    var totalBytes: Int64 {
        prefixBytes + gamesBytes + runtimeBytes + otherBytes
    }
}

struct StorageMigrationProgress: Equatable, Sendable {
    let fraction: Double
    let phaseTitle: String
    let detail: String
    let copiedBytes: Int64
    let totalBytes: Int64
}

struct ExistingExternalInspection: Equatable, Sendable {
    let detectedMode: StorageMigrationMode
    let targetURL: URL
    let volume: VolumeInspection
    let summaryText: String
}

enum StorageMigrationError: LocalizedError {
    case invalidDestination(String)
    case incompatibleVolume(String)
    case insufficientSpace(requiredBytes: Int64, availableBytes: Int64)
    case copyFailed(String)
    case verificationFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidDestination(let msg): return msg
        case .incompatibleVolume(let msg): return msg
        case .insufficientSpace(let req, let avail):
            return "目标磁盘空间不足：至少需要 \(StorageMigrationManager.formatBytes(req))，当前可用 \(StorageMigrationManager.formatBytes(avail))。"
        case .copyFailed(let msg): return "迁移复制失败：\(msg)"
        case .verificationFailed(let msg): return "迁移完整性校验未通过（已安全保留原目录）：\(msg)"
        case .cancelled: return "已取消本次迁移（原容器与游戏数据完好无损）"
        }
    }
}

enum StorageMigrationManager {
    /// Inspect the macOS volume hosting `url` (falls back to nearest existing ancestor directory).
    static func inspectVolume(for url: URL) -> VolumeInspection? {
        let fm = FileManager.default
        var probe = url.standardizedFileURL
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }

        var st = statfs()
        guard statfs(probe.path, &st) == 0 else { return nil }

        let fsType = withUnsafePointer(to: &st.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) {
                String(cString: $0).lowercased()
            }
        }
        let mountPoint = withUnsafePointer(to: &st.f_mntonname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }

        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeSupportsCaseSensitiveNamesKey,
            .volumeIsReadOnlyKey,
            .volumeSupportsSymbolicLinksKey,
            .volumeIsInternalKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        let vals = try? probe.resourceValues(forKeys: keys)

        let volName = vals?.volumeName ?? URL(fileURLWithPath: mountPoint).lastPathComponent
        let isCaseSensitive = vals?.volumeSupportsCaseSensitiveNames ?? false
        let isReadOnly = (vals?.volumeIsReadOnly ?? false) || ((st.f_flags & UInt32(MNT_RDONLY)) != 0)
        let supportsSymlinks = vals?.volumeSupportsSymbolicLinks ?? (fsType == "apfs" || fsType == "hfs")
        let isInternal = vals?.volumeIsInternal ?? (mountPoint == "/")
        let avail: Int64 = {
            if let important = vals?.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let regular = vals?.volumeAvailableCapacity, regular > 0 {
                return Int64(regular)
            }
            return Int64(st.f_bavail) * Int64(st.f_bsize)
        }()

        let formatDisplay: String = {
            if let localized = vals?.volumeLocalizedFormatDescription, !localized.isEmpty {
                return localized
            }
            switch fsType {
            case "apfs": return isCaseSensitive ? "APFS (区分大小写)" : "APFS"
            case "hfs": return isCaseSensitive ? "Mac OS 扩展 (区分大小写)" : "Mac OS 扩展 (HFS+)"
            case "exfat": return "ExFAT"
            case "msdos": return "FAT32"
            case "ntfs": return "NTFS"
            default: return fsType.uppercased()
            }
        }()

        return VolumeInspection(
            mountPoint: mountPoint,
            volumeName: volName,
            fsType: fsType,
            formatDisplayName: formatDisplay,
            isCaseSensitive: isCaseSensitive,
            isReadOnly: isReadOnly,
            supportsSymlinks: supportsSymlinks,
            isExternal: !isInternal,
            availableBytes: avail
        )
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: max(0, bytes))
    }

    /// Computes logical file byte size of a directory without following symlinks (safe & fast).
    static func directoryLogicalBytes(at url: URL, excludingNames: Set<String> = []) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        var total: Int64 = 0
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }
        for case let fileURL as URL in enumerator {
            if !excludingNames.isEmpty && excludingNames.contains(fileURL.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
               vals.isRegularFile == true,
               vals.isSymbolicLink != true,
               let size = vals.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    static func computeUsageSummary(paths: ContainerPaths) -> StorageUsageSummary {
        let prefixBytes = directoryLogicalBytes(at: paths.prefixURL)
        let gamesBytes = directoryLogicalBytes(at: paths.gamesURL)
        let rtBytes = directoryLogicalBytes(at: paths.managedRuntimeURL)
            + directoryLogicalBytes(at: paths.managedFexRuntimeURL)
        let otherBytes = directoryLogicalBytes(at: paths.cacheURL)
            + directoryLogicalBytes(at: paths.logsURL)
            + directoryLogicalBytes(at: paths.backendsURL)
            + directoryLogicalBytes(at: paths.configURL)
        return StorageUsageSummary(
            prefixBytes: prefixBytes,
            gamesBytes: gamesBytes,
            runtimeBytes: rtBytes,
            otherBytes: otherBytes
        )
    }

    /// Detect whether a user-selected existing folder is a full Val-Wine container or a standalone games folder.
    static func inspectExistingDirectory(at url: URL) throws -> ExistingExternalInspection {
        let stdURL = url.standardizedFileURL
        guard let vol = inspectVolume(for: stdURL) else {
            throw StorageMigrationError.invalidDestination("无法识别所选目录所在的磁盘信息。")
        }

        let fm = FileManager.default
        let hasPrefix = fm.fileExists(atPath: stdURL.appendingPathComponent("prefix/system.reg").path)
        let hasRuntime = fm.fileExists(atPath: stdURL.appendingPathComponent("runtime/bin/wine").path)
        let hasState = fm.fileExists(atPath: stdURL.appendingPathComponent("config/state.json").path)

        if hasPrefix || hasRuntime || hasState {
            if let reason = vol.blockingReason(for: .fullContainer) {
                throw StorageMigrationError.incompatibleVolume(reason)
            }
            let tags = [
                hasPrefix ? "容器系统盘" : nil,
                hasRuntime ? "运行时" : nil,
                fm.fileExists(atPath: stdURL.appendingPathComponent("games").path) ? "游戏库" : nil
            ].compactMap { $0 }.joined(separator: " + ")
            return ExistingExternalInspection(
                detectedMode: .fullContainer,
                targetURL: stdURL,
                volume: vol,
                summaryText: "检测到整套 Val-Wine 容器（\(tags.isEmpty ? "配置目录" : tags) · \(vol.formatDisplayName)）"
            )
        }

        // Check if this looks like a games folder (contains VALORANT/ or game launcher executables)
        let hasValorantDir = fm.fileExists(atPath: stdURL.appendingPathComponent("VALORANT").path)
        let entries = (try? fm.contentsOfDirectory(atPath: stdURL.path)) ?? []
        let looksLikeGames = hasValorantDir || entries.contains { name in
            let low = name.lowercased()
            return low.contains("valorant") || low.contains("riot") || low.contains("live") || low.contains("aclos")
        }
        if looksLikeGames {
            if let reason = vol.blockingReason(for: .gamesOnly) {
                throw StorageMigrationError.incompatibleVolume(reason)
            }
            return ExistingExternalInspection(
                detectedMode: .gamesOnly,
                targetURL: stdURL,
                volume: vol,
                summaryText: "检测到游戏库目录（D: 盘 · \(vol.formatDisplayName)）"
            )
        }

        throw StorageMigrationError.invalidDestination("所选文件夹中未发现已有的 Val-Wine 容器（prefix / runtime / config）或游戏目录（VALORANT）。如需新建迁移，请点击上方的「迁移」按钮。")
    }

    /// Resolve the actual destination folder inside the user-picked parent directory.
    static func resolveTargetDirectory(parentURL: URL, mode: StorageMigrationMode) -> URL {
        let std = parentURL.standardizedFileURL
        let name = std.lastPathComponent
        switch mode {
        case .fullContainer:
            return (name == "Val-Wine") ? std : std.appendingPathComponent("Val-Wine", isDirectory: true)
        case .gamesOnly:
            return (name == "Val-Wine-Games" || name == "games")
                ? std
                : std.appendingPathComponent("Val-Wine-Games", isDirectory: true)
        }
    }

    /// Execute safe staged migration using macOS native /usr/bin/ditto with real-time progress reporting.
    static func migrate(
        currentPaths: ContainerPaths,
        targetURL: URL,
        mode: StorageMigrationMode,
        deleteSourceAfterSuccess: Bool,
        onProgress: @escaping @Sendable (StorageMigrationProgress) -> Void
    ) async throws -> StorageLocationConfig {
        let fm = FileManager.default
        let dstURL = targetURL.standardizedFileURL
        let dstParent = dstURL.deletingLastPathComponent()

        // Guard against picking /Volumes root directly
        if dstURL.path == "/Volumes" || dstParent.path == "/Volumes" && !fm.fileExists(atPath: dstURL.path) {
            throw StorageMigrationError.invalidDestination("请在外置硬盘内部选择目录，不能直接选 /Volumes 根目录。")
        }

        guard let vol = inspectVolume(for: dstParent) else {
            throw StorageMigrationError.invalidDestination("无法读取目标磁盘属性，请确认外置硬盘已正确连接。")
        }
        if let reason = vol.blockingReason(for: mode) {
            throw StorageMigrationError.incompatibleVolume(reason)
        }

        // Prevent source/destination overlap or cycle
        let srcCheckURL = (mode == .fullContainer) ? currentPaths.rootURL.standardizedFileURL : currentPaths.gamesURL.standardizedFileURL
        if dstURL.path == srcCheckURL.path {
            throw StorageMigrationError.invalidDestination("目标路径与当前存储目录相同，无需重复迁移。")
        }
        if dstURL.path.hasPrefix(srcCheckURL.path + "/") || srcCheckURL.path.hasPrefix(dstURL.path + "/") {
            throw StorageMigrationError.invalidDestination("目标路径与原目录存在父子包含关系，请选择其他独立目录。")
        }

        // Ensure target does not already contain non-empty data we might overwrite
        let defaultRoot = StorageLocationStore.defaultRootURL().standardizedFileURL.path
        let isMovingToDefaultRoot = (mode == .fullContainer && dstURL.path == defaultRoot)
        if fm.fileExists(atPath: dstURL.path) {
            let ignored: Set<String> = isMovingToDefaultRoot ? [".DS_Store", "storage.json"] : [".DS_Store"]
            let existing = (try? fm.contentsOfDirectory(atPath: dstURL.path))?.filter { !ignored.contains($0) } ?? []
            let nonEmptyExists: Bool = {
                if existing.isEmpty { return false }
                // Allow an empty auto-created VALORANT/ placeholder inside default local games/
                if mode == .gamesOnly && existing == ["VALORANT"] {
                    let valItems = (try? fm.contentsOfDirectory(atPath: dstURL.appendingPathComponent("VALORANT").path))?.filter { $0 != ".DS_Store" } ?? []
                    return !valItems.isEmpty
                }
                return true
            }()
            if nonEmptyExists {
                throw StorageMigrationError.invalidDestination("目标目录 \(dstURL.lastPathComponent) 已存在文件；若要直接使用它请点「关联已有外置目录」，或另选空白目录。")
            }
        }

        onProgress(StorageMigrationProgress(
            fraction: 0.02,
            phaseTitle: "正在统计待迁移数据大小...",
            detail: "源目录：\(srcCheckURL.path)",
            copiedBytes: 0,
            totalBytes: 0
        ))

        let excludeTopNames: Set<String> = ["storage.json", ".DS_Store"]
        let sourceBytes: Int64 = {
            switch mode {
            case .fullContainer:
                var total = directoryLogicalBytes(at: currentPaths.rootURL, excludingNames: excludeTopNames)
                if currentPaths.isCustomGames {
                    total += directoryLogicalBytes(at: currentPaths.gamesURL)
                }
                return total
            case .gamesOnly:
                return directoryLogicalBytes(at: currentPaths.gamesURL)
            }
        }()

        // Require 10% + 512MB safety margin
        let requiredBytes = Int64(Double(sourceBytes) * 1.1) + 512 * 1024 * 1024
        if vol.availableBytes < requiredBytes {
            throw StorageMigrationError.insufficientSpace(requiredBytes: requiredBytes, availableBytes: vol.availableBytes)
        }

        try fm.createDirectory(at: dstParent, withIntermediateDirectories: true)
        let stagingURL = dstParent.appendingPathComponent(".Val-Wine-migrating-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? fm.removeItem(at: stagingURL)
        try fm.createDirectory(at: stagingURL, withIntermediateDirectories: true)

        do {
            // Build list of (src, dst) ditto copy tasks
            var copyJobs: [(URL, URL, String)] = []
            switch mode {
            case .fullContainer:
                let topItems = (try? fm.contentsOfDirectory(at: currentPaths.rootURL, includingPropertiesForKeys: nil)) ?? []
                for item in topItems {
                    let name = item.lastPathComponent
                    if excludeTopNames.contains(name) || name.hasPrefix(".Val-Wine-migrating-") || name.hasPrefix(".runtime-fex-staging-") {
                        continue
                    }
                    // Skip stale local games/ if external games are being consolidated from customGamesPath
                    if name == "games" && currentPaths.isCustomGames {
                        continue
                    }
                    copyJobs.append((item, stagingURL.appendingPathComponent(name), name))
                }
                if currentPaths.isCustomGames && fm.fileExists(atPath: currentPaths.gamesURL.path) {
                    copyJobs.append((currentPaths.gamesURL, stagingURL.appendingPathComponent("games", isDirectory: true), "games"))
                }
            case .gamesOnly:
                if fm.fileExists(atPath: currentPaths.gamesURL.path) {
                    let gameItems = (try? fm.contentsOfDirectory(at: currentPaths.gamesURL, includingPropertiesForKeys: nil)) ?? []
                    for item in gameItems where item.lastPathComponent != ".DS_Store" {
                        copyJobs.append((item, stagingURL.appendingPathComponent(item.lastPathComponent), item.lastPathComponent))
                    }
                }
            }

            // Progress polling task during ditto copy
            let totalForProgress = max(sourceBytes, 1)
            let progressTask = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    if Task.isCancelled { break }
                    let copied = Self.directoryLogicalBytes(at: stagingURL)
                    let rawFrac = Double(copied) / Double(totalForProgress)
                    let frac = min(0.90, max(0.05, 0.05 + rawFrac * 0.85))
                    onProgress(StorageMigrationProgress(
                        fraction: frac,
                        phaseTitle: "正在复制到 \(vol.volumeName)（\(vol.formatDisplayName)）...",
                        detail: "已复制 \(Self.formatBytes(copied)) / \(Self.formatBytes(sourceBytes))",
                        copiedBytes: copied,
                        totalBytes: sourceBytes
                    ))
                }
            }
            defer { progressTask.cancel() }

            for (src, dst, label) in copyJobs {
                if Task.isCancelled {
                    throw StorageMigrationError.cancelled
                }
                onProgress(StorageMigrationProgress(
                    fraction: 0.05,
                    phaseTitle: "正在复制 \(label) 到 \(vol.volumeName)...",
                    detail: "保留全部文件与链接结构（共 \(Self.formatBytes(sourceBytes))）",
                    copiedBytes: Self.directoryLogicalBytes(at: stagingURL),
                    totalBytes: sourceBytes
                ))
                try await runDittoCopy(src: src, dst: dst)
            }
            progressTask.cancel()

            if Task.isCancelled {
                throw StorageMigrationError.cancelled
            }

            // Integrity verification before switching pointer
            onProgress(StorageMigrationProgress(
                fraction: 0.93,
                phaseTitle: "正在核验迁移数据完整性...",
                detail: "校验关键容器文件与总大小",
                copiedBytes: sourceBytes,
                totalBytes: sourceBytes
            ))

            if mode == .fullContainer {
                if fm.fileExists(atPath: currentPaths.systemRegURL.path) &&
                    !fm.fileExists(atPath: stagingURL.appendingPathComponent("prefix/system.reg").path) {
                    throw StorageMigrationError.verificationFailed("目标缺少 prefix/system.reg")
                }
                if fm.fileExists(atPath: currentPaths.managedRuntimeURL.appendingPathComponent("bin/wine").path) &&
                    !fm.fileExists(atPath: stagingURL.appendingPathComponent("runtime/bin/wine").path) {
                    throw StorageMigrationError.verificationFailed("目标缺少 runtime/bin/wine")
                }
            }

            let copiedFinal = directoryLogicalBytes(at: stagingURL)
            if sourceBytes > 10 * 1024 * 1024 && copiedFinal < Int64(Double(sourceBytes) * 0.85) {
                throw StorageMigrationError.verificationFailed("目标体积 \(formatBytes(copiedFinal)) 明显小于原目录 \(formatBytes(sourceBytes))")
            }

            // Atomically commit staging -> dstURL (preserving storage.json when returning to default AppSupport)
            if isMovingToDefaultRoot {
                try fm.createDirectory(at: dstURL, withIntermediateDirectories: true)
                let stagedChildren = (try? fm.contentsOfDirectory(at: stagingURL, includingPropertiesForKeys: nil)) ?? []
                for child in stagedChildren {
                    let destChild = dstURL.appendingPathComponent(child.lastPathComponent)
                    if fm.fileExists(atPath: destChild.path) {
                        try fm.removeItem(at: destChild)
                    }
                    try fm.moveItem(at: child, to: destChild)
                }
                try? fm.removeItem(at: stagingURL)
            } else {
                if fm.fileExists(atPath: dstURL.path) {
                    try fm.removeItem(at: dstURL)
                }
                try fm.moveItem(at: stagingURL, to: dstURL)
            }

            // Build new storage config (auto-normalizes to localDefault if moved back to default AppSupport)
            let newConfig: StorageLocationConfig = {
                switch mode {
                case .fullContainer:
                    return StorageLocationConfig(customRootPath: dstURL.path, customGamesPath: nil)
                case .gamesOnly:
                    return StorageLocationConfig(customRootPath: nil, customGamesPath: dstURL.path)
                }
            }()

            // Persist pointer BEFORE deleting source so crashes never lose the new location
            StorageLocationStore.save(newConfig)

            if deleteSourceAfterSuccess {
                onProgress(StorageMigrationProgress(
                    fraction: 0.97,
                    phaseTitle: "迁移校验通过，正在清理旧目录释放空间...",
                    detail: "保留本地指针配置，安全回收旧文件",
                    copiedBytes: copiedFinal,
                    totalBytes: sourceBytes
                ))
                cleanupOldSource(currentPaths: currentPaths, mode: mode, newDestination: dstURL)
            }

            onProgress(StorageMigrationProgress(
                fraction: 1.0,
                phaseTitle: "存储位置迁移完成",
                detail: "当前已切换至 \(dstURL.path)",
                copiedBytes: copiedFinal,
                totalBytes: sourceBytes
            ))

            return StorageLocationStore.load()
        } catch {
            try? fm.removeItem(at: stagingURL)
            if error is CancellationError {
                throw StorageMigrationError.cancelled
            }
            throw error
        }
    }

    private static func cleanupOldSource(currentPaths: ContainerPaths, mode: StorageMigrationMode, newDestination: URL) {
        let fm = FileManager.default
        let defaultRoot = StorageLocationStore.defaultRootURL().standardizedFileURL.path
        let newDstPath = newDestination.standardizedFileURL.path

        switch mode {
        case .fullContainer:
            let oldRoot = currentPaths.rootURL.standardizedFileURL
            if oldRoot.path != newDstPath {
                if oldRoot.path == defaultRoot {
                    // Preserve storage.json in ~/Library/Application Support/Val-Wine!
                    let items = (try? fm.contentsOfDirectory(at: oldRoot, includingPropertiesForKeys: nil)) ?? []
                    for item in items where item.lastPathComponent != "storage.json" {
                        try? fm.removeItem(at: item)
                    }
                } else {
                    try? fm.removeItem(at: oldRoot)
                }
            }
            if currentPaths.isCustomGames {
                let oldGames = currentPaths.gamesURL.standardizedFileURL
                if oldGames.path != newDstPath && !newDstPath.hasPrefix(oldGames.path + "/") {
                    try? fm.removeItem(at: oldGames)
                }
            }
        case .gamesOnly:
            let oldGames = currentPaths.gamesURL.standardizedFileURL
            if oldGames.path != newDstPath {
                try? fm.removeItem(at: oldGames)
            }
        }
    }

    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func attach(_ proc: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            process = proc
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let p = process
            lock.unlock()
            if let p, p.isRunning {
                p.terminate()
            }
        }
    }

    private static func runDittoCopy(src: URL, dst: URL) async throws {
        let box = ProcessBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = [src.path, dst.path]
                let errPipe = Pipe()
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = errPipe

                proc.terminationHandler = { p in
                    if p.terminationStatus == 0 {
                        continuation.resume()
                    } else if p.terminationReason == .uncaughtSignal || Task.isCancelled {
                        continuation.resume(throwing: StorageMigrationError.cancelled)
                    } else {
                        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        continuation.resume(throwing: StorageMigrationError.copyFailed(
                            errText.isEmpty ? "ditto 退出码 \(p.terminationStatus)" : String(errText.prefix(220))
                        ))
                    }
                }

                guard box.attach(proc) else {
                    continuation.resume(throwing: StorageMigrationError.cancelled)
                    return
                }

                do {
                    try proc.run()
                } catch {
                    continuation.resume(throwing: StorageMigrationError.copyFailed(error.localizedDescription))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
