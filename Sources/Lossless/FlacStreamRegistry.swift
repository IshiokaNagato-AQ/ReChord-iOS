// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Parallel priority lossless stream registry adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - flaccore/src/re/muwmix/yuma/flaccore/streaming/FlacStreamRegistry.kt

import Foundation

public typealias FlacProviderResolver = @Sendable (TrackQuery, FlacQuality) async -> FlacStreamUrl?

/// Runs all enabled lossless providers concurrently under a shared timeout, awaiting results in
/// user-configured priority order, returning the highest-priority non-null result, and cancelling
/// slower lower-priority tasks immediately.
public final class FlacStreamRegistry: @unchecked Sendable {
    private let monochrome: FlacProviderResolver?
    private let qobuz: FlacProviderResolver?
    private let providerOrder: @Sendable () -> [String]
    private let dynamicResolvers: @Sendable () -> [String: FlacProviderResolver]
    private let isInteractiveVerificationActive: @Sendable () -> Bool
    public let timeoutNanoseconds: UInt64
    public let maxInteractiveTimeoutNanoseconds: UInt64
    public let postInteractionGraceNanoseconds: UInt64

    public init(
        monochrome: FlacProviderResolver? = nil,
        qobuz: FlacProviderResolver? = nil,
        providerOrder: @escaping @Sendable () -> [String] = { LosslessProviderID.defaultOrder },
        dynamicResolvers: @escaping @Sendable () -> [String: FlacProviderResolver] = { [:] },
        timeoutNanoseconds: UInt64 = 12_000_000_000,
        isInteractiveVerificationActive: @escaping @Sendable () -> Bool = { false },
        maxInteractiveTimeoutNanoseconds: UInt64 = 90_000_000_000,
        postInteractionGraceNanoseconds: UInt64 = 6_000_000_000
    ) {
        self.monochrome = monochrome
        self.qobuz = qobuz
        self.providerOrder = providerOrder
        self.dynamicResolvers = dynamicResolvers
        self.timeoutNanoseconds = timeoutNanoseconds
        self.isInteractiveVerificationActive = isInteractiveVerificationActive
        self.maxInteractiveTimeoutNanoseconds = max(timeoutNanoseconds, maxInteractiveTimeoutNanoseconds)
        self.postInteractionGraceNanoseconds = postInteractionGraceNanoseconds
    }

    public func resolve(query: TrackQuery, requestedQuality: FlacQuality) async -> FlacStreamUrl? {
        var available: [String: FlacProviderResolver] = dynamicResolvers()
        if let monochrome {
            available[LosslessProviderID.monochrome] = monochrome
        }
        if let qobuz {
            available[LosslessProviderID.qobuz] = qobuz
        }
        guard !available.isEmpty else { return nil }

        let configuredOrder = providerOrder()
        var orderedKeys: [String] = []
        var seen = Set<String>()
        for key in configuredOrder where available[key] != nil {
            if seen.insert(key).inserted {
                orderedKeys.append(key)
            }
        }
        for key in available.keys.sorted() where seen.insert(key).inserted {
            orderedKeys.append(key)
        }

        let resolvers: [(name: String, fn: FlacProviderResolver)] = orderedKeys.compactMap { key in
            available[key].map { (key, $0) }
        }
        guard !resolvers.isEmpty else { return nil }

        let timeoutMs = timeoutNanoseconds / 1_000_000
        let namesList = resolvers.map(\.name).joined(separator: ",")
        AppLog.log("Lossless", "Parallel resolve for \"\(query.title)\": [\(namesList)] quality=\(requestedQuality.shortBadge) timeout=\(timeoutMs)ms")

        let collector = ResultCollector(count: resolvers.count)
        let startNs = DispatchTime.now().uptimeNanoseconds

        let childTasks: [Task<FlacStreamUrl?, Never>] = resolvers.enumerated().map { index, entry in
            Task {
                let providerStart = DispatchTime.now().uptimeNanoseconds
                let result = await entry.fn(query, requestedQuality)
                let elapsedMs = (DispatchTime.now().uptimeNanoseconds - providerStart) / 1_000_000
                if let result {
                    collector.store(result, at: index)
                    let depth = result.bitsPerSample.map { "\($0)bit" } ?? "-"
                    let rate = result.sampleRateHz.map { "\($0)Hz" } ?? "-"
                    AppLog.log("Lossless", "\(entry.name) resolved \"\(query.title)\" in \(elapsedMs)ms (\(result.origin) \(depth)/\(rate))")
                } else if !Task.isCancelled {
                    AppLog.log("Lossless", "\(entry.name) returned nil for \"\(query.title)\" in \(elapsedMs)ms")
                }
                return result
            }
        }

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            if Task.isCancelled { return }
            // Do not abort lossless resolution while the user is actively completing an interactive
            // verification sheet (e.g. Monochrome Turnstile); extend up to maxInteractiveTimeoutNanoseconds.
            var waitedForInteraction = false
            let pollInterval = min(UInt64(200_000_000), max(UInt64(10_000_000), timeoutNanoseconds / 4))
            while !Task.isCancelled && isInteractiveVerificationActive() {
                let elapsed = DispatchTime.now().uptimeNanoseconds - startNs
                if elapsed >= maxInteractiveTimeoutNanoseconds {
                    break
                }
                waitedForInteraction = true
                try? await Task.sleep(nanoseconds: pollInterval)
            }
            if waitedForInteraction && !Task.isCancelled {
                let grace = min(postInteractionGraceNanoseconds, timeoutNanoseconds)
                if grace > 0 {
                    try? await Task.sleep(nanoseconds: grace)
                }
            }
            if !Task.isCancelled {
                for task in childTasks {
                    task.cancel()
                }
            }
        }

        let cancelAll: @Sendable () -> Void = {
            timeoutTask.cancel()
            for task in childTasks {
                task.cancel()
            }
        }

        defer {
            cancelAll()
        }

        let winner: FlacStreamUrl? = await withTaskCancellationHandler {
            for (index, task) in childTasks.enumerated() {
                if Task.isCancelled {
                    return nil
                }
                let result = await task.value
                if let result {
                    timeoutTask.cancel()
                    for (otherIndex, otherTask) in childTasks.enumerated() where otherIndex != index {
                        otherTask.cancel()
                    }
                    return result
                }
            }
            return nil
        } onCancel: {
            cancelAll()
        }

        if let winner {
            return winner
        }

        if Task.isCancelled {
            return nil
        }

        // If the shared timeout cancelled a higher-priority provider while a lower-priority
        // provider had already succeeded, pick the highest-priority completed result.
        let totalMs = (DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000
        if let fallback = collector.highestPriorityResult() {
            AppLog.log("Lossless", "\(resolvers[fallback.index].name) won \"\(query.title)\" after shared timeout (\(totalMs)ms)")
            return fallback.stream
        }

        AppLog.log("Lossless", "All lossless providers missed or timed out for \"\(query.title)\" after \(totalMs)ms")
        return nil
    }
}

private final class ResultCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [FlacStreamUrl?]

    init(count: Int) {
        self.results = Array(repeating: nil, count: count)
    }

    func store(_ stream: FlacStreamUrl, at index: Int) {
        lock.lock()
        if results.indices.contains(index) {
            results[index] = stream
        }
        lock.unlock()
    }

    func highestPriorityResult() -> (index: Int, stream: FlacStreamUrl)? {
        lock.lock()
        defer { lock.unlock() }
        for (idx, item) in results.enumerated() {
            if let item {
                return (idx, item)
            }
        }
        return nil
    }
}
