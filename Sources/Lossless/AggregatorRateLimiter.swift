// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Per-source token bucket rate limiter with 429 auto-backoff & circuit breaker adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - flaccore/src/re/muwmix/yuma/flaccore/ratelimit/AggregatorRateLimiter.kt

import Foundation

public struct AggregatorRateLimitConfig: Equatable, Sendable {
    public let tokensPerSecond: Double
    public let burstCapacity: Double
    public let backoff429Ms: Int64
    public let circuitBreakAfter: Int
    public let circuitBreakDurationMs: Int64
    public let rateLimitTripsBreaker: Bool

    public init(
        tokensPerSecond: Double = 1.0 / 8.0,
        burstCapacity: Double = 3.0,
        backoff429Ms: Int64 = 60_000,
        circuitBreakAfter: Int = 5,
        circuitBreakDurationMs: Int64 = 10 * 60_000,
        rateLimitTripsBreaker: Bool = true
    ) {
        self.tokensPerSecond = max(1.0 / 60.0, tokensPerSecond)
        self.burstCapacity = max(1.0, burstCapacity)
        self.backoff429Ms = max(1_000, backoff429Ms)
        self.circuitBreakAfter = max(1, circuitBreakAfter)
        self.circuitBreakDurationMs = max(1_000, circuitBreakDurationMs)
        self.rateLimitTripsBreaker = rateLimitTripsBreaker
    }
}

public struct AggregatorRateLimitState: Equatable, Sendable {
    public let tokensAvailable: Double
    public let msUntilNextToken: Int64
    public let isCircuitBroken: Bool
    public let msUntilUnblock: Int64
    public let recentFailures: Int
}

