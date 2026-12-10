import CryptoKit
import Foundation
import OSLog
import SQLite3
import zlib

@_silgen_name("ysp_apply_bundle_delta")
private func applyAuthorizedBundleDelta(_ path: UnsafePointer<CChar>, _ sql: UnsafePointer<CChar>, _ bytes: Int,
                                        _ error: UnsafeMutablePointer<CChar>, _ errorSize: Int) -> Int32

actor V3BundleManager {
    private nonisolated static let logger = Logger(subsystem: "de.youspeed.SpeedConsumer", category: "bundle-manager")
    private struct CoverageRing {
        let isHole: Bool
        let points: [(lon: Double, lat: Double)]
    }

    private struct CoverageEntry {
        let region: String
        let bundleVersion: String
        let countryCode: String?
        let dbPath: String
        let dbSHA256: String
        let bbox: BundleCoverageBBox
        let rings: [CoverageRing]
    }

    private struct DeltaPathStep {
        let manifestURL: URL
        let manifest: V3DeltaManifest
    }

    private let fileManager: FileManager
    private let session: URLSession
    private let decoder: JSONDecoder
    private let resourceBundle: Bundle
    private let minimumFreeDiskReserveBytes: Int64 = 256 * 1024 * 1024
    private let coverageCacheTTLSeconds: TimeInterval = 60
    private var coverageCacheUpdatedAt: Date?
    private var coverageCacheSelectedDBPath: String?
    private var cachedCoverageEntries: [CoverageEntry] = []
    private var packedCatalogCache: (at: Date, value: PackedBundleCatalog?)?

    func configuredShardRegions(forCountryCode countryCode: String) -> [String] {
        guard let config = try? V3BundleTargetsConfig.loadBundled(),
              let country = config.country(countryCode: countryCode) else {
            return []
        }
        return country.regions.map(\.regionID)
    }

    init(
        fileManager: FileManager = .default,
        session: URLSession = .shared,
        resourceBundle: Bundle = Bundle(for: SpeedConsumerAppDelegate.self)
    ) {
        self.fileManager = fileManager
        self.session = session
        self.decoder = JSONDecoder()
        self.resourceBundle = resourceBundle
    }

    func syncFromManifestEndpoints(
        _ endpoints: [V3ManifestEndpoint],
        preferredCountryCode: String? = nil,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)? = nil
    ) async throws -> BundleSyncResult {
        let preferredCode = preferredCountryCode?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let preferredEndpoints = endpoints.filter { endpoint in
            guard let preferredCode else {
                return true
            }
            return endpoint.countryCode.uppercased() == preferredCode
        }
        guard !endpoints.isEmpty else {
            throw ConsumerAppError.invalidManifest("No embedded manifest endpoints available")
        }

        func runSequence(_ effectiveEndpoints: [V3ManifestEndpoint], fallbackPass: Bool) async throws -> BundleSyncResult? {
            var lastSuccess: BundleSyncResult?
            var firstFailure: Error?
            let total = effectiveEndpoints.count
            for (index, endpoint) in effectiveEndpoints.enumerated() {
                let itemIndex = index + 1
                let prefix = fallbackPass
                    ? "[fallback \(itemIndex)/\(total)] \(endpoint.countryCode) \(endpoint.regionID)"
                    : "[\(itemIndex)/\(total)] \(endpoint.countryCode) \(endpoint.regionID)"
                Self.logger.notice("sync endpoint begin endpoint=\(prefix, privacy: .public)")
                do {
                    let result = try await syncFromManifestURL(endpoint.manifestURL) { progress in
                        guard let onProgress else {
                            return
                        }
                        onProgress(
                            BundleSyncProgress(
                                stage: progress.stage,
                                detail: "\(prefix): \(progress.detail)",
                                completedBytes: progress.completedBytes,
                                totalBytes: progress.totalBytes,
                                partDownloads: progress.partDownloads
                            )
                        )
                    }
                    lastSuccess = result
                    Self.logger.notice(
                        "sync endpoint success endpoint=\(prefix, privacy: .public) version=\(result.bundleVersion, privacy: .public)"
                    )
                } catch {
                    if firstFailure == nil {
                        firstFailure = error
                    }
                    Self.logger.error("sync endpoint failed endpoint=\(prefix, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                }
            }
            if let lastSuccess {
                return lastSuccess
            }
            if let firstFailure {
                throw firstFailure
            }
            return nil
        }

        let primarySequence = preferredEndpoints.isEmpty ? endpoints : preferredEndpoints
        if let result = try await runSequence(primarySequence, fallbackPass: false) {
            return result
        }
        if !preferredEndpoints.isEmpty {
            let fallbackEndpoints = endpoints.filter { endpoint in
                endpoint.countryCode.uppercased() != (preferredCode ?? "")
            }
            if !fallbackEndpoints.isEmpty,
               let result = try await runSequence(fallbackEndpoints, fallbackPass: true) {
                return result
            }
        }
        throw ConsumerAppError.invalidManifest("No manifest endpoint could be synchronized")
    }

    func removeDownloadedBundlesKeepingSeed() throws -> Int {
        let bundlesRoot = try bundlesDir()
        let entries = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var removedCount = 0
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else {
                continue
            }
            if entry.lastPathComponent == "seed" {
                continue
            }
            try? removeItemIfExists(at: entry)
            removedCount += 1
        }
        if let state = try activeState(),
           state.bundleVersion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "seed" {
            try? clearActiveState()
        }
        cachedCoverageEntries = []
        coverageCacheUpdatedAt = nil
        Self.logger.notice("maintenance remove_downloaded_bundles removed=\(removedCount, privacy: .public)")
        return removedCount
    }

    func listDownloadedBundles() throws -> [DownloadedBundleInfo] {
        let bundlesRoot = try bundlesDir()
        let entries = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        var out: [DownloadedBundleInfo] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else {
                continue
            }
            if entry.lastPathComponent == "seed" {
                continue
            }
            let manifestURL = entry.appendingPathComponent("bundle-manifest.v3.json")
            guard let manifest = decodeManifestIfPresent(at: manifestURL) else {
                continue
            }
            let dbURL = entry.appendingPathComponent(manifest.db.file)
            guard installedDatabaseIsAvailable(at: dbURL) else {
                continue
            }
            var installedSize: Int64? = 0
            for artifact in [manifest.db] + (manifest.packedBase?.artifacts ?? []) {
                guard let size = try? fileSize(entry.appendingPathComponent(artifact.file)), let current = installedSize else {
                    installedSize = nil; break
                }
                let addition = current.addingReportingOverflow(size)
                installedSize = addition.overflow ? nil : addition.partialValue
            }
            out.append(
                DownloadedBundleInfo(
                    region: manifest.region,
                    bundleVersion: manifest.bundleVersion,
                    countryCode: manifest.countryCode,
                    dbFileName: manifest.db.file,
                    dbPath: dbURL.path,
                    createdAtUTC: manifest.createdAtUTC,
                    installedBytes: installedSize
                )
            )
        }
        out.sort { lhs, rhs in
            if lhs.region != rhs.region {
                return lhs.region < rhs.region
            }
            if lhs.bundleVersion != rhs.bundleVersion {
                return lhs.bundleVersion > rhs.bundleVersion
            }
            return lhs.dbFileName < rhs.dbFileName
        }
        return out
    }

    func removeDownloadedBundles(forManifestRegion region: String) throws -> Int {
        let normalized = region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            return 0
        }
        let bundlesRoot = try bundlesDir()
        let entries = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var removed = 0
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else {
                continue
            }
            if entry.lastPathComponent == "seed" {
                continue
            }
            let manifestURL = entry.appendingPathComponent("bundle-manifest.v3.json")
            guard let manifest = decodeManifestIfPresent(at: manifestURL) else {
                continue
            }
            if manifest.region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized {
                try? removeItemIfExists(at: entry)
                removed += 1
            }
        }
        if removed > 0,
           let state = try activeState(),
           state.region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized {
            try? clearActiveState()
        }
        cachedCoverageEntries = []
        coverageCacheUpdatedAt = nil
        Self.logger.notice(
            "maintenance remove_downloaded_region region=\(normalized, privacy: .public) removed=\(removed, privacy: .public)"
        )
        return removed
    }

    static func applicationSupportDirectory(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent("SpeedConsumer", isDirectory: true)
    }

    private func rootDir() throws -> URL {
        let dir = try Self.applicationSupportDirectory(fileManager: fileManager)
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func bundlesDir() throws -> URL {
        let dir = try rootDir().appendingPathComponent("bundles", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // Resolve sandbox aliases before appending generation paths that do not exist yet.
        return dir.resolvingSymlinksInPath().standardizedFileURL
    }

    private func stateFileURL() throws -> URL {
        try rootDir().appendingPathComponent("active_bundle.json")
    }

    func activeState() throws -> ActiveBundleState? {
        let stateURL = try stateFileURL()
        guard fileManager.fileExists(atPath: stateURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: stateURL)
        let state = try decoder.decode(ActiveBundleState.self, from: data)
        guard (try? BundlePathSafety.validateRegion(state.region)) != nil,
              (try? BundlePathSafety.validateFileName(state.bundleVersion)) != nil,
              (try? BundlePathSafety.validateFileName(state.dbFileName)) != nil else { return nil }
        if state.bundleVersion != "seed", let path = state.dbPath {
            guard !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
            guard (try? BundlePathSafety.descendant(URL(fileURLWithPath: path), of: bundlesDir())) != nil else { return nil }
        }
        return state
    }

    func selectedLocalBundleRoute() throws -> LocalBundleRoute? {
        guard let state = try activeState() else { return nil }
        let url = try resolveDatabaseURL(for: state).resolvingSymlinksInPath().standardizedFileURL
        guard installedDatabaseIsAvailable(at:url) else { return nil }
        return LocalBundleRoute(region:state.region,bundleVersion:state.bundleVersion,countryCode:decodeManifestIfPresent(at:url.deletingLastPathComponent().appendingPathComponent("bundle-manifest.v3.json"))?.countryCode,
            dbPath:url.path,dbSHA256:state.dbSHA256)
    }

    func activeDatabaseURL() throws -> URL? {
        guard let state = try activeState() else {
            return nil
        }
        let dbURL = try resolveDatabaseURL(for: state)
        return installedDatabaseIsAvailable(at: dbURL) ? dbURL : nil
    }

    func resolveLocalBundleRoutes(lat: Double, lon: Double, fallbackDBPath: String?) throws -> [LocalBundleRoute] {
        let entries = try loadCoverageEntriesIfNeeded()
        guard !entries.isEmpty else {
            if let fallback = fallbackDBPath?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
                return [LocalBundleRoute(region: "unknown", bundleVersion: "unknown", countryCode: nil, dbPath: fallback)]
            }
            return []
        }

        let matches = entries.filter { pointIsInsideCoverage(lon: lon, lat: lat, entry: $0) }
        if matches.isEmpty {
            if let fallback = fallbackDBPath?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
                return [LocalBundleRoute(region: "unknown", bundleVersion: "unknown", countryCode: nil, dbPath: fallback)]
            }
            return []
        }

        return matches.sorted { lhs, rhs in
            let lhsArea = bboxArea(lhs.bbox)
            let rhsArea = bboxArea(rhs.bbox)
            if lhsArea != rhsArea {
                return lhsArea < rhsArea
            }
            if lhs.bundleVersion != rhs.bundleVersion {
                return lhs.bundleVersion > rhs.bundleVersion
            }
            return lhs.region < rhs.region
        }.map {
            LocalBundleRoute(
                region: $0.region,
                bundleVersion: $0.bundleVersion,
                countryCode: $0.countryCode,
                dbPath: $0.dbPath,
                dbSHA256: $0.dbSHA256
            )
        }
    }

    func resolveLocalBundleRoute(lat: Double, lon: Double, fallbackDBPath: String?) throws -> LocalBundleRoute? {
        try resolveLocalBundleRoutes(lat: lat, lon: lon, fallbackDBPath: fallbackDBPath).first
    }

    func resolvePenaltyRuleContext(forDBPath dbPath: String?) throws -> PenaltyRuleContext? {
        guard let dbPath, !dbPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let normalizedDBPath = URL(fileURLWithPath: dbPath).standardizedFileURL.path
        let bundlesRoot = try bundlesDir()
        let bundleDirs = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }

        for bundleDir in bundleDirs {
            let manifestURL = bundleDir.appendingPathComponent("bundle-manifest.v3.json")
            guard let manifest = decodeManifestIfPresent(at: manifestURL) else {
                continue
            }
            let manifestDBPath = bundleDir.appendingPathComponent(manifest.db.file).standardizedFileURL.path
            guard manifestDBPath == normalizedDBPath else {
                continue
            }
            var rulesPath: String?
            var rulesFileName: String?
            if let penaltyRules = manifest.penaltyRules {
                let candidate = bundleDir.appendingPathComponent(penaltyRules.file)
                rulesFileName = penaltyRules.file
                if fileManager.fileExists(atPath: candidate.path) {
                    rulesPath = candidate.path
                }
            }
            return PenaltyRuleContext(
                countryCode: manifest.countryCode,
                rulesPath: rulesPath,
                rulesFileName: rulesFileName
            )
        }
        return nil
    }

    /// Removes writable local correction artifacts so the app can rely on
    /// upstream OSM-derived daily diffs after user-side editor uploads.
    /// Does not remove active runtime bundles or active bundle state.
    func flushLocalContributionState() throws -> Int {
        let root = try rootDir()
        let sqliteBaseNames = [
            "local_corrections.sqlite",
            "local_overrides.sqlite",
            "local_observation_store.sqlite",
            "local_overlay_cache.sqlite",
            "map_data_amendments.sqlite",
            "osm-editor-export-outbox.sqlite",
        ]
        let sqliteCompanionSuffixes = ["", "-shm", "-wal"]
        let removableFiles = sqliteBaseNames.flatMap { baseName in
            sqliteCompanionSuffixes.map { suffix in
                root.appendingPathComponent(baseName + suffix)
            }
        }
        let removableDirectories = [
            root.appendingPathComponent("osm-editor-export-outbox", isDirectory: true),
            root.appendingPathComponent("osm-editor-packages", isDirectory: true),
            root.appendingPathComponent("local-corrections-export", isDirectory: true),
            root.appendingPathComponent("local_observation_store", isDirectory: true),
            root.appendingPathComponent("local_overlay_cache", isDirectory: true),
        ]

        var removedCount = 0
        for fileURL in removableFiles {
            if fileManager.fileExists(atPath: fileURL.path) {
                try removeItemIfExists(at: fileURL)
                removedCount += 1
            }
        }
        for directoryURL in removableDirectories {
            if fileManager.fileExists(atPath: directoryURL.path) {
                try removeItemIfExists(at: directoryURL)
                removedCount += 1
            }
        }
        Self.logger.notice("maintenance flush_local_contribution_state removed=\(removedCount, privacy: .public)")
        return removedCount
    }

    private func resolveDatabaseURL(for state: ActiveBundleState) throws -> URL {
        if let explicitPath = state.dbPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitPath.isEmpty {
            return URL(fileURLWithPath: explicitPath, isDirectory: false)
        }
        let root = try bundlesDir()
        let preferred = try BundlePathSafety.descendant(
            bundleDirectoryURL(region: state.region, bundleVersion: state.bundleVersion).appendingPathComponent(state.dbFileName), of: root)
        if fileManager.fileExists(atPath: preferred.path) {
            return preferred
        }
        return try BundlePathSafety.descendant(root.appendingPathComponent(state.bundleVersion, isDirectory: true)
            .appendingPathComponent(state.dbFileName), of: root)
    }

    private func bundleDirectoryURL(region: String, bundleVersion: String) throws -> URL {
        try BundlePathSafety.validateRegion(region)
        try BundlePathSafety.validateFileName(bundleVersion)
        let root = try bundlesDir()
        return try BundlePathSafety.descendant(root.appendingPathComponent(
            bundleDirectoryName(region: region, bundleVersion: bundleVersion), isDirectory: true), of: root)
    }

    private func bundleDirectoryName(region: String, bundleVersion: String) -> String {
        let regionKey = region
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "_", with: "-")
        let versionKey = normalizeBundleVersion(bundleVersion)
        if regionKey.isEmpty || regionKey == "unknown" {
            return versionKey
        }
        return "\(regionKey)-\(versionKey)"
    }

    func recoverLocalDataAtStartup(
        onProgress: (@Sendable (_ detail: String, _ fraction: Double) -> Void)? = nil
    ) throws -> BundleSyncResult? {
        Self.logger.notice("startup_recovery begin")
        var seedFallback: BundleSyncResult?

        emitStartupProgress(onProgress, detail: "Pruefe aktives Bundle", fraction: 0.05)
        if let active = try recoverFromActiveState(onProgress: onProgress) {
            if active.bundleVersion == "seed" {
                seedFallback = active
                Self.logger.notice("startup_recovery active_state seed_kept_as_fallback")
            } else {
                Self.logger.notice("startup_recovery active_state recovered version=\(active.bundleVersion, privacy: .public)")
                try? cleanupStagingArtifacts()
                try? cleanupMultipartCacheArtifacts(removeAll: false)
                return active
            }
        }

        let hasRecoveryArtifacts = (try? hasAnyLocalRecoveryArtifacts()) ?? false
        if !hasRecoveryArtifacts {
            emitStartupProgress(onProgress, detail: "Keine lokalen Download-Daten gefunden", fraction: 0.9)
            if let seedFallback {
                try? cleanupStagingArtifacts()
                try? cleanupMultipartCacheArtifacts(removeAll: true)
                Self.logger.notice("startup_recovery fast_path using_existing_seed")
                return seedFallback
            }
            emitStartupProgress(onProgress, detail: "Keine wiederverwendbaren lokalen Daten gefunden", fraction: 1.0)
            Self.logger.notice("startup_recovery fast_path no_recovery_artifacts")
            return nil
        }

        emitStartupProgress(onProgress, detail: "Suche heruntergeladene Bundles", fraction: 0.18)
        if let bundle = try recoverFromBundleDirectories(onProgress: onProgress, includeSeed: false) {
            Self.logger.notice("startup_recovery bundles recovered version=\(bundle.bundleVersion, privacy: .public)")
            try? cleanupStagingArtifacts()
            try? cleanupMultipartCacheArtifacts(removeAll: false)
            return bundle
        }

        emitStartupProgress(onProgress, detail: "Pruefe teilweise heruntergeladene Daten", fraction: 0.62)
        if let staging = try recoverFromStagingArtifacts(onProgress: onProgress) {
            Self.logger.notice("startup_recovery staging recovered version=\(staging.bundleVersion, privacy: .public)")
            try? cleanupStagingArtifacts()
            try? cleanupMultipartCacheArtifacts(removeAll: false)
            return staging
        }

        emitStartupProgress(onProgress, detail: "Pruefe zusammengesetzte Download-Dateien", fraction: 0.78)
        if let cache = try recoverFromMultipartAssembledCache(onProgress: onProgress) {
            Self.logger.notice("startup_recovery multipart_cache recovered version=\(cache.bundleVersion, privacy: .public)")
            try? cleanupStagingArtifacts()
            try? cleanupMultipartCacheArtifacts(removeAll: false)
            return cache
        }

        emitStartupProgress(onProgress, detail: "Pruefe Seed-Bundle als Rueckfall", fraction: 0.9)
        if seedFallback == nil {
            seedFallback = try recoverFromBundleDirectories(onProgress: onProgress, includeSeed: true, onlySeed: true)
            if seedFallback != nil {
                Self.logger.notice("startup_recovery seed_fallback recovered_from_bundles")
            }
        }
        if let seedFallback {
            try? cleanupStagingArtifacts()
            // Download artifacts were not recoverable; remove stale remnants to free space.
            try? cleanupMultipartCacheArtifacts(removeAll: true)
            Self.logger.notice("startup_recovery fallback_using_seed")
            return seedFallback
        }

        emitStartupProgress(onProgress, detail: "Entferne unbrauchbare Download-Reste", fraction: 0.9)
        try? cleanupStagingArtifacts()
        try? cleanupMultipartCacheArtifacts(removeAll: true)
        emitStartupProgress(onProgress, detail: "Keine wiederverwendbaren lokalen Daten gefunden", fraction: 1.0)
        Self.logger.notice("startup_recovery no_recoverable_local_data")
        return nil
    }

    func bootstrapSeedIfNeeded(resourceName: String = "karlsruhe-regbez_speeds", bundle: Bundle = .main) throws -> BundleSyncResult {
        let seedDBFileName = "\(resourceName).sqlite"
        let bundledSeed = bundle.url(forResource: resourceName, withExtension: "sqlite")

        if let state = try activeState() {
            let dbURL = try resolveDatabaseURL(for: state)
            if installedDatabaseIsAvailable(at: dbURL) {
                if state.bundleVersion == "seed", let bundledSeed {
                    let bundledPath = bundledSeed.path
                    if dbURL.path != bundledPath {
                        let seedSHA256 = try fileSHA256(at: bundledSeed)
                        let migrated = ActiveBundleState(
                            region: state.region,
                            bundleVersion: state.bundleVersion,
                            dbFileName: state.dbFileName,
                            activatedAtUTC: nowUTC(),
                            dbPath: bundledPath,
                            dbSHA256: seedSHA256
                        )
                        try writeActiveState(migrated)
                        let seedDir = try bundlesDir().appendingPathComponent("seed", isDirectory: true)
                        try? removeItemIfExists(at: seedDir)
                        Self.logger.notice("seed bootstrap migrated_to_bundled_resource")
                        return BundleSyncResult(
                            mode: .bootstrap,
                            bundleVersion: state.bundleVersion,
                            dbPath: bundledPath,
                            details: "seed bundle referenced",
                            dbSHA256: seedSHA256
                        )
                    }
                }
                return BundleSyncResult(mode: .upToDate, bundleVersion: state.bundleVersion, dbPath: dbURL.path, details: "existing active bundle", dbSHA256: installedDatabaseSHA256(state, at: dbURL))
            }
            try? clearActiveState()
        }

        guard let bundledSeed else {
            // Bundled seed is optional; app can continue with manifest/release download flow.
            return BundleSyncResult(
                mode: .upToDate,
                bundleVersion: "none",
                dbPath: "",
                details: "no bundled seed resource"
            )
        }
        try quickValidateDB(at: bundledSeed, runQuickCheck: false)
        let seedSHA256 = try fileSHA256(at: bundledSeed)

        try writeActiveState(
            ActiveBundleState(
                region: "karlsruhe-regbez",
                bundleVersion: "seed",
                dbFileName: seedDBFileName,
                activatedAtUTC: nowUTC(),
                dbPath: bundledSeed.path,
                dbSHA256: seedSHA256
            )
        )
        let seedDir = try bundlesDir().appendingPathComponent("seed", isDirectory: true)
        try? removeItemIfExists(at: seedDir)

        return BundleSyncResult(
            mode: .bootstrap,
            bundleVersion: "seed",
            dbPath: bundledSeed.path,
            details: "seed bundle referenced",
            dbSHA256: seedSHA256
        )
    }

    func syncFromManifestURL(
        _ requestedManifestURL: URL,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)? = nil
    ) async throws -> BundleSyncResult {
        Self.logger.notice("sync manifest begin url=\(requestedManifestURL.absoluteString, privacy: .public)")
        try? cleanupStagingArtifacts()
        emitProgress(
            onProgress,
            stage: .preparing,
            detail: "Loading bundle manifest",
            completedBytes: 0,
            totalBytes: 0
        )
        let (manifestURL, manifestData, manifest) = try await resolvePublishedManifest(
            from: requestedManifestURL
        )
        Self.logger.notice(
            "sync manifest loaded version=\(manifest.bundleVersion, privacy: .public) region=\(manifest.region, privacy: .public) has_parts=\((manifest.dbParts?.isEmpty == false), privacy: .public)"
        )

        do {
            let current = try activeState()
            var targetIdentityChanged = false
            if current?.bundleVersion == manifest.bundleVersion,
               current?.region == manifest.region,
               let current,
               let currentDB = try activeDatabaseURL() {
                let installedSHA = installedDatabaseSHA256(current, at: currentDB)
                targetIdentityChanged = installedSHA != nil && installedSHA != expectedInstalledSHA256(for: manifest.db)
                let savedManifest = decodeManifestIfPresent(at: currentDB.deletingLastPathComponent().appendingPathComponent("bundle-manifest.v3.json"))
                targetIdentityChanged = targetIdentityChanged
                    || packedIdentity(savedManifest?.packedBase) != packedIdentity(manifest.packedBase)
                if !targetIdentityChanged {
                    emitProgress(
                        onProgress,
                        stage: .completed,
                        detail: "Bundle already up to date",
                        completedBytes: manifest.db.bytes,
                        totalBytes: manifest.db.bytes
                    )
                    try? cleanupStagingArtifacts()
                    Self.logger.notice("sync manifest up_to_date version=\(manifest.bundleVersion, privacy: .public)")
                    return BundleSyncResult(
                        mode: .upToDate,
                        bundleVersion: manifest.bundleVersion,
                        dbPath: currentDB.path,
                        details: "already active",
                        dbSHA256: installedSHA
                    )
                }
            }

            let forceFullReload = targetIdentityChanged || shouldForceFullReload(currentVersion: current?.bundleVersion, targetVersion: manifest.bundleVersion, maxAgeDays: 30)

            // A date/version is only meaningful within one region. Reusing a
            // different region's DB produces an invalid zero-hop delta when
            // releases share a date, or patches the wrong base on later dates.
            if manifest.packedBase == nil, !forceFullReload,
               let current,
               current.region == manifest.region,
               current.bundleVersion != manifest.bundleVersion,
               let deltaRef = manifest.deltaIndex,
               let result = try await tryApplyDelta(
                   current: current,
                   manifest: manifest,
                   manifestURL: manifestURL,
                   deltaIndexRef: deltaRef,
                   onProgress: onProgress
               ) {
                emitProgress(
                    onProgress,
                    stage: .completed,
                    detail: "Delta update applied",
                    completedBytes: manifest.db.bytes,
                    totalBytes: manifest.db.bytes
                )
                try? cleanupStagingArtifacts()
                Self.logger.notice("sync manifest delta_applied version=\(manifest.bundleVersion, privacy: .public)")
                return result
            }

            let fullDownload = try await fullDownloadActivate(
                manifest: manifest,
                manifestURL: manifestURL,
                onProgress: onProgress
            )
            emitProgress(
                onProgress,
                stage: .completed,
                detail: "Download completed",
                completedBytes: manifest.db.bytes,
                totalBytes: manifest.db.bytes
            )
            try? cleanupStagingArtifacts()
            Self.logger.notice("sync manifest full_download_completed version=\(manifest.bundleVersion, privacy: .public)")
            return fullDownload
        } catch {
            try? cleanupStagingArtifacts()
            Self.logger.error("sync manifest failed error=\(String(describing: error), privacy: .public)")
            throw error
        }
    }

    func resolvePublishedManifest(
        from requestedURL: URL, readLegacy: (@Sendable () async throws -> Data)? = nil
    ) async throws -> (url: URL, data: Data, manifest: V3BundleManifest) {
        let path = requestedURL.pathComponents
        let suffix = "_manifest.json"
        // The conventional release endpoint identifies the region even when only a packed generation exists.
        guard requestedURL.host?.lowercased() == "github.com", path.count == 7,
              path[1].lowercased() == "volzinnovation", path[2].lowercased() == "youspeed.de",
              path[3] == "releases", path[4] == "download", !path[5].contains("-packed-v1-"),
              path[6].hasSuffix(suffix),
              let entry = try await packedCatalogEntry(region: String(path[6].dropLast(suffix.count))),
              let candidate = entry.manifest.url.flatMap(URL.init(string:)) else {
            let data: Data
            if let readLegacy { data = try await readLegacy() }
            else { data = try await downloadData(from: requestedURL) }
            let manifest = try decoder.decode(V3BundleManifest.self, from: data)
            try validateManifestCompatibility(manifest)
            return (requestedURL, data, manifest)
        }
        let data = try await downloadData(from: candidate)
        guard data.count == entry.manifest.bytes else {
            throw ConsumerAppError.checksum("Packed catalog manifest byte-count mismatch")
        }
        try validateSHA256(data: data, expectedHex: entry.manifest.sha256, label: "packed bundle manifest")
        let packed = try decoder.decode(V3BundleManifest.self, from: data)
        guard packed.region == entry.region, packed.bundleVersion == entry.bundleVersion,
              packed.countryCode?.uppercased() == entry.countryCode.uppercased(), packed.packedBase != nil else {
            throw ConsumerAppError.invalidManifest("Packed catalog manifest identity mismatch")
        }
        try validateManifestCompatibility(packed)
        return (candidate, data, packed)
    }

    private func packedCatalogEntry(region: String) async throws -> PackedBundleCatalog.Entry? {
        if let cache = packedCatalogCache, Date().timeIntervalSince(cache.at) < 60 {
            return cache.value?.bundles.first { $0.region == region }
        }
        let catalogURL = PackedBundleCatalog.releaseURL
        let resolved: URL
        do { resolved = try await resolveGitHubReleaseAssetAPIURLIfNeeded(catalogURL) }
        catch {
            if error.localizedDescription.contains("status=404") {
                packedCatalogCache = (Date(), nil)
                return nil
            }
            throw error
        }
        let (data, response) = try await session.data(for: makeRequest(url: resolved))
        guard let response = response as? HTTPURLResponse else { throw ConsumerAppError.network("Non-HTTP packed catalog response") }
        if response.statusCode == 404 {
            packedCatalogCache = (Date(), nil)
            return nil
        }
        guard (200...299).contains(response.statusCode) else {
            throw ConsumerAppError.network("Packed catalog HTTP status=\(response.statusCode)")
        }
        let catalog = try PackedBundleCatalog.decode(data)
        packedCatalogCache = (Date(), catalog)
        return catalog.bundles.first { $0.region == region }
    }

    private func tryApplyDelta(
        current: ActiveBundleState,
        manifest: V3BundleManifest,
        manifestURL: URL,
        deltaIndexRef: BundleArtifact,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?
    ) async throws -> BundleSyncResult? {
        emitProgress(
            onProgress,
            stage: .preparing,
            detail: "Loading delta index",
            completedBytes: 0,
            totalBytes: 0
        )
        let deltaIndexURL = try resolveArtifactURL(deltaIndexRef, relativeTo: manifestURL)
        let deltaIndexData = try await downloadData(from: deltaIndexURL)
        let deltaIndex = try decoder.decode(V3DeltaIndex.self, from: deltaIndexData)
        guard deltaIndex.format == "youspeed.v3.delta.index" else {
            throw ConsumerAppError.invalidManifest("Unexpected delta index format")
        }

        guard let pathEntries = resolveDeltaPathEntries(
            in: deltaIndex.entries,
            fromVersion: current.bundleVersion,
            toVersion: manifest.bundleVersion,
            region: manifest.region
        ) else {
            return nil
        }
        Self.logger.notice(
            "delta path selected from=\(current.bundleVersion, privacy: .public) to=\(manifest.bundleVersion, privacy: .public) hops=\(pathEntries.count, privacy: .public)"
        )

        var expectedFromVersion = current.bundleVersion
        var deltaSteps: [DeltaPathStep] = []
        deltaSteps.reserveCapacity(pathEntries.count)
        for entry in pathEntries {
            let deltaManifestURL = URL(string: entry.deltaManifestFile, relativeTo: deltaIndexURL)?.absoluteURL
            guard let deltaManifestURL else {
                throw ConsumerAppError.invalidManifest("Unable to resolve delta manifest URL")
            }

            let deltaManifestData = try await downloadData(from: deltaManifestURL)
            let deltaManifest = try decoder.decode(V3DeltaManifest.self, from: deltaManifestData)
            guard deltaManifest.format == "youspeed.v3.delta.manifest" else {
                throw ConsumerAppError.invalidManifest("Unexpected delta manifest format")
            }
            guard deltaManifest.fromBundleVersion == expectedFromVersion,
                  deltaManifest.toBundleVersion == entry.toBundleVersion,
                  deltaManifest.toBundleVersion != deltaManifest.fromBundleVersion else {
                throw ConsumerAppError.invalidManifest("Delta manifest version mismatch in update chain")
            }
            if deltaManifest.region != manifest.region {
                throw ConsumerAppError.invalidManifest("Delta manifest region mismatch in update chain")
            }
            deltaSteps.append(DeltaPathStep(manifestURL: deltaManifestURL, manifest: deltaManifest))
            expectedFromVersion = deltaManifest.toBundleVersion
        }
        guard expectedFromVersion == manifest.bundleVersion else {
            throw ConsumerAppError.invalidManifest("Delta path does not terminate at target bundle version")
        }

        guard let activeDB = try activeDatabaseURL(), fileManager.fileExists(atPath: activeDB.path) else {
            return nil
        }
        let activeDBBytes = try fileSize(activeDB)
        let totalPatchBytes = deltaSteps.reduce(Int64(0)) { partial, step in
            let patchBytes = max(0, step.manifest.patch.bytes)
            if partial > Int64.max - patchBytes {
                return Int64.max
            }
            return partial + patchBytes
        }
        try ensureSufficientDiskSpace(
            requiredBytes: activeDBBytes + totalPatchBytes,
            reason: "delta update staging"
        )

        let stagingDB = try stageCopyOfActiveDB(forVersion: manifest.bundleVersion)
        let installedSHA: String
        do {
            var downloadedBytes: Int64 = 0
            for (index, step) in deltaSteps.enumerated() {
                let stepNumber = index + 1
                let patch = step.manifest.patch
                let patchURL = try resolveArtifactURL(patch, relativeTo: step.manifestURL)
                emitProgress(
                    onProgress,
                    stage: .downloading,
                    detail: "Downloading delta patch \(stepNumber)/\(deltaSteps.count)",
                    completedBytes: downloadedBytes,
                    totalBytes: totalPatchBytes
                )
                let patchData = try await downloadData(from: patchURL)
                try validateSHA256(data: patchData, expectedHex: patch.sha256, label: "delta patch")
                let patchSQL = try decodePatchSQL(from: patchData, artifact: patch)

                downloadedBytes = min(totalPatchBytes, downloadedBytes + max(0, patch.bytes))
                emitProgress(
                    onProgress,
                    stage: .applyingDelta,
                    detail: "Applying delta patch \(stepNumber)/\(deltaSteps.count)",
                    completedBytes: downloadedBytes,
                    totalBytes: totalPatchBytes
                )
                try applyPatchSQL(patchSQL, toDBPath: stagingDB.path)
            }
            try quickValidateDB(at: stagingDB)
            let bundleDir = try bundleDirectoryURL(region: manifest.region, bundleVersion: manifest.bundleVersion)
            try await installPenaltyRules(
                manifest: manifest,
                manifestURL: manifestURL,
                bundleDir: bundleDir,
                onProgress: onProgress
            )
            installedSHA = try activatePreparedDB(
                preparedDB: stagingDB,
                manifest: manifest,
                mode: .deltaPatch,
                details: "applied \(deltaSteps.count) delta patch(es) from \(current.bundleVersion)"
            )
        } catch {
            try? removeItemIfExists(at: stagingDB)
            throw error
        }

        return BundleSyncResult(
            mode: .deltaPatch,
            bundleVersion: manifest.bundleVersion,
            dbPath: try activeDatabaseURL()?.path ?? stagingDB.path,
            details: "delta chain applied",
            dbSHA256: installedSHA
        )
    }

    private func resolveDeltaPathEntries(
        in entries: [V3DeltaIndex.Entry],
        fromVersion: String,
        toVersion: String,
        region: String
    ) -> [V3DeltaIndex.Entry]? {
        guard fromVersion != toVersion else {
            return []
        }
        let filtered = entries.filter { entry in
            entry.fromBundleVersion != entry.toBundleVersion
                && (entry.region == nil || entry.region == region)
        }
        guard !filtered.isEmpty else {
            return nil
        }

        var adjacency: [String: [V3DeltaIndex.Entry]] = [:]
        for entry in filtered {
            adjacency[entry.fromBundleVersion, default: []].append(entry)
        }
        for key in adjacency.keys {
            adjacency[key]?.sort {
                if $0.toBundleVersion == $1.toBundleVersion {
                    return $0.deltaManifestFile < $1.deltaManifestFile
                }
                return $0.toBundleVersion < $1.toBundleVersion
            }
        }

        var queue: [String] = [fromVersion]
        var visited: Set<String> = [fromVersion]
        var parent: [String: V3DeltaIndex.Entry] = [:]

        var idx = 0
        while idx < queue.count {
            let version = queue[idx]
            idx += 1
            guard let outgoing = adjacency[version] else {
                continue
            }
            for edge in outgoing {
                let next = edge.toBundleVersion
                if visited.contains(next) {
                    continue
                }
                visited.insert(next)
                parent[next] = edge
                if next == toVersion {
                    break
                }
                queue.append(next)
            }
            if visited.contains(toVersion) {
                break
            }
        }

        guard visited.contains(toVersion) else {
            return nil
        }

        var path: [V3DeltaIndex.Entry] = []
        var cursor = toVersion
        while cursor != fromVersion {
            guard let edge = parent[cursor] else {
                return nil
            }
            path.append(edge)
            cursor = edge.fromBundleVersion
        }
        return path.reversed()
    }

    private func fullDownloadActivate(
        manifest: V3BundleManifest,
        manifestURL: URL,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?
    ) async throws -> BundleSyncResult {
        emitProgress(
            onProgress,
            stage: .preparing,
            detail: "Checking free disk space",
            completedBytes: 0,
            totalBytes: 0
        )
        let requiredBytes = ([manifest.db] + (manifest.packedBase?.artifacts ?? [])).reduce(Int64(0)) { total, artifact in
            let next = requiredDiskBytes(for: artifact)
            return total > Int64.max - next ? Int64.max : total + next
        }
        try ensureSufficientDiskSpace(requiredBytes: requiredBytes, reason: "bundle download")

        var stagingDB: URL
        if let dbParts = manifest.dbParts, !dbParts.isEmpty {
            stagingDB = try await writeMultipartStagingDB(
                parts: dbParts,
                manifest: manifest,
                manifestURL: manifestURL,
                onProgress: onProgress
            )
        } else {
            let dbURL = try resolveArtifactURL(manifest.db, relativeTo: manifestURL)
            let declaredBytes = manifest.db.bytes
            let detail = "Downloading \(manifest.db.file)"
            emitProgress(
                onProgress,
                stage: .downloading,
                detail: detail,
                completedBytes: 0,
                totalBytes: declaredBytes
            )
            let downloaded = try await downloadFile(from: dbURL) { completedBytes, totalBytes in
                let expected = totalBytes ?? declaredBytes
                onProgress?(
                    BundleSyncProgress(
                        stage: .downloading,
                        detail: detail,
                        completedBytes: max(0, min(completedBytes, expected)),
                        totalBytes: max(0, expected),
                        partDownloads: []
                    )
                )
            }
            defer {
                try? removeItemIfExists(at: downloaded)
            }
            guard try fileSize(downloaded) == manifest.db.bytes else {
                throw ConsumerAppError.checksum("Byte-count mismatch for bundle db download")
            }
            try validateSHA256(fileAt: downloaded, expectedHex: manifest.db.sha256, label: "bundle db")
            stagingDB = try prepareDownloadedDB(
                artifactFile: downloaded,
                artifact: manifest.db,
                version: manifest.bundleVersion,
                onProgress: onProgress
            )
        }

        if manifest.packedBase != nil {
            stagingDB = try await stagePackedGeneration(database: stagingDB, manifest: manifest,
                                                       manifestURL: manifestURL, onProgress: onProgress)
        }
        let packedStagingDirectory = manifest.packedBase == nil ? nil : stagingDB.deletingLastPathComponent()
        defer { if let packedStagingDirectory { try? removeItemIfExists(at: packedStagingDirectory) } }

        let installedSHA: String
        do {
            emitProgress(
                onProgress,
                stage: .validating,
                detail: "Checking downloaded database schema",
                completedBytes: 0,
                totalBytes: manifest.db.bytes
            )
            // Full-file SHA256 was already validated during download/assembly.
            // Keep startup responsive by skipping heavy PRAGMA quick_check here.
            try quickValidateDB(at: stagingDB, runQuickCheck: false)
            try validatePackedGeneration(database: stagingDB, manifest: manifest)
            let bundleDir = try packedStagingDirectory ?? bundleDirectoryURL(region: manifest.region, bundleVersion: manifest.bundleVersion)
            try await installPenaltyRules(
                manifest: manifest,
                manifestURL: manifestURL,
                bundleDir: bundleDir,
                onProgress: onProgress
            )
            installedSHA = try activatePreparedDB(
                preparedDB: stagingDB,
                manifest: manifest,
                mode: .fullDownload,
                details: "full bundle download",
                verifiedDatabaseSHA256: normalizedCompression(for: manifest.db) == nil
                    ? manifest.db.sha256.lowercased()
                    : expectedInstalledSHA256(for: manifest.db)
            )
        } catch {
            try? removeItemIfExists(at: stagingDB)
            throw error
        }

        return BundleSyncResult(
            mode: .fullDownload,
            bundleVersion: manifest.bundleVersion,
            dbPath: try activeDatabaseURL()?.path ?? stagingDB.path,
            details: "full bundle activated",
            dbSHA256: installedSHA
        )
    }

    /// All immutable files are validated in one private staging directory. A
    /// partially downloaded generation is never exposed by active_bundle.json.
    private func stagePackedGeneration(
        database: URL, manifest: V3BundleManifest, manifestURL: URL,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?
    ) async throws -> URL {
        guard let packed = manifest.packedBase else { return database }
        try packed.validate(databaseFile: manifest.db.file)
        let directory = try stagingDirectory().appendingPathComponent("packed-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let context = directory.appendingPathComponent(manifest.db.file)
            try fileManager.moveItem(at: database, to: context)
            for artifact in packed.artifacts {
                let source = try resolveArtifactURL(artifact, relativeTo: manifestURL)
                let download = try await downloadFile(from: source) { completed, total in
                    onProgress?(BundleSyncProgress(stage: .downloading, detail: "Downloading \(artifact.file)",
                        completedBytes: completed, totalBytes: total ?? artifact.bytes, partDownloads: []))
                }
                defer { try? removeItemIfExists(at: download) }
                guard try fileSize(download) == artifact.bytes else {
                    throw ConsumerAppError.checksum("Byte-count mismatch for packed artifact \(artifact.file)")
                }
                try validateSHA256(fileAt: download, expectedHex: artifact.sha256, label: artifact.file)
                let materialized = try prepareDownloadedDB(artifactFile: download, artifact: artifact,
                    version: manifest.bundleVersion, onProgress: onProgress)
                defer { try? removeItemIfExists(at: materialized) }
                _ = try validatePreparedDatabase(at: materialized, artifact: artifact, label: artifact.file,
                    verifiedSHA256: normalizedCompression(for: artifact) == nil ? artifact.sha256 : expectedInstalledSHA256(for: artifact))
                try fileManager.moveItem(at: materialized, to: directory.appendingPathComponent(artifact.file))
            }
            try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("bundle-manifest.v3.json"), options: .atomic)
            return context
        } catch {
            try? removeItemIfExists(at: directory)
            throw error
        }
    }

    private func installPenaltyRules(
        manifest: V3BundleManifest,
        manifestURL: URL,
        bundleDir: URL,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?
    ) async throws {
        guard let artifact = manifest.penaltyRules else {
            return
        }
        let fileName = artifact.file.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fileName.isEmpty,
              !fileName.contains("/"),
              !fileName.contains("\\"),
              fileName != ".",
              fileName != ".." else {
            throw ConsumerAppError.invalidManifest("Invalid penalty rules artifact path")
        }
        if !fileManager.fileExists(atPath: bundleDir.path) {
            try fileManager.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        }
        let finalURL = bundleDir.appendingPathComponent(fileName)
        let sourceURL = try resolveArtifactURL(artifact, relativeTo: manifestURL)
        emitProgress(
            onProgress,
            stage: .downloading,
            detail: "Downloading \(fileName)",
            completedBytes: 0,
            totalBytes: artifact.bytes
        )
        let downloaded = try await downloadFile(from: sourceURL) { completedBytes, totalBytes in
            onProgress?(
                BundleSyncProgress(
                    stage: .downloading,
                    detail: "Downloading \(fileName)",
                    completedBytes: max(0, completedBytes),
                    totalBytes: max(artifact.bytes, totalBytes ?? artifact.bytes),
                    partDownloads: []
                )
            )
        }
        defer { try? removeItemIfExists(at: downloaded) }
        guard try fileSize(downloaded) == artifact.bytes else {
            throw ConsumerAppError.checksum("Byte-count mismatch for penalty rules artifact")
        }
        try validateSHA256(fileAt: downloaded, expectedHex: artifact.sha256, label: "penalty rules")
        try? removeItemIfExists(at: finalURL)
        try fileManager.moveItem(at: downloaded, to: finalURL)
    }

    private func activatePreparedDB(
        preparedDB: URL,
        manifest: V3BundleManifest,
        mode: BundleSyncResult.Mode,
        details: String,
        verifiedDatabaseSHA256: String? = nil
    ) throws -> String {
        try validateManifestCompatibility(manifest)
        // Persist the digest of the final SQLite bytes. Downloads and inflation
        // already verified those bytes; delta output is verified here.
        let verifiedSHA = try validatePreparedDatabase(
            at: preparedDB,
            artifact: manifest.db,
            label: "materialized bundle db",
            verifiedSHA256: verifiedDatabaseSHA256
        )
        let baseDirectoryName = bundleDirectoryName(region: manifest.region, bundleVersion: manifest.bundleVersion)
        let directoryName: String
        if let packed = manifest.packedBase {
            let identities = ([manifest.db] + packed.artifacts).map { expectedInstalledSHA256(for: $0) }.joined(separator: "|")
            let digest = SHA256.hash(data: Data(identities.utf8)).map { String(format: "%02x", $0) }.joined()
            directoryName = baseDirectoryName + "-" + digest.prefix(16)
        } else { directoryName = baseDirectoryName }
        let root = try bundlesDir()
        let bundleDir = try BundlePathSafety.descendant(root.appendingPathComponent(directoryName, isDirectory: true), of: root)
        if manifest.packedBase != nil {
            return try activatePreparedPackedGeneration(database: preparedDB, directory: bundleDir,
                                                       manifest: manifest, verifiedSHA: verifiedSHA)
        }
        if !fileManager.fileExists(atPath: bundleDir.path) {
            try fileManager.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        }

        let finalDB = try BundlePathSafety.descendant(bundleDir.appendingPathComponent(manifest.db.file), of: bundleDir)
        let finalTmp = try BundlePathSafety.descendant(bundleDir.appendingPathComponent("\(manifest.db.file).tmp"), of: bundleDir)
        let sqliteCompanionSuffixes = ["-wal", "-shm"]
        do {
            try? removeItemIfExists(at: finalTmp)
            for suffix in sqliteCompanionSuffixes {
                let preparedCompanion = sqliteCompanionURL(for: preparedDB, suffix: suffix)
                let finalTmpCompanion = sqliteCompanionURL(for: finalTmp, suffix: suffix)
                try? removeItemIfExists(at: finalTmpCompanion)
                if fileManager.fileExists(atPath: preparedCompanion.path) {
                    try fileManager.moveItem(at: preparedCompanion, to: finalTmpCompanion)
                }
            }
            try fileManager.moveItem(at: preparedDB, to: finalTmp)
            if fileManager.fileExists(atPath: finalDB.path) {
                _ = try fileManager.replaceItemAt(finalDB, withItemAt: finalTmp)
            } else {
                try fileManager.moveItem(at: finalTmp, to: finalDB)
            }
            for suffix in sqliteCompanionSuffixes {
                let finalCompanion = sqliteCompanionURL(for: finalDB, suffix: suffix)
                let finalTmpCompanion = sqliteCompanionURL(for: finalTmp, suffix: suffix)
                try? removeItemIfExists(at: finalCompanion)
                if fileManager.fileExists(atPath: finalTmpCompanion.path) {
                    try fileManager.moveItem(at: finalTmpCompanion, to: finalCompanion)
                }
            }
        } catch {
            try? removeItemIfExists(at: finalTmp)
            try? removeItemIfExists(at: preparedDB)
            for suffix in sqliteCompanionSuffixes {
                let preparedCompanion = sqliteCompanionURL(for: preparedDB, suffix: suffix)
                let finalTmpCompanion = sqliteCompanionURL(for: finalTmp, suffix: suffix)
                try? removeItemIfExists(at: preparedCompanion)
                try? removeItemIfExists(at: finalTmpCompanion)
            }
            throw error
        }

        let manifestURL = bundleDir.appendingPathComponent("bundle-manifest.v3.json")
        let encodedManifest = try JSONEncoder().encode(manifest)
        try encodedManifest.write(to: manifestURL, options: .atomic)

        try writeActiveState(
            ActiveBundleState(
                region: manifest.region,
                bundleVersion: manifest.bundleVersion,
                dbFileName: manifest.db.file,
                activatedAtUTC: nowUTC(),
                dbSHA256: verifiedSHA
            )
        )
        try? pruneInactiveBundles(keepingVersions: [manifest.bundleVersion])

        _ = mode
        _ = details
        return verifiedSHA
    }

    private func activatePreparedPackedGeneration(database: URL, directory: URL,
                                                   manifest: V3BundleManifest, verifiedSHA: String) throws -> String {
        guard let packed = manifest.packedBase else { throw ConsumerAppError.invalidManifest("Missing packed generation") }
        let staged = database.deletingLastPathComponent()
        for artifact in packed.artifacts {
            _ = try validatePreparedDatabase(at: staged.appendingPathComponent(artifact.file), artifact: artifact,
                label: artifact.file, verifiedSHA256: expectedInstalledSHA256(for: artifact))
        }
        try JSONEncoder().encode(manifest).write(to: staged.appendingPathComponent("bundle-manifest.v3.json"), options: .atomic)
        if fileManager.fileExists(atPath: directory.path) {
            // An existing generation is immutable. Reuse it only after proving
            // every byte matches; never replace files underneath live readers.
            for artifact in [manifest.db] + packed.artifacts {
                _ = try validatePreparedDatabase(at: directory.appendingPathComponent(artifact.file),
                    artifact: artifact, label: "existing packed generation \(artifact.file)")
            }
            try removeItemIfExists(at: staged)
        } else {
            try fileManager.moveItem(at: staged, to: directory)
        }
        try writeActiveState(ActiveBundleState(region: manifest.region, bundleVersion: manifest.bundleVersion,
            dbFileName: manifest.db.file, activatedAtUTC: nowUTC(),
            dbPath: directory.appendingPathComponent(manifest.db.file).path, dbSHA256: verifiedSHA))
        try? pruneInactiveBundles(keepingVersions: [manifest.bundleVersion])
        return verifiedSHA
    }

    private func packedIdentity(_ packed: BundlePackedBase?) -> String? {
        packed.map { base in
            "\(base.version)|" + base.artifacts.map { "\($0.file):\(expectedInstalledSHA256(for: $0)):\(expectedInstalledBytes(for: $0))" }.joined(separator: "|")
        }
    }

    private func validatePackedGeneration(database: URL, manifest: V3BundleManifest) throws {
        guard let packed = manifest.packedBase else { return }
        guard try PackedBundleRuntime.isPackedContext(at: database) else {
            throw ConsumerAppError.invalidManifest("V4 context artifact is not a packed SQLite image")
        }
        let db = try PackedBundleRuntime.openReadOnly(path: database.path)
        defer { sqlite3_close(db) }
        guard PackedBundleRuntime.metadata("packed_generation", database: db) == manifest.bundleVersion,
              PackedBundleRuntime.metadata("packed_geometry_file", database: db) == packed.roads.file,
              PackedBundleRuntime.metadata("packed_geometry_sha256", database: db)?.lowercased() == expectedInstalledSHA256(for: packed.roads) else {
            throw ConsumerAppError.invalidManifest("Packed context and manifest refer to different generations")
        }
        if let nodes = packed.nodes {
            _ = try PackedGenericSpeedSignSource(url: database.deletingLastPathComponent().appendingPathComponent(nodes.file))
        }
    }

    private func recoverFromActiveState(
        onProgress: (@Sendable (_ detail: String, _ fraction: Double) -> Void)?
    ) throws -> BundleSyncResult? {
        guard let state = try activeState() else {
            Self.logger.notice("startup_recovery active_state missing")
            return nil
        }
        let dbURL = try resolveDatabaseURL(for: state)
        Self.logger.notice(
            "startup_recovery active_state candidate version=\(state.bundleVersion, privacy: .public) db=\(dbURL.lastPathComponent, privacy: .public)"
        )
        guard installedDatabaseIsAvailable(at: dbURL) else {
            Self.logger.error("startup_recovery active_state file_missing path=\(dbURL.path, privacy: .public)")
            if state.dbPath == nil {
                let preferredDir = try bundleDirectoryURL(region: state.region, bundleVersion: state.bundleVersion)
                let legacyDir = try bundlesDir().appendingPathComponent(state.bundleVersion, isDirectory: true)
                try? removeItemIfExists(at: preferredDir)
                try? removeItemIfExists(at: legacyDir)
            }
            try? clearActiveState()
            return nil
        }
        emitStartupProgress(onProgress, detail: "Lade aktives Bundle \(state.bundleVersion)", fraction: 0.12)
        Self.logger.notice("startup_recovery active_state available version=\(state.bundleVersion, privacy: .public)")
        return BundleSyncResult(
            mode: .upToDate,
            bundleVersion: state.bundleVersion,
            dbPath: dbURL.path,
            details: "recovered active bundle",
            dbSHA256: installedDatabaseSHA256(state, at: dbURL)
        )
    }

    private func recoverFromBundleDirectories(
        onProgress: (@Sendable (_ detail: String, _ fraction: Double) -> Void)?,
        includeSeed: Bool,
        onlySeed: Bool = false
    ) throws -> BundleSyncResult? {
        let bundlesRoot = try bundlesDir()
        let entries = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var directories = entries.filter { entry in
            (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if onlySeed {
            directories = directories.filter { $0.lastPathComponent == "seed" }
        } else if !includeSeed {
            directories = directories.filter { $0.lastPathComponent != "seed" }
        }
        directories.sort { $0.lastPathComponent > $1.lastPathComponent }
        if includeSeed, let seedIndex = directories.firstIndex(where: { $0.lastPathComponent == "seed" }) {
            let seed = directories.remove(at: seedIndex)
            directories.append(seed)
        }
        Self.logger.notice("startup_recovery bundles scan_count=\(directories.count, privacy: .public)")

        let count = max(1, directories.count)
        for (index, bundleDir) in directories.enumerated() {
            let fraction = 0.2 + (0.38 * (Double(index) / Double(count)))
            let versionName = bundleDir.lastPathComponent
            emitStartupProgress(onProgress, detail: "Pruefe Bundle \(versionName)", fraction: fraction)
            Self.logger.notice("startup_recovery bundles candidate version=\(versionName, privacy: .public)")

            let manifestURL = bundleDir.appendingPathComponent("bundle-manifest.v3.json")
            guard let manifest = decodeManifestIfPresent(at: manifestURL) else {
                Self.logger.error("startup_recovery bundles manifest_missing_or_invalid version=\(versionName, privacy: .public)")
                continue
            }
            guard (try? validateManifestCompatibility(manifest)) != nil else { continue }
            let dbFileName = manifest.db.file
            guard !dbFileName.isEmpty else {
                Self.logger.error("startup_recovery bundles no_sqlite version=\(versionName, privacy: .public) removing_dir")
                try? removeItemIfExists(at: bundleDir)
                continue
            }
            let dbURL = bundleDir.appendingPathComponent(dbFileName)
            guard installedDatabaseIsAvailable(at: dbURL) else {
                Self.logger.error("startup_recovery bundles db_missing version=\(versionName, privacy: .public) db=\(dbFileName, privacy: .public)")
                try? removeItemIfExists(at: bundleDir)
                continue
            }

            guard (try? quickValidateDB(at: dbURL, runQuickCheck: false)) != nil,
                  (try? validatePackedGeneration(database: dbURL, manifest: manifest)) != nil else { continue }
            Self.logger.notice("startup_recovery bundles available version=\(versionName, privacy: .public) db=\(dbFileName, privacy: .public)")

            let state = ActiveBundleState(
                region: manifest.region,
                bundleVersion: manifest.bundleVersion,
                dbFileName: dbFileName,
                activatedAtUTC: nowUTC(),
                dbPath: manifest.packedBase == nil ? nil : dbURL.path,
                dbSHA256: expectedInstalledSHA256(for: manifest.db)
            )
            try writeActiveState(state)
            try? pruneInactiveBundles(keepingVersions: [state.bundleVersion, "seed"])
            Self.logger.notice("startup_recovery bundles activated version=\(state.bundleVersion, privacy: .public)")
            return BundleSyncResult(
                mode: .upToDate,
                bundleVersion: state.bundleVersion,
                dbPath: dbURL.path,
                details: "recovered local bundle",
                dbSHA256: state.dbSHA256
            )
        }
        return nil
    }

    private func recoverFromStagingArtifacts(
        onProgress: (@Sendable (_ detail: String, _ fraction: Double) -> Void)?
    ) throws -> BundleSyncResult? {
        let stageDir = try stagingDirectory()
        let entries = try fileManager.contentsOfDirectory(
            at: stageDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        var sqliteCandidates = entries.filter { $0.pathExtension.lowercased() == "sqlite" }
        sqliteCandidates.sort {
            let lhsDate = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhsDate = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhsDate > rhsDate
        }
        Self.logger.notice("startup_recovery staging scan_count=\(sqliteCandidates.count, privacy: .public)")
        let count = max(1, sqliteCandidates.count)
        for (index, candidate) in sqliteCandidates.enumerated() {
            let fraction = 0.64 + (0.12 * (Double(index) / Double(count)))
            emitStartupProgress(onProgress, detail: "Validiere lokale Daten aus Staging", fraction: fraction)
            Self.logger.notice("startup_recovery staging candidate=\(candidate.lastPathComponent, privacy: .public)")
            do {
                try quickValidateDB(at: candidate, runQuickCheck: false)
                let recoveredVersion = parseVersionPrefix(fromStagingFileName: candidate.lastPathComponent)
                    ?? "recovered-\(startupRecoveryTimestamp())"
                Self.logger.notice(
                    "startup_recovery staging validation_ok candidate=\(candidate.lastPathComponent, privacy: .public) version=\(recoveredVersion, privacy: .public)"
                )
                return try activateRecoveredDatabase(
                    sourceDB: candidate,
                    bundleVersion: recoveredVersion,
                    region: "recovered",
                    dbFileName: candidate.lastPathComponent,
                    details: "activated recovered staging bundle"
                )
            } catch {
                Self.logger.error(
                    "startup_recovery staging validation_failed candidate=\(candidate.lastPathComponent, privacy: .public) error=\(String(describing: error), privacy: .public)"
                )
                try? removeSQLiteWithCompanions(at: candidate)
            }
        }
        return nil
    }

    private func recoverFromMultipartAssembledCache(
        onProgress: (@Sendable (_ detail: String, _ fraction: Double) -> Void)?
    ) throws -> BundleSyncResult? {
        let cacheDir = try multipartPartsCacheDirectory()
        let entries = try fileManager.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        var assembledCandidates = entries.filter { $0.lastPathComponent.hasSuffix(".assembled.sqlite") }
        assembledCandidates.sort {
            let lhsDate = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhsDate = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhsDate > rhsDate
        }
        Self.logger.notice("startup_recovery multipart_cache scan_count=\(assembledCandidates.count, privacy: .public)")
        let count = max(1, assembledCandidates.count)
        for (index, candidate) in assembledCandidates.enumerated() {
            let fraction = 0.8 + (0.1 * (Double(index) / Double(count)))
            emitStartupProgress(onProgress, detail: "Validiere zusammengesetzte Download-Datei", fraction: fraction)
            Self.logger.notice("startup_recovery multipart_cache candidate=\(candidate.lastPathComponent, privacy: .public)")
            do {
                try quickValidateDB(at: candidate, runQuickCheck: false)
                Self.logger.notice("startup_recovery multipart_cache validation_ok candidate=\(candidate.lastPathComponent, privacy: .public)")
                let prefix = candidate.deletingPathExtension().deletingPathExtension().lastPathComponent
                let result = try activateRecoveredDatabase(
                    sourceDB: candidate,
                    bundleVersion: "recovered-\(startupRecoveryTimestamp())",
                    region: "recovered",
                    dbFileName: "\(prefix).sqlite",
                    details: "activated recovered multipart cache"
                )
                let checkpoint = cacheDir.appendingPathComponent("\(prefix).checkpoint.json")
                try? removeItemIfExists(at: checkpoint)
                return result
            } catch {
                Self.logger.error(
                    "startup_recovery multipart_cache validation_failed candidate=\(candidate.lastPathComponent, privacy: .public) error=\(String(describing: error), privacy: .public)"
                )
                try? removeSQLiteWithCompanions(at: candidate)
                let prefix = candidate.deletingPathExtension().deletingPathExtension().lastPathComponent
                let checkpoint = cacheDir.appendingPathComponent("\(prefix).checkpoint.json")
                try? removeItemIfExists(at: checkpoint)
            }
        }
        return nil
    }

    private func activateRecoveredDatabase(
        sourceDB: URL,
        bundleVersion: String,
        region: String,
        dbFileName: String,
        details: String
    ) throws -> BundleSyncResult {
        let normalizedVersion = normalizeBundleVersion(bundleVersion)
        Self.logger.notice(
            "startup_recovery activate begin source=\(sourceDB.lastPathComponent, privacy: .public) version=\(normalizedVersion, privacy: .public)"
        )
        try BundlePathSafety.validateFileName(dbFileName)
        let bundleDir = try bundleDirectoryURL(region: region, bundleVersion: normalizedVersion)
        if !fileManager.fileExists(atPath: bundleDir.path) {
            try fileManager.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        }

        let finalDB = bundleDir.appendingPathComponent(dbFileName)
        if sourceDB.standardizedFileURL != finalDB.standardizedFileURL {
            let finalTmp = bundleDir.appendingPathComponent("\(dbFileName).recover.tmp")
            try? removeItemIfExists(at: finalTmp)
            for suffix in ["-wal", "-shm"] {
                let sourceCompanion = sqliteCompanionURL(for: sourceDB, suffix: suffix)
                let tmpCompanion = sqliteCompanionURL(for: finalTmp, suffix: suffix)
                try? removeItemIfExists(at: tmpCompanion)
                if fileManager.fileExists(atPath: sourceCompanion.path) {
                    try fileManager.moveItem(at: sourceCompanion, to: tmpCompanion)
                }
            }
            try fileManager.moveItem(at: sourceDB, to: finalTmp)
            if fileManager.fileExists(atPath: finalDB.path) {
                _ = try fileManager.replaceItemAt(finalDB, withItemAt: finalTmp)
            } else {
                try fileManager.moveItem(at: finalTmp, to: finalDB)
            }
            for suffix in ["-wal", "-shm"] {
                let finalCompanion = sqliteCompanionURL(for: finalDB, suffix: suffix)
                let tmpCompanion = sqliteCompanionURL(for: finalTmp, suffix: suffix)
                try? removeItemIfExists(at: finalCompanion)
                if fileManager.fileExists(atPath: tmpCompanion.path) {
                    try fileManager.moveItem(at: tmpCompanion, to: finalCompanion)
                }
            }
        }

        try writeActiveState(
            ActiveBundleState(
                region: region,
                bundleVersion: normalizedVersion,
                dbFileName: dbFileName,
                activatedAtUTC: nowUTC()
            )
        )
        try? pruneInactiveBundles(keepingVersions: [normalizedVersion, "seed"])
        Self.logger.notice(
            "startup_recovery activate success version=\(normalizedVersion, privacy: .public) db=\(finalDB.lastPathComponent, privacy: .public)"
        )

        return BundleSyncResult(
            mode: .bootstrap,
            bundleVersion: normalizedVersion,
            dbPath: finalDB.path,
            details: details
        )
    }

    private func emitStartupProgress(
        _ onProgress: (@Sendable (_ detail: String, _ fraction: Double) -> Void)?,
        detail: String,
        fraction: Double
    ) {
        guard let onProgress else {
            return
        }
        onProgress(detail, min(1, max(0, fraction)))
    }

    private func clearActiveState() throws {
        let stateURL = try stateFileURL()
        try? removeItemIfExists(at: stateURL)
    }

    private func decodeManifestIfPresent(at manifestURL: URL) -> V3BundleManifest? {
        guard fileManager.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL) else {
            return nil
        }
        return try? decoder.decode(V3BundleManifest.self, from: data)
    }

    private func firstSQLiteFileName(in directory: URL) -> String? {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let sqliteNames = entries
            .filter { $0.pathExtension.lowercased() == "sqlite" }
            .map(\.lastPathComponent)
            .sorted()
        return sqliteNames.first
    }

    private func loadCoverageEntriesIfNeeded(forceReload: Bool = false) throws -> [CoverageEntry] {
        let now = Date()
        let selectedDBPath = try activeDatabaseURL()?.resolvingSymlinksInPath().standardizedFileURL.path
        if !forceReload,
           let updatedAt = coverageCacheUpdatedAt,
           selectedDBPath == coverageCacheSelectedDBPath,
           now.timeIntervalSince(updatedAt) < coverageCacheTTLSeconds {
            return cachedCoverageEntries
        }

        let bundlesRoot = try bundlesDir()
        let bundleDirs = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }

        var loaded: [CoverageEntry] = []
        for bundleDir in bundleDirs {
            let manifestURL = bundleDir.appendingPathComponent("bundle-manifest.v3.json")
            guard let manifest = decodeManifestIfPresent(at: manifestURL),
                  let coverage = manifest.coverage else {
                continue
            }
            let dbURL = bundleDir.appendingPathComponent(manifest.db.file)
            guard installedDatabaseIsAvailable(at: dbURL) else {
                continue
            }

            let rings: [CoverageRing]
            if let poly = coverage.poly {
                if let polyURL = resolveCoveragePolyURL(polyFile: poly.file, region: manifest.region, bundleDir: bundleDir) {
                    do {
                        rings = try parsePolyRings(at: polyURL)
                    } catch {
                        Self.logger.error(
                            "coverage poly parse failed region=\(manifest.region, privacy: .public) poly_file=\(poly.file, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
                        )
                        rings = []
                    }
                } else {
                    Self.logger.notice(
                        "coverage poly missing region=\(manifest.region, privacy: .public) poly_file=\(poly.file, privacy: .public) fallback=bbox_only"
                    )
                    rings = []
                }
            } else {
                rings = []
            }

            loaded.append(
                CoverageEntry(
                    region: manifest.region,
                    bundleVersion: manifest.bundleVersion,
                    countryCode: manifest.countryCode,
                    dbPath: dbURL.resolvingSymlinksInPath().standardizedFileURL.path,
                    dbSHA256: expectedInstalledSHA256(for: manifest.db),
                    bbox: coverage.bbox,
                    rings: rings
                )
            )
        }

        // Activation is explicit; a lexically later obsolete copy cannot replace
        // a selected conditional version merely because it supplies more scalars.
        // Other regions retain their existing version and coverage rules.
        let latest = Dictionary(grouping: loaded, by: { $0.region.lowercased() }).values.compactMap { entries in
            if let selected = entries.first(where: { $0.dbPath == selectedDBPath }) { return selected }
            return entries.max { ($0.bundleVersion == "seed" ? "" : $0.bundleVersion) < ($1.bundleVersion == "seed" ? "" : $1.bundleVersion) }
        }
        cachedCoverageEntries = latest
        coverageCacheSelectedDBPath = selectedDBPath
        coverageCacheUpdatedAt = now
        return latest
    }

    private func resolveCoveragePolyURL(polyFile: String, region: String, bundleDir: URL) -> URL? {
        let requestedName = URL(fileURLWithPath: polyFile).lastPathComponent
        let localCandidates = [polyFile, requestedName]
        for candidate in localCandidates {
            guard !candidate.isEmpty else {
                continue
            }
            let candidateURL = bundleDir.appendingPathComponent(candidate)
            if fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }

        return embeddedCoveragePolyURL(polyFile: polyFile, region: region)
    }

    private func embeddedCoveragePolyURL(polyFile: String, region: String) -> URL? {
        var requestedNames: [String] = []

        func appendRequestedName(_ raw: String) {
            let normalized = URL(fileURLWithPath: raw).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else {
                return
            }
            if !requestedNames.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                requestedNames.append(normalized)
            }
        }

        appendRequestedName(polyFile)
        appendRequestedName(normalizedCoveragePolyName(forRegion: region))

        for requestedName in requestedNames {
            if let url = resourceBundle.url(forResource: requestedName, withExtension: nil, subdirectory: "CoveragePolys") {
                return url
            }
            if let url = resourceBundle.url(forResource: requestedName, withExtension: nil) {
                return url
            }
        }

        let availableURLs =
            (resourceBundle.urls(forResourcesWithExtension: "poly", subdirectory: "CoveragePolys") ?? []) +
            (resourceBundle.urls(forResourcesWithExtension: "poly", subdirectory: nil) ?? [])
        for requestedName in requestedNames {
            let normalizedRequested = requestedName.lowercased()
            if let match = availableURLs.first(where: { normalizedRequested.hasSuffix($0.lastPathComponent.lowercased()) }) {
                return match
            }
        }
        return nil
    }

    private func normalizedCoveragePolyName(forRegion region: String) -> String {
        let trimmed = region
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let lastComponent = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        let normalized = lastComponent
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "_", with: "-")
        return normalized.isEmpty ? "" : "\(normalized).poly"
    }

    private func bboxArea(_ bbox: BundleCoverageBBox) -> Double {
        let width = max(0, bbox.maxLon - bbox.minLon)
        let height = max(0, bbox.maxLat - bbox.minLat)
        return width * height
    }

    private func pointIsInsideCoverage(lon: Double, lat: Double, entry: CoverageEntry) -> Bool {
        if lon < entry.bbox.minLon || lon > entry.bbox.maxLon || lat < entry.bbox.minLat || lat > entry.bbox.maxLat {
            return false
        }

        guard !entry.rings.isEmpty else {
            return true
        }

        var insideOuter = false
        for ring in entry.rings where !ring.isHole {
            if pointInRing(lon: lon, lat: lat, ring: ring.points) {
                insideOuter = true
                break
            }
        }
        guard insideOuter else {
            return false
        }
        for ring in entry.rings where ring.isHole {
            if pointInRing(lon: lon, lat: lat, ring: ring.points) {
                return false
            }
        }
        return true
    }

    private func parsePolyRings(at polyURL: URL) throws -> [CoverageRing] {
        let content = try String(contentsOf: polyURL, encoding: .utf8)
        let lines = content.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !lines.isEmpty else {
            return []
        }

        var rings: [CoverageRing] = []
        var index = 1 // first line is polygon label
        while index < lines.count {
            let token = lines[index]
            index += 1
            if token.isEmpty {
                continue
            }
            if token.uppercased() == "END" {
                break
            }

            let isHole = token.hasPrefix("!")
            var points: [(lon: Double, lat: Double)] = []
            while index < lines.count {
                let pointLine = lines[index]
                index += 1
                if pointLine.isEmpty {
                    continue
                }
                if pointLine.uppercased() == "END" {
                    break
                }
                let comps = pointLine.split(whereSeparator: \.isWhitespace)
                if comps.count < 2 {
                    continue
                }
                guard let lon = Double(comps[0]), let lat = Double(comps[1]) else {
                    continue
                }
                points.append((lon: lon, lat: lat))
            }
            if points.count >= 3 {
                if points.first?.lon != points.last?.lon || points.first?.lat != points.last?.lat {
                    points.append(points[0])
                }
                if points.count >= 4 {
                    rings.append(CoverageRing(isHole: isHole, points: points))
                }
            }
        }
        return rings
    }

    private func pointInRing(lon: Double, lat: Double, ring: [(lon: Double, lat: Double)]) -> Bool {
        guard ring.count >= 4 else {
            return false
        }
        var inside = false
        for idx in 0..<(ring.count - 1) {
            let a = ring[idx]
            let b = ring[idx + 1]
            if pointOnSegment(lon: lon, lat: lat, a: a, b: b) {
                return true
            }
            let intersects = ((a.lat > lat) != (b.lat > lat)) &&
                (lon < (b.lon - a.lon) * (lat - a.lat) / ((b.lat - a.lat) != 0 ? (b.lat - a.lat) : 1e-30) + a.lon)
            if intersects {
                inside.toggle()
            }
        }
        return inside
    }

    private func pointOnSegment(
        lon: Double,
        lat: Double,
        a: (lon: Double, lat: Double),
        b: (lon: Double, lat: Double),
        eps: Double = 1e-12
    ) -> Bool {
        let cross = (lon - a.lon) * (b.lat - a.lat) - (lat - a.lat) * (b.lon - a.lon)
        if abs(cross) > eps {
            return false
        }
        let dot = (lon - a.lon) * (b.lon - a.lon) + (lat - a.lat) * (b.lat - a.lat)
        if dot < -eps {
            return false
        }
        let sqLen = (b.lon - a.lon) * (b.lon - a.lon) + (b.lat - a.lat) * (b.lat - a.lat)
        return dot - sqLen <= eps
    }

    private func hasAnyLocalRecoveryArtifacts() throws -> Bool {
        let bundlesRoot = try bundlesDir()
        let bundleEntries = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        let hasDownloadedBundle = bundleEntries.contains { entry in
            guard entry.lastPathComponent != "seed" else {
                return false
            }
            return (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if hasDownloadedBundle {
            return true
        }

        let stageDir = try stagingDirectory()
        let stageEntries = try fileManager.contentsOfDirectory(
            at: stageDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        if !stageEntries.isEmpty {
            return true
        }

        let cacheDir = try multipartPartsCacheDirectory()
        let cacheEntries = try fileManager.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return !cacheEntries.isEmpty
    }

    private func parseVersionPrefix(fromStagingFileName fileName: String) -> String? {
        let parts = fileName.split(separator: "-")
        guard parts.count >= 3 else {
            return nil
        }
        let candidate = "\(parts[0])-\(parts[1])-\(parts[2])"
        return parseDayVersion(candidate) != nil ? candidate : nil
    }

    private func startupRecoveryTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.string(from: Date())
    }

    private func normalizeBundleVersion(_ value: String) -> String {
        let cleaned = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_.")
        let filtered = cleaned.map { allowed.contains($0) ? $0 : "-" }
        let joined = String(filtered).trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        return joined.isEmpty ? "recovered-\(startupRecoveryTimestamp())" : joined
    }

    private func removeSQLiteWithCompanions(at dbURL: URL) throws {
        try? removeItemIfExists(at: dbURL)
        for suffix in ["-wal", "-shm"] {
            try? removeItemIfExists(at: sqliteCompanionURL(for: dbURL, suffix: suffix))
        }
    }

    private func writeActiveState(_ state: ActiveBundleState) throws {
        let stateURL = try stateFileURL()
        let data = try JSONEncoder().encode(state)
        let tmp = stateURL.appendingPathExtension("tmp")
        if fileManager.fileExists(atPath: tmp.path) {
            try fileManager.removeItem(at: tmp)
        }
        try data.write(to: tmp, options: .atomic)
        if fileManager.fileExists(atPath: stateURL.path) {
            try fileManager.removeItem(at: stateURL)
        }
        try fileManager.moveItem(at: tmp, to: stateURL)
        coverageCacheUpdatedAt = nil
        cachedCoverageEntries = []
    }

    private func stagingDirectory() throws -> URL {
        let stageDir = try rootDir().appendingPathComponent("staging", isDirectory: true)
        if !fileManager.fileExists(atPath: stageDir.path) {
            try fileManager.createDirectory(at: stageDir, withIntermediateDirectories: true)
        }
        return stageDir
    }

    private func multipartPartsCacheDirectory() throws -> URL {
        let cacheDir = try rootDir().appendingPathComponent("multipart-cache", isDirectory: true)
        if !fileManager.fileExists(atPath: cacheDir.path) {
            try fileManager.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        }
        return cacheDir
    }

    private func multipartAssembledCacheIdentity(manifest: V3BundleManifest, sortedParts: [BundleArtifact]) -> String {
        var identity = "\(manifest.bundleVersion)|\(manifest.db.file)|\(manifest.db.sha256)|\(manifest.db.bytes)"
        if let compression = normalizedCompression(for: manifest.db) {
            identity.append("|\(compression)|\(expectedInstalledSHA256(for: manifest.db))|\(expectedInstalledBytes(for: manifest.db))")
        }
        for part in sortedParts {
            identity.append("|\(part.file)|\(part.sha256)|\(part.bytes)")
        }
        return identity
    }

    private func multipartAssembledCacheFileURL(manifest: V3BundleManifest, sortedParts: [BundleArtifact]) throws -> URL {
        let identity = multipartAssembledCacheIdentity(manifest: manifest, sortedParts: sortedParts)
        let digest = SHA256.hash(data: Data(identity.utf8))
        let key = digest.map { String(format: "%02x", $0) }.joined()
        let suffix = normalizedCompression(for: manifest.db) == nil ? ".assembled.sqlite" : ".assembled.download"
        return try multipartPartsCacheDirectory().appendingPathComponent("\(key)\(suffix)")
    }

    private func multipartAssembleCheckpointFileURL(manifest: V3BundleManifest, sortedParts: [BundleArtifact]) throws -> URL {
        let identity = multipartAssembledCacheIdentity(manifest: manifest, sortedParts: sortedParts)
        let digest = SHA256.hash(data: Data(identity.utf8))
        let key = digest.map { String(format: "%02x", $0) }.joined()
        return try multipartPartsCacheDirectory().appendingPathComponent("\(key).checkpoint.json")
    }

    private func isReusableCachedArtifact(
        _ url: URL,
        expectedBytes: Int64,
        expectedSHA256: String,
        preserveOnMismatch: Bool = false
    ) throws -> Bool {
        guard fileManager.fileExists(atPath: url.path) else {
            return false
        }
        guard try fileSize(url) == expectedBytes else {
            if !preserveOnMismatch {
                try? removeItemIfExists(at: url)
            }
            return false
        }
        do {
            try validateSHA256(fileAt: url, expectedHex: expectedSHA256, label: "bundle db cached artifact")
            return true
        } catch {
            if !preserveOnMismatch {
                try? removeItemIfExists(at: url)
            }
            return false
        }
    }

    private func normalizedCompression(for artifact: BundleArtifact) -> String? {
        let raw = artifact.compression?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        guard !raw.isEmpty, raw != "none" else {
            return nil
        }
        return raw
    }

    private func expectedInstalledBytes(for artifact: BundleArtifact) -> Int64 {
        max(0, artifact.uncompressedBytes ?? artifact.bytes)
    }

    private func expectedInstalledSHA256(for artifact: BundleArtifact) -> String {
        let raw = artifact.uncompressedSHA256?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return raw.isEmpty ? artifact.sha256.lowercased() : raw
    }

    private func requiredDiskBytes(for artifact: BundleArtifact) -> Int64 {
        let installedBytes = expectedInstalledBytes(for: artifact)
        guard normalizedCompression(for: artifact) != nil else {
            return installedBytes
        }
        let downloadBytes = max(0, artifact.bytes)
        if downloadBytes > Int64.max - installedBytes {
            return Int64.max
        }
        return downloadBytes + installedBytes
    }

    private func stagingDBURL(forVersion version: String) throws -> URL {
        try BundlePathSafety.validateFileName(version)
        let stageDir = try stagingDirectory()
        return stageDir.appendingPathComponent("\(version)-\(UUID().uuidString).sqlite")
    }

    private func writeStagingDB(downloadedFile: URL, version: String) throws -> URL {
        let fileURL = try stagingDBURL(forVersion: version)
        try fileManager.moveItem(at: downloadedFile, to: fileURL)
        return fileURL
    }

    private func prepareDownloadedDB(
        artifactFile: URL,
        artifact: BundleArtifact,
        version: String,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?
    ) throws -> URL {
        guard let compression = normalizedCompression(for: artifact) else {
            return try writeStagingDB(downloadedFile: artifactFile, version: version)
        }

        let stagingDB = try stagingDBURL(forVersion: version)
        do {
            try materializeCompressedBundleArtifact(
                artifactFile: artifactFile,
                artifact: artifact,
                compression: compression,
                outputDB: stagingDB,
                onProgress: onProgress
            )
            return stagingDB
        } catch {
            try? removeItemIfExists(at: stagingDB)
            throw error
        }
    }

    private func materializeCompressedBundleArtifact(
        artifactFile: URL,
        artifact: BundleArtifact,
        compression: String,
        outputDB: URL,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?
    ) throws {
        guard let expectedBytes = artifact.uncompressedBytes else {
            throw ConsumerAppError.invalidManifest("Compressed bundle DB is missing uncompressed_bytes for \(artifact.file)")
        }
        let expectedSHA256 = artifact.uncompressedSHA256?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        guard !expectedSHA256.isEmpty else {
            throw ConsumerAppError.invalidManifest("Compressed bundle DB is missing uncompressed_sha256 for \(artifact.file)")
        }
        emitProgress(
            onProgress,
            stage: .assembling,
            detail: "Decompressing \(artifact.file)",
            completedBytes: 0,
            totalBytes: expectedBytes
        )

        switch compression {
        case "gzip":
            try gunzipFile(
                sourceURL: artifactFile,
                destinationURL: outputDB,
                expectedBytes: expectedBytes,
                expectedSHA256: expectedSHA256
            ) { completedBytes in
                self.emitProgress(
                    onProgress,
                    stage: .assembling,
                    detail: "Decompressing \(artifact.file)",
                    completedBytes: min(expectedBytes, completedBytes),
                    totalBytes: expectedBytes
                )
            }
        default:
            throw ConsumerAppError.invalidManifest("Unsupported bundle DB compression '\(compression)' for \(artifact.file)")
        }
    }

    private func gunzipFile(
        sourceURL: URL,
        destinationURL: URL,
        expectedBytes: Int64,
        expectedSHA256: String,
        onProgress: @escaping (_ completedBytes: Int64) -> Void
    ) throws {
        try? removeItemIfExists(at: destinationURL)
        fileManager.createFile(atPath: destinationURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: destinationURL)
        var gzFile: gzFile?
        do {
            gzFile = gzopen(sourceURL.path, "rb")
            guard let gzFile else {
                throw ConsumerAppError.invalidManifest("Failed to open gzip bundle artifact \(sourceURL.lastPathComponent)")
            }

            defer {
                gzclose(gzFile)
                try? outHandle.close()
            }

            var hasher = SHA256()
            var totalBytes: Int64 = 0
            let bufferSize = 256 * 1024
            var buffer = [UInt8](repeating: 0, count: bufferSize)

            while true {
                let readCount = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
                    guard let baseAddress = rawBuffer.baseAddress else {
                        return 0
                    }
                    return gzread(gzFile, baseAddress, UInt32(bufferSize))
                }
                if readCount < 0 {
                    var errorCode: Int32 = 0
                    let messagePtr = gzerror(gzFile, &errorCode)
                    let message = messagePtr.map { String(cString: $0) } ?? "unknown gzip read failure"
                    throw ConsumerAppError.invalidManifest("Failed to decompress gzip bundle \(sourceURL.lastPathComponent): \(message)")
                }
                if readCount == 0 {
                    break
                }
                let chunk = Data(buffer[0..<Int(readCount)])
                try outHandle.write(contentsOf: chunk)
                hasher.update(data: chunk)
                totalBytes += Int64(readCount)
                onProgress(totalBytes)
            }

            if totalBytes != expectedBytes {
                throw ConsumerAppError.invalidManifest(
                    "bundle db size mismatch after decompression: expected \(expectedBytes), got \(totalBytes)"
                )
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            if digest != expectedSHA256.lowercased() {
                throw ConsumerAppError.checksum("Checksum mismatch for decompressed bundle db \(sourceURL.lastPathComponent)")
            }
        } catch {
            try? outHandle.close()
            try? removeItemIfExists(at: destinationURL)
            throw error
        }
    }

    private func stageCopyOfActiveDB(forVersion version: String) throws -> URL {
        try BundlePathSafety.validateFileName(version)
        guard let current = try activeDatabaseURL(), fileManager.fileExists(atPath: current.path) else {
            throw ConsumerAppError.io("No active DB for delta patch")
        }
        let stageDir = try stagingDirectory()
        let out = stageDir.appendingPathComponent("\(version)-delta-\(UUID().uuidString).sqlite")
        try fileManager.copyItem(at: current, to: out)
        return out
    }

    private func writeMultipartStagingDB(
        parts: [BundleArtifact],
        manifest: V3BundleManifest,
        manifestURL: URL,
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?
    ) async throws -> URL {
        let sortedParts = parts.sorted { $0.file < $1.file }
        if sortedParts.isEmpty {
            throw ConsumerAppError.invalidManifest("db_parts is empty")
        }

        let declaredTotalBytes = manifest.db.bytes
        let assembledOut = try multipartAssembledCacheFileURL(manifest: manifest, sortedParts: sortedParts)
        let checkpointURL = try multipartAssembleCheckpointFileURL(manifest: manifest, sortedParts: sortedParts)
        if try isReusableCachedArtifact(
            assembledOut,
            expectedBytes: declaredTotalBytes,
            expectedSHA256: manifest.db.sha256,
            preserveOnMismatch: true
        ) {
            try? removeItemIfExists(at: checkpointURL)
            emitProgress(
                onProgress,
                stage: .assembling,
                detail: "Reusing cached assembled database",
                completedBytes: declaredTotalBytes,
                totalBytes: declaredTotalBytes
            )
            guard normalizedCompression(for: manifest.db) != nil else {
                return assembledOut
            }
            return try prepareDownloadedDB(
                artifactFile: assembledOut,
                artifact: manifest.db,
                version: manifest.bundleVersion,
                onProgress: onProgress
            )
        }

        if !fileManager.fileExists(atPath: assembledOut.path) {
            fileManager.createFile(atPath: assembledOut.path, contents: nil)
        }

        var totalBytes: Int64 = 0
        var nextPartIndex = 0
        if let checkpoint = try? loadMultipartAssembleCheckpoint(at: checkpointURL) {
            let expectedPrefixBytes = expectedMultipartPrefixBytes(parts: sortedParts, upToPartIndex: checkpoint.nextPartIndex)
            let existingBytes = (try? fileSize(assembledOut)) ?? 0
            if checkpoint.nextPartIndex >= 0,
               checkpoint.nextPartIndex <= sortedParts.count,
               checkpoint.assembledBytes == expectedPrefixBytes,
               existingBytes >= expectedPrefixBytes {
                nextPartIndex = checkpoint.nextPartIndex
                totalBytes = expectedPrefixBytes
            } else {
                try resetMultipartAssemblyState(assembledOut: assembledOut, checkpointURL: checkpointURL)
            }
        } else if ((try? fileSize(assembledOut)) ?? 0) > 0 {
            // Partial file without checkpoint is ambiguous; reset to keep recovery deterministic.
            try resetMultipartAssemblyState(assembledOut: assembledOut, checkpointURL: checkpointURL)
        }

        let outHandle = try FileHandle(forWritingTo: assembledOut)
        defer {
            try? outHandle.close()
        }
        try outHandle.truncate(atOffset: UInt64(max(0, totalBytes)))
        try outHandle.seekToEnd()

        if nextPartIndex > 0 {
            emitMultipartSequentialProgress(
                onProgress: onProgress,
                detail: "Resuming multipart assembly at part \(nextPartIndex + 1)/\(sortedParts.count)",
                parts: sortedParts,
                completedPartCount: nextPartIndex,
                activePartIndex: nil,
                activePartCompletedBytes: 0,
                completedBytes: totalBytes,
                totalBytes: declaredTotalBytes,
                stage: .assembling
            )
        }

        for index in nextPartIndex..<sortedParts.count {
            let part = sortedParts[index]
            let partURL = try resolveArtifactURL(part, relativeTo: manifestURL)
            let partLabel = "Part \(index + 1)/\(sortedParts.count): \(part.file)"
            let partStart = totalBytes

            emitMultipartSequentialProgress(
                onProgress: onProgress,
                detail: "Downloading \(partLabel)",
                parts: sortedParts,
                completedPartCount: index,
                activePartIndex: index,
                activePartCompletedBytes: 0,
                completedBytes: partStart,
                totalBytes: declaredTotalBytes,
                stage: .downloading
            )

            do {
                let partBytes = try await downloadAndAppendMultipartPart(
                    part: part,
                    partURL: partURL,
                    outHandle: outHandle
                ) { completedBytesInPart in
                    let overallCompleted = min(declaredTotalBytes, partStart + completedBytesInPart)
                    self.emitMultipartSequentialProgress(
                        onProgress: onProgress,
                        detail: "Downloading \(partLabel)",
                        parts: sortedParts,
                        completedPartCount: index,
                        activePartIndex: index,
                        activePartCompletedBytes: completedBytesInPart,
                        completedBytes: overallCompleted,
                        totalBytes: declaredTotalBytes,
                        stage: .downloading
                    )
                }
                totalBytes = partStart + partBytes
            } catch {
                // Roll back the partial part so restart can continue from last fully completed part.
                try outHandle.truncate(atOffset: UInt64(max(0, partStart)))
                try outHandle.seekToEnd()
                totalBytes = partStart
                throw error
            }

            try saveMultipartAssembleCheckpoint(
                MultipartAssembleCheckpoint(nextPartIndex: index + 1, assembledBytes: totalBytes),
                to: checkpointURL
            )
            emitMultipartSequentialProgress(
                onProgress: onProgress,
                detail: "Assembled \(index + 1)/\(sortedParts.count) parts",
                parts: sortedParts,
                completedPartCount: index + 1,
                activePartIndex: nil,
                activePartCompletedBytes: 0,
                completedBytes: totalBytes,
                totalBytes: declaredTotalBytes,
                stage: .assembling
            )
        }

        if totalBytes != declaredTotalBytes {
            throw ConsumerAppError.invalidManifest(
                "db_parts size mismatch: expected \(declaredTotalBytes), got \(totalBytes)"
            )
        }
        do {
            try validateSHA256(fileAt: assembledOut, expectedHex: manifest.db.sha256, label: "bundle db (assembled)")
            try? removeItemIfExists(at: checkpointURL)
            guard normalizedCompression(for: manifest.db) != nil else {
                return assembledOut
            }
            return try prepareDownloadedDB(
                artifactFile: assembledOut,
                artifact: manifest.db,
                version: manifest.bundleVersion,
                onProgress: onProgress
            )
        } catch {
            try? removeItemIfExists(at: assembledOut)
            try? removeItemIfExists(at: checkpointURL)
            throw error
        }
    }

    private func loadMultipartAssembleCheckpoint(at url: URL) throws -> MultipartAssembleCheckpoint? {
        guard fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try decoder.decode(MultipartAssembleCheckpoint.self, from: data)
    }

    private func saveMultipartAssembleCheckpoint(_ checkpoint: MultipartAssembleCheckpoint, to url: URL) throws {
        let data = try JSONEncoder().encode(checkpoint)
        try data.write(to: url, options: .atomic)
    }

    private func expectedMultipartPrefixBytes(parts: [BundleArtifact], upToPartIndex: Int) -> Int64 {
        guard upToPartIndex > 0 else {
            return 0
        }
        let upperBound = min(upToPartIndex, parts.count)
        var sum: Int64 = 0
        for index in 0..<upperBound {
            let next = max(0, parts[index].bytes)
            if sum > Int64.max - next {
                return Int64.max
            }
            sum += next
        }
        return sum
    }

    private func resetMultipartAssemblyState(assembledOut: URL, checkpointURL: URL) throws {
        try? removeItemIfExists(at: checkpointURL)
        try? removeItemIfExists(at: assembledOut)
        fileManager.createFile(atPath: assembledOut.path, contents: nil)
    }

    private nonisolated func emitMultipartSequentialProgress(
        onProgress: (@Sendable (BundleSyncProgress) -> Void)?,
        detail: String,
        parts: [BundleArtifact],
        completedPartCount: Int,
        activePartIndex: Int?,
        activePartCompletedBytes: Int64,
        completedBytes: Int64,
        totalBytes: Int64,
        stage: BundleSyncProgress.Stage
    ) {
        guard let onProgress else {
            return
        }
        let partDownloads = parts.enumerated().map { index, part in
            let label = "Part \(index + 1)/\(parts.count): \(part.file)"
            let total = max(0, part.bytes)
            if index < completedPartCount {
                return PartDownloadProgress(
                    id: part.file,
                    detail: "\(label) [completed]",
                    completedBytes: total,
                    totalBytes: total
                )
            }
            if activePartIndex == index {
                return PartDownloadProgress(
                    id: part.file,
                    detail: "\(label) [downloading]",
                    completedBytes: min(max(0, activePartCompletedBytes), total),
                    totalBytes: total
                )
            }
            return PartDownloadProgress(
                id: part.file,
                detail: "\(label) [waiting]",
                completedBytes: 0,
                totalBytes: total
            )
        }
        onProgress(
            BundleSyncProgress(
                stage: stage,
                detail: detail,
                completedBytes: max(0, min(completedBytes, totalBytes)),
                totalBytes: max(0, totalBytes),
                partDownloads: partDownloads
            )
        )
    }

    private func downloadAndAppendMultipartPart(
        part: BundleArtifact,
        partURL: URL,
        outHandle: FileHandle,
        onProgress: @escaping @Sendable (_ completedBytesInPart: Int64) -> Void
    ) async throws -> Int64 {
        let resolvedURL = try await resolveGitHubReleaseAssetAPIURLIfNeeded(partURL)
        let request = makeRequest(url: resolvedURL)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConsumerAppError.network("Unexpected non-HTTP response for \(partURL.absoluteString)")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ConsumerAppError.network("Unexpected HTTP response status=\(http.statusCode) url=\(response.url?.absoluteString ?? partURL.absoluteString)")
        }

        var hasher = SHA256()
        var downloadedBytes: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(256 * 1024)
        var lastProgressAt = Date.distantPast
        var lastProgressBytes: Int64 = -1

        func emitProgress(force: Bool) {
            let now = Date()
            if !force {
                let elapsed = now.timeIntervalSince(lastProgressAt)
                let byteDelta = downloadedBytes - lastProgressBytes
                if elapsed < 0.25 && byteDelta < (2 * 1024 * 1024) {
                    return
                }
            }
            lastProgressAt = now
            lastProgressBytes = downloadedBytes
            onProgress(downloadedBytes)
        }

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 256 * 1024 {
                try outHandle.write(contentsOf: buffer)
                hasher.update(data: buffer)
                downloadedBytes += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                emitProgress(force: false)
            }
        }
        if !buffer.isEmpty {
            try outHandle.write(contentsOf: buffer)
            hasher.update(data: buffer)
            downloadedBytes += Int64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
        }
        emitProgress(force: true)

        if downloadedBytes != part.bytes {
            throw ConsumerAppError.invalidManifest(
                "db part size mismatch for \(part.file): expected \(part.bytes), got \(downloadedBytes)"
            )
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if digest != part.sha256.lowercased() {
            throw ConsumerAppError.checksum("Checksum mismatch for bundle db part \(part.file)")
        }
        return downloadedBytes
    }

    private func resolveArtifactURL(_ artifact: BundleArtifact, relativeTo baseURL: URL) throws -> URL {
        if let raw = artifact.url?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL {
            return resolved
        }
        guard !artifact.file.isEmpty,
              let relative = URL(string: artifact.file, relativeTo: baseURL)?.absoluteURL else {
            throw ConsumerAppError.invalidManifest("Cannot resolve artifact URL for \(artifact.file)")
        }
        return relative
    }

    private func downloadData(from url: URL) async throws -> Data {
        let resolvedURL = try await resolveGitHubReleaseAssetAPIURLIfNeeded(url)
        let request = makeRequest(url: resolvedURL)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConsumerAppError.network("Unexpected non-HTTP response for \(url.absoluteString)")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ConsumerAppError.network(httpErrorMessage(requestURL: url, response: http, bodyPreviewData: data))
        }
        return data
    }

    private func downloadFile(
        from url: URL,
        onProgress: (@Sendable (_ completedBytes: Int64, _ totalBytes: Int64?) -> Void)? = nil
    ) async throws -> URL {
        let resolvedURL = try await resolveGitHubReleaseAssetAPIURLIfNeeded(url)
        let request = makeRequest(url: resolvedURL)
        let (tmpURL, response): (URL, URLResponse)
        if shouldUseBackgroundDownloadTransport() {
            (tmpURL, response) = try await BackgroundDownloadCenter.shared.download(
                request: request,
                requestURL: url,
                onProgress: onProgress
            )
        } else {
            (tmpURL, response) = try await downloadFileViaCurrentSession(
                request: request,
                requestURL: url,
                onProgress: onProgress
            )
        }
        guard let http = response as? HTTPURLResponse else {
            try? removeItemIfExists(at: tmpURL)
            throw ConsumerAppError.network("Unexpected non-HTTP response for \(url.absoluteString)")
        }
        guard (200...299).contains(http.statusCode) else {
            let previewData = try? Data(contentsOf: tmpURL)
            try? removeItemIfExists(at: tmpURL)
            throw ConsumerAppError.network(
                httpErrorMessage(
                    requestURL: url,
                    response: http,
                    bodyPreviewData: previewData
                )
            )
        }
        if let onProgress {
            let finalSize = (try? fileSize(tmpURL)) ?? 0
            let total = http.expectedContentLength > 0 ? http.expectedContentLength : nil
            onProgress(finalSize, total)
        }
        return tmpURL
    }

    private func shouldUseBackgroundDownloadTransport() -> Bool {
        let protocolClasses = session.configuration.protocolClasses ?? []
        return protocolClasses.isEmpty
    }

    private func downloadFileViaCurrentSession(
        request: URLRequest,
        requestURL: URL,
        onProgress: (@Sendable (_ completedBytes: Int64, _ totalBytes: Int64?) -> Void)? = nil
    ) async throws -> (URL, URLResponse) {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        var observation: NSKeyValueObservation?
        var progressPoller: Task<Void, Never>?
        defer {
            observation?.invalidate()
            progressPoller?.cancel()
        }

        return try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: request) { tmpURL, response, error in
                progressPoller?.cancel()
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let tmpURL, let response else {
                    continuation.resume(throwing: ConsumerAppError.network("Empty download response for \(requestURL.absoluteString)"))
                    return
                }
                let retainedURL = tempRoot.appendingPathComponent("download-\(UUID().uuidString).tmp")
                do {
                    if FileManager.default.fileExists(atPath: retainedURL.path) {
                        try FileManager.default.removeItem(at: retainedURL)
                    }
                    try FileManager.default.moveItem(at: tmpURL, to: retainedURL)
                    continuation.resume(returning: (retainedURL, response))
                } catch {
                    continuation.resume(throwing: error)
                }
            }

            if let onProgress {
                observation = task.progress.observe(\.completedUnitCount, options: [.initial, .new]) { progress, _ in
                    let totalUnitCount = progress.totalUnitCount
                    let totalBytes: Int64? = totalUnitCount > 0 ? totalUnitCount : nil
                    onProgress(progress.completedUnitCount, totalBytes)
                }
                progressPoller = Task.detached(priority: .utility) { [weak task] in
                    guard let task else {
                        return
                    }
                    while !Task.isCancelled {
                        let expected = task.countOfBytesExpectedToReceive
                        let totalBytes: Int64? = expected > 0 ? expected : nil
                        let completed = max(0, task.countOfBytesReceived)
                        onProgress(completed, totalBytes)
                        if task.state == .completed || task.state == .canceling {
                            break
                        }
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                }
            }
            task.resume()
        }
    }

    private func emitProgress(
        _ onProgress: (@Sendable (BundleSyncProgress) -> Void)?,
        stage: BundleSyncProgress.Stage,
        detail: String,
        completedBytes: Int64,
        totalBytes: Int64,
        partDownloads: [PartDownloadProgress] = []
    ) {
        guard let onProgress else {
            return
        }
        onProgress(
            BundleSyncProgress(
                stage: stage,
                detail: detail,
                completedBytes: max(0, completedBytes),
                totalBytes: max(0, totalBytes),
                partDownloads: partDownloads
            )
        )
    }

    private func resolveGitHubReleaseAssetAPIURLIfNeeded(_ url: URL) async throws -> URL {
        url
    }

    private func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("YouSpeedConsumer/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func httpErrorMessage(
        requestURL: URL,
        response: HTTPURLResponse,
        bodyPreviewData: Data?
    ) -> String {
        let finalURL = response.url?.absoluteString ?? requestURL.absoluteString
        let status = response.statusCode
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "unknown"

        var bodyPreview = ""
        if let bodyPreviewData, !bodyPreviewData.isEmpty {
            let head = bodyPreviewData.prefix(384)
            if var text = String(data: head, encoding: .utf8) {
                text = text.replacingOccurrences(of: "\n", with: " ")
                text = text.replacingOccurrences(of: "\r", with: " ")
                bodyPreview = " body_preview=\"\(text)\""
            } else {
                bodyPreview = " body_preview=<non-utf8 \(head.count)b>"
            }
        }

        let host = response.url?.host?.lowercased() ?? requestURL.host?.lowercased() ?? ""
        let githubPrivateHint: String
        if (status == 403 || status == 404), (host.contains("github.com") || host.contains("githubusercontent.com")) {
            githubPrivateHint = " hint=\"GitHub asset may be private or inaccessible without auth\""
        } else {
            githubPrivateHint = ""
        }

        return "Unexpected HTTP response status=\(status) url=\(finalURL) content_type=\(contentType)\(bodyPreview)\(githubPrivateHint)"
    }

    private func validateSHA256(data: Data, expectedHex: String, label: String) throws {
        let digest = SHA256.hash(data: data)
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        if actual != expectedHex.lowercased() {
            throw ConsumerAppError.checksum("Checksum mismatch for \(label)")
        }
    }

    private func validateSHA256(fileAt url: URL, expectedHex: String, label: String) throws {
        let actual = try fileSHA256(at: url)
        if actual != expectedHex.lowercased() {
            throw ConsumerAppError.checksum("Checksum mismatch for \(label)")
        }
    }

    /// Verifies materialized SQLite bytes once, before installing a download or
    /// delta result. Installed bundles reuse the identity persisted at activation.
    private func validatePreparedDatabase(
        at url: URL,
        artifact: BundleArtifact,
        label: String,
        verifiedSHA256: String? = nil
    ) throws -> String {
        let expectedBytes = expectedInstalledBytes(for: artifact)
        let expectedSHA = expectedInstalledSHA256(for: artifact).lowercased()
        guard expectedBytes > 0,
              expectedSHA.range(
                of: "^[0-9a-f]{64}$",
                options: .regularExpression
              ) != nil else {
            throw ConsumerAppError.invalidManifest("Invalid installed database digest metadata")
        }
        let attrs = try fileManager.attributesOfItem(atPath: url.path)
        let actualBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard actualBytes == expectedBytes else {
            throw ConsumerAppError.checksum("Byte-count mismatch for \(label)")
        }
        // Downloads already verify their final bytes during transfer/assembly or
        // decompression. Only a newly applied delta still needs a checksum pass.
        let actualSHA = try verifiedSHA256 ?? fileSHA256(at: url).lowercased()
        guard actualSHA == expectedSHA else {
            throw ConsumerAppError.checksum("Checksum mismatch for \(label)")
        }
        return actualSHA
    }

    /// Loading an installed database never reads its contents to verify it again.
    /// Older installations can recover their identity from the saved manifest.
    private func installedDatabaseSHA256(
        _ state: ActiveBundleState,
        at dbURL: URL
    ) -> String? {
        if let storedSHA = state.dbSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !storedSHA.isEmpty {
            return storedSHA
        }
        let manifestURL = dbURL.deletingLastPathComponent()
            .appendingPathComponent("bundle-manifest.v3.json")
        if let manifest = decodeManifestIfPresent(at: manifestURL),
           manifest.bundleVersion == state.bundleVersion,
           manifest.region == state.region,
           manifest.db.file == dbURL.lastPathComponent {
            return expectedInstalledSHA256(for: manifest.db)
        }
        return nil
    }

    private func installedDatabaseIsAvailable(at url: URL) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else {
            return false
        }
        guard ((attributes[.size] as? NSNumber)?.int64Value ?? 0) > 0 else { return false }
        let manifestURL = url.deletingLastPathComponent().appendingPathComponent("bundle-manifest.v3.json")
        if let manifest = decodeManifestIfPresent(at: manifestURL), let packed = manifest.packedBase {
            guard (try? packed.validate(databaseFile: manifest.db.file)) != nil else { return false }
            for artifact in packed.artifacts {
                let companion = url.deletingLastPathComponent().appendingPathComponent(artifact.file)
                guard let size = try? fileSize(companion), size == expectedInstalledBytes(for: artifact) else { return false }
            }
        } else if url.pathExtension.lowercased() == "yspc" {
            // A packed context without its generation manifest is incomplete.
            return false
        }
        return true
    }

    private func fileSHA256(at url: URL) throws -> String {
        let inHandle = try FileHandle(forReadingFrom: url)
        defer {
            try? inHandle.close()
        }

        var hasher = SHA256()
        var hasMoreBytes = true
        while hasMoreBytes {
            // Release Foundation buffers between reads, even for multi-GB bundles.
            hasMoreBytes = try autoreleasepool {
                guard let chunk = try inHandle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty else {
                    return false
                }
                hasher.update(data: chunk)
                return true
            }
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func fileSize(_ url: URL) throws -> Int64 {
        let attrs = try fileManager.attributesOfItem(atPath: url.path)
        let sizeNum = attrs[.size] as? NSNumber
        return sizeNum?.int64Value ?? 0
    }

    private func removeItemIfExists(at url: URL) throws {
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    private func sqliteCompanionURL(for dbURL: URL, suffix: String) -> URL {
        URL(fileURLWithPath: dbURL.path + suffix)
    }

    private func cleanupStagingArtifacts() throws {
        let stageDir = try stagingDirectory()
        let entries = try fileManager.contentsOfDirectory(
            at: stageDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        if !entries.isEmpty {
            Self.logger.notice("startup_recovery cleanup staging count=\(entries.count, privacy: .public)")
        }
        for entry in entries {
            try? removeItemIfExists(at: entry)
        }
    }

    private func cleanupMultipartCacheArtifacts(removeAll: Bool) throws {
        let cacheDir = try multipartPartsCacheDirectory()
        let entries = try fileManager.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        if !entries.isEmpty {
            Self.logger.notice(
                "startup_recovery cleanup multipart_cache count=\(entries.count, privacy: .public) remove_all=\(removeAll, privacy: .public)"
            )
        }
        for entry in entries {
            if removeAll || entry.pathExtension.lowercased() == "json" {
                try? removeItemIfExists(at: entry)
            }
        }
    }

    private func pruneInactiveBundles(keepingVersions: Set<String>) throws {
        _ = keepingVersions
        let bundlesRoot = try bundlesDir()
        let entries = try fileManager.contentsOfDirectory(
            at: bundlesRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else {
                continue
            }
            if entry.lastPathComponent == "seed" {
                continue
            }
            let manifestURL = entry.appendingPathComponent("bundle-manifest.v3.json")
            if fileManager.fileExists(atPath: manifestURL.path) {
                continue
            }
            if firstSQLiteFileName(in: entry) != nil {
                continue
            }
            // A country/shard region retains its existing nested layout. The
            // top-level country is a container, not an abandoned generation.
            if containsStoredBundleDescendant(in: entry, bundlesRoot: bundlesRoot) {
                continue
            }
            try? removeItemIfExists(at: entry)
        }
    }

    private func containsStoredBundleDescendant(in directory: URL, bundlesRoot: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let descendants = fileManager.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else {
            return false
        }
        for case let candidate as URL in descendants {
            guard let properties = try? candidate.resourceValues(forKeys: keys), properties.isSymbolicLink != true else {
                descendants.skipDescendants()
                continue
            }
            guard properties.isDirectory == true else { continue }
            guard (try? BundlePathSafety.descendant(candidate, of: bundlesRoot)) != nil else {
                descendants.skipDescendants()
                continue
            }
            let manifestURL = candidate.appendingPathComponent("bundle-manifest.v3.json")
            guard let manifestProperties = try? manifestURL.resourceValues(forKeys: keys),
                  manifestProperties.isRegularFile == true, manifestProperties.isSymbolicLink != true,
                  let manifest = decodeManifestIfPresent(at: manifestURL),
                  (try? validateManifestCompatibility(manifest)) != nil else { continue }
            let artifacts = [manifest.db] + (manifest.packedBase?.artifacts ?? [])
            if artifacts.allSatisfy({ artifact in
                let file = candidate.appendingPathComponent(artifact.file)
                guard (try? BundlePathSafety.descendant(file, of: candidate)) != nil,
                      let values = try? file.resourceValues(forKeys: keys) else { return false }
                return values.isRegularFile == true && values.isSymbolicLink != true
            }) { return true }
        }
        return false
    }

    private func ensureSufficientDiskSpace(requiredBytes: Int64, reason: String) throws {
        guard requiredBytes > 0 else {
            return
        }
        guard let availableBytes = availableDiskSpaceBytes() else {
            return
        }
        let minimumRequired = requiredBytes > Int64.max - minimumFreeDiskReserveBytes
            ? Int64.max
            : requiredBytes + minimumFreeDiskReserveBytes
        guard availableBytes >= minimumRequired else {
            throw ConsumerAppError.io(
                "Insufficient free disk space for \(reason). Required at least \(byteCountString(minimumRequired)), available \(byteCountString(availableBytes))."
            )
        }
    }

    private func availableDiskSpaceBytes() -> Int64? {
        do {
            let root = try rootDir()
            let values = try root.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityForOpportunisticUsageKey,
                .volumeAvailableCapacityKey,
            ])
            if let important = values.volumeAvailableCapacityForImportantUsage {
                return important
            }
            if let opportunistic = values.volumeAvailableCapacityForOpportunisticUsage {
                return opportunistic
            }
            if let available = values.volumeAvailableCapacity {
                return Int64(available)
            }
            return nil
        } catch {
            return nil
        }
    }

    private func byteCountString(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func validateManifestCompatibility(_ manifest: V3BundleManifest) throws {
        try BundleCompatibility.validate(
            manifest, appVersion: resourceBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        )
    }

    func quickValidateDB(at url: URL, runQuickCheck: Bool = true) throws {
        let db = try PackedBundleRuntime.openReadOnly(path: url.path)
        defer { sqlite3_close(db) }

        try BundleCompatibility.validateSettlementCapability(db: db)
        let required = ["ways", "ways_rtree", "way_geom"]
        for table in required {
            let escaped = table.replacingOccurrences(of: "'", with: "''")
            let acceptedKinds = table == "way_geom" ? "('table','view')" : "('table')"
            let sql = "SELECT 1 FROM sqlite_master WHERE type IN \(acceptedKinds) AND name='\(escaped)' LIMIT 1"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  let stmt else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw ConsumerAppError.sqlite("prepare failed for schema check: \(msg)")
            }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) != SQLITE_ROW {
                throw ConsumerAppError.sqlite("missing table in v3 db: \(table)")
            }
        }

        guard runQuickCheck else {
            return
        }
        var check: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check", -1, &check, nil) == SQLITE_OK,
              let check else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw ConsumerAppError.sqlite("quick_check prepare failed: \(msg)")
        }
        defer { sqlite3_finalize(check) }
        // A successful PRAGMA execution can return integrity errors as rows.
        // Only its sole "ok" row establishes that the database passed.
        guard sqlite3_step(check) == SQLITE_ROW,
              let result = sqlite3_column_text(check, 0) else {
            throw ConsumerAppError.sqlite("quick_check returned no result: \(String(cString: sqlite3_errmsg(db)))")
        }
        let resultText = String(cString: result)
        guard resultText == "ok" else {
            throw ConsumerAppError.sqlite("quick_check failed: \(resultText)")
        }
        guard sqlite3_step(check) == SQLITE_DONE else {
            throw ConsumerAppError.sqlite("quick_check did not finish with a single ok result")
        }
    }

    private func decodePatchSQL(from patchData: Data, artifact: BundleArtifact) throws -> String {
        let rawCompression = artifact.compression?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let compression: String
        if rawCompression.isEmpty {
            if artifact.file.lowercased().hasSuffix(".zlib") || artifact.file.lowercased().hasSuffix(".sqlz") {
                compression = "zlib"
            } else {
                compression = "none"
            }
        } else {
            compression = rawCompression
        }

        let sqlData: Data
        switch compression {
        case "none", "identity":
            sqlData = patchData
        case "zlib":
            if #available(iOS 13.0, macOS 10.15, *) {
                do {
                    sqlData = try (patchData as NSData).decompressed(using: .zlib) as Data
                } catch {
                    throw ConsumerAppError.invalidManifest("Failed to decompress zlib patch \(artifact.file): \(error.localizedDescription)")
                }
            } else {
                throw ConsumerAppError.invalidManifest("zlib delta patch compression requires iOS 13+")
            }
        default:
            throw ConsumerAppError.invalidManifest("Unsupported delta patch compression '\(compression)' for \(artifact.file)")
        }

        guard let patchSQL = String(data: sqlData, encoding: .utf8) else {
            throw ConsumerAppError.invalidManifest("Delta patch is not valid UTF-8 SQL text: \(artifact.file)")
        }
        return patchSQL
    }

    private func applyPatchSQL(_ patchSQL: String, toDBPath path: String) throws {
        guard !path.utf8.contains(0) else { throw ConsumerAppError.sqlite("Invalid delta database path") }
        var error = [CChar](repeating: 0, count: 1024)
        let code = path.withCString { filePath in
            patchSQL.withCString { sql in
                applyAuthorizedBundleDelta(filePath, sql, patchSQL.utf8.count, &error, 1024)
            }
        }
        guard code == SQLITE_OK else { throw ConsumerAppError.sqlite("delta patch failed: \(String(cString: error))") }
    }

    private func nowUTC() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private func shouldForceFullReload(currentVersion: String?, targetVersion: String, maxAgeDays: Int) -> Bool {
        guard let currentVersion else {
            return false
        }
        if currentVersion == "seed" {
            // Allow incremental promotion from bundled seed when the release provides
            // an explicit seed -> target (or chained) delta path.
            return false
        }
        if currentVersion == targetVersion {
            return false
        }
        guard let currentDay = parseDayVersion(currentVersion),
              let targetDay = parseDayVersion(targetVersion) else {
            return true
        }
        let deltaDays = Int(targetDay.timeIntervalSince(currentDay) / 86400.0)
        return deltaDays > maxAgeDays
    }

    private func parseDayVersion(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)
    }
}

private struct MultipartAssembleCheckpoint: Codable, Sendable {
    let nextPartIndex: Int
    let assembledBytes: Int64
}
