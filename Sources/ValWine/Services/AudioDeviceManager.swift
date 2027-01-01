import CoreAudio
import Foundation

struct HostAudioDevice: Identifiable, Equatable, Sendable {
    var id: String { uid }
    let deviceID: AudioDeviceID
    let uid: String
    let name: String
    let hasOutput: Bool
    let hasInput: Bool
    let isDefaultOutput: Bool
    let isDefaultInput: Bool
    let isVirtualOrRemote: Bool

    var roleBadges: [String] {
        var tags: [String] = []
        if hasOutput { tags.append("输出") }
        if hasInput { tags.append("输入") }
        if isDefaultOutput || isDefaultInput { tags.append("系统默认") }
        if isVirtualOrRemote { tags.append("虚拟/远控") }
        return tags
    }
}

enum AudioDeviceManager {
    private static let virtualKeywords: [String] = [
        "orayvirtualaudiodevice",
        "blackhole",
        "vbcable",
        "vb-cable",
        "loopback",
        "steamstreaming",
        "steam streaming",
        "aggregate",
        "jumpdesktop",
        "splashtop",
        "soundflower",
        "backgroundmusic",
        "nullaudio",
        "krisp",
        "zoomaudio",
        "teamsaudio",
        "cadefaultdeviceaggregate"
    ]

    static func isVirtualOrRemoteDevice(uid: String, name: String) -> Bool {
        let lowUID = uid.lowercased()
        let lowName = name.lowercased()
        return virtualKeywords.contains { kw in
            lowUID.contains(kw) || lowName.contains(kw)
        }
    }

    static func listHostAudioDevices() -> [HostAudioDevice] {
        let defaultOut = getDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let defaultIn = getDefaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize, &deviceIDs
        ) == noErr else {
            return []
        }

        var result: [HostAudioDevice] = []
        var seenUIDs: Set<String> = []
        for devID in deviceIDs {
            let hasOut = deviceHasChannels(devID, scope: kAudioDevicePropertyScopeOutput)
            let hasIn = deviceHasChannels(devID, scope: kAudioDevicePropertyScopeInput)
            guard hasOut || hasIn else { continue }
            guard let uid = getStringProperty(devID, selector: kAudioDevicePropertyDeviceUID),
                  !uid.isEmpty,
                  seenUIDs.insert(uid).inserted else { continue }
            let name = getStringProperty(devID, selector: kAudioObjectPropertyName) ?? uid
            let isVirt = isVirtualOrRemoteDevice(uid: uid, name: name)
            result.append(
                HostAudioDevice(
                    deviceID: devID,
                    uid: uid,
                    name: name,
                    hasOutput: hasOut,
                    hasInput: hasIn,
                    isDefaultOutput: devID == defaultOut,
                    isDefaultInput: devID == defaultIn,
                    isVirtualOrRemote: isVirt
                )
            )
        }

