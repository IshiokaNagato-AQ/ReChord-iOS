// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// High-level coordinator that resolves lossless FLAC streams across all enabled providers
/// according to `LosslessPreferencesSnapshot`.
public final class LosslessStreamService: @unchecked Sendable {
    public static let shared = LosslessStreamService(
        monochrome: { query, quality in
            await MonochromeProvider.shared.resolveStream(query: query, requestedQuality: quality, allowInteractiveVerification: true)
        },
        monochromeBackground: { query, quality in
            await MonochromeProvider.shared.resolveStream(query: query, requestedQuality: quality, allowInteractiveVerification: false)
        },
        qobuz: { query, quality in
            await QobuzProvider.shared.resolveStream(query: query, requestedQuality: quality)
        },
        dynamicResolvers: {
            BitChordAddonStore.shared.dynamicResolvers()
        }
    )

    private let lock = NSLock()
    private var monochromeResolver: FlacProviderResolver?
    private var monochromeBackgroundResolver: FlacProviderResolver?
    private var qobuzResolver: FlacProviderResolver?
    private var dynamicResolversProvider: (@Sendable () -> [String: FlacProviderResolver])?
    public let timeoutNanoseconds: UInt64

    public init(
        monochrome: FlacProviderResolver? = nil,
        monochromeBackground: FlacProviderResolver? = nil,
        qobuz: FlacProviderResolver? = nil,
        dynamicResolvers: (@Sendable () -> [String: FlacProviderResolver])? = nil,
        timeoutNanoseconds: UInt64 = 12_000_000_000
    ) {
        self.monochromeResolver = monochrome
        self.monochromeBackgroundResolver = monochromeBackground
        self.qobuzResolver = qobuz
        self.dynamicResolversProvider = dynamicResolvers
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    public func registerProviders(
        monochrome: FlacProviderResolver? = nil,
        monochromeBackground: FlacProviderResolver? = nil,
        qobuz: FlacProviderResolver? = nil,
        dynamicResolvers: (@Sendable () -> [String: FlacProviderResolver])? = nil
    ) {
        lock.lock()
        if let monochrome { self.monochromeResolver = monochrome }
        if let monochromeBackground { self.monochromeBackgroundResolver = monochromeBackground }
        if let qobuz { self.qobuzResolver = qobuz }
        if let dynamicResolvers { self.dynamicResolversProvider = dynamicResolvers }
        lock.unlock()
    }

    public func resolve(
        track: Track,
        preferences: LosslessPreferencesSnapshot = LosslessPreferencesSnapshot.current(),
        allowInteractiveVerification: Bool = true
    ) async -> FlacStreamUrl? {
        let query = TrackQuery(track: track)
        return await resolve(
            query: query,
            preferences: preferences,
            allowInteractiveVerification: allowInteractiveVerification
        )
    }

    public func resolve(
        query: TrackQuery,
        preferences: LosslessPreferencesSnapshot = LosslessPreferencesSnapshot.current(),
        allowInteractiveVerification: Bool = true
    ) async -> FlacStreamUrl? {
        lock.lock()
        let selectedMono = allowInteractiveVerification
            ? monochromeResolver
            : (monochromeBackgroundResolver ?? monochromeResolver)
        let mono = preferences.monochromeEnabled ? selectedMono : nil
        let qobuz = preferences.qobuzEnabled ? qobuzResolver : nil
        let dynProvider = dynamicResolversProvider
        lock.unlock()

        let interactionCheck: @Sendable () -> Bool = allowInteractiveVerification
            ? { MonochromeSessionStore.shared.isAwaitingInteractiveVerification }
            : { false }

        let registry = FlacStreamRegistry(
            monochrome: mono,
            qobuz: qobuz,
            providerOrder: { preferences.providerOrder },
            dynamicResolvers: { dynProvider?() ?? [:] },
            timeoutNanoseconds: timeoutNanoseconds,
            isInteractiveVerificationActive: interactionCheck
        )
        return await registry.resolve(query: query, requestedQuality: preferences.flacQuality)
    }
}
