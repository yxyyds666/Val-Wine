import Foundation

/// Fast, zero-dependency pure-Swift PE Authenticode signature verifier & prefix syncer.
/// Inspects every valid PE32/PE32+ binary (.dll/.exe/.sys/.drv) in the active runtime
/// and container prefix to verify an embedded PKCS#7 WIN_CERTIFICATE block exists.
enum PESignatureVerifier {
    struct Report: Sendable {
        let checkedRuntimeCount: Int
        let unsignedRuntimeFiles: [String]
        let repairedPrefixCount: Int
        let unsignedPrefixFiles: [String]

        var isHealthy: Bool {
            unsignedRuntimeFiles.isEmpty && unsignedPrefixFiles.isEmpty
        }

        var totalUnsigned: Int {
            unsignedRuntimeFiles.count + unsignedPrefixFiles.count
        }

        var sampleUnsignedNames: String {
            let combined = (unsignedRuntimeFiles + unsignedPrefixFiles).prefix(4)
            return combined.joined(separator: "、")
        }
    }

    private static let peExtensions: Set<String> = ["dll", "exe", "sys", "drv", "cpl", "ocx"]
    private static let syncLock = NSLock()

    enum PECheckState {
        case notPE
        case signed
        case unsigned
    }

    /// Reads only the PE headers and the WIN_CERTIFICATE header (a few hundred bytes per file)
    /// so scanning 1,500+ libraries completes in ~80-150ms without external CLI tools.
    static func inspectPEFile(at url: URL) -> PECheckState {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .notPE }
        defer { try? fh.close() }

        guard let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap({ $0 }),
              fileSize >= 128 else {
            return .notPE
        }

        guard let dos = try? fh.read(upToCount: 64), dos.count == 64 else { return .notPE }
        if dos[0] != 0x4D || dos[1] != 0x5A { return .notPE } // "MZ"

        let peOff = readUInt32LE(dos, at: 60)
        guard peOff >= 64, UInt64(peOff) + 24 + 152 <= UInt64(fileSize) else { return .notPE }