        // Physical devices first, defaults at top, virtual devices at bottom
        return result.sorted { lhs, rhs in
            if lhs.isVirtualOrRemote != rhs.isVirtualOrRemote {
                return !lhs.isVirtualOrRemote
            }
            let lhsDefault = lhs.isDefaultOutput || lhs.isDefaultInput
            let rhsDefault = rhs.isDefaultOutput || rhs.isDefaultInput
            if lhsDefault != rhsDefault {
                return lhsDefault
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func defaultPhysicalUIDs(from devices: [HostAudioDevice]) -> [String] {
        let physical = devices.filter { !$0.isVirtualOrRemote }.map(\.uid)
        if !physical.isEmpty { return physical }
        return devices.filter { $0.isDefaultOutput || $0.isDefaultInput }.map(\.uid)
    }

    /// Removes disallowed audio device cache entries from user.reg / system.reg, and strips stale
    /// Wine Mono uninstall/installer keys in system.reg without affecting user data or game files.
    @discardableResult
    static func cleanDisallowedAudioAndLegacyRegistry(
        prefixURL: URL,
        allowedUIDs: Set<String>,
        allDevices: [HostAudioDevice]
    ) -> (removedUserSections: Int, removedSystemSections: Int) {
        let fm = FileManager.default
        let userRegURL = prefixURL.appendingPathComponent("user.reg")
        let systemRegURL = prefixURL.appendingPathComponent("system.reg")

        let disallowedDevices = allDevices.filter { !allowedUIDs.contains($0.uid) }
        let disallowedTokens: [String] = disallowedDevices.flatMap { dev in
            [dev.uid.lowercased(), dev.name.lowercased()].filter { $0.count >= 4 }
        }
        let allowedTokens: [String] = allDevices
            .filter { allowedUIDs.contains($0.uid) }
            .flatMap { [$0.uid.lowercased(), $0.name.lowercased()] }

        let activeVirtualKeywords = virtualKeywords.filter { kw in
            !allowedTokens.contains { $0.contains(kw) }
        }

        var removedUser = 0
        var removedSystem = 0

        // 1. Clean user.reg: [Software\\Wine\\Drivers\\winecoreaudio.drv\\devices\\...]
        if fm.fileExists(atPath: userRegURL.path),
           let raw = readRegText(at: userRegURL) {
            let (cleaned, count) = filterRegSections(raw) { header, body in
                let lowHeader = header.lowercased()
                let prefix = "[software\\\\wine\\\\drivers\\\\winecoreaudio.drv\\\\devices\\\\"
                guard lowHeader.hasPrefix(prefix) else { return true }
                // Extract UID segment from section header
                let afterPrefix = String(header.dropFirst(prefix.count))
                let uidPart = afterPrefix.split(separator: "]").first.map(String.init) ?? ""
                let unescapedUID = uidPart.replacingOccurrences(of: "\\\\", with: "\\")
                if allowedUIDs.contains(unescapedUID) || allowedUIDs.contains(uidPart) {
                    return true
                }
                // Check if body matches an allowed UID directly
                let lowBody = body.lowercased()
                if allowedUIDs.contains(where: { lowBody.contains($0.lowercased()) }) {
                    return true
                }
                return false
            }
            if count > 0 {
                try? cleaned.write(to: userRegURL, atomically: true, encoding: .utf8)
                removedUser = count
            }
        }

        // 2. Clean system.reg: disallowed/virtual MMDevices & SWD\\MMDEVAPI endpoints + Wine Mono uninstall entries
        if fm.fileExists(atPath: systemRegURL.path),
           let raw = readRegText(at: systemRegURL) {
            // Pass 1: find GUIDs of disallowed audio endpoints so their parent & \Properties blocks are both removed
            var blockedEndpointGUIDs: Set<String> = []
            let sections = splitRegSections(raw)
            for sec in sections {
                let lowHeader = sec.header.lowercased()
                let isMMDev = lowHeader.contains("mmdevices\\\\audio\\\\render\\\\")
                    || lowHeader.contains("mmdevices\\\\audio\\\\capture\\\\")
                    || lowHeader.contains("enum\\\\swd\\\\mmdevapi\\\\")
                guard isMMDev else { continue }
                let lowBlock = (sec.header + "\n" + sec.body).lowercased()
                let matchesDisallowed = disallowedTokens.contains { lowBlock.contains($0) }
                    || activeVirtualKeywords.contains { lowBlock.contains($0) }
                if matchesDisallowed {
                    if let guid = extractEndpointGUID(from: lowHeader) {
                        blockedEndpointGUIDs.insert(guid)
                    }
                }
            }

            let (cleaned, count) = filterRegSections(raw) { header, body in
                let lowHeader = header.lowercased()
                let lowBlock = (header + "\n" + body).lowercased()

                if lowHeader.contains("mmdevices\\\\audio\\\\render\\\\")
                    || lowHeader.contains("mmdevices\\\\audio\\\\capture\\\\")
                    || lowHeader.contains("enum\\\\swd\\\\mmdevapi\\\\") {
                    if let guid = extractEndpointGUID(from: lowHeader),
                       blockedEndpointGUIDs.contains(guid) {
                        return false
                    }
                    if disallowedTokens.contains(where: { lowBlock.contains($0) })
                        || activeVirtualKeywords.contains(where: { lowBlock.contains($0) }) {
                        return false
                    }
                }

                // Strip Wine Mono Uninstall/Installer entries
                if (lowHeader.contains("\\\\uninstall\\\\")
                    || lowHeader.contains("\\\\installer\\\\products\\\\")
                    || lowHeader.contains("\\\\installer\\\\userdata\\\\"))
                    && (lowBlock.contains("wine mono") || lowBlock.contains("wine-mono") || lowBlock.contains("wine_mono")) {
                    return false
                }
                return true
            }

            if count > 0 {
                try? cleaned.write(to: systemRegURL, atomically: true, encoding: .utf8)
                removedSystem = count
            }
        }

        return (removedUser, removedSystem)
    }

    // MARK: - CoreAudio Helpers

    private static func getDefaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID
        ) == noErr else {
            return 0
        }
        return devID
    }