/// Thread-safe per-source token bucket with 429 auto-backoff and circuit breaker so background
/// prefetching and rapid track skipping never hammer upstream lossless APIs into rate-limit bans.
public actor AggregatorRateLimiter {
    public static let shared = AggregatorRateLimiter()

    public static let qobuzSourceId = "qbdlx_qobuz"
    public static let monochromeSourceId = "monochrome"

    private struct Bucket {
        var tokens: Double
        var lastRefillMs: Int64
        var consecutiveFailures: Int = 0
        var blockedUntilMs: Int64 = 0
        var totalAcquires: Int64 = 0
        var totalRateLimited: Int64 = 0
        var rateLimitTimestamps: [Int64] = []
    }

    private let nowMsProvider: @Sendable () -> Int64
    private let sleepProvider: @Sendable (UInt64) async throws -> Void
    private var configs: [String: AggregatorRateLimitConfig] = [:]
    private var buckets: [String: Bucket] = [:]
    private let defaultConfig = AggregatorRateLimitConfig()

    public init(
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        sleepNs: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.nowMsProvider = nowMs
        self.sleepProvider = sleepNs
        self.configs[Self.qobuzSourceId] = AggregatorRateLimitConfig(
            tokensPerSecond: 1.0 / 3.0,
            burstCapacity: 2.0,
            backoff429Ms: 60_000,
            circuitBreakAfter: 5,
            circuitBreakDurationMs: 10 * 60_000,
            rateLimitTripsBreaker: false
        )
        self.configs[Self.monochromeSourceId] = AggregatorRateLimitConfig(
            tokensPerSecond: 1.0 / 1.5,
            burstCapacity: 3.0,
            backoff429Ms: 15_000,
            circuitBreakAfter: 5,
            circuitBreakDurationMs: 5 * 60_000,
            rateLimitTripsBreaker: false
        )
    }

    public func configure(sourceId: String, config: AggregatorRateLimitConfig) {
        configs[sourceId] = config
    }

    /// Acquires a token for `sourceId` (waiting up to the next token refill if empty), or returns
    /// `false` immediately if the source is currently backed off / circuit-broken or cancelled.
    public func acquire(sourceId: String) async -> Bool {
        while !Task.isCancelled {
            let now = nowMsProvider()
            let cfg = configFor(sourceId)
            var bucket = bucketFor(sourceId, config: cfg, now: now)

            if now < bucket.blockedUntilMs {
                buckets[sourceId] = bucket
                return false
            }

            refill(&bucket, config: cfg, now: now)
            if bucket.tokens >= 1.0 {
                bucket.tokens -= 1.0
                bucket.totalAcquires += 1
                buckets[sourceId] = bucket
                return true
            }

            let waitMs = msToNextToken(bucket: bucket, config: cfg)
            buckets[sourceId] = bucket
            if waitMs <= 0 {
                continue
            }
            do {
                try await sleepProvider(UInt64(waitMs) * 1_000_000)
            } catch {
                return false
            }
        }
        return false
    }

    public func reportSuccess(sourceId: String) {
        let now = nowMsProvider()
        let cfg = configFor(sourceId)
        var bucket = bucketFor(sourceId, config: cfg, now: now)
        bucket.consecutiveFailures = 0
        buckets[sourceId] = bucket
    }

    public func reportRateLimited(sourceId: String, retryAfterMs: Int64? = nil) {
        let now = nowMsProvider()
        let cfg = configFor(sourceId)
        var bucket = bucketFor(sourceId, config: cfg, now: now)
        let backoff = max(cfg.backoff429Ms, retryAfterMs ?? 0)
        bucket.blockedUntilMs = max(bucket.blockedUntilMs, now + backoff)
        bucket.totalRateLimited += 1

        bucket.rateLimitTimestamps.append(now)
        bucket.rateLimitTimestamps.removeAll { $0 < now - 60_000 }
        if bucket.rateLimitTimestamps.count >= 5 {
            let newRate = max(1.0 / 60.0, cfg.tokensPerSecond / 2.0)
            if newRate < cfg.tokensPerSecond {
                configs[sourceId] = AggregatorRateLimitConfig(
                    tokensPerSecond: newRate,
                    burstCapacity: cfg.burstCapacity,
                    backoff429Ms: cfg.backoff429Ms,
                    circuitBreakAfter: cfg.circuitBreakAfter,
                    circuitBreakDurationMs: cfg.circuitBreakDurationMs,
                    rateLimitTripsBreaker: cfg.rateLimitTripsBreaker
                )
                AppLog.log("Lossless", "RateLimiter: \(sourceId) hit 5+ 429s/min; halving rate to \(String(format: "%.3f", newRate)) tok/s")
                bucket.rateLimitTimestamps.removeAll()
            }
        }

        if cfg.rateLimitTripsBreaker {
            bucket.consecutiveFailures += 1
            maybeTripBreaker(&bucket, config: cfg, now: now)
        }
        buckets[sourceId] = bucket
    }

    public func reportFailure(sourceId: String) {
        let now = nowMsProvider()
        let cfg = configFor(sourceId)
        var bucket = bucketFor(sourceId, config: cfg, now: now)
        bucket.consecutiveFailures += 1
        maybeTripBreaker(&bucket, config: cfg, now: now)
        buckets[sourceId] = bucket
    }

    public func reset(sourceId: String) {
        let now = nowMsProvider()
        let cfg = configFor(sourceId)
        buckets[sourceId] = Bucket(
            tokens: cfg.burstCapacity,
            lastRefillMs: now,
            consecutiveFailures: 0,
            blockedUntilMs: 0
        )
    }

    public func stateOf(sourceId: String) -> AggregatorRateLimitState {
        let now = nowMsProvider()
        let cfg = configFor(sourceId)
        var bucket = bucketFor(sourceId, config: cfg, now: now)
        refill(&bucket, config: cfg, now: now)
        buckets[sourceId] = bucket
        return AggregatorRateLimitState(
            tokensAvailable: bucket.tokens,
            msUntilNextToken: bucket.tokens >= 1.0 ? 0 : msToNextToken(bucket: bucket, config: cfg),
            isCircuitBroken: now < bucket.blockedUntilMs,
            msUntilUnblock: max(0, bucket.blockedUntilMs - now),
            recentFailures: bucket.consecutiveFailures
        )
    }

    private func configFor(_ sourceId: String) -> AggregatorRateLimitConfig {
        configs[sourceId] ?? defaultConfig
    }

    private func bucketFor(_ sourceId: String, config: AggregatorRateLimitConfig, now: Int64) -> Bucket {
        if let existing = buckets[sourceId] {
            return existing
        }
        let created = Bucket(tokens: config.burstCapacity, lastRefillMs: now)
        buckets[sourceId] = created
        return created
    }

    private func refill(_ bucket: inout Bucket, config: AggregatorRateLimitConfig, now: Int64) {
        guard now > bucket.lastRefillMs else { return }
        let elapsedSec = Double(now - bucket.lastRefillMs) / 1000.0
        bucket.tokens = min(config.burstCapacity, bucket.tokens + elapsedSec * config.tokensPerSecond)
        bucket.lastRefillMs = now
    }

    private func msToNextToken(bucket: Bucket, config: AggregatorRateLimitConfig) -> Int64 {
        let deficit = max(0.0, 1.0 - bucket.tokens)
        guard deficit > 0 else { return 0 }
        return Int64(ceil((deficit / config.tokensPerSecond) * 1000.0))
    }

    private func maybeTripBreaker(_ bucket: inout Bucket, config: AggregatorRateLimitConfig, now: Int64) {
        if bucket.consecutiveFailures >= config.circuitBreakAfter {
            bucket.blockedUntilMs = max(bucket.blockedUntilMs, now + config.circuitBreakDurationMs)
        }
    }
}
