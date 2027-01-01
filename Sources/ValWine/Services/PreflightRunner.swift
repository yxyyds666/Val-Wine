import Foundation

struct PreflightSummary: Equatable {
    let passed: Int
    let warned: Int
    let failed: Int
    let elapsedMs: Int
}

enum PreflightRunnerError: LocalizedError {
    case executableMissing(String)
    case timedOut
    case noResultReceived(exitCode: Int32)

    var errorDescription: String? {
        switch self {
        case .executableMissing(let path):
            return "未找到启动自检程序（\(path)），请先更新或重新校验运行时。"
        case .timedOut:
            return "启动自检超时（超过 20 秒未返回），请点击重试或检查后台容器进程。"
        case .noResultReceived(let code):
            return "启动自检程序异常退出（退出码 \(code)），未收到有效检测结果。"
        }
    }
}

enum PreflightRunner {
    private static let linePrefix = "VALWINE_PREFLIGHT:"

    private struct WireEnvelope: Decodable {
        let type: String
        let id: String?
        let group: String?
        let title: String?
        let status: String?
        let detail: String?
        let passed: Int?
        let warned: Int?
        let failed: Int?
        let elapsedMs: Int?
    }

    /// Executes the packaged PE preflight binary inside the Wine container and streams each check live.
    static func run(
        runtime: WineRuntimeInfo,
        environment: [String: String],
        timeoutSeconds: Double = 20.0,
        onItem: @escaping @Sendable (PreflightCheckItem) -> Void
    ) async throws -> PreflightSummary {
        let exeURL = runtime.preflightExecutable
        guard FileManager.default.fileExists(atPath: exeURL.path) else {
            throw PreflightRunnerError.executableMissing(exeURL.lastPathComponent)
        }

        return try await withTaskCancellationHandler {
            try await runProcessStreaming(
                wineURL: runtime.wineExecutable,
                exeURL: exeURL,
                environment: environment,
                timeoutSeconds: timeoutSeconds,
                onItem: onItem
            )
        } onCancel: {
            // Process termination is handled inside runProcessStreaming via cancellation polling/handle
        }
    }

    private static func runProcessStreaming(
        wineURL: URL,
        exeURL: URL,
        environment: [String: String],
        timeoutSeconds: Double,
        onItem: @escaping @Sendable (PreflightCheckItem) -> Void
    ) async throws -> PreflightSummary {
        let proc = Process()
        proc.executableURL = wineURL
        proc.arguments = [exeURL.path]

        var env = environment
        env["WINEDEBUG"] = "-all"
        env["MTL_HUD_ENABLED"] = "0"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        final class StreamCollector: @unchecked Sendable {
            let lock = NSLock()
            var buffer = Data()
            var passed = 0
            var warned = 0
            var failed = 0
            var summary: PreflightSummary?
            var receivedAny = false
            let onItem: @Sendable (PreflightCheckItem) -> Void

            init(onItem: @escaping @Sendable (PreflightCheckItem) -> Void) {
                self.onItem = onItem
            }

            func append(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                var completedLines: [String] = []
                lock.lock()
                buffer.append(chunk)
                while let nlRange = buffer.range(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: 0..<nlRange.lowerBound)
                    buffer.removeSubrange(0..<nlRange.upperBound)
                    if let s = String(data: lineData, encoding: .utf8) {
                        completedLines.append(s.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                lock.unlock()
                for line in completedLines {
                    processLine(line)
                }
            }

            func snapshot() -> (summary: PreflightSummary?, receivedAny: Bool, passed: Int, warned: Int, failed: Int) {
                lock.withLock {
                    (summary, receivedAny, passed, warned, failed)
                }
            }

            func flushRemainder() {
                var tail: String?
                lock.lock()
                if !buffer.isEmpty, let s = String(data: buffer, encoding: .utf8) {
                    tail = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    buffer.removeAll()
                }
                lock.unlock()
                if let tail, !tail.isEmpty {
                    processLine(tail)
                }
            }

            private func processLine(_ line: String) {
                guard line.hasPrefix(PreflightRunner.linePrefix) else { return }
                let jsonStr = String(line.dropFirst(PreflightRunner.linePrefix.count))
                guard let data = jsonStr.data(using: .utf8),
                      let env = try? JSONDecoder().decode(WireEnvelope.self, from: data) else {
                    return
                }
                if env.type == "item",
                   let id = env.id,
                   let group = env.group,
                   let title = env.title,
                   let statusRaw = env.status,
                   let detail = env.detail {
                    let st = PreflightItemStatus(rawValue: statusRaw) ?? .fail
                    lock.lock()
                    receivedAny = true
                    switch st {
                    case .pass: passed += 1
                    case .warn: warned += 1
                    case .fail: failed += 1
                    }
                    lock.unlock()
                    onItem(PreflightCheckItem(id: id, group: group, title: title, status: st, detail: detail))
                } else if env.type == "done" {
                    let s = PreflightSummary(
                        passed: env.passed ?? passed,
                        warned: env.warned ?? warned,
                        failed: env.failed ?? failed,
                        elapsedMs: env.elapsedMs ?? 0
                    )
                    lock.lock()
                    receivedAny = true
                    summary = s
                    lock.unlock()
                }
            }
        }

        let collector = StreamCollector(onItem: onItem)
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        outHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            collector.append(data)
        }
        // Drain stderr so Wine never blocks on a full stderr pipe buffer
        errHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            }
        }

        try proc.run()

        let start = Date()
        var didTimeout = false
        while proc.isRunning {
            if Task.isCancelled {
                proc.terminate()
                break
            }
            if Date().timeIntervalSince(start) >= timeoutSeconds {
                didTimeout = true
                proc.terminate()
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        proc.waitUntilExit()

        outHandle.readabilityHandler = nil
        errHandle.readabilityHandler = nil
        if let rest = try? outHandle.readToEnd(), !rest.isEmpty {
            collector.append(rest)
        }
        collector.flushRemainder()

        if Task.isCancelled {
            throw CancellationError()
        }
        if didTimeout {
            throw PreflightRunnerError.timedOut
        }

        let snap = collector.snapshot()
        if let summary = snap.summary {
            return summary
        }
        if snap.receivedAny {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return PreflightSummary(passed: snap.passed, warned: snap.warned, failed: snap.failed, elapsedMs: ms)
        }
        throw PreflightRunnerError.noResultReceived(exitCode: proc.terminationStatus)
    }
}