    private static func deviceHasChannels(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else {
            return false
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, rawPtr) == noErr else {
            return false
        }
        let ablPtr = rawPtr.bindMemory(to: AudioBufferList.self, capacity: 1)
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    private static func getStringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfStr) == noErr,
              let value = cfStr?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    // MARK: - Wine .reg Section Parser

    private struct RegSection {
        let header: String
        let body: String
    }

    private static func readRegText(at url: URL) -> String? {
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            return utf8
        }
        return try? String(contentsOf: url, encoding: .isoLatin1)
    }

    private static func splitRegSections(_ text: String) -> [RegSection] {
        let lines = text.components(separatedBy: "\n")
        var sections: [RegSection] = []
        var curHeader: String? = nil
        var curBodyLines: [String] = []

        for line in lines {
            if line.hasPrefix("[") {
                if let h = curHeader {
                    sections.append(RegSection(header: h, body: curBodyLines.joined(separator: "\n")))
                }
                curHeader = line
                curBodyLines = []
            } else if curHeader != nil {
                curBodyLines.append(line)
            }
        }
        if let h = curHeader {
            sections.append(RegSection(header: h, body: curBodyLines.joined(separator: "\n")))
        }
        return sections
    }

    private static func filterRegSections(
        _ text: String,
        keep: (_ header: String, _ body: String) -> Bool
    ) -> (String, Int) {
        let lines = text.components(separatedBy: "\n")
        var preamble: [String] = []
        var outChunks: [String] = []
        var curHeader: String? = nil
        var curBodyLines: [String] = []
        var removed = 0

        func flushSection() {
            guard let h = curHeader else { return }
            let body = curBodyLines.joined(separator: "\n")
            if keep(h, body) {
                outChunks.append(h + (curBodyLines.isEmpty ? "" : "\n" + body))
            } else {
                removed += 1
            }
            curHeader = nil
            curBodyLines = []
        }

        for line in lines {
            if line.hasPrefix("[") {
                flushSection()
                curHeader = line
            } else if curHeader == nil {
                preamble.append(line)
            } else {
                curBodyLines.append(line)
            }
        }
        flushSection()

        let headerPrefix = preamble.joined(separator: "\n")
        if outChunks.isEmpty {
            return (headerPrefix, removed)
        }
        let bodyJoined = outChunks.joined(separator: "\n")
        let result = headerPrefix.isEmpty ? bodyJoined : headerPrefix + "\n" + bodyJoined
        return (result, removed)
    }

    private static func extractEndpointGUID(from lowHeader: String) -> String? {
        guard let start = lowHeader.range(of: "{"),
              let end = lowHeader[start.lowerBound...].range(of: "}") else {
            return nil
        }
        return String(lowHeader[start.lowerBound...end.lowerBound])
    }
}