        do {
            try fh.seek(toOffset: UInt64(peOff))
            guard let hdr = try fh.read(upToCount: 24 + 160), hdr.count >= 24 + 152 else {
                return .notPE
            }
            // "PE\0\0"
            guard hdr[0] == 0x50, hdr[1] == 0x45, hdr[2] == 0x00, hdr[3] == 0x00 else {
                return .notPE
            }

            let optOff = 24
            let magic = readUInt16LE(hdr, at: optOff)
            let secDirOff: Int
            let numRvaOff: Int
            if magic == 0x010B { // PE32
                numRvaOff = optOff + 92
                secDirOff = optOff + 128 // DataDirectory[4] = Security
            } else if magic == 0x020B { // PE32+
                numRvaOff = optOff + 108
                secDirOff = optOff + 144 // DataDirectory[4] = Security
            } else {
                return .notPE
            }

            let numRvas = readUInt32LE(hdr, at: numRvaOff)
            guard numRvas > 4 else { return .unsigned }

            let certFileOff = readUInt32LE(hdr, at: secDirOff)
            let certSize = readUInt32LE(hdr, at: secDirOff + 4)
            guard certFileOff > 0,
                  certSize >= 64,
                  UInt64(certFileOff) + UInt64(certSize) <= UInt64(fileSize) else {
                return .unsigned
            }

            // Validate WIN_CERTIFICATE header + PKCS#7 ASN.1 SEQUENCE tag (0x30)
            try fh.seek(toOffset: UInt64(certFileOff))
            guard let certHdr = try fh.read(upToCount: 12), certHdr.count >= 12 else {
                return .unsigned
            }
            let dwLength = readUInt32LE(certHdr, at: 0)
            let wCertificateType = readUInt16LE(certHdr, at: 6)
            // WIN_CERT_TYPE_PKCS_SIGNED_DATA == 0x0002, DER PKCS#7 starts with 0x30
            if dwLength >= 64 && dwLength <= certSize && wCertificateType == 0x0002 && certHdr[8] == 0x30 {
                return .signed
            }
            return .unsigned
        } catch {
            return .notPE
        }
    }

    /// Scans all PE libraries in active runtime and auto-repairs any unsigned/stale copies in prefix.
    static func verifyAndHeal(
        runtime: WineRuntimeInfo,
        paths: ContainerPaths,
        graphicsBackend: GraphicsBackend = .maltDxmt
    ) -> Report {
        syncLock.lock()
        defer { syncLock.unlock() }

        let fm = FileManager.default
        let wineLib = runtime.libURL.appendingPathComponent("wine", isDirectory: true)
        let aarch64Win = wineLib.appendingPathComponent("aarch64-windows", isDirectory: true)
        let i386Win = wineLib.appendingPathComponent("i386-windows", isDirectory: true)
        let activeDxmtRoot = runtime.activeDxmtDirectory(for: graphicsBackend)
        let dxmtAarch64 = activeDxmtRoot.appendingPathComponent("aarch64-windows", isDirectory: true)
        let dxmtI386 = activeDxmtRoot.appendingPathComponent("i386-windows", isDirectory: true)
        let activeDxmtLabel = activeDxmtRoot.lastPathComponent

        var scanDirs: [(URL, String)] = [
            (aarch64Win, "aarch64-windows"),
            (i386Win, "i386-windows"),
            (dxmtAarch64, "\(activeDxmtLabel)/aarch64-windows"),
            (dxmtI386, "\(activeDxmtLabel)/i386-windows")
        ]
        // Also audit the secondary DXMT directory if installed so runtime completeness is verified
        let otherDxmtRoot = (activeDxmtRoot == runtime.officialDxmtDllPath) ? runtime.maltDxmtDllPath : runtime.officialDxmtDllPath
        if otherDxmtRoot != activeDxmtRoot && fm.fileExists(atPath: otherDxmtRoot.path) {
            let otherLabel = otherDxmtRoot.lastPathComponent
            scanDirs.append((otherDxmtRoot.appendingPathComponent("aarch64-windows", isDirectory: true), "\(otherLabel)/aarch64-windows"))
            scanDirs.append((otherDxmtRoot.appendingPathComponent("i386-windows", isDirectory: true), "\(otherLabel)/i386-windows"))
        }

        var checkedRuntime = 0
        var unsignedRuntime: [String] = []
        var signedAarch64Map: [String: URL] = [:]
        var signedI386Map: [String: URL] = [:]

        for (dir, label) in scanDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items {
                let ext = item.pathExtension.lowercased()
                guard peExtensions.contains(ext) else { continue }
                if let vals = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
                   vals.isSymbolicLink == true || vals.isRegularFile != true {
                    continue
                }
                let state = inspectPEFile(at: item)
                switch state {
                case .notPE:
                    continue
                case .signed:
                    checkedRuntime += 1
                    let key = item.lastPathComponent.lowercased()
                    if label == "aarch64-windows" {
                        signedAarch64Map[key] = item
                    } else if label == "i386-windows" {
                        signedI386Map[key] = item
                    } else if graphicsBackend != .molten3d && label == "\(activeDxmtLabel)/aarch64-windows" {
                        signedAarch64Map[key] = item
                    } else if graphicsBackend != .molten3d && label == "\(activeDxmtLabel)/i386-windows" {
                        signedI386Map[key] = item
                    }
                case .unsigned:
                    checkedRuntime += 1
                    unsignedRuntime.append("\(label)/\(item.lastPathComponent)")
                }
            }
        }

        // Check prefix system32 / system32/drivers / syswow64 for runtime-managed PEs and auto-heal if unsigned/stale
        let winDir = paths.driveCURL.appendingPathComponent("windows", isDirectory: true)
        let prefixChecks: [(URL, [String: URL], String)] = [
            (winDir.appendingPathComponent("system32", isDirectory: true), signedAarch64Map, "system32"),
            (winDir.appendingPathComponent("system32/drivers", isDirectory: true), signedAarch64Map, "system32/drivers"),
            (winDir.appendingPathComponent("syswow64", isDirectory: true), signedI386Map, "syswow64"),
            (winDir.appendingPathComponent("syswow64/drivers", isDirectory: true), signedI386Map, "syswow64/drivers")
        ]

        var repairedPrefix = 0
        var unsignedPrefix: [String] = []
        let graphicsManagedNames: Set<String> = [
            "d3d9.dll", "d3d10core.dll", "d3d11.dll", "d3d12.dll", "dxgi.dll", "dxil.dll", "nvapi64.dll"
        ]

        func needsSync(prefixItem: URL, runtimeSource: URL, state: PECheckState) -> Bool {
            if state == .unsigned { return true }
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            let pVals = try? prefixItem.resourceValues(forKeys: keys)
            let rVals = try? runtimeSource.resourceValues(forKeys: keys)
            let pSize = pVals?.fileSize ?? -1
            let rSize = rVals?.fileSize ?? -2
            if pSize != rSize { return true }
            if pVals?.contentModificationDate != rVals?.contentModificationDate {
                return !fm.contentsEqual(atPath: prefixItem.path, andPath: runtimeSource.path)
            }
            return false
        }

        for (pDir, rtMap, label) in prefixChecks {
            guard let items = try? fm.contentsOfDirectory(
                at: pDir,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items {
                let key = item.lastPathComponent.lowercased()
                guard let rtSource = rtMap[key] else { continue }
                if let vals = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
                   vals.isSymbolicLink == true || vals.isRegularFile != true {
                    continue
                }
                let state = inspectPEFile(at: item)
                // Only skip graphics-managed DLLs when Molten3D owns them via symlinks
                if graphicsBackend == .molten3d && graphicsManagedNames.contains(key) {
                    if state == .unsigned {
                        unsignedPrefix.append("\(label)/\(item.lastPathComponent)")
                    }
                    continue
                }
                // Auto-heal when unsigned, size differs, or content differs (e.g. switching dev <-> user runtime)
                if needsSync(prefixItem: item, runtimeSource: rtSource, state: state) {
                    let tmpURL = item.deletingLastPathComponent()
                        .appendingPathComponent(".\(item.lastPathComponent).valwine-tmp-\(UUID().uuidString)")
                    try? fm.removeItem(at: tmpURL)
                    do {
                        try fm.copyItem(at: rtSource, to: tmpURL)
                        _ = try fm.replaceItemAt(item, withItemAt: tmpURL, backupItemName: nil, options: [])
                    } catch {
                        try? fm.removeItem(at: tmpURL)
                    }
                    if inspectPEFile(at: item) == .signed {
                        repairedPrefix += 1
                    } else {
                        unsignedPrefix.append("\(label)/\(item.lastPathComponent)")
                    }
                }
            }
        }

        return Report(
            checkedRuntimeCount: checkedRuntime,
            unsignedRuntimeFiles: unsignedRuntime.sorted(),
            repairedPrefixCount: repairedPrefix,
            unsignedPrefixFiles: unsignedPrefix.sorted()
        )
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
