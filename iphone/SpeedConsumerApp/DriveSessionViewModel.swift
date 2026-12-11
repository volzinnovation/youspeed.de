import CoreLocation
import AVFoundation
import Foundation
import OSLog
import Speech
import UIKit

struct TunnelModeTracker {
    enum State: String, Equatable {
        case inactive
        case active
    }

    private(set) var state: State = .inactive

    mutating func reset() {
        state = .inactive
    }

    mutating func consumeFix(isTunnelSegment: Bool) {
        state = isTunnelSegment ? .active : .inactive
    }

    var isTunnelModeActive: Bool {
        state != .inactive
    }
}

private final class ConfirmationTonePlayer {
    private static let sampleRate: Double = 44_100
    private static let frequencyHz: Double = 432
    private static let durationSeconds: Double = 0.18
    private static let amplitude: Float = 0.30

    private let toneBuffer: AVAudioPCMBuffer?
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private(set) var isPlaying = false

    init() {
        toneBuffer = Self.makeToneBuffer()
    }

    func play() {
        guard let toneBuffer else {
            return
        }
        stop()

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.duckOthers])
        try? session.setActive(true)

        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: toneBuffer.format)
        playerNode.scheduleBuffer(toneBuffer, at: nil, options: [.interrupts]) { [weak self] in
            DispatchQueue.main.async {
                self?.stopAndDeactivate()
            }
        }

        do {
            try engine.start()
        } catch {
            stopAndDeactivate()
            return
        }

        self.engine = engine
        self.playerNode = playerNode
        isPlaying = true
        playerNode.play()
    }

    private func stopAndDeactivate() {
        stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func stop() {
        isPlaying = false
        playerNode?.stop()
        engine?.stop()
        playerNode = nil
        engine = nil
    }

    private static func makeToneBuffer() -> AVAudioPCMBuffer? {
        let frameCount = Int(sampleRate * durationSeconds)
        guard frameCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let channel = buffer.floatChannelData?.pointee else {
            return nil
        }

        let attackFrames = max(1, Int(sampleRate * 0.012))
        let releaseFrames = max(1, Int(sampleRate * 0.04))
        for frame in 0..<frameCount {
            let t = Double(frame) / sampleRate
            let wave = sin(2.0 * Double.pi * frequencyHz * t)
            let attack = min(1.0, Double(frame) / Double(attackFrames))
            let release = min(1.0, Double(frameCount - frame) / Double(releaseFrames))
            let envelope = Float(min(attack, release))
            channel[frame] = Float(wave) * amplitude * envelope
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        return buffer
    }
}

enum TrafficSignFeedbackMode: String, CaseIterable, Identifiable {
    case spokenSpeed = "spoken_speed"
    case spokenSpeedAndSigns = "spoken_speed_and_signs"
    case sound
    case silent

    var id: String { rawValue }

    var label: String {
        switch self {
        case .spokenSpeed:
            return NSLocalizedString("drive_recorder.settings.tsr_feedback_spoken", comment: "")
        case .spokenSpeedAndSigns:
            return NSLocalizedString("drive_recorder.settings.tsr_feedback_spoken_signs", comment: "")
        case .sound:
            return NSLocalizedString("drive_recorder.settings.tsr_feedback_sound", comment: "")
        case .silent:
            return NSLocalizedString("drive_recorder.settings.tsr_feedback_silent", comment: "")
        }
    }
}

/// Prevents a confirmed sign from speaking or chiming on every camera frame.
/// Fusion track IDs suppress repeats for the complete recorder session; the
/// short context cooldown also covers a detector that briefly loses a track.
struct TrafficSignFeedbackGate {
    private struct RecentRecognition: Equatable {
        let speedKmh: Int
        let wayID: String
        let direction: TrafficSignTravelDirection
        let timestamp: Date
    }

    private var emittedTrackKeys = Set<String>()
    private var recentRecognition: RecentRecognition?
    private let fragmentedTrackCooldown: TimeInterval

    init(fragmentedTrackCooldown: TimeInterval = 8) {
        self.fragmentedTrackCooldown = max(0, fragmentedTrackCooldown)
    }

    mutating func shouldEmit(
        trackID: String?,
        speedKmh: Int,
        context: TrafficSignDetectionContext,
        timestamp: Date
    ) -> Bool {
        guard speedKmh > 0 else { return false }
        let normalizedTrackID = trackID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trackKey = normalizedTrackID.flatMap {
            $0.isEmpty
                ? nil
                : "\(context.wayId):\(context.travelDirection.rawValue):\($0):\(speedKmh)"
        }
        let current = RecentRecognition(
            speedKmh: speedKmh,
            wayID: context.wayId,
            direction: context.travelDirection,
            timestamp: timestamp
        )
        if let trackKey {
            guard emittedTrackKeys.insert(trackKey).inserted else { return false }
            recentRecognition = current
            return true
        }

        // A missing track ID is rare, but can occur while a track is being
        // rebuilt. Only that ambiguous case uses a short context cooldown;
        // distinct non-empty track IDs always represent distinct signs.
        if let recentRecognition,
           recentRecognition.speedKmh == current.speedKmh,
           recentRecognition.wayID == current.wayID,
           recentRecognition.direction == current.direction,
           abs(current.timestamp.timeIntervalSince(recentRecognition.timestamp))
                < fragmentedTrackCooldown {
            return false
        }

        recentRecognition = current
        return true
    }

    mutating func reset() {
        emittedTrackKeys.removeAll(keepingCapacity: true)
        recentRecognition = nil
    }
}

enum AppScreenshotState: String {
    case trafficSignPictogram = "traffic-sign-pictogram"
    case countryPenalty = "country-penalty"
    case warnLevel0 = "warn-level-0"
    case warnLevel1 = "warn-level-1"
    case warnLevel2 = "warn-level-2"
    case warnLevel3 = "warn-level-3"
    case cameraLimitActive = "camera-limit-active"
    case mobidataSigns = "mobidata-signs"
    case osmInventorySigns = "osm-inventory-signs"
    case pedestrianZone = "pedestrian-zone"
    case autobahnUnlimitedAbove130 = "autobahn-unlimited-above-130"

    struct Fixture {
        let currentSpeedKmh: Double
        let speedLimitKmh: Int?
        let speedLimitDisplayText: String?
        let isUnlimitedSpeedLimitActive: Bool
        let streetName: String
        let cityName: String
        let wayID: String
        let insideCity: Bool
        let latitude: Double
        let longitude: Double
        let gpsHorizontalAccuracyM: Double
        let gpsSignalBars: Int

        var baseEffectiveSpeedLimitState: EffectiveSpeedLimitState {
            EffectiveSpeedLimitState.base(
                localValue: speedLimitDisplayText == "Schritt" ? "walk" : nil,
                bundledSpeedKmh: speedLimitKmh,
                bundledUnlimited: isUnlimitedSpeedLimitActive
            )
        }
    }

    static func current(processInfo: ProcessInfo = .processInfo) -> AppScreenshotState? {
        let raw = processInfo.environment["YOUSPEED_SCREENSHOT_STATE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let raw, !raw.isEmpty else {
            return nil
        }
        return AppScreenshotState(rawValue: raw)
    }

    var fixture: Fixture {
        switch self {
        case .trafficSignPictogram:
            return AppScreenshotState.warnLevel0.fixture
        case .mobidataSigns, .osmInventorySigns:
            return AppScreenshotState.cameraLimitActive.fixture
        case .countryPenalty:
            let input = CountryPenaltyScreenshotInput.current()
            let place: (String, String, Double, Double)
            switch input.countryCode {
            case "FRA": place = ("Avenue de la République", "Paris", 48.8566, 2.3522)
            case "BEL": place = ("Rue de la Loi / Wetstraat", "Bruxelles / Brussel", 50.8466, 4.3528)
            case "NLD": place = ("Damrak", "Amsterdam", 52.3676, 4.9041)
            case "CHE": place = ("Bahnhofstrasse", "Zürich", 47.3769, 8.5417)
            default: place = ("Durlacher Allee", "Karlsruhe", 49.0102, 8.4266)
            }
            return Fixture(currentSpeedKmh: Double(input.postedLimitKmh + input.deltaKmh), speedLimitKmh: input.postedLimitKmh,
                           speedLimitDisplayText: nil, isUnlimitedSpeedLimitActive: false,
                           streetName: place.0, cityName: place.1, wayID: "country-review-\(input.countryCode)",
                           insideCity: input.insideCity, latitude: place.2, longitude: place.3, gpsHorizontalAccuracyM: 5, gpsSignalBars: 4)
        case .warnLevel0:
            return Fixture(
                currentSpeedKmh: 47,
                speedLimitKmh: 50,
                speedLimitDisplayText: nil,
                isUnlimitedSpeedLimitActive: false,
                streetName: "Durlacher Allee",
                cityName: "Karlsruhe",
                wayID: "karlsruhe-warn-0",
                insideCity: true,
                latitude: 49.0102,
                longitude: 8.4266,
                gpsHorizontalAccuracyM: 6,
                gpsSignalBars: 4
            )
        case .warnLevel1:
            return Fixture(
                currentSpeedKmh: 67,
                speedLimitKmh: 50,
                speedLimitDisplayText: nil,
                isUnlimitedSpeedLimitActive: false,
                streetName: "Durlacher Allee",
                cityName: "Karlsruhe",
                wayID: "karlsruhe-warn-1",
                insideCity: true,
                latitude: 49.0102,
                longitude: 8.4266,
                gpsHorizontalAccuracyM: 6,
                gpsSignalBars: 4
            )
        case .warnLevel2:
            return Fixture(
                currentSpeedKmh: 73,
                speedLimitKmh: 50,
                speedLimitDisplayText: nil,
                isUnlimitedSpeedLimitActive: false,
                streetName: "Durlacher Allee",
                cityName: "Karlsruhe",
                wayID: "karlsruhe-warn-2",
                insideCity: true,
                latitude: 49.0102,
                longitude: 8.4266,
                gpsHorizontalAccuracyM: 6,
                gpsSignalBars: 4
            )
        case .warnLevel3:
            return Fixture(
                currentSpeedKmh: 86,
                speedLimitKmh: 50,
                speedLimitDisplayText: nil,
                isUnlimitedSpeedLimitActive: false,
                streetName: "Durlacher Allee",
                cityName: "Karlsruhe",
                wayID: "karlsruhe-warn-3",
                insideCity: true,
                latitude: 49.0102,
                longitude: 8.4266,
                gpsHorizontalAccuracyM: 6,
                gpsSignalBars: 4
            )
        case .cameraLimitActive:
            return Fixture(
                currentSpeedKmh: 0,
                speedLimitKmh: 30,
                speedLimitDisplayText: nil,
                isUnlimitedSpeedLimitActive: false,
                streetName: "Lindenweg",
                cityName: "Bad Herrenalb",
                wayID: "bad-herrenalb-camera-limit-active",
                insideCity: true,
                latitude: 48.7966,
                longitude: 8.4361,
                gpsHorizontalAccuracyM: 5,
                gpsSignalBars: 4
            )
        case .pedestrianZone:
            return Fixture(
                currentSpeedKmh: 5,
                speedLimitKmh: nil,
                speedLimitDisplayText: "Schritt",
                isUnlimitedSpeedLimitActive: false,
                streetName: "Im Kloster",
                cityName: "Bad Herrenalb",
                wayID: "bad-herrenalb-pedestrian-zone",
                insideCity: true,
                latitude: 48.7966,
                longitude: 8.4361,
                gpsHorizontalAccuracyM: 5,
                gpsSignalBars: 4
            )
        case .autobahnUnlimitedAbove130:
            return Fixture(
                currentSpeedKmh: 142,
                speedLimitKmh: nil,
                speedLimitDisplayText: nil,
                isUnlimitedSpeedLimitActive: true,
                streetName: "A 5",
                cityName: "Karlsruhe",
                wayID: "autobahn-unlimited-130-plus",
                insideCity: false,
                latitude: 49.0180,
                longitude: 8.3501,
                gpsHorizontalAccuracyM: 5,
                gpsSignalBars: 4
            )
        }
    }
}

struct CountryPenaltyScreenshotInput {
    let countryCode: String
    let deltaKmh: Int
    let postedLimitKmh: Int
    let insideCity: Bool
    let highway: String?

    static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        Self(countryCode: PenaltyCountryCode.normalized(environment["YOUSPEED_SCREENSHOT_COUNTRY"]) ?? "FRA",
             deltaKmh: min(200, max(0, Int(environment["YOUSPEED_SCREENSHOT_DELTA"] ?? "0") ?? 0)),
             postedLimitKmh: min(200, max(1, Int(environment["YOUSPEED_SCREENSHOT_LIMIT"] ?? "50") ?? 50)),
             insideCity: environment["YOUSPEED_SCREENSHOT_INSIDE_CITY"] != "0",
             highway: environment["YOUSPEED_SCREENSHOT_HIGHWAY"])
    }
}

enum MatcherDebugProfile: String, CaseIterable, Identifiable {
    case m1
    case m2
    case m3
    case m4
    case m5
    case m6
    case m7
    case m8
    case m9
    case m10
    case m11
    case m12

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .m1: return "M1"
        case .m2: return "M2"
        case .m3: return "M3"
        case .m4: return "M4"
        case .m5: return "M5"
        case .m6: return "M6"
        case .m7: return "M7"
        case .m8: return "M8"
        case .m9: return "M9"
        case .m10: return "M10"
        case .m11: return "M11"
        case .m12: return "M12"
        }
    }

    var displayName: String {
        switch self {
        case .m1: return "Connected baseline"
        case .m2: return "Nearest + street-ref continuity"
        case .m3: return "M2 + connected-candidate gate"
        case .m4: return "Corridor raw mini-HMM"
        case .m5: return "Corridor-aware final"
        case .m6: return "M2 + urban consecutive distance-gap release"
        case .m7: return "M6 + 10m search window"
        case .m8: return "M6 + no-ref street-name continuity"
        case .m9: return "M8 + guarded stale-ref suppression"
        case .m10: return "M9 + node-direction-aware junction release"
        case .m11: return "M10 + topology-only particle sequence"
        case .m12: return "M11 + 10-fix HMM/Viterbi"
        }
    }

    var debugLabel: String { "\(shortLabel) \(displayName)" }

    var matchingModel: V3SpeedLimitService.MatchingModel {
        switch self {
        case .m1: return .connectedBaseline
        case .m2: return .simpleSpeedRefHeuristic
        case .m3: return .simpleSpeedRefConnectedHeuristic
        case .m4: return .corridorHMMRawMiniHMM
        case .m5: return .corridorHMM
        case .m6: return .simpleSpeedRefUrbanReleaseHeuristic
        case .m7: return .simpleSpeedRefUrbanReleaseNarrowWindowHeuristic
        case .m8: return .simpleSpeedRefStreetNameFallbackHeuristic
        case .m9: return .simpleSpeedRefStreetNameGuardHeuristic
        case .m10: return .simpleSpeedRefStreetNameGuardNodeAwareHeuristic
        case .m11: return .simpleSequenceParticleHeuristic
        case .m12: return .simpleSequenceViterbiHeuristic
        }
    }

    static let defaultProfile: MatcherDebugProfile = .m7
    static let forcedProfileVersion: Int = 8

    static func resolveInitialProfile(storedRawValue: String?, forcedVersion: Int) -> MatcherDebugProfile {
        if forcedVersion < forcedProfileVersion {
            return defaultProfile
        }
        guard let storedRawValue else {
            return defaultProfile
        }
        return MatcherDebugProfile(rawValue: storedRawValue) ?? defaultProfile
    }
}

final class PanoramaxLocalDeletionIntentRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var itemIDsByBatch: [String: Set<String>] = [:]

    func mark(batchID: String, itemIDs: Set<String>) {
        guard !itemIDs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        itemIDsByBatch[batchID, default: []].formUnion(itemIDs)
    }

    func contains(batchID: String, itemID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return itemIDsByBatch[batchID]?.contains(itemID) == true
    }

    func clear(batchID: String, itemIDs: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        itemIDsByBatch[batchID]?.subtract(itemIDs)
        if itemIDsByBatch[batchID]?.isEmpty == true {
            itemIDsByBatch[batchID] = nil
        }
    }

    /// Clears only deletion requests that are no longer present in the
    /// durable queue. A failed queue mutation keeps its intent, preventing a
    /// pending upload from starting after the maintenance task returns.
    func reconcile(
        batchID: String,
        requestedItemIDs: Set<String>,
        remainingItemIDs: Set<String>
    ) {
        clear(
            batchID: batchID,
            itemIDs: requestedItemIDs.subtracting(remainingItemIDs)
        )
    }
}

enum PanoramaxGalleryDeletionPolicy {
    /// Pending items are blocked by `PanoramaxLocalDeletionIntentRegistry` at
    /// the pre-transport boundary. Cancellation is reserved for the deleted
    /// current item or a batch-level create/poll request with no item boundary.
    @discardableResult
    static func cancelUploadTaskIfNeeded(
        _ task: Task<Void, Never>?,
        deleting itemIDs: Set<String>,
        inFlightItemID: String?,
        batchState: PanoramaxBatchState?
    ) -> Bool {
        guard let task, !itemIDs.isEmpty else { return false }
        let deletesCurrentItem = inFlightItemID.map(itemIDs.contains) ?? false
        let deletesDuringBatchRequest = batchState == .creatingUploadSet || batchState == .processing
        guard deletesCurrentItem || deletesDuringBatchRequest else { return false }
        task.cancel()
        return true
    }
}

@MainActor
final class DriveSessionViewModel: NSObject, ObservableObject {
    /// Provisional v1.4 foundations: local only; no upload/recognizer hook yet.
    let signCollectionFoundation = SignCollectionFoundation()
    private let panoramaxSignFilter = SignCaptureFilter()
    @Published var panoramaxRecognizedSignsOnly = UserDefaults.standard.bool(forKey: "youspeed.panoramax.recognized_signs_only") {
        didSet {
            guard panoramaxRecognizedSignsOnly != oldValue else { return }
            UserDefaults.standard.set(panoramaxRecognizedSignsOnly, forKey: "youspeed.panoramax.recognized_signs_only")
            if panoramaxRecognizedSignsOnly { panoramaxInventorySignsOnly = false }
            panoramaxSignFilter.reset(); applyPanoramaxConfiguration()
        }
    }
    @Published var panoramaxInventorySignsOnly = UserDefaults.standard.bool(forKey: "youspeed.panoramax.inventory_signs_only") {
        didSet {
            guard panoramaxInventorySignsOnly != oldValue else { return }
            UserDefaults.standard.set(panoramaxInventorySignsOnly, forKey: "youspeed.panoramax.inventory_signs_only")
            if panoramaxInventorySignsOnly { panoramaxRecognizedSignsOnly = false }
            applyPanoramaxConfiguration()
        }
    }
    private let inventorySignEncounters = InventorySignEncounterRuntime(journal: InventorySignJournal(evidenceSink: { payload, at in
        TripJournal.shared.signEvent(payload, at: at)
    }))
    @Published private(set) var inventorySecondarySign: InventoryTrafficSign?
    private var inventorySecondaryDisplay = InventorySecondaryDisplaySelection()
    private var lastInventoryEndEncounterID: String?
    private var inventorySecondaryExpiryTask: Task<Void, Never>?
    private var cameraSecondaryDisplayWindow = SecondarySignDisplayWindow()
    private var cameraSecondaryDeadline: ContinuousClock.Instant?
    private var cameraSecondaryExpiryTask: Task<Void, Never>?
    @Published private var cameraSecondaryExpired = false
    private var lastInventoryDisplayDiagnostic: String?
    private var secondaryUIPresentationTracker=SignUIPresentationTracker()
    private var primaryUIPresentationTracker=SignUIPresentationTracker()
    private var primarySignProbe = CameraSignPresentationProvenance()
    private var secondarySignProbe = CameraSignPresentationProvenance()
    private var currentSignProbeOrigin: CameraSignPresentationOrigin?
    var primarySignVisibleResponseOrigin: CameraSignPresentationOrigin? {
        guard CameraSignPresentationProvenance.enabled, !isInSpeedCaptureMode,
              trafficSignPendingSpeedKmh == nil, !trafficSignEndOverlayVisible,
              effectiveSpeedLimitState.source == .camera else { return nil }
        return primarySignProbe.origin(inCaptureSession: driveCaptureCoordinator?.activeCaptureSessionID)
    }
    var secondarySignVisibleResponseOrigin: CameraSignPresentationOrigin? {
        guard CameraSignPresentationProvenance.enabled,
              let descriptor = secondaryUIPresentationDescriptor, descriptor.sourceID == "camera",
              descriptor.identity == secondarySignProbe.identity else { return nil }
        return secondarySignProbe.origin(inCaptureSession: driveCaptureCoordinator?.activeCaptureSessionID)
    }
    private func logSignProbeSource(surface: String, identity: String?, origin: CameraSignPresentationOrigin?) {
        guard CameraSignPresentationProvenance.enabled, let identity else { return }
        let fields: [String: Any] = ["schemaVersion": 1, "surface": surface, "identity": identity,
            "frameID": origin?.frameID as Any? ?? NSNull(),
            "captureSessionID": origin?.captureSessionID as Any? ?? NSNull(),
            "captureHostSeconds": origin?.captureHostSeconds as Any? ?? NSNull(),
            "status": origin == nil ? "missing_causal_capture" : "causal_capture_available",
            "paintObserved": false, "captureDefinition": "triggering_producer_exposure",
            "firstAppearanceCaptureKnown": false]
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) { appendTSRLog("visible_response_source_v1=\(text)") }
    }
    private(set) var secondaryDisplayChangeReason="initial"
    var secondaryUIPresentationDescriptor: SignUIPresentationDescriptor? {
        guard trafficSignPictogramEnabled else { return nil }
        if let sign=inventorySecondarySign {
            return .init(surface:"secondary",itemID:sign.signID,sourceID:sign.sourceID,identityKind:"inventory_sign",
                signID:sign.signID,signCode:sign.code,triggerAt:inventorySecondaryDisplay.triggeredAt,
                bundleSHA256:activeBundleDBSHA256,bundleVersion:activeBundleVersion)
        }
        if let sign=trafficSignPictogramForDisplay {
            return .init(surface:"secondary",itemID:sign.classID,sourceID:"camera",identityKind:"classifier_class",
                signCode:sign.signCode,classID:sign.classID,bundleSHA256:activeBundleDBSHA256,bundleVersion:activeBundleVersion)
        }
        return nil
    }
    var primarySpeedUIPresentationDescriptor: SignUIPresentationDescriptor? {
        guard !isInSpeedCaptureMode else { return nil }
        if trafficSignEndOverlayVisible, let sign=trafficSignEndPictogram {
            return .init(surface:"primary_speed",itemID:sign.classID,sourceID:"camera",
                identityKind:"end_overlay",signCode:sign.signCode,classID:sign.classID,
                bundleSHA256:activeBundleDBSHA256,bundleVersion:activeBundleVersion)
        }
        if let pending=trafficSignPendingSpeedKmh {
            return .init(surface:"primary_speed",itemID:String(pending),sourceID:"camera_candidate",
                identityKind:"pending_limit",value:String(pending),bundleSHA256:activeBundleDBSHA256,bundleVersion:activeBundleVersion)
        }
        let value:String
        switch effectiveSpeedLimitState.value {
        case .numeric(let speed): value=String(speed)
        case .walk: value="walk"
        case .unlimited: value="unlimited"
        case .unknown: value="unknown"
        }
        let provenance=effectiveSpeedLimitState.source == .bundle ? currentBundleSpeedProvenance : nil
        let source=effectiveSpeedLimitState.source.rawValue
        let itemID="\(value):\(provenance?.kind.rawValue ?? source):\(provenance?.signID ?? "")"
        return .init(surface:"primary_speed",itemID:itemID,sourceID:source,identityKind:"effective_limit",
            value:value,provenance:provenance,bundleSHA256:activeBundleDBSHA256,bundleVersion:activeBundleVersion)
    }
    func recordDashboardUIPresentation(visible: Bool, screenMounted: Bool, applicationActive: Bool,
                                        reason: String, at: Date = Date()) {
        let events=secondaryUIPresentationTracker.update(secondaryUIPresentationDescriptor,visible:visible,
            screenMounted:screenMounted,applicationActive:applicationActive,at:at,reason:reason)
            + primaryUIPresentationTracker.update(primarySpeedUIPresentationDescriptor,visible:visible,
            screenMounted:screenMounted,applicationActive:applicationActive,at:at,reason:reason)
        guard debugLoggingEnabled else { return }
        for event in events {
            if let data=try? JSONSerialization.data(withJSONObject:event.fields,options:[.sortedKeys]),
               let json=String(data:data,encoding:.utf8) { appendTSRLog("ui_presentation_v1=\(json)",timestamp:at) }
        }
    }
    private var inventoryBoundaryPassageTracker = InventoryBoundaryPassageTracker()
    private var inventoryBundleIdentity: String?
    private var lastInventoryCancellationID: String?
    private var inventoryEstablishedCityContext: Bool?
    private var cameraTownLocality = CameraTownLocalityLatch()
    private var inventoryTownBoundaryWayID: String?
    private var inventoryEndResetScope: (way:String,direction:Int)?
    private var inventoryTownOrigin: BundleSpeedProvenance?
    private var inventoryEndOrigin: BundleSpeedProvenance?
    var inventorySignLogURL: URL? {
        let url=inventorySignEncounters.journal.url
        return FileManager.default.fileExists(atPath:url.path) ? url : nil
    }
    var trafficSignPictogramForDisplay: TrafficSignPresentationCatalog.Sign? {
        guard trafficSignPictogramEnabled else { return nil }
        if let inventorySecondarySign {
            return trafficSignPresentationCatalog?.sign(forInventory: inventorySecondarySign)
        }
        return cameraSecondaryExpired ? nil : trafficSignPictogram
    }
    var inventorySecondaryValueText: String? {
        guard let sign = inventorySecondarySign, let valueText = sign.parameterText else { return nil }
        let provider = MobiDataSignSourcePresentation.isMobiData(sourceID: sign.sourceID) ? "MobiData BW"
            : sign.sourceID == "osm-traffic-sign" ? "OSM" : nil
        return provider.map { valueText + " · " + $0 } ?? valueText
    }
    lazy var signCollection = SignCollectionCoordinator(foundation: signCollectionFoundation)
    #if DEBUG
    /// Opt-in device-test access to the actual app owner, avoiding a second loaded model/camera.
    private(set) static weak var testActiveInstance: DriveSessionViewModel?
    var testDriveCaptureCoordinator: DriveCaptureCoordinator? { driveCaptureCoordinator }
    var testTrafficSignRuntime: TrafficSignRuntime? { trafficSignRuntime }
    var testIsDriving: Bool { isDriving }
    var testPanoramaxQueueStore: PanoramaxQueueStore? { panoramaxQueueStore }
    var testSpeedCaptureConfirmationTone: (() -> Void)?
    #endif
    private nonisolated static let logger = Logger(subsystem: "de.youspeed.SpeedConsumer", category: "session")
    private nonisolated static let tsrLogger = Logger(subsystem: "de.youspeed.SpeedConsumer", category: "tsr")
    enum SpeedCaptureMode: Equatable {
        case idle
        case speakingPrompt
        case listening
        case evaluating
        case saving
    }

    enum StartupDataState: String {
        case loading
        case ready
        case failed
    }

    struct BundleDownloadOption: Identifiable, Hashable {
        let id: String
        let countryCode: String
        let countryName: String
        let displayName: String
        let endpoint: V3ManifestEndpoint
    }

    struct BundleDownloadCountrySection: Identifiable, Hashable {
        let id: String
        let countryCode: String
        let countryName: String
        let options: [BundleDownloadOption]
    }

    @Published var syncStatus: String = "not_synced"
    @Published var syncProgressStage: String = "idle"
    @Published var syncProgressDetail: String = ""
    private var validationDeadline: Date?
    var syncValidationDeadline: Date? {
        syncProgressStage == BundleSyncProgress.Stage.validating.rawValue ? validationDeadline : nil
    }
    @Published var syncProgressCompletedBytes: Int64 = 0
    @Published var syncProgressTotalBytes: Int64 = 0
    @Published var syncProgressBytesPerSecond: Double = 0
    @Published var syncProgressETASeconds: Double?
    @Published var syncPartDownloads: [PartDownloadProgress] = []
    @Published var maintenanceMessage: String = ""
    @Published private(set) var firstLocationPackStatus = NSLocalizedString("first_location.waiting", comment: "")
    @Published private(set) var countryModelPackStatus = NSLocalizedString("first_location.model_waiting", comment: "")
    private let regionalPackCatalog = RegionalPackCatalog.bundled()
    private let countryPackRegistry = TrafficSignCountryPackRegistry.bundled()
    private var countryPackSelection = TrafficSignCountrySelection()
    private var penaltyCountrySelection = PenaltyCountrySelection()
    @Published private(set) var penaltyRulesAreApplicable = false
    private var lastPenaltyFixTimestamp: Double?
    private var latestPenaltyFixIsValid = false
    private var penaltyCountryExpiryTask: Task<Void, Never>?
    private var activeMapCountryCode: String?
    private var penaltyRulesUseBundledSource = false
    private var firstLocationRegion: RegionalPackCatalog.Region?
    private var hasRequestedOnboardingLocation = false
    @Published private(set) var recommendedBundleOptionID: String?
    @Published private(set) var onboardingStateLoaded = false
    @Published private(set) var onboardingCompleted = false
    @Published private(set) var onboardingStep = 0
    @Published private(set) var onboardingLocationAuthorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var onboardingHasPreciseLocation = false
    deinit {
        upcomingSpeedLimitExpiryTask?.cancel()
        inventorySecondaryExpiryTask?.cancel()
        cameraSecondaryExpiryTask?.cancel()
        penaltyCountryExpiryTask?.cancel()
        bundleMetadataTask?.cancel()
        bundleMetadataIndexTask?.cancel()
        bundleTargetsTask?.cancel()
        trafficSignSupplementaryExpiryTask?.cancel()
    }
    @Published var driveStatus: String = "stopped"
    @Published var activeBundleVersion: String = "none"
    @Published var activeDBPath: String = ""
    @Published var currentSpeedKmh: Double = 0
    @Published private(set) var drivingControlsAllowed = true
    @Published private(set) var phoneIsFlat = false
    @Published private(set) var drivingControlHasSignal = false
    @Published private(set) var cameraTSRDaylightAllowed = false
    private var daylightTransitionGeneration = 0
    private var lastLoggedCameraDaylightReason: String?
    private var speedControlsAllowed = true
    private var drivingControlAngleDegrees: Double?
    private var drivingControlObservedAt: Date?
    private var drivingControlAccuracy: Double?
    private let drivingControlPostureMotion = DrivingControlPostureMotion()
    @Published private(set) var stationarySpeedObservedAt: Date?
    @Published private(set) var isVisionDismissalListening = false
    @Published private(set) var upcomingSpeedLimit: UpcomingSpeedLimitCandidate?
    @Published private(set) var inactiveSpeedLimitPreview: ConditionalSpeedPreview?
    @Published private(set) var activeConditionalRestrictionText: String?
    var upcomingSpeedLimitForDisplay: UpcomingSpeedLimitCandidate? {
        guard !isInSpeedCaptureMode, trafficSignPendingSpeedKmh == nil, !trafficSignEndOverlayVisible else { return nil }
#if DEBUG
        if isScreenshotMode, ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_UPCOMING"] == "1" {
            return .init(signID: "screenshot-upcoming", sourceID: "synthetic-fixture",
                snapshotSHA256: "fixture", ruleID: "fixture", originWayID: "fixture", direction: 1,
                stationM: 220, speedKmh: 20, distanceM: 120)
        }
#endif
        return upcomingSpeedLimit
    }
    private var upcomingSpeedLimitTracker = UpcomingSpeedLimitTracker()
    private var upcomingSpeedLimitGeneration: UInt64 = 0
    private var upcomingSpeedLimitExpiryTask: Task<Void, Never>?
    private var upcomingSpeedLimitDiagnostic: String?
    @Published var speedLimitKmh: Int?
    @Published var speedLimitDisplayText: String?
    @Published var limitWayID: String?
    @Published var limitStreetName: String?
    @Published var limitCityName: String?
    @Published var limitCityPlaceName: String?
    @Published var limitCityDistrictName: String?
    @Published var lastError: String = ""
    @Published var currentLatitude: Double?
    @Published var currentLongitude: Double?
    @Published var gpsHorizontalAccuracyM: Double?
    @Published var gpsSignalBars: Int = 0
    @Published var lookupMaxCandidates: Int = 512
    @Published var lastLookupStatus: String = "idle"
    @Published var lastLookupQueryMs: Double = 0
    @Published var lastLookupCandidateCount: Int = 0
    @Published var lastLookupSpeedCandidateCount: Int = 0
    @Published var lastLookupNearestCandidateM: Double?
    @Published var lastLookupNearestSpeedCandidateM: Double?
    @Published var lastLookupInsideCity: Bool?
    @Published private(set) var lastLookupHighway: String?
    @Published var lastLookupCitySource: String = "n/a"
    @Published var lastLookupCityResolveMs: Double = 0
    @Published var lastLookupCityCandidateBoundaries: Int = 0
    @Published var lastLookupCityContainingBoundaries: Int = 0
    @Published var lastLookupCityPlaceCandidates: Int = 0
    @Published var lookupEventLog: [String] = []
    @Published var gpsFixCount: Int = 0
    @Published var gpsLogPath: String = ""
    @Published var matchLogPath: String = ""
    @Published var tsrLogPath: String = ""
    @Published var lastCandidateTraces: [MatchCandidateTrace] = []
    @Published var lastSelectionTrace: [MatchSelectionTrace] = []
    @Published private(set) var startupLogReviewState: StartupLogReviewState = .checking
    @Published private(set) var startupLogError = ""
    private var startupLogTask: Task<Void, Never>?
    private var startupLogRetryClears = false
    @Published private(set) var debugLoggingEnabled = DebugLogPersistence.shared.isEnabled
    @Published var startupDataState: StartupDataState = .loading
    @Published var startupProgress: Double = 0
    @Published var startupDetail: String = "Lokale Daten werden vorbereitet"
    @Published var observationDraftVoiceCommand: String = ""
    @Published var localObservations: [LocalObservation] = []
    @Published var localObservationStreetNames: [String: String] = [:]
    @Published var localObservationStatus: String = ""
    @Published var lastExportDirectoryPath: String = ""
    @Published var localObservationShareURL: URL?
    @Published private(set) var bundleDownloadSections: [BundleDownloadCountrySection] = []
    @Published private(set) var downloadedBundleCountByRegion: [String: Int] = [:]
    @Published private(set) var downloadedBundleLatestVersionByRegion: [String: String] = [:]
    @Published private(set) var expectedBundleBytesByRegion: [String: Int64] = [:]
    @Published private(set) var activeDownloadOptionID: String?
    @Published private(set) var bundleDownloadErrors: [String: String] = [:]
    @Published private(set) var missingCoverageDownloadOptionID: String?
    var missingCoverageDownloadOption: BundleDownloadOption? {
        bundleDownloadSections.flatMap(\.options).first { $0.id == missingCoverageDownloadOptionID }
    }

    private struct BundleDownloadRequest: Identifiable {
        let option: BundleDownloadOption
        let firstLocationSetup: Bool
        var id: String { option.id }
    }
    @Published private var bundleDownloadQueue = BundleDownloadQueue<BundleDownloadRequest>()
    var queuedBundleDownloadIDs: [String] { bundleDownloadQueue.ids }

    func cancelQueuedBundleDownload(_ option: BundleDownloadOption) {
        bundleDownloadQueue.remove(id: option.id)
    }

    private func startNextBundleDownload() {
        guard let request = bundleDownloadQueue.next(isBusy: isManagingBundles) else { return }
        startBundleDownload(request.option, firstLocationSetup: request.firstLocationSetup)
    }

    @Published private(set) var bundleMetadataByRegion: [String: BundleDisplayMetadata] = [:]
    @Published private(set) var bundleMetadataStateByRegion: [String: BundleMetadataLoadState] = [:]
    @Published private(set) var installedBundleMetadataByRegion: [String: BundleDisplayMetadata] = [:]
    @Published private(set) var installedBundleTotalBytesByRegion: [String: Int64] = [:]
    @Published private(set) var bundleInventoryError = false
    @Published private(set) var isDeletingBundle = false
    @Published var dataManagerSelectedOptionID: String?
    @Published var dataManagerMapViewport = RegionMapViewport.overview
    let dataManagerMapCatalog = OfficialRegionMapCatalog.bundled()
    private var bundleMetadataIndexTask: Task<Void, Never>?
    private var bundleMetadataIndexCheckedAt: Date?
    private var bundleMetadataIndexCacheLoaded = false
    private var bundleMetadataTask: Task<Void, Never>?
    private var bundleMetadataTaskRegion: String?
    private var bundleMetadataPriorState = BundleMetadataLoadState.unknown
    @Published var dashcamRecordingEnabled: Bool {
        didSet {
            guard dashcamRecordingEnabled != oldValue else { return }
            UserDefaults.standard.set(dashcamRecordingEnabled, forKey: Self.dashcamRecordingEnabledDefaultsKey)
        }
    }
    @Published var trafficSignRecognitionEnabled: Bool {
        didSet {
            guard trafficSignRecognitionEnabled != oldValue else { return }
            signCollection.visualTSRChanged(enabled: trafficSignRecognitionEnabled)
            UserDefaults.standard.set(trafficSignRecognitionEnabled, forKey: Self.trafficSignRecognitionEnabledDefaultsKey)
            trafficSignRecognitionState = trafficSignRecognitionEnabled ? .unavailable : .disabled
            trafficSignDebugRoadContextInvalid = false
            trafficSignDebugGenerationSessionContextMismatch = false
            trafficSignDebugRuntimeUnhealthy = false
            handleTrafficSignRecognitionSettingChange()
        }
    }
    @Published var showDetectedLanes: Bool {
        didSet {
            UserDefaults.standard.set(showDetectedLanes, forKey: "youspeed.drive_recorder.show_detected_lanes")
            refreshLaneDetectionActivity(reason: "lane_overlay_toggle")
        }
    }
    private var lastLoggedLaneCaptureConfiguration: String?
    let lanePreviewSession = RoadPathSession(previewMode: true)
    lazy var laneDetectionRuntime = LaneDetectionRuntime(previewSession: lanePreviewSession, calibrationStore: visualCalibrationStore)
    let roadPathSession = RoadPathSession()
    let visualCalibrationStore = VisualRoadCalibrationStore()
    lazy var intelRoadPreview = IntelRoadPreviewRuntime(calibrationStore: visualCalibrationStore)
    var legacyLaneWorkloadPreview: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["LANE_FULL_WORKLOAD_RUN_ID"] != nil
        #else
        return false
        #endif
    }
    private var laneDepartureEvaluator = LaneDepartureEvaluator()
    private var laneDepartureMotionHistory = LaneDepartureMotionHistory()
    private var roadAssistanceScope: String?
    private var lastDepartureFixUTC: Date?
    private var lastRoadGeometryLogTime = -Double.infinity
    private var lastDepartureDiagnostic: String?
    private var lastDepartureLogTime = -Double.infinity
    private let visualCalibrationPreviewConsumer = VisualRoadCalibrationPreviewConsumer()
    @Published private(set) var visualRoadCalibration: VisualRoadCalibration?
    @Published private(set) var visualCalibrationPreview: VisualRoadCalibrationPreview?
    @Published private(set) var visualCalibrationActive = false
    var visualCalibrationStatus: String { driveCaptureCoordinator?.lastCaptureDetail ?? "" }
    var lanePreviewSourceGeometry: LanePreviewSourceGeometry? { driveCaptureCoordinator?.lanePreviewSourceGeometry }
    var lanePreviewActivityAllowed: Bool {
        trafficSignApplicationIsActive && driveCaptureCoordinator?.state == .recording
    }
    var lanePreviewContextAvailable: Bool {
        !trafficSignRecognitionEnabled || (trafficSignFrameContextIsCurrent && latestTrafficSignDetectionContext?.isValid == true)
    }
    private var lastLanePresentationSignature: String?
    private var lastLanePresentationLogUptime = -Double.infinity

    func logLanePreviewPresentation(_ diagnostic: LanePreviewPresentationDiagnostic) {
        guard debugLoggingEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let source = diagnostic.source, profile = diagnostic.calibration
        let signature = "\(diagnostic.decision.mode.rawValue):\(diagnostic.decision.reason):\(source?.geometryKey ?? "none"):\(profile?.revision ?? "none"):\(diagnostic.matureBoundaryCount)"
        guard now - lastLanePresentationLogUptime >= 0.5,
              signature != lastLanePresentationSignature || now - lastLanePresentationLogUptime >= 5 else { return }
        lastLanePresentationSignature = signature; lastLanePresentationLogUptime = now
        var fields: [String: Any] = ["schemaVersion": 1, "mode": diagnostic.decision.mode.rawValue,
            "reason": diagnostic.decision.reason, "displayOnly": true,
            "matureBoundaryCount": diagnostic.matureBoundaryCount,
            "referenceLineCount": diagnostic.decision.referenceLines.count,
            "referenceOpacity": diagnostic.decision.referenceOpacity,
            "referenceDashed": diagnostic.decision.mode == .calibrationReference]
        if let source {
            fields["sourceGeometry"] = ["captureSessionID": source.captureSessionID,
                "rawWidth": source.rawWidth, "rawHeight": source.rawHeight,
                "imageWidth": source.imageWidth, "imageHeight": source.imageHeight,
                "rotationDegrees": source.rotationDegrees, "orientationKey": source.orientationKey,
                "sourceAgeMs": (now - source.observedAtUptimeSeconds) * 1000]
        }
        if let profile, let encoded = try? JSONEncoder().encode(profile),
           let object = try? JSONSerialization.jsonObject(with: encoded) { fields["visualCalibration"] = object }
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        appendTSRLog("lane_presentation_v1=\(json)", timestamp: Date())
    }

    private func recordRoadAssistance(_ frame: IntelRoadPreviewFrame) {
        guard trafficSignApplicationIsActive,
              frame.captureSessionID == driveCaptureCoordinator?.activeCaptureSessionID else { return }
        let scope = "\(frame.captureSessionID):\(frame.imageWidth)x\(frame.imageHeight):\(frame.rotationDegrees):\(frame.calibrationRevision ?? "none")"
        if roadAssistanceScope != scope {
            roadAssistanceScope = scope
            laneDepartureEvaluator.reset(); laneDepartureMotionHistory.reset()
            lastDepartureFixUTC = nil; lastDepartureDiagnostic = nil
        }
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let profile = visualCalibrationStore.snapshot().flatMap {
            $0.revision == frame.calibrationRevision ? $0 : nil
        }
        let rows = frame.overlay?.outline.rows ?? []
        let targetY = min(0.82, (profile?.roadBottomY ?? 0.92) - 0.06)
        let row = rows.min(by: { abs($0.left.y - targetY) < abs($1.left.y - targetY) })
            .flatMap { abs($0.left.y - targetY) <= 0.035 ? $0 : nil }
        var referenceX: Double?
        if let profile, let row {
            func guide(_ bottom: LanePoint, _ topX: Double) -> Double? {
                guard row.left.y >= profile.horizonY, row.left.y <= bottom.y else { return nil }
                let t = (row.left.y - profile.horizonY) / (bottom.y - profile.horizonY)
                return topX + t * (bottom.x - topX)
            }
            if let left = guide(profile.leftBottom, profile.leftTopX),
               let right = guide(profile.rightBottom, profile.rightTopX) { referenceX = (left + right) / 2 }
        }
        let sample = LaneDepartureSample(
            context: LaneDepartureContext(sessionID: frame.captureSessionID, imageWidth: frame.imageWidth,
                imageHeight: frame.imageHeight, orientation: String(frame.rotationDegrees),
                calibrationRevision: profile?.revision ?? "unavailable"),
            captureTimeSeconds: frame.captureHostSeconds, nowTimeSeconds: now,
            boundaries: row.map { LaneDepartureBoundaries(leftX: $0.left.x, rightX: $0.right.x,
                rowY: $0.left.y, confidence: nil, kind: .roadEnvelope, verified: false) },
            footprint: nil, imageReferenceX: referenceX,
            motion: laneDepartureMotionHistory.motion(at: frame.captureHostSeconds))
        let evaluation = laneDepartureEvaluator.evaluate(sample)
        guard debugLoggingEnabled else { return }
        var fields: [String: Any] = ["schemaVersion": 1,
            "model": "road-segmentation-adas-0001", "pipelineRevision": "v1.6-road-context-v1",
            "inputWidth": IntelRoadDetector.width, "inputHeight": IntelRoadDetector.height,
            "captureSessionID": frame.captureSessionID, "captureHostSeconds": frame.captureHostSeconds,
            "completedHostSeconds": frame.completedHostSeconds,
            "captureToRoadOutputMs": (frame.completedHostSeconds - frame.captureHostSeconds) * 1000,
            "outcome": frame.outcome, "imageWidth": frame.imageWidth, "imageHeight": frame.imageHeight,
            "rotationDegrees": frame.rotationDegrees, "calibrationRevision": frame.calibrationRevision as Any? ?? NSNull(),
            "roadRowCount": rows.count, "centerSegmentCount": frame.overlay?.centerMarkings.count ?? 0,
            "visibleResponseMeasured": false]
        if frame.captureHostSeconds - lastRoadGeometryLogTime >= 1 {
            lastRoadGeometryLogTime = frame.captureHostSeconds
            fields["roadRows"] = rows.map { [$0.left.y, $0.left.x, $0.right.x] }
            fields["centerMarkings"] = frame.overlay?.centerMarkings.map { $0.map { [$0.x, $0.y] } } ?? []
        }
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) { appendTSRLog("intel_road_frame_v1=\(text)") }
        let signature = "\(evaluation.status):\(String(describing: evaluation.side)):\(evaluation.basis):\(evaluation.reason)"
        if evaluation.shouldLogEvent || signature != lastDepartureDiagnostic || now - lastDepartureLogTime >= 5,
           let data = try? JSONEncoder().encode(evaluation),
           var fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            fields["captureSessionID"] = frame.captureSessionID
            fields["captureHostSeconds"] = frame.captureHostSeconds
            fields["imageReferenceX"] = referenceX as Any? ?? NSNull()
            fields["referenceRowY"] = row?.left.y as Any? ?? NSNull()
            if let encoded = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
               let text = String(data: encoded, encoding: .utf8) {
                lastDepartureDiagnostic = signature; lastDepartureLogTime = now
                appendTSRLog("lane_departure_silent_v1=\(text)")
            }
        }
    }

    func beginVisualRoadCalibration() {
        guard drivingControlsAllowed else { return }
        visualCalibrationActive = true
        visualCalibrationPreview = nil
        visualCalibrationPreviewConsumer.setEnabled(true)
        driveCaptureCoordinator?.setCalibrationPreviewConsumer(visualCalibrationPreviewConsumer)
        ensureVisualCalibrationCamera()
    }

    private func ensureVisualCalibrationCamera() {
        guard visualCalibrationActive, drivingControlsAllowed, trafficSignApplicationIsActive, let coordinator = driveCaptureCoordinator else { return }
        switch coordinator.state {
        case .disabled, .denied, .unavailable, .failed:
            coordinator.start(dashcamEnabled: false, trafficSignRecognitionEnabled: false,
                              panoramaxEnabled: false, purpose: .calibration,
                              allowCameraPermissionRequest: cameraPermissionMayBeRequested)
        default: break
        }
    }

    func endVisualRoadCalibration() {
        guard visualCalibrationActive else { return }
        visualCalibrationActive = false
        visualCalibrationPreviewConsumer.setEnabled(false)
        driveCaptureCoordinator?.setCalibrationPreviewConsumer(nil)
        visualCalibrationPreview = nil
        if driveCaptureCoordinator?.sessionPurpose == .calibration { driveCaptureCoordinator?.stop() }
        else { reconcileAutomaticCapture() }
    }

    @discardableResult func saveVisualRoadCalibration(_ draft: VisualRoadCalibration) -> Bool {
        guard drivingControlsAllowed, visualCalibrationActive, let frame = visualCalibrationPreview,
              Date().timeIntervalSince(frame.capturedAt) <= 2,
              draft.compatible(width: frame.width, height: frame.height, orientationKey: frame.orientationKey) else { return false }
        var saved = draft
        saved.revision = UUID().uuidString
        saved.imageWidth = frame.width; saved.imageHeight = frame.height
        guard visualCalibrationStore.save(saved) else { return false }
        visualRoadCalibration = saved
        // Only invalidate in-flight visual work whose coordinates predate the saved crop.
        trafficSignContextGeneration &+= 1
        roadPathSession.invalidateOverlay()
        lanePreviewSession.invalidateOverlay()
        updateTrafficSignWriteGate()
        refreshTrafficSignFrameSnapshot()
        appendTSRLog("event=visual_calibration_saved revision=\(saved.revision) width=\(saved.imageWidth) height=\(saved.imageHeight) orientation=\(saved.orientationKey) crop_left=\(saved.leftTopX)")
        return true
    }

    @Published var trafficSignRecognitionIndependentEnabled: Bool {
        didSet {
            guard trafficSignRecognitionIndependentEnabled != oldValue else { return }
            UserDefaults.standard.set(
                trafficSignRecognitionIndependentEnabled,
                forKey: Self.trafficSignRecognitionIndependentEnabledDefaultsKey
            )
            reconcileAutomaticCapture(allowTerminalRetry: true)
            appendCaptureConfigurationDiagnostic(reason: "independent_recognition_selection")
        }
    }
    @Published var trafficSignPictogramEnabled: Bool {
        didSet {
            UserDefaults.standard.set(trafficSignPictogramEnabled, forKey: "youspeed.drive_recorder.tsr_pictogram_enabled")
            secondaryDisplayChangeReason=trafficSignPictogramEnabled ? "display_enabled" : "display_disabled"
            if !trafficSignPictogramEnabled { resetTrafficSignPictogram(resetSupplementaryText: false,preserveDisplay:true) }
        }
    }
    @Published private(set) var trafficSignPictogram: TrafficSignPresentationCatalog.Sign?
    @Published private(set) var trafficSignSupplementaryText: TrafficSignSupplementaryOCRAnnotation?
    @Published private(set) var retainedTrafficSignSupplementaryText: TrafficSignSupplementaryOCRAnnotation?
    /// Visual recognition may precede OCR; this never enters the speed resolver.
    @Published private(set) var trafficSignPendingSpeedKmh: Int? {
        didSet { refreshUpcomingSpeedLimit() }
    }
    private var trafficSignSupplementaryExpiryTask: Task<Void, Never>?
    private var supplementaryTrafficSignSpeechGate = TrafficSignSecondarySpeechGate()
    private var lastSpokenTrafficSignSpeed: Int?
    private var lastSpokenTrafficSignSpeedAt = Date.distantPast
    private var lastSupplementarySpeechDiagnostic: String?

    var trafficSignNumericSupplementaryText: String? {
        if appScreenshotState == .cameraLimitActive, !isInSpeedCaptureMode,
           let text = ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_SUPPLEMENTARY_TEXT"] {
            return TrafficSignOCRTextFormatting.display(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        if !isInSpeedCaptureMode, let activeConditionalRestrictionText { return activeConditionalRestrictionText }
        guard !isInSpeedCaptureMode, let observation = retainedTrafficSignSupplementaryText,
              let speed = observation.primarySpeedKmh, speed > 0, speed == speedLimitKmh else { return nil }
        return observation.text
    }

    var trafficSignPictogramSupplementaryText: String? {
        if inventorySecondarySign != nil { return inventorySecondaryValueText }
        guard !isInSpeedCaptureMode, trafficSignPictogramEnabled,
              let observation = retainedTrafficSignSupplementaryText,
              observation.primarySpeedKmh == nil,
              observation.primaryClassID == trafficSignPictogram?.classID else { return nil }
        return observation.text
    }
    @Published private(set) var trafficSignEndOverlayVisible = false {
        didSet { refreshUpcomingSpeedLimit() }
    }
    @Published private(set) var trafficSignEndPictogram: TrafficSignPresentationCatalog.Sign?
    private var trafficSignPresentationCatalog = TrafficSignPresentationCatalog.bundled()
    private var trafficSignDisplayState = TrafficSignDisplayState()
    var trafficSignCityEntryRecognitionAvailable: Bool {
        ["city:start", "city_entry", "DE:310"].contains { trafficSignPresentationCatalog?.canRecognize($0) == true }
    }
    @Published var trafficSignFeedbackMode: TrafficSignFeedbackMode {
        didSet {
            guard trafficSignFeedbackMode != oldValue else { return }
            UserDefaults.standard.set(
                trafficSignFeedbackMode.rawValue,
                forKey: Self.trafficSignFeedbackModeDefaultsKey
            )
            trafficSignFeedbackGate.reset()
            secondaryTrafficSignSpeechGate.reset()
            supplementaryTrafficSignSpeechGate.reset()
            lastSpokenTrafficSignSpeed = nil
            cancelTrafficSignSpeech()
            Self.tsrLogger.notice(
                "timestamp=\(Self.trafficSignTimestamp(Date()), privacy: .public) setting=feedback mode=\(self.trafficSignFeedbackMode.rawValue, privacy: .public)"
            )
        }
    }
    @Published var panoramaxCaptureEnabled: Bool {
        didSet {
            guard panoramaxCaptureEnabled != oldValue else { return }
            UserDefaults.standard.set(panoramaxCaptureEnabled, forKey: Self.panoramaxCaptureEnabledDefaultsKey)
            reconcileAutomaticCapture(allowTerminalRetry: true)
            appendCaptureConfigurationDiagnostic(reason: "photo_capture_selection")
        }
    }
    @Published private(set) var screenOrientation = ScreenOrientation.load()
    @Published var screenOrientationError: String?
    @Published private(set) var driveInteractionPending = false
    @Published var driveInteractionError: String?
    private let driveInteractionGate = DriveInteractionGate()
    private var driveInteractionIntentAt: Date?

    func performDriveInteraction(_ action: @escaping () -> Void) {
        guard drivingControlsAllowed else { return }
        let intentAt = Date()
        driveInteractionGate.perform(
            needsFinalization: driveCaptureCoordinator?.needsDashcamFinalization ?? false,
            finalize: { [weak self] completion in
                guard let self, let coordinator = driveCaptureCoordinator else {
                    completion(.failure(DriveInteractionError.finalizationFailed))
                    return
                }
                coordinator.finalizeDashcamForInteraction(completion: completion)
            },
            changed: { [weak self] pending in self?.driveInteractionPending = pending },
            failed: { [weak self] error in self?.driveInteractionError = error.localizedDescription },
            action: { [weak self] in
                guard let self, self.drivingControlsAllowed else { return }
                if driveInteractionGate.didFinalizeForCurrentAction {
                    dashcamRecordingEnabled = false
                    syncDriveRecorderState()
                }
                self.driveInteractionIntentAt = intentAt
                defer { self.driveInteractionIntentAt = nil }
                action()
            }
        )
    }

    func cancelPendingDriveInteraction() {
        driveInteractionGate.cancel()
        driveInteractionPending = false
    }

    func selectScreenOrientation(_ selection: ScreenOrientation) {
        guard selection != screenOrientation else { return }
        performDriveInteraction { [weak self] in
            guard let self else { return }
            // Reject work still in flight under the previous frame coordinates.
            trafficSignContextGeneration &+= 1
            trafficSignDebugGenerationSessionContextMismatch = false
            trafficSignFrameContextIsCurrent = false
            latestTrafficSignDetectionContext = nil
            latestCollectionPhoneRoadMatch = nil
            trafficSignFrameState.update(nil)
            updateTrafficSignWriteGate()
            // Already confirmed limits and pictograms retain their ordinary
            // road/expiry rules; changing the mount only invalidates frames.
            driveCaptureCoordinator?.setScreenOrientation(selection)
            screenOrientationError = nil
            screenOrientation = selection
            UserDefaults.standard.set(selection.rawValue, forKey: ScreenOrientation.defaultsKey)
            ManualScreenOrientationController.shared.selection = selection
        }
    }

    @Published private(set) var driveRecorderState: DriveRecorderState = .disabled
    @Published private(set) var driveRecorderStartedAt: Date?
    @Published private(set) var dashcamFileURL: URL?
    @Published private(set) var dashcamRecordings: [DashcamRecording] = []
    @Published private(set) var driveRecorderDashcamActive = false
    @Published private(set) var driveRecorderDashcamTransitioning = false
    @Published private(set) var driveRecorderDashcamAvailable = false
    @Published private(set) var driveRecorderTrafficSignRecognitionActive = false
    @Published private(set) var driveRecorderTrafficSignRecognitionAvailable = false
    @Published private(set) var driveRecorderPanoramaxActive = false
    @Published private(set) var trafficSignRecognitionState: TrafficSignRecognitionState = .unavailable
    @Published private(set) var trafficSignDebugRoadContextInvalid = false
    @Published private(set) var trafficSignDebugGenerationSessionContextMismatch = false
    @Published private(set) var trafficSignDebugRuntimeUnhealthy = false
    @Published private(set) var trafficSignRecognitionLastEvent: TrafficSignRecognitionEvent?
    @Published private(set) var trafficSignRecognitionActiveOverride: TrafficSignTransientSpeedOverride?
    @Published private(set) var effectiveSpeedLimitState: EffectiveSpeedLimitState = .none
    @Published private(set) var trafficSignPassageUpdate: TrafficSignPassageFinalizerUpdate = .idle
    @Published private(set) var trafficSignRecognitionModelPackID: String?
    @Published private(set) var trafficSignRecognitionUnavailableDetail = "Traffic-sign recognition is unavailable."
    @Published private(set) var panoramaxCaptureState: PanoramaxRecorderState = .disabled
    @Published private(set) var panoramaxCaptureCount = 0
    @Published private(set) var drivingPhotoCaptureFailed = false
    @Published private(set) var panoramaxLastCaptureAt: Date?
    @Published private(set) var panoramaxLastCaptureDetail = "Noch keine Aufnahme"
    @Published private(set) var panoramaxLastAccuracyMeters: Double?
    @Published private(set) var panoramaxBatches: [PanoramaxBatchRecord] = []
    @Published private(set) var panoramaxUploadStatusByBatch: [String: String] = [:]
    @Published private(set) var panoramaxUploadProgressByBatch: [String: PanoramaxUploadProgress] = [:]
    @Published private(set) var activePanoramaxUploadBatchIDs: Set<String> = []
    @Published private(set) var panoramaxMaintenanceIssue: String?
    @Published private(set) var panoramaxQueueMaintenanceInProgress = false
    @Published var panoramaxTriggerMode: PanoramaxCaptureTriggerMode {
        didSet {
            UserDefaults.standard.set(panoramaxTriggerMode.rawValue, forKey: Self.panoramaxTriggerModeDefaultsKey)
            applyPanoramaxConfiguration()
        }
    }
    @Published var panoramaxMinimumDistanceMeters: Double {
        didSet {
            let clamped = min(max(panoramaxMinimumDistanceMeters, 10), 90)
            if clamped != panoramaxMinimumDistanceMeters { panoramaxMinimumDistanceMeters = clamped; return }
            UserDefaults.standard.set(panoramaxMinimumDistanceMeters, forKey: Self.panoramaxMinimumDistanceDefaultsKey)
            applyPanoramaxConfiguration()
        }
    }
    @Published var panoramaxMinimumIntervalSeconds: Double {
        didSet {
            let clamped = min(max(panoramaxMinimumIntervalSeconds, 5), 240)
            if clamped != panoramaxMinimumIntervalSeconds { panoramaxMinimumIntervalSeconds = clamped; return }
            UserDefaults.standard.set(panoramaxMinimumIntervalSeconds, forKey: Self.panoramaxMinimumIntervalDefaultsKey)
            applyPanoramaxConfiguration()
        }
    }
    @Published var panoramaxUnlimitedStorage: Bool {
        didSet {
            UserDefaults.standard.set(panoramaxUnlimitedStorage, forKey: Self.panoramaxUnlimitedStorageDefaultsKey)
            applyPanoramaxConfiguration()
            enforcePanoramaxStorageLimit()
        }
    }
    @Published var panoramaxStorageLimitMB: Double {
        didSet {
            let clamped = min(max(panoramaxStorageLimitMB, 100), 10_000)
            if clamped != panoramaxStorageLimitMB { panoramaxStorageLimitMB = clamped; return }
            UserDefaults.standard.set(panoramaxStorageLimitMB, forKey: Self.panoramaxStorageLimitDefaultsKey)
            applyPanoramaxConfiguration()
            enforcePanoramaxStorageLimit()
        }
    }
    @Published var panoramaxDeleteUploadedImages: Bool {
        didSet {
            UserDefaults.standard.set(
                panoramaxDeleteUploadedImages,
                forKey: Self.panoramaxDeleteUploadedImagesDefaultsKey
            )
            if panoramaxDeleteUploadedImages {
                retryCompletedPanoramaxRetention()
            }
        }
    }
    @Published private(set) var speedCaptureMode: SpeedCaptureMode = .idle {
        didSet { refreshUpcomingSpeedLimit() }
    }
    @Published private(set) var tunnelModeState: TunnelModeTracker.State = .inactive
    @Published private(set) var isUnlimitedSpeedLimitActive: Bool = false
    @Published private(set) var appScreenshotState: AppScreenshotState?
    @Published private(set) var activePenaltyRules: SpeedPenaltyRuleSet
    @Published private(set) var activePenaltyRulesFile: String
    @Published var audioAlertThresholdKmh: Int {
        didSet {
            let clamped = min(max(audioAlertThresholdKmh, 0), 80)
            if clamped != audioAlertThresholdKmh {
                audioAlertThresholdKmh = clamped
                return
            }
            guard audioAlertThresholdKmh != oldValue else {
                return
            }
            UserDefaults.standard.set(audioAlertThresholdKmh, forKey: Self.audioAlertThresholdDefaultsKey)
        }
    }
    @Published var audioAlertsEnabled: Bool {
        didSet {
            guard audioAlertsEnabled != oldValue else {
                return
            }
            UserDefaults.standard.set(audioAlertsEnabled, forKey: Self.audioAlertsEnabledDefaultsKey)
            if !audioAlertsEnabled {
                stopSpeechImmediately()
            }
        }
    }
    @Published var matcherDebugProfile: MatcherDebugProfile {
        didSet {
            guard matcherDebugProfile != oldValue else {
                return
            }
            UserDefaults.standard.set(matcherDebugProfile.rawValue, forKey: Self.matcherDebugProfileDefaultsKey)
            resetWayMatchContinuity()
            resetTunnelModeTracking()
            invalidateTrafficSignOverrideForBaseSourceMutation()
            if appScreenshotState == nil, !activeDBPath.isEmpty {
                speedLimitService = makeSpeedLimitService(dbPath: activeDBPath)
            }
        }
    }

    private let bundleManager = V3BundleManager()
    private let localObservationStore = LocalObservationStore()
    private let locationManager = CLLocationManager()
    private let speechSynthesizer = AVSpeechSynthesizer()
    private let captureConfirmationTonePlayer = ConfirmationTonePlayer()
    private let bundleTargetsSource = BundleTargetsSource()
    private var bundleTargetsConfig: V3BundleTargetsConfig?
    private var bundleTargetsTask: Task<Void, Never>?
    private var bundleTargetsCheckedAt: Date?
    private var manifestEndpoints: [V3ManifestEndpoint] {
        Self.manifestEndpoints(config: bundleTargetsConfig, bundle: .main, preferredCountryCode: "DEU")
    }
    let panoramaxAccount: PanoramaxAccountModel
    private var panoramaxQueueStore: PanoramaxQueueStore?
    private var speedLimitService: V3SpeedLimitService?
    private let speedLimitServicePool = V3SpeedLimitServicePool()
    private let mapLookupWorker = LatestPendingLookupWorker()
    private var mapLookupPauseState = MapLookupPauseState()
    private var localObservationRefreshRevision: UInt64 = 0
    private var driveCaptureCoordinator: DriveCaptureCoordinator?
    private var driveRecorderStartPending = false
    private var previousDriveCapturePurpose: DriveCaptureSessionPurpose?
    private var previousDriveCaptureState: DriveRecorderState = .disabled
    private let trafficSignFrameState = TrafficSignAtomicFrameState()
    private var trafficSignRuntime: TrafficSignRuntime?
    private var trafficSignRuntimeLoadTask: Task<Void, Never>?
    private var trafficSignRuntimeRequestedCountryCode: String?
    private var trafficSignRuntimeCountryCode: String?
    private var trafficSignApplicationIsActive = true
    private var trafficSignRecorderGeneration: UInt64 = 0
    private var trafficSignContextGeneration: UInt64 = 0
    private var trafficSignFrameContextIsCurrent = false
    private var trafficSignFeedbackGate = TrafficSignFeedbackGate()
    private var secondaryTrafficSignSpeechGate = TrafficSignSecondarySpeechGate()
    private var activeSpeechUtteranceID: ObjectIdentifier?
    private var trafficSignSpeechUtterance: AVSpeechUtterance?
    private var trafficSignSpeechIsSecondary = false
    private var lastTrafficSignConsoleLogSignature: String?
    private var lastTrafficSignConsoleLogAt = Date.distantPast
    private var lastTrafficSignDebugLogSignature: String?
    private var lastTrafficSignDebugLogAt = Date.distantPast
    private var latestTrafficSignLookupFixID = 0
    private var panoramaxUploadTasks: [String: Task<Void, Never>] = [:]
    private var panoramaxInFlightItemIDByBatch: [String: String] = [:]
    private let panoramaxLocalDeletionIntents = PanoramaxLocalDeletionIntentRegistry()
    private var panoramaxQueueMaintenanceTask: Task<Void, Never>?
    private var panoramaxQueueMaintenanceGeneration: UInt64 = 0
    private var panoramaxBatchPublicationGeneration: UInt64 = 0
    private var panoramaxStorageLimitTask: Task<Void, Never>?
    private var panoramaxStorageLimitGeneration: UInt64 = 0
    private var isDriving = false
    private var latestManualPhotoLocation: CLLocation?
#if DEBUG && targetEnvironment(simulator)
    private var manualPhotoTestFixture = false
#endif
    private var hasPreparedGPSLogFile = false
    private var preparedMatchLogURL: URL?
    private var preparedTSRLogURL: URL?
    private var lastProgressUIUpdate = Date.distantPast
    private var lastLoggedSyncProgressSignature: String = ""
    private var lastDownloadProgressAt: Date?
    private var lastDownloadProgressBytes: Int64?
    private var syncBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var syncTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var lastAudioFeedbackAt = Date.distantPast
    private var lastAnnouncedSpeechText: String?
    private var wasDrivingBanWarningActive = false
    private var lastDrivingBanWarningAt = Date.distantPast
    private var recentSpeedSampleLocations: [CLLocation] = []
    private var previousMatchedWayID: String?
    private var previousMatchedHighway: String?
    private var previousMatchedEndpointProximityM: Double?
    private var previousMatchedStreetRef: String?
    private var previousMatchedStreetName: String?
    private var recentMatchedWayIDs: [String] = []
    private var recentObservedFixes: [WayMatchRecentFix] = []
    private var sameRefUrbanReleaseStreak = 0
    private var recentMatchedStreetRefs: [String] = []
    private var consecutiveNoRefMatchCount = 0
    private var recentNearbyTunnelWayIDs: [String] = []
    private var recentNearbyTunnelRefs: [String] = []
    private var recentTunnelApproachWayIDs: [String] = []
    private var recentTunnelApproachRefs: [String] = []
    private var tunnelApproachFixCount = 0
    private var tunnelApproachBaselineAccuracyM: Double?
    private var tunnelApproachBaselineSignalBars: Int?
    private var motorwayModeActive = false
    private var activeCorridorState: CorridorMatchState?
    private var approachCorridorState: CorridorMatchState?
    private var approachCorridorFixCount = 0
    private var approachCorridorStartDepthM: Double?
    private var approachCorridorStartDepthNodes: Int?
    private var recentMatchHypotheses: [WayMatchHypothesis] = []
    private var matchedFixCount = 0
    private var hadRecentGPSSignalLoss = false
    private var speedCapturePromptFallbackTask: Task<Void, Never>?
    private var speedCaptureListeningTimeoutTask: Task<Void, Never>?
    private var awaitingSpeedCapturePromptCompletion = false
    private var speedCapturePromptUtteranceID: ObjectIdentifier?
    private var speedCaptureRecognizer: SFSpeechRecognizer?
    private var speedCaptureRecognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var speedCaptureRecognitionTask: SFSpeechRecognitionTask?
    private var speedCaptureAudioEngine: AVAudioEngine?
    private var speedCaptureOwnsAudioSession = false
    private var speedCaptureStartListeningTask: Task<Void, Never>?
    private var trafficSignEndOverlayTask: Task<Void, Never>?
    private var trafficSignEndOverlayGeneration = 0
    private var speedCaptureLatestTranscript: String = ""
    private var speedCaptureDidResolve = false
    private var speedCaptureAttemptID = UUID()
    private var lastKnownLimitPresentation = LastKnownSpeedLimitPresentation()
    private var speedReference = SpeedReferenceRuntime()
    private var lastCameraReferenceOfferDiagnostic: NSDictionary?
    private var visionDismissalGate = VisionDismissalGate()
    private var visionDismissalVoiceWindow = VisionDismissalVoiceWindow()
    private var visionDismissalFreshTrack: String?
    private var visionDismissalSpeechListener: VisionDismissalSpeechListener?
    private var visionDismissalVoiceTask: Task<Void, Never>?
    private var visionDismissalPermissionTask: Task<Void, Never>?
    private var visionDismissalPermissionStationary = false
    private var testReferenceClock: Date?
    private var speedReferenceTickTask: Task<Void, Never>?
    private var speedReferenceLastLocation: CLLocation?
    private var conditionalClockContext: (rule: ConditionalSpeedRules.Reevaluation, way: String, path: String, generation: UInt64)?
    private var conditionalBundleEvaluation: ConditionalSpeedRules.Result?
    private var conditionalCameraPreview: (scope: String, value: ConditionalSpeedPreview)?
    private var conditionalClockMinute: Int?
    private var conditionalOCRAuthorityGate = ConditionalOCRInterpretation.AuthorityGate()
    private struct LiveConditionalCamera {
        let originAt: Date
        let originElapsed: Double
        let originDistance: Double
        let speed: Int
        let context: TrafficSignDetectionContext
        let scope: String
        let referenceGeneration: Int
        var tracker = ConditionalOCRInterpretation.LiveTracker()
        var record: ConditionalOCRInterpretation.Record?
        var plain = false
        var authorityEligible = false
        var plainEligible = false
        var knownPlate = false
        var vehiclePlate: String?
        var frames = Set<String>()
        var lastVerdict: ConditionalOCRInterpretation.Verdict?
        var reason = "pixel_verification_pending"
        var lastOCRStatus = "not_returned"
        var bundleLinkDiagnostic: String?
        var offered = false
        var superseded = false
        var freshAfterVoice: Date?
    }
    private var conditionalOCRLive = [String: LiveConditionalCamera]()
    private var conditionalOCRLiveAliases = [String: String]()
    private var conditionalOCRLiveScope = ""

    private var lastKnownSpeedLimitKmh: Int?
    private var lastKnownBundleSpeedLimitKmh: Int?
    private var lastKnownBundleSpeedLimitAt: Date?
    private var lastKnownBundleSpeedLimitCoordinate: CLLocationCoordinate2D?
    private var lastKnownBundleDBPath: String?
    private var staleBundleSpeedLimitActive = false
    private static let staleBundleSpeedLimitMaxAge: TimeInterval = 15
    private static let staleBundleSpeedLimitMaxDistanceM: CLLocationDistance = 150
    private var localSpeedOverridesByWayID: [String: Int] = [:]
    private var localSpeedOverrideValuesByWayID: [String: String] = [:]
    private var localSpeedOverrideRevisionsByWayID: [String: String] = [:]
    private var activeLocalSpeedCorrection: ActiveLocalSpeedCorrection?
    private var trafficSignOverridePolicy = TrafficSignTransientOverridePolicy()
    private var trafficSignEffectiveLimitResolver = TrafficSignEffectiveLimitResolver()
    private var trafficSignBundleContextTracker = TrafficSignBundleContextTracker()
    private var trafficSignTraversalTracker = TrafficSignTraversalTracker()
    private let trafficSignWriteGate = TrafficSignWriteGate()
    private let trafficSignProcessingGate = TrafficSignWriteGate()
    private var currentTrafficSignSourceSignature: TrafficSignRuntimeSourceSignature?
    private var currentBundledSpeedLimitKmh: Int?
    @Published private(set) var currentBundleSpeedProvenance: BundleSpeedProvenance?
    var speedLimitSourceLabel: String {
        if trafficSignPendingSpeedKmh != nil, !isInSpeedCaptureMode {
            return NSLocalizedString("speed.source.camera_pending",comment: "")
        }
        return NSLocalizedString(SpeedLimitSourcePresentation.localizationKey(state: effectiveSpeedLimitState,
            provenance: currentBundleSpeedProvenance), comment: "")
    }
    var trafficSignCaptureActivity: TSRCaptureActivity {
        TSRCaptureActivity.resolve(selected: trafficSignRecognitionEnabled, daylightAllowed: cameraTSRDaylightAllowed,
            locationKnown: currentLatitude != nil && currentLongitude != nil,
            applicationActive: trafficSignApplicationIsActive, driving: isDriving,
            modelReady: trafficSignRuntime != nil, recognitionActive: driveRecorderTrafficSignRecognitionActive,
            independent: trafficSignRecognitionIndependentEnabled,
            driveRecording: driveCaptureCoordinator?.sessionPurpose == .driveRecording
                && driveCaptureCoordinator?.state == .recording)
    }
    var trafficSignCaptureActivityText: String {
        NSLocalizedString(trafficSignCaptureActivity.localizationKey, comment: "")
    }
    var photoCameraActive: Bool {
        driveCaptureCoordinator?.state == .recording && driveCaptureCoordinator?.isPhotoOutputAvailable == true
    }
    var photoCaptureStatusText: String {
        let key=driveRecorderPanoramaxActive ? "capture.photos.active"
            : photoCameraActive ? "capture.photo_camera.ready"
            : panoramaxCaptureEnabled ? "capture.photos.selected" : "capture.photos.off"
        return NSLocalizedString(key,comment: "")
    }
    private var activeBundleDBSHA256: String?
    private var currentLocalCorrectionSpeedKmh: Int?
    private var currentLocalCorrectionValue: String?
    private var currentLocalCorrectionIsUser = false
    private var currentBaseSpeedLimitDisplayText: String?
    private var currentBundledUnlimitedSpeedLimitActive = false
    private var currentBaseUnlimitedSpeedLimitActive = false
    private var currentTrafficSignTravelDirection: TrafficSignTravelDirection = .unknown
    private var latestCollectionPhoneRoadMatch: SignCollectionPhoneRoadMatch?
    private var latestTrafficSignMapFix: TSRMapFix?
    private var latestTrafficSignDetectionContext: TrafficSignDetectionContext?
    private var limitStreetBaseName: String?
    private var limitStreetRef: String?
    private var tunnelModeTracker = TunnelModeTracker()
    private static let audioAlertThresholdDefaultsKey = "youspeed.audio_alert_threshold_kmh"
    private static let audioAlertsEnabledDefaultsKey = "youspeed.audio_alerts_enabled"
    private static let dashcamRecordingEnabledDefaultsKey = "youspeed.drive_recorder.dashcam_enabled"
    private static let trafficSignRecognitionEnabledDefaultsKey = "youspeed.drive_recorder.tsr_enabled"
    private static let trafficSignRecognitionIndependentEnabledDefaultsKey =
        "youspeed.drive_recorder.tsr_independent_enabled"
    private static let trafficSignFeedbackModeDefaultsKey = "youspeed.drive_recorder.tsr_feedback_mode"
    // The legacy key represented whether the old Panoramax-only recorder was
    // running and was written back to false whenever recording stopped. It is
    // not a valid module preference. A new key prevents that stopped state from
    // disabling every consumer after migration to the shared Drive Recorder.
    private static let panoramaxCaptureEnabledDefaultsKey = "youspeed.drive_recorder.panoramax_enabled"
    private static let panoramaxTriggerModeDefaultsKey = "youspeed.panoramax_trigger_mode"
    private static let panoramaxMinimumDistanceDefaultsKey = "youspeed.panoramax_minimum_distance_m"
    private static let panoramaxMinimumIntervalDefaultsKey = "youspeed.panoramax_minimum_interval_s"
    private static let panoramaxUnlimitedStorageDefaultsKey = "youspeed.panoramax_unlimited_storage"
    private static let panoramaxStorageLimitDefaultsKey = "youspeed.panoramax_storage_limit_mb"
    private static let panoramaxDeleteUploadedImagesDefaultsKey = "youspeed.panoramax_delete_uploaded_images"
    private static let matcherDebugProfileDefaultsKey = "youspeed.matcher_debug_profile"
    private static let matcherDebugProfileForcedVersionDefaultsKey = "youspeed.matcher_debug_profile_forced_version"
    private static let defaultAudioAlertThresholdKmh = 8
    private static let defaultAudioAlertsEnabled = true
    private static let defaultTrafficSignCountryCode = "DE"
    private var pendingTrafficSignEndDisplay: (classID: String, timestamp: Date)?
    private static let trafficSignEndOverlayDurationNanos: UInt64 = 2_000_000_000
    private static let drivingBanWarningReminderInterval: TimeInterval = 24
    private static let fallbackLookupRadiusM: Double = 50.0
    private static let minLookupRadiusM: Double = 50.0
    private static let maxLookupRadiusM: Double = 160.0
    private static let lookupRadiusAccuracyMultiplier: Double = 2.2
    private static let startupSeedActivationFloorProgress: Double = 0.92
    private static let recentMatchedWayHistoryLimit = 5
    private static let recentMatchedFixHistoryLimit = 10
    private static let recentMatchedStreetRefHistoryLimit = 6
    private static let derivedSpeedComputationMinWindowSeconds: TimeInterval = 2.0
    private static let derivedSpeedComputationMaxWindowSeconds: TimeInterval = 4.5
    nonisolated private static let lowSpeedDerivedFallbackThresholdKmh: Double = 7.0
    private static let speedCaptureListeningWindowSeconds: UInt64 = 4
    private static let speedCaptureTimeoutPaddingNanos: UInt64 = 350_000_000
    private static let speedCaptureStartDelayNanos: UInt64 = 300_000_000
    private static let gpsLogCSVHeader = "fix_id,timestamp_utc,lat,lon,speed_kmh,hacc_m,vacc_m,course_deg,status,way_id,street_name,city_name,inside_city,city_source,city_resolve_ms,city_candidate_boundaries,city_containing_boundaries,city_place_candidates,speed_limit_kmh,query_ms,candidate_count,speed_candidate_count,nearest_candidate_m,nearest_speed_candidate_m,error\n"
    private struct SpeedCaptureWhitelistEntry {
        let value: String
        let count: Int
        let contextualPhrases: [String]
        let displayLabel: String
    }
    private struct ActiveLocalSpeedCorrection {
        let wayID: String
        let maxspeedValue: String
        let numericSpeedKmh: Int?
        var roadIdentity: String? = nil
        var direction: TrafficSignTravelDirection = .unknown
        var observationID: String? = nil
        var startedAt: Date = Date()
        var lastMatchedAt: Date = Date()
    }
    // Source: https://taginfo.openstreetmap.org/api/4/key/values?key=maxspeed&filter=all&lang=de&sortname=count&sortorder=desc&rp=26
    // Snapshot date: 2026-03-03
    private static let speedCaptureWhitelistByPriority: [SpeedCaptureWhitelistEntry] = [
        .init(value: "50", count: 4_638_156, contextualPhrases: ["50", "fuenfzig"], displayLabel: "50 km/h"),
        .init(value: "30", count: 4_230_894, contextualPhrases: ["30", "dreissig"], displayLabel: "30 km/h"),
        .init(value: "40", count: 1_489_813, contextualPhrases: ["40", "vierzig"], displayLabel: "40 km/h"),
        .init(value: "60", count: 1_296_509, contextualPhrases: ["60", "sechzig"], displayLabel: "60 km/h"),
        .init(value: "80", count: 990_073, contextualPhrases: ["80", "achtzig"], displayLabel: "80 km/h"),
        .init(value: "70", count: 716_723, contextualPhrases: ["70", "siebzig"], displayLabel: "70 km/h"),
        .init(value: "100", count: 657_012, contextualPhrases: ["100", "hundert"], displayLabel: "100 km/h"),
        .init(value: "20", count: 634_365, contextualPhrases: ["20", "zwanzig"], displayLabel: "20 km/h"),
        .init(value: "90", count: 480_306, contextualPhrases: ["90", "neunzig"], displayLabel: "90 km/h"),
        .init(value: "120", count: 266_492, contextualPhrases: ["120", "hundertzwanzig"], displayLabel: "120 km/h"),
        .init(value: "10", count: 157_726, contextualPhrases: ["10", "zehn"], displayLabel: "10 km/h"),
        .init(value: "110", count: 152_915, contextualPhrases: ["110", "hundertzehn"], displayLabel: "110 km/h"),
        .init(value: "130", count: 111_960, contextualPhrases: ["130", "hundertdreissig"], displayLabel: "130 km/h"),
        .init(value: "walk", count: 5_788, contextualPhrases: ["fussgaengerzone", "fussgaenger zone", "walk"], displayLabel: "Fussgaengerzone"),
    ]
    private static let speedCaptureValueSet: Set<String> = Set(speedCaptureWhitelistByPriority.map(\.value))
    private static let speedCapturePhraseToValue: [String: String] = [
        "zehn": "10",
        "zwanzig": "20",
        "dreissig": "30",
        "vierzig": "40",
        "fuenfzig": "50",
        "sechzig": "60",
        "siebzig": "70",
        "achtzig": "80",
        "neunzig": "90",
        "hundert": "100",
        "hundert zehn": "110",
        "hundertzehn": "110",
        "einhundert zehn": "110",
        "einhundertzehn": "110",
        "hundert zwanzig": "120",
        "hundertzwanzig": "120",
        "einhundert zwanzig": "120",
        "einhundertzwanzig": "120",
        "hundert dreissig": "130",
        "hundertdreissig": "130",
        "einhundert dreissig": "130",
        "einhundertdreissig": "130",
        "fussgaengerzone": "walk",
        "fussgaenger zone": "walk",
        "fussgaengerbereich": "walk",
        "walk": "walk",
    ]
    private static let speedCaptureContextualStrings: [String] = {
        var out: [String] = []
        var seen = Set<String>()
        for entry in speedCaptureWhitelistByPriority {
            let tokens = [entry.value] + entry.contextualPhrases
            for token in tokens {
                guard seen.insert(token).inserted else {
                    continue
                }
                out.append(token)
            }
        }
        return out
    }()

    private static func speedCaptureLanguageIdentifier() -> String {
        let preferred = trafficSignSpeechLanguageIdentifier().lowercased()
        if preferred.hasPrefix("fr") {
            return "fr-FR"
        }
        if preferred.hasPrefix("nl") {
            return "nl-NL"
        }
        if preferred.hasPrefix("de") {
            return "de-DE"
        }
        return "en-US"
    }

    private static func speedCaptureLanguageDisplayName(_ identifier: String) -> String {
        switch identifier.lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return "franzoesische"
        case "nl":
            return "niederlaendische"
        case "en":
            return "englische"
        default:
            return "englische"
        }
    }

    private static func speedCaptureWhitelistByPriority(for languageIdentifier: String) -> [SpeedCaptureWhitelistEntry] {
        switch languageIdentifier.lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return [
                .init(value: "50", count: 1, contextualPhrases: ["50", "cinquante"], displayLabel: "50 km/h"),
                .init(value: "30", count: 2, contextualPhrases: ["30", "trente"], displayLabel: "30 km/h"),
                .init(value: "70", count: 3, contextualPhrases: ["70", "soixante dix", "soixante-dix"], displayLabel: "70 km/h"),
                .init(value: "90", count: 4, contextualPhrases: ["90", "quatre vingt dix", "quatre-vingt-dix"], displayLabel: "90 km/h"),
                .init(value: "110", count: 5, contextualPhrases: ["110", "cent dix", "cent-dix"], displayLabel: "110 km/h"),
                .init(value: "130", count: 6, contextualPhrases: ["130", "cent trente", "cent-trente"], displayLabel: "130 km/h"),
                .init(value: "10", count: 7, contextualPhrases: ["10", "dix"], displayLabel: "10 km/h"),
                .init(value: "20", count: 8, contextualPhrases: ["20", "vingt"], displayLabel: "20 km/h"),
                .init(value: "40", count: 9, contextualPhrases: ["40", "quarante"], displayLabel: "40 km/h"),
                .init(value: "60", count: 10, contextualPhrases: ["60", "soixante"], displayLabel: "60 km/h"),
                .init(value: "80", count: 11, contextualPhrases: ["80", "quatre vingt", "quatre-vingt"], displayLabel: "80 km/h"),
                .init(value: "100", count: 12, contextualPhrases: ["100", "cent"], displayLabel: "100 km/h"),
                .init(value: "120", count: 13, contextualPhrases: ["120", "cent vingt", "cent-vingt"], displayLabel: "120 km/h"),
                .init(value: "walk", count: 14, contextualPhrases: ["zone pietonne", "zone pieton", "zone piétonne", "walk"], displayLabel: "Zone piétonne"),
            ]
        case "nl":
            return [
                .init(value: "50", count: 1, contextualPhrases: ["50", "vijftig"], displayLabel: "50 km/h"),
                .init(value: "30", count: 2, contextualPhrases: ["30", "dertig"], displayLabel: "30 km/h"),
                .init(value: "80", count: 3, contextualPhrases: ["80", "tachtig"], displayLabel: "80 km/h"),
                .init(value: "100", count: 4, contextualPhrases: ["100", "honderd"], displayLabel: "100 km/h"),
                .init(value: "120", count: 5, contextualPhrases: ["120", "honderd twintig", "honderdtwintig"], displayLabel: "120 km/h"),
                .init(value: "130", count: 6, contextualPhrases: ["130", "honderd dertig", "honderddertig"], displayLabel: "130 km/h"),
                .init(value: "10", count: 7, contextualPhrases: ["10", "tien"], displayLabel: "10 km/h"),
                .init(value: "20", count: 8, contextualPhrases: ["20", "twintig"], displayLabel: "20 km/h"),
                .init(value: "40", count: 9, contextualPhrases: ["40", "veertig"], displayLabel: "40 km/h"),
                .init(value: "60", count: 10, contextualPhrases: ["60", "zestig"], displayLabel: "60 km/h"),
                .init(value: "70", count: 11, contextualPhrases: ["70", "zeventig"], displayLabel: "70 km/h"),
                .init(value: "90", count: 12, contextualPhrases: ["90", "negentig"], displayLabel: "90 km/h"),
                .init(value: "walk", count: 13, contextualPhrases: ["voetgangersgebied", "voetgangers zone", "voetgangerszone", "walk"], displayLabel: "Voetgangersgebied"),
            ]
        case "en":
            return [
                .init(value: "50", count: 1, contextualPhrases: ["50", "fifty"], displayLabel: "50 km/h"),
                .init(value: "30", count: 2, contextualPhrases: ["30", "thirty"], displayLabel: "30 km/h"),
                .init(value: "60", count: 3, contextualPhrases: ["60", "sixty"], displayLabel: "60 km/h"),
                .init(value: "80", count: 4, contextualPhrases: ["80", "eighty"], displayLabel: "80 km/h"),
                .init(value: "100", count: 5, contextualPhrases: ["100", "one hundred"], displayLabel: "100 km/h"),
                .init(value: "120", count: 6, contextualPhrases: ["120", "one hundred twenty", "one hundred and twenty"], displayLabel: "120 km/h"),
                .init(value: "130", count: 7, contextualPhrases: ["130", "one hundred thirty", "one hundred and thirty"], displayLabel: "130 km/h"),
                .init(value: "10", count: 8, contextualPhrases: ["10", "ten"], displayLabel: "10 km/h"),
                .init(value: "20", count: 9, contextualPhrases: ["20", "twenty"], displayLabel: "20 km/h"),
                .init(value: "40", count: 10, contextualPhrases: ["40", "forty"], displayLabel: "40 km/h"),
                .init(value: "70", count: 11, contextualPhrases: ["70", "seventy"], displayLabel: "70 km/h"),
                .init(value: "90", count: 12, contextualPhrases: ["90", "ninety"], displayLabel: "90 km/h"),
                .init(value: "110", count: 13, contextualPhrases: ["110", "one hundred ten", "one hundred and ten"], displayLabel: "110 km/h"),
                .init(value: "walk", count: 14, contextualPhrases: ["pedestrian zone", "pedestrians zone", "walk"], displayLabel: "Pedestrian zone"),
            ]
        default:
            return speedCaptureWhitelistByPriority(for: "en-US")
        }
    }

    private static func speedCapturePhraseToValue(for languageIdentifier: String) -> [String: String] {
        switch languageIdentifier.lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return [
                "dix": "10", "vingt": "20", "trente": "30", "quarante": "40", "cinquante": "50",
                "soixante": "60", "soixante dix": "70", "quatre vingt": "80", "quatre vingt dix": "90",
                "cent": "100", "cent dix": "110", "cent vingt": "120", "cent trente": "130",
                "zone pietonne": "walk", "zone pieton": "walk", "walk": "walk",
            ]
        case "nl":
            return [
                "tien": "10", "twintig": "20", "dertig": "30", "veertig": "40", "vijftig": "50",
                "zestig": "60", "zeventig": "70", "tachtig": "80", "negentig": "90", "honderd": "100",
                "honderd tien": "110", "honderdtien": "110", "honderd twintig": "120", "honderdtwintig": "120",
                "honderd dertig": "130", "honderddertig": "130", "voetgangersgebied": "walk",
                "voetgangers zone": "walk", "voetgangerszone": "walk", "walk": "walk",
            ]
        case "en":
            return [
                "ten": "10", "twenty": "20", "thirty": "30", "forty": "40", "fifty": "50",
                "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90", "one hundred": "100",
                "one hundred ten": "110", "one hundred and ten": "110", "one hundred twenty": "120",
                "one hundred and twenty": "120", "one hundred thirty": "130", "one hundred and thirty": "130",
                "pedestrian zone": "walk", "pedestrians zone": "walk", "walk": "walk",
            ]
        default:
            return speedCapturePhraseToValue(for: "en-US")
        }
    }

    private static func speedCaptureContextualStrings(for languageIdentifier: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for entry in speedCaptureWhitelistByPriority(for: languageIdentifier) {
            for token in [entry.value] + entry.contextualPhrases where seen.insert(token).inserted {
                out.append(token)
            }
        }
        return out
    }

    private static func speedCapturePromptText(for languageIdentifier: String) -> String {
        switch languageIdentifier.lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return "Correction. Parlez maintenant."
        case "nl":
            return "Correctie. Spreek nu."
        case "en":
            return "Correction. Speak now."
        default:
            return "Correction. Speak now."
        }
    }

    private static func speedCaptureListeningStatus(for languageIdentifier: String) -> String {
        switch languageIdentifier.lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return "Parlez maintenant : 10 à 130 ou zone piétonne."
        case "nl":
            return "Spreek nu: 10 tot 130 of voetgangersgebied."
        case "en":
            return "Speak now: 10 to 130 or pedestrian zone."
        default:
            return "Speak now: 10 to 130 or pedestrian zone."
        }
    }

    private static func speedCaptureFailureText() -> String {
        switch speedCaptureLanguageIdentifier().lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return "Reconnaissance vocale non initialisée."
        case "nl":
            return "Spraakherkenning is niet geïnitialiseerd."
        case "en":
            return "Speech recognition is not initialized."
        default:
            return "Speech recognition is not initialized."
        }
    }

    private static func speedCaptureNoSpeechText() -> String {
        switch speedCaptureLanguageIdentifier().lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return "Aucune parole détectée. Veuillez réessayer."
        case "nl":
            return "Geen spraak herkend. Probeer het opnieuw."
        case "en":
            return "No speech detected. Please try again."
        default:
            return "No speech detected. Please try again."
        }
    }

    private static func speedCaptureUnmatchedText() -> String {
        switch speedCaptureLanguageIdentifier().lowercased().split(separator: "-").first.map(String.init) {
        case "fr":
            return "Non compris. Utilisez 10 à 130 ou zone piétonne."
        case "nl":
            return "Niet begrepen. Gebruik 10 tot 130 of voetgangersgebied."
        case "en":
            return "Not understood. Use 10 to 130 or pedestrian zone."
        default:
            return "Not understood. Use 10 to 130 or pedestrian zone."
        }
    }
    private static let lookupTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let exportTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return formatter
    }()

    static func defaultManifestURL(bundle: Bundle = .main) -> URL? {
        defaultManifestURL(infoDictionary: bundle.infoDictionary)
    }

    static func defaultManifestURL(infoDictionary: [String: Any]?) -> URL? {
        let candidates = [
            "YouSpeedV3ManifestURL",
            "YouSpeedBundleManifestURL",
        ]
        for key in candidates {
            guard let raw = infoDictionary?[key] as? String else {
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.contains("$(") {
                continue
            }
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }
            return url
        }
        return nil
    }

    static func defaultManifestEndpoints(
        bundle: Bundle = .main,
        preferredCountryCode: String? = "DEU"
    ) -> [V3ManifestEndpoint] {
        manifestEndpoints(config: try? V3BundleTargetsConfig.loadBundled(bundle: bundle), bundle: bundle,
                          preferredCountryCode: preferredCountryCode)
    }

    private static func manifestEndpoints(
        config: V3BundleTargetsConfig?, bundle: Bundle, preferredCountryCode: String?
    ) -> [V3ManifestEndpoint] {
        var endpoints = config?.manifestEndpoints(preferredCountryCode: preferredCountryCode) ?? []
        if let explicitURL = defaultManifestURL(bundle: bundle) {
            endpoints.append(
                V3ManifestEndpoint(
                    countryID: "custom",
                    countryCode: "UNK",
                    regionID: "custom",
                    manifestRegion: "custom",
                    manifestURL: explicitURL
                )
            )
        }
        var seen = Set<URL>()
        var deduped: [V3ManifestEndpoint] = []
        for endpoint in endpoints {
            guard seen.insert(endpoint.manifestURL).inserted else {
                continue
            }
            deduped.append(endpoint)
        }
        return deduped
    }

    private func refreshDownloadedBundleInventory() async {
        do {
            let downloaded = try await bundleManager.listDownloadedBundles()
            var countByRegion: [String: Int] = [:]
            var latestByRegion: [String: String] = [:]
            var metadataByRegion: [String: BundleDisplayMetadata] = [:]
            for bundle in downloaded {
                let key = bundle.region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                countByRegion[key, default: 0] += 1
                if let existing = latestByRegion[key] {
                    if bundle.bundleVersion > existing {
                        latestByRegion[key] = bundle.bundleVersion
                    }
                } else {
                    latestByRegion[key] = bundle.bundleVersion
                }
                if metadataByRegion[key] == nil || bundle.bundleVersion > metadataByRegion[key]!.version {
                    metadataByRegion[key] = BundleDisplayMetadata(version: bundle.bundleVersion,
                        createdAtUTC: bundle.createdAtUTC, bytes: bundle.installedBytes)
                }
            }
            let groups = Dictionary(grouping: downloaded) {
                $0.region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            installedBundleTotalBytesByRegion = groups.compactMapValues {
                BundleInventorySelection.totalBytes($0.map(\.installedBytes))
            }
            installedBundleMetadataByRegion = metadataByRegion
            bundleInventoryError = false
            downloadedBundleCountByRegion = countByRegion
            downloadedBundleLatestVersionByRegion = latestByRegion
        } catch {
            Self.logger.warning("bundle inventory refresh failed: \(error.localizedDescription, privacy: .public)")
            // Keep the last successful inventory rather than claiming maps were deleted.
            bundleInventoryError = true
        }
    }

    private func buildBundleDownloadSections() -> [BundleDownloadCountrySection] {
        guard let config = bundleTargetsConfig else {
            return []
        }
        var sections: [BundleDownloadCountrySection] = []
        let locale = Locale.current
        let configuredEndpoints = manifestEndpoints
        for country in config.countries {
            let countryCode = country.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let countryName = localizedCountryName(for: country, locale: locale)
            let endpointsForCountry = configuredEndpoints.filter {
                $0.countryID.lowercased() == country.countryID.lowercased()
            }
            guard !endpointsForCountry.isEmpty else {
                continue
            }
            let options = endpointsForCountry.map { endpoint in
                BundleDownloadOption(
                    id: "\(endpoint.countryID)|\(endpoint.manifestRegion)",
                    countryCode: countryCode,
                    countryName: countryName,
                    displayName: localizedRegionName(for: endpoint, countryName: countryName, locale: locale),
                    endpoint: endpoint
                )
            }.sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            sections.append(
                BundleDownloadCountrySection(
                    id: countryCode,
                    countryCode: countryCode,
                    countryName: countryName,
                    options: options
                )
            )
        }
        return sections.sorted {
            $0.countryName.localizedCaseInsensitiveCompare($1.countryName) == .orderedAscending
        }
    }

    func refreshDataManagerMetadata(for option: BundleDownloadOption) {
        guard !isScreenshotMode else { return }
        requestDataManagerMetadata(for: option, force: true)
        Task { @MainActor [weak self] in
            await self?.refreshDownloadedBundleInventory()
        }
    }

    private func requestDataManagerMetadata(for option: BundleDownloadOption, force: Bool = false) {
        guard !isScreenshotMode else { return }
        let region = normalizedManifestRegion(option.endpoint.manifestRegion)
        let state = bundleMetadataStateByRegion[region] ?? .unknown
        guard region != bundleMetadataTaskRegion || state != .loading else { return }
        // Selection has one metadata request at a time. It never owns the
        // independent map-download task, which continues after navigation.
        bundleMetadataTask?.cancel()
        if let previous = bundleMetadataTaskRegion, bundleMetadataStateByRegion[previous] == .loading {
            bundleMetadataStateByRegion[previous] = bundleMetadataPriorState
        }
        bundleMetadataTask = nil
        bundleMetadataTaskRegion = nil
        guard force || state == .unknown else { return }
        bundleMetadataPriorState = state
        bundleMetadataStateByRegion[region] = .loading
        bundleMetadataTaskRegion = region
        bundleMetadataTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await loadDataManagerMetadata(for: option)
            if !Task.isCancelled, bundleMetadataTaskRegion == region {
                bundleMetadataTask = nil
                bundleMetadataTaskRegion = nil
            }
        }
    }

    func prepareDataManager() {
        guard !isScreenshotMode else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await refreshBundleTargets()
            requestDataManagerMetadataIndex()
            if dataManagerSelectedOptionID == nil { dataManagerSelectedOptionID = recommendedBundleOptionID }
            if let option = bundleDownloadSections.flatMap(\.options).first(where: { $0.id == dataManagerSelectedOptionID }) {
                requestDataManagerMetadata(for: option)
            }
            await refreshDownloadedBundleInventory()
        }
    }

    private func refreshBundleTargets() async {
        guard !isScreenshotMode else { return }
        if let bundleTargetsTask {
            await bundleTargetsTask.value
            return
        }
        guard bundleTargetsCheckedAt.map({ Date().timeIntervalSince($0) < 300 }) != true else { return }
        let source = bundleTargetsSource
        let task = Task { @MainActor [weak self] in
            let config = try? await source.refresh()
            guard let self, !Task.isCancelled else { return }
            bundleTargetsCheckedAt = Date()
            guard let config else { return }
            bundleTargetsConfig = config
            let sections = buildBundleDownloadSections()
            guard sections != bundleDownloadSections else { return }
            bundleDownloadSections = sections
            if let selected = dataManagerSelectedOptionID,
               !sections.flatMap(\.options).contains(where: { $0.id == selected }) {
                dataManagerSelectedOptionID = nil
            }
            continueFirstLocationSetup()
        }
        bundleTargetsTask = task
        await task.value
        bundleTargetsTask = nil
    }

    private func applyDataManagerMetadataIndex(_ index: BundleMetadataIndex, fresh: Bool) {
        let urls = Dictionary(uniqueKeysWithValues: bundleDownloadSections.flatMap(\.options).map { ($0.id, $0.endpoint.manifestURL) })
        for entry in index.matching(urls) {
            let region = normalizedManifestRegion(entry.id.split(separator: "|").last.map(String.init) ?? entry.id)
            let state = bundleMetadataStateByRegion[region] ?? .unknown
            // The legacy index is a preview until the selected manifest is checked.
            guard state != .available && state != .unavailable else { continue }
            if !fresh && bundleMetadataByRegion[region] != nil { continue }
            if let currentDate = bundleMetadataByRegion[region]?.packageDate,
               let indexDate = entry.metadata.packageDate, currentDate > indexDate { continue }
            bundleMetadataByRegion[region] = entry.metadata
            expectedBundleBytesByRegion[region] = entry.metadata.bytes
        }
    }

    private func requestDataManagerMetadataIndex() {
        guard let owner = bundleTargetsConfig?.githubOwner, let repo = bundleTargetsConfig?.githubRepo,
              let url = BundleMetadataIndex.releaseURL(owner: owner, repo: repo) else { return }
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first.map {
            BundleMetadataIndexCache(directory: $0, sourceURL: url)
        }
        if !bundleMetadataIndexCacheLoaded {
            bundleMetadataIndexCacheLoaded = true
            if let cached = cache?.load() { applyDataManagerMetadataIndex(cached, fresh: false) }
        }
        guard bundleMetadataIndexTask == nil,
              bundleMetadataIndexCheckedAt.map({ Date().timeIntervalSince($0) >= 900 }) ?? true else { return }
        bundleMetadataIndexTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { bundleMetadataIndexTask = nil }
            do {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 15
                configuration.timeoutIntervalForResource = 20
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }
                let (bytes, response) = try await session.bytes(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      response.expectedContentLength <= BundleMetadataIndex.maximumBytes else { throw URLError(.badServerResponse) }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < BundleMetadataIndex.maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
                    data.append(byte)
                }
                try Task.checkCancellation()
                let index = try BundleMetadataIndex.decode(data)
                applyDataManagerMetadataIndex(index, fresh: true)
                _ = try? cache?.save(data)
                bundleMetadataIndexCheckedAt = Date()
            } catch {
                // Retain the validated snapshot offline. Individual refresh and
                // download-time manifest validation remain independent.
            }
        }
    }

    func selectDataManagerRegion(_ option: BundleDownloadOption, focus: Bool = false) {
        dataManagerSelectedOptionID = option.id
        if focus, let region = dataManagerMapCatalog?.regions.first(where: { $0.id == option.id }) {
            dataManagerMapViewport = RegionMapViewport(bbox: region.bbox).zoomed(by: 0.8)
        }
        requestDataManagerMetadata(for: option)
    }

    private func loadDataManagerMetadata(for option: BundleDownloadOption) async {
        let region = normalizedManifestRegion(option.endpoint.manifestRegion)
        guard !Task.isCancelled else { return }
        bundleMetadataStateByRegion[region] = .loading
        do {
            let url = option.endpoint.manifestURL
            let manifest = try await bundleManager.resolvePublishedManifest(from: url) {
                try await Self.readLegacyPackageMetadata(at: url)
            }.manifest
            try Task.checkCancellation()
            guard normalizedManifestRegion(manifest.region) == region else {
                throw ConsumerAppError.invalidManifest("Manifest region does not match selected region")
            }
            let metadata = BundleDisplayMetadata(manifest: manifest)
            bundleMetadataByRegion[region] = metadata
            expectedBundleBytesByRegion[region] = metadata.bytes
            bundleMetadataStateByRegion[region] = .available
        } catch is LegacyPackageUnavailable {
            guard !Task.isCancelled else { return }
            bundleMetadataByRegion.removeValue(forKey: region)
            expectedBundleBytesByRegion.removeValue(forKey: region)
            bundleMetadataStateByRegion[region] = .unavailable
        } catch {
            guard !Task.isCancelled else { return }
            // A network error says nothing about whether a release exists.
            // Keep any previously fetched metadata explicitly marked as cached.
            bundleMetadataStateByRegion[region] = .failed
        }
    }

    private nonisolated static func readLegacyPackageMetadata(at url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 || http.statusCode == 410 { throw LegacyPackageUnavailable() }
        guard (200...299).contains(http.statusCode), response.expectedContentLength <= 2_000_000 else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    private struct LegacyPackageUnavailable: Error {}

    func dataManagerDownloadState(for option: BundleDownloadOption) -> DataManagerDownloadState {
        DataManagerDownloadState.resolve(optionID: option.id,
            activeID: hasActiveBundleDownload ? activeDownloadOptionID : nil,
            queuedIDs: queuedBundleDownloadIDs, failures: bundleDownloadErrors)
    }

    func canRequestDataManagerDownload(_ option: BundleDownloadOption) -> Bool {
        // A different region's active transfer and startup work may hold the
        // FIFO, but must not block adding an independent request to that FIFO.
        !isDeletingBundle && dataManagerMetadataState(for: option) != .unavailable
            && dataManagerDownloadState(for: option).acceptsDownloadRequest
    }

    func canDeleteDataManagerBundle(_ option: BundleDownloadOption) -> Bool {
        !isManagingBundles && !bundleInventoryError && !queuedBundleDownloadIDs.contains(option.id)
    }

    func dataManagerDisplayState(for option: BundleDownloadOption) -> BundleMapDisplayState {
        let state = dataManagerMetadataState(for: option)
        return BundleMapDisplayState.resolve(installed: isBundleDownloaded(option),
            metadataState: state == .unknown && dataManagerMetadata(for: option) != nil ? .available : state)
    }

    func dataManagerMetadataState(for option: BundleDownloadOption) -> BundleMetadataLoadState {
        bundleMetadataStateByRegion[normalizedManifestRegion(option.endpoint.manifestRegion)] ?? .unknown
    }

    func dataManagerMetadata(for option: BundleDownloadOption) -> BundleDisplayMetadata? {
        bundleMetadataByRegion[normalizedManifestRegion(option.endpoint.manifestRegion)]
    }

    func installedBundleRegion(for option: BundleDownloadOption) -> String? {
        BundleInventorySelection.regionKey(primary: normalizedManifestRegion(option.endpoint.manifestRegion),
            country: countryManifestRegionToken(for: option), counts: downloadedBundleCountByRegion)
    }

    func installedBundleScopeName(for option: BundleDownloadOption) -> String? {
        guard let region = installedBundleRegion(for: option) else { return nil }
        return region == normalizedManifestRegion(option.endpoint.manifestRegion) ? option.displayName : option.countryName
    }

    func installedBundleMetadata(for option: BundleDownloadOption) -> BundleDisplayMetadata? {
        guard let region = installedBundleRegion(for: option) else { return nil }
        guard let metadata = installedBundleMetadataByRegion[region] else { return nil }
        return BundleDisplayMetadata(version: metadata.version, createdAtUTC: metadata.createdAtUTC,
                                     bytes: installedBundleTotalBytesByRegion[region])
    }

    var isManagingBundles: Bool { isSyncingNow || isDeletingBundle }

    private func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else {
            return "0 MB"
        }
        let gb = Double(bytes) / 1_000_000_000.0
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.numberStyle = .decimal
        if gb >= 1.0 {
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = gb < 10 ? 1 : 0
            let value = formatter.string(from: NSNumber(value: gb)) ?? String(format: "%.1f", gb)
            return "\(value) GB"
        }
        let mb = Double(bytes) / 1_000_000.0
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 0
        let value = formatter.string(from: NSNumber(value: mb.rounded())) ?? String(Int(mb.rounded()))
        return "\(value) MB"
    }

    private func localizedCountryName(for country: V3BundleTargetCountryConfig, locale: Locale) -> String {
        let iso2 = country.iso2?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        if let localized = locale.localizedString(forRegionCode: iso2), !localized.isEmpty {
            return localized
        }
        let raw = country.countryID.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return String(raw.prefix(1)).uppercased(with: locale) + String(raw.dropFirst())
    }

    private func localizedRegionName(for endpoint: V3ManifestEndpoint, countryName: String, locale: Locale) -> String {
        let normalizedCountryID = endpoint.countryID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedRegionID = endpoint.regionID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedCountryID == normalizedRegionID {
            return countryName
        }
        let localizationKey = "map.region.\(normalizedRegionID)"
        let localizedRegion = NSLocalizedString(localizationKey, comment: "")
        if localizedRegion != localizationKey {
            return localizedRegion
        }
        if let configured = endpoint.regionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty {
            return configured
        }
        let tail = normalizedRegionID.split(separator: "/").last.map(String.init) ?? normalizedRegionID

        let words = tail
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
        let title = words
            .map { token in
                String(token.prefix(1)).uppercased(with: locale) + String(token.dropFirst())
            }
            .joined(separator: " ")
        return title.isEmpty ? countryName : title
    }

    private func normalizedManifestRegion(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func idToken(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: "/", with: "-")
    }

    private func countryManifestRegionToken(for option: BundleDownloadOption) -> String {
        idToken(option.endpoint.countryID)
    }

    private func normalizedCountryCode(_ raw: String?) -> String? {
        PenaltyCountryCode.normalized(raw)
    }

    private func isBundledExplicitUnlimitedMatch(result: SpeedLimitResult, localOverrideValue: String?) -> Bool {
        guard localOverrideValue == nil,
              result.isUnlimitedSpeedLimit == true,
              activeMapCountryCode == "DEU" else {
            return false
        }
        // The lookup sets this flag only for an explicit maxspeed=none tag.
        // Ramps and divided trunk roads may carry the same explicit evidence;
        // an unsigned road does not acquire an unlimited default here.
        return true
    }

    private func inferCountryCodeFromDBPath(_ dbPath: String) -> String? {
        let fileName = URL(fileURLWithPath: dbPath).lastPathComponent.uppercased()
        if fileName.count >= 3 {
            let prefix = String(fileName.prefix(3))
            if prefix.allSatisfy(\.isLetter) {
                return prefix
            }
        }
        return nil
    }

    private func makeSpeedLimitService(dbPath: String, preferredCountryCode: String? = nil) -> V3SpeedLimitService {
        speedLimitServicePool.service(
            dbPath: dbPath,
            bundleIdentity: activeBundleDBSHA256,
            countryCode: normalizedCountryCode(preferredCountryCode)
                ?? activeMapCountryCode
                ?? normalizedCountryCode(inferCountryCodeFromDBPath(dbPath)),
            matchingModel: matcherDebugProfile.matchingModel,
            regulationRegion: { SpeedRegulationRegions.bundled?.region(latitude: $0, longitude: $1) }
        )
    }

    private func applyCountryContextForActiveBundle(
        preferredCountryCode: String? = nil,
        modelSelectionReason: String = "active_bundle_country"
    ) async {
        var context: PenaltyRuleContext?
        let requestedDBPath = activeDBPath
        if !activeDBPath.isEmpty {
            context = try? await bundleManager.resolvePenaltyRuleContext(forDBPath: activeDBPath)
        }
        guard activeDBPath == requestedDBPath else { return }
        activeMapCountryCode = normalizedCountryCode(preferredCountryCode)
            ?? normalizedCountryCode(context?.countryCode)
            ?? normalizedCountryCode(inferCountryCodeFromDBPath(activeDBPath))

        // Startup restores the active map before the first location lookup.
        // The route can then stay unchanged for an entire drive, so selecting
        // the national model only on route/download changes leaves the default
        // German model running against another country's map. Reconcile here
        // for every bundle activation, independently of penalty eligibility.
        switchTrafficSignModelIfNeeded(for: countryPackSelection.activeCountry ?? activeMapCountryCode,
                                       reason: modelSelectionReason)

        // Location evidence outranks an installed map, including when the
        // driver has crossed into a country whose map has not been downloaded.
        if penaltyCountrySelection.hasLocationEvidence {
            guard let country = penaltyCountrySelection.countryCode,
                  latestPenaltyFixIsValid,
                  let timestamp = lastPenaltyFixTimestamp,
                  Date().timeIntervalSince1970 - timestamp <= 30 else {
                penaltyRulesAreApplicable = false
                return
            }
            applyBundledPenaltyRules(
                countryCode: country,
                bundleRulesPath: context?.rulesPath,
                bundleRulesCountryCode: context?.countryCode
            )
            return
        }

        // A downloaded map supplies map metadata, never proof of location or
        // a newer tariff than the reviewed rules shipped with this app.
        penaltyRulesAreApplicable = false
    }

    private func applyBundledPenaltyRules(
        countryCode: String,
        bundleRulesPath: String? = nil,
        bundleRulesCountryCode: String? = nil
    ) {
        let bundledStem = "\(countryCode)-rules"
        let packagedRules = try? SpeedPenaltyRuleSet.loadBundled(named: bundledStem)
        if let bundleRulesPath,
           PenaltyCountryCode.normalized(bundleRulesCountryCode) == countryCode,
           let rules = try? SpeedPenaltyRuleSet.loadFile(at: URL(fileURLWithPath: bundleRulesPath)),
           PenaltyCountryCode.normalized(rules.countryCode) == countryCode,
           !rules.bands.isEmpty,
           SpeedPenaltyRuleSet.prefersDownloaded(rules, over: packagedRules) {
            activePenaltyRules = rules
            activePenaltyRulesFile = URL(fileURLWithPath: bundleRulesPath).lastPathComponent
            penaltyRulesUseBundledSource = true
            penaltyRulesAreApplicable = true
            return
        }
        if let rules = packagedRules {
            activePenaltyRules = rules
            activePenaltyRulesFile = "\(bundledStem).json"
            penaltyRulesUseBundledSource = true
            penaltyRulesAreApplicable = true
            return
        }
        penaltyRulesAreApplicable = false
    }

    func updatePenaltyCountry(latitude: Double, longitude: Double, accuracy: Double, timestamp: Double, now: Double) {
        expirePenaltyCountry(at: now)
        guard FirstLocationPackPolicy.acceptsFix(latitude: latitude, longitude: longitude, accuracy: accuracy, timestamp: timestamp, now: now),
              let regionalPackCatalog else {
            latestPenaltyFixIsValid = false
            penaltyRulesAreApplicable = false
            penaltyCountrySelection.suspend()
            TrafficSignOCRLanguageContext.configure(countryCode: nil)
            return
        }
        if let lastPenaltyFixTimestamp, timestamp <= lastPenaltyFixTimestamp { return }
        latestPenaltyFixIsValid = true
        lastPenaltyFixTimestamp = timestamp
        penaltyCountryExpiryTask?.cancel()
        let delay = max(0, 30.05 - (now - timestamp))
        penaltyCountryExpiryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.expirePenaltyCountry(at: Date().timeIntervalSince1970)
        }
        let countries = Set(regionalPackCatalog.matches(longitude: longitude, latitude: latitude).map(\.country))
        guard let country = penaltyCountrySelection.update(countries: countries, timestamp: timestamp) else {
            penaltyRulesAreApplicable = false
            TrafficSignOCRLanguageContext.configure(countryCode: nil)
            return
        }
        TrafficSignOCRLanguageContext.configure(countryCode: country)
        if !penaltyRulesAreApplicable || !penaltyRulesUseBundledSource || normalizedCountryCode(activePenaltyRules.countryCode) != country {
            applyBundledPenaltyRules(countryCode: country)
        }
    }

    func expirePenaltyCountry(at now: Double) {
        guard let timestamp = lastPenaltyFixTimestamp, now - timestamp > 30 else { return }
        latestPenaltyFixIsValid = false
        penaltyCountrySelection.suspend()
        penaltyRulesAreApplicable = false
        TrafficSignOCRLanguageContext.configure(countryCode: nil)
    }

    var penaltyCountryDisplayName: String {
        guard penaltyRulesAreApplicable else { return NSLocalizedString("penalty.country_unresolved", comment: "") }
        let code = PenaltyCountryCode.alpha2(activePenaltyRules.countryCode) ?? activePenaltyRules.countryCode
        return Locale.current.localizedString(forRegionCode: code) ?? activePenaltyRules.countryName
    }

    override init() {
        let storedThreshold = UserDefaults.standard.object(forKey: Self.audioAlertThresholdDefaultsKey) as? Int
        let storedAudioEnabled = UserDefaults.standard.object(forKey: Self.audioAlertsEnabledDefaultsKey) as? Bool
        let storedDashcamEnabled = UserDefaults.standard.object(forKey: Self.dashcamRecordingEnabledDefaultsKey) as? Bool
        let storedTSREnabled = UserDefaults.standard.object(forKey: Self.trafficSignRecognitionEnabledDefaultsKey) as? Bool
        let storedTSRIndependentEnabled = UserDefaults.standard.object(
            forKey: Self.trafficSignRecognitionIndependentEnabledDefaultsKey
        ) as? Bool
        let storedTSRFeedbackMode = UserDefaults.standard
            .string(forKey: Self.trafficSignFeedbackModeDefaultsKey)
            .flatMap(TrafficSignFeedbackMode.init(rawValue:))
        let storedPanoramaxEnabled = UserDefaults.standard.object(forKey: Self.panoramaxCaptureEnabledDefaultsKey) as? Bool
        let storedTriggerMode = UserDefaults.standard.string(forKey: Self.panoramaxTriggerModeDefaultsKey).flatMap(PanoramaxCaptureTriggerMode.init(rawValue:)) ?? .distance
        let storedMinimumDistance = UserDefaults.standard.object(forKey: Self.panoramaxMinimumDistanceDefaultsKey) as? Double
        let storedMinimumInterval = UserDefaults.standard.object(forKey: Self.panoramaxMinimumIntervalDefaultsKey) as? Double
        let storedUnlimitedStorage = UserDefaults.standard.object(forKey: Self.panoramaxUnlimitedStorageDefaultsKey) as? Bool
        let storedStorageLimit = UserDefaults.standard.object(forKey: Self.panoramaxStorageLimitDefaultsKey) as? Double
        let storedDeleteUploadedImages = UserDefaults.standard.object(
            forKey: Self.panoramaxDeleteUploadedImagesDefaultsKey
        ) as? Bool
        let storedMatcherProfile = UserDefaults.standard.string(forKey: Self.matcherDebugProfileDefaultsKey)
        let storedMatcherForcedVersion = UserDefaults.standard.integer(forKey: Self.matcherDebugProfileForcedVersionDefaultsKey)
        let bundledRules = (try? SpeedPenaltyRuleSet.loadBundled(named: "DEU-rules")) ?? SpeedPenaltyRuleSet.fallbackDEU()
        let initialMatcherProfile = MatcherDebugProfile.resolveInitialProfile(
            storedRawValue: storedMatcherProfile,
            forcedVersion: storedMatcherForcedVersion
        )
        activePenaltyRules = bundledRules
        activePenaltyRulesFile = "DEU-rules.json"
        audioAlertThresholdKmh = min(max(storedThreshold ?? Self.defaultAudioAlertThresholdKmh, 0), 80)
        audioAlertsEnabled = storedAudioEnabled ?? Self.defaultAudioAlertsEnabled
        dashcamRecordingEnabled = storedDashcamEnabled ?? false
        // Keep on-device TSR opt-in; its German bootstrap model ships with the
        // app and is prepared in the background.
        trafficSignRecognitionEnabled = storedTSREnabled ?? false
        // Moving the experimental preview into Diagnostics requires a fresh opt-in.
        // Reset once; subsequent launches preserve the user's Diagnostics choice.
        if !UserDefaults.standard.bool(forKey: "youspeed.drive_recorder.lane_diagnostics_opt_in_v1") {
            UserDefaults.standard.set(false, forKey: "youspeed.drive_recorder.show_detected_lanes")
            UserDefaults.standard.set(true, forKey: "youspeed.drive_recorder.lane_diagnostics_opt_in_v1")
        }
        showDetectedLanes = UserDefaults.standard.bool(forKey: "youspeed.drive_recorder.show_detected_lanes")
        trafficSignRecognitionIndependentEnabled = storedTSRIndependentEnabled ?? false
        trafficSignPictogramEnabled = UserDefaults.standard.bool(forKey: "youspeed.drive_recorder.tsr_pictogram_enabled")
        trafficSignFeedbackMode = storedTSRFeedbackMode ?? .sound
        panoramaxCaptureEnabled = storedPanoramaxEnabled ?? true
        panoramaxTriggerMode = storedTriggerMode
        panoramaxMinimumDistanceMeters = min(max(storedMinimumDistance ?? 25, 10), 90)
        panoramaxMinimumIntervalSeconds = min(max(storedMinimumInterval ?? 5, 5), 240)
        panoramaxUnlimitedStorage = storedUnlimitedStorage ?? false
        panoramaxStorageLimitMB = min(max(storedStorageLimit ?? 1000, 100), 10_000)
        panoramaxDeleteUploadedImages = storedDeleteUploadedImages ?? false
        matcherDebugProfile = initialMatcherProfile
        let cachedTargets = AppScreenshotState.current() == nil ? bundleTargetsSource.cached() : nil
        bundleTargetsConfig = cachedTargets ?? (try? V3BundleTargetsConfig.loadBundled())
        panoramaxAccount = PanoramaxAccountModel()
        super.init()
        let endpointCount = manifestEndpoints.count
        Self.logger.notice("sync endpoints configured count=\(endpointCount, privacy: .public)")
        #if DEBUG
        if ProcessInfo.processInfo.environment["LANE_FULL_WORKLOAD_RUN_ID"] != nil { Self.testActiveInstance = self }
        #endif
        visualRoadCalibration = visualCalibrationStore.snapshot()
        visualCalibrationPreviewConsumer.onPreview = { [weak self] preview in
            Task { @MainActor [weak self] in
                guard let self, self.visualCalibrationActive, self.drivingControlsAllowed,
                      self.visualCalibrationPreviewConsumer.isCurrent(preview) else { return }
                self.visualCalibrationPreview = preview
            }
        }
        trafficSignRecognitionState = trafficSignRecognitionEnabled ? .unavailable : .disabled
        driveCaptureCoordinator = DriveCaptureCoordinator(queueStore: nil)
        startPanoramaxQueueMaintenance()
        driveCaptureCoordinator?.setScreenOrientation(screenOrientation)
        driveCaptureCoordinator?.setLaneFrameConsumer(legacyLaneWorkloadPreview ? laneDetectionRuntime : intelRoadPreview)
        intelRoadPreview.onFrame = { [weak self] frame in
            Task { @MainActor [weak self] in self?.recordRoadAssistance(frame) }
        }
        drivingControlPostureMotion.onRotation = { [weak self] time, rate in
            self?.laneDepartureMotionHistory.recordRotation(timeSeconds: time, rateDegreesPerSecond: rate)
        }
        if (showDetectedLanes || trafficSignRecognitionEnabled) && !legacyLaneWorkloadPreview { intelRoadPreview.prepare() }
        laneDetectionRuntime.onPreviewDiagnostic = { [weak self] text in
            guard let self, self.debugLoggingEnabled else { return }
            self.appendTSRLog("lane_preview_frame_v1=\(text)", timestamp:Date())
        }
        laneDetectionRuntime.onActivityChange = { [weak self] enabled in
            self?.driveCaptureCoordinator?.setLaneAnalysisEnabled(enabled)
        }
        if panoramaxInventorySignsOnly { panoramaxRecognizedSignsOnly = false }
        applyPanoramaxConfiguration()
        driveCaptureCoordinator?.onInventoryCaptureResult = { [weak self] ids, saved, captureID in
            self?.inventorySignEncounters.captureFinished(ids, saved: saved, captureID: captureID, now: Date())
        }
        driveCaptureCoordinator?.onChange = { [weak self] in
            self?.syncDriveRecorderState()
        }
        driveCaptureCoordinator?.onDiagnostic = { [weak self] detail in
            self?.appendTSRLog("event=drive_capture \(detail)")
        }
        driveCaptureCoordinator?.onPanoramaxQueueChange = { [weak self] in self?.refreshPanoramaxBatches() }
        driveCaptureCoordinator?.onTrafficSignAnnotation = { [weak self] detail in
            self?.appendTSRLog("image_link=attached \(detail)")
            self?.refreshPanoramaxBatches()
        }
        prepareDrivingLogsOnAppLaunch()
        syncDriveRecorderState()
        refreshDashcamRecordings()
        refreshPanoramaxBatches()
        if storedMatcherForcedVersion < MatcherDebugProfile.forcedProfileVersion
            || storedMatcherProfile != initialMatcherProfile.rawValue
        {
            UserDefaults.standard.set(initialMatcherProfile.rawValue, forKey: Self.matcherDebugProfileDefaultsKey)
            UserDefaults.standard.set(
                MatcherDebugProfile.forcedProfileVersion,
                forKey: Self.matcherDebugProfileForcedVersionDefaultsKey
            )
        }
        if let screenshotState = AppScreenshotState.current() {
            startupLogReviewState = .complete
            configureForScreenshotMode(screenshotState)
#if DEBUG
            if let step = onboardingScreenshotStep {
                // Isolated UI fixture: no map download or location/camera prompt.
                downloadedBundleLatestVersionByRegion = ["onboarding-fixture": "screenshot"]
                UserDefaults.standard.set(step, forKey: "youspeed.onboarding.step")
                driveStatus = "stopped"
                currentSpeedKmh = 0
                speedControlsAllowed = true
                refreshDrivingControlAvailability()
                prepareOnboardingAfterStartup()
            }
#endif
            return
        }
        prepareTrafficSignRecognitionRuntime()
        bundleDownloadSections = buildBundleDownloadSections()
        locationManager.delegate = self
        speechSynthesizer.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        checkStartupLogs()
        Task { @MainActor [weak self] in
            await self?.refreshLocalObservations()
            await self?.refreshDownloadedBundleInventory()
        }
    }

    var hasOnboardingMap: Bool {
        FirstRunOnboardingPolicy.hasUsableMap(
            databaseReady: isDatabaseReadyForQueries,
            bundleVersion: activeBundleVersion
        ) || (startupDataState == .ready && downloadedBundleLatestVersionByRegion.values.contains {
            FirstRunOnboardingPolicy.hasUsableMap(databaseReady: true, bundleVersion: $0)
        })
    }

    var shouldPresentOnboarding: Bool {
        onboardingStateLoaded && (!onboardingCompleted || !hasOnboardingMap)
    }

    var canAdvanceOnboarding: Bool {
        FirstRunOnboardingPolicy.canAdvance(
            step: onboardingStep, hasMap: hasOnboardingMap,
            hasPreciseLocation: onboardingHasPreciseLocation
        )
    }

    /// Resolve migration only after the active map has been validated. Writing
    /// false now prevents a first download from masquerading as an old install.
    private func prepareOnboardingAfterStartup() {
        let defaults = UserDefaults.standard
        let stored = defaults.object(forKey: "youspeed.onboarding.completed") as? Bool
        onboardingCompleted = FirstRunOnboardingPolicy.resolveCompletion(
            storedCompletion: stored, hasMap: hasOnboardingMap
        )
        defaults.set(onboardingCompleted, forKey: "youspeed.onboarding.completed")
        onboardingStep = FirstRunOnboardingPolicy.resolvedStep(
            storedStep: defaults.integer(forKey: "youspeed.onboarding.step"),
            hasMap: hasOnboardingMap
        )
        defaults.set(onboardingStep, forKey: "youspeed.onboarding.step")
        refreshOnboardingLocationPermission()
        onboardingStateLoaded = true
        if !hasOnboardingMap, !isScreenshotMode {
            Task { @MainActor [weak self] in await self?.refreshBundleTargets() }
        }
    }

    func normalizeOnboardingState() {
        guard onboardingStateLoaded, !hasOnboardingMap else { return }
        onboardingCompleted = false
        setOnboardingStep(0)
        UserDefaults.standard.set(false, forKey: "youspeed.onboarding.completed")
        if isDriving { stopDriving() }
    }

    func advanceOnboarding() {
        guard canAdvanceOnboarding else { return }
        if onboardingStep == FirstRunOnboardingPolicy.lastStep {
            guard FirstRunOnboardingPolicy.canFinish(
                hasMap: hasOnboardingMap, hasPreciseLocation: onboardingHasPreciseLocation
            ) else { return }
            UserDefaults.standard.set(true, forKey: "youspeed.onboarding.completed")
            onboardingCompleted = true
        } else {
            setOnboardingStep(onboardingStep + 1)
        }
    }

    func goBackInOnboarding() {
        setOnboardingStep(max(0, onboardingStep - 1))
    }

    func replayOnboarding() {
        guard !isDriveRecorderActive else { return }
        stopDriving()
        onboardingCompleted = false
        UserDefaults.standard.set(false, forKey: "youspeed.onboarding.completed")
        setOnboardingStep(0)
    }

    private func setOnboardingStep(_ step: Int) {
        onboardingStep = FirstRunOnboardingPolicy.resolvedStep(storedStep: step, hasMap: hasOnboardingMap)
        UserDefaults.standard.set(onboardingStep, forKey: "youspeed.onboarding.step")
    }

    func refreshOnboardingLocationPermission() {
        onboardingLocationAuthorization = locationManager.authorizationStatus
        onboardingHasPreciseLocation =
            (onboardingLocationAuthorization == .authorizedAlways
                || onboardingLocationAuthorization == .authorizedWhenInUse)
            && locationManager.accuracyAuthorization == .fullAccuracy
    }

    func requestOnboardingLocation() {
        hasRequestedOnboardingLocation = true
        firstLocationPackStatus = NSLocalizedString("first_location.waiting", comment: "")
        refreshOnboardingLocationPermission()
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            locationManager.requestLocation()
        default:
            firstLocationPackStatus = NSLocalizedString("first_location.permission", comment: "")
        }
    }

    func selectOnboardingMap(_ optionID: String) {
        // A location reply may arrive after the user opens the region picker.
        // Clear the suggestion intent so that reply cannot replace their choice.
        hasRequestedOnboardingLocation = false
        firstLocationRegion = nil
        recommendedBundleOptionID = nil
        if !isDriving { locationManager.stopUpdatingLocation() }
        if let option = bundleDownloadSections.flatMap(\.options).first(where: { $0.id == optionID }) {
            firstLocationPackStatus = String(format: NSLocalizedString("onboarding.map.selected", comment: ""), option.displayName)
        }
    }

    var isDatabaseReadyForQueries: Bool {
        startupDataState == .ready && speedLimitService != nil && !activeDBPath.isEmpty
    }

    var driveRecorderPreviewSession: AVCaptureSession? {
        driveCaptureCoordinator?.session
    }

    var panoramaxPreviewSession: AVCaptureSession? {
        driveRecorderPreviewSession
    }

    var isDriveRecorderActive: Bool {
        switch driveRecorderState {
        case .preparing, .recording, .stopping:
            return true
        case .disabled, .denied, .unavailable, .failed:
            return false
        }
    }

    var showsDrivingPhotoButton: Bool {
        DrivingPhotoPolicy.showsButton(speedKmh: currentSpeedKmh)
    }

    var replacesSettingsWithDrivingPhotoButton: Bool {
        DrivingPhotoPolicy.replacesSettings(speedKmh: currentSpeedKmh, hasSignal: drivingControlHasSignal, phoneIsFlat: phoneIsFlat)
    }

    func canCaptureDrivingPhoto(at now: Date = Date()) -> Bool {
#if DEBUG && targetEnvironment(simulator)
        if manualPhotoTestFixture {
            return showsDrivingPhotoButton && trafficSignApplicationIsActive
                && driveCaptureCoordinator?.canCaptureManualPhoto(location: manualPhotoFixtureLocation(at: now), now: now) == true
        }
#endif
        guard isDriving, !isScreenshotMode, !visualCalibrationActive,
              trafficSignApplicationIsActive, showsDrivingPhotoButton,
              !panoramaxQueueMaintenanceInProgress, let location = latestManualPhotoLocation else { return false }
        return driveCaptureCoordinator?.canCaptureManualPhoto(location: location, now: now) == true
    }

    /// This action intentionally bypasses performDriveInteraction: a still must
    /// not finalize or interrupt the current Dashcam movie.
    @discardableResult
    func captureDrivingPhoto() -> Bool {
        guard canCaptureDrivingPhoto() else { return false }
#if DEBUG && targetEnvironment(simulator)
        if manualPhotoTestFixture {
            return driveCaptureCoordinator?.captureManualPhoto(location: manualPhotoFixtureLocation(at: Date()), speedKmh: currentSpeedKmh) == true
        }
#endif
        guard let location = latestManualPhotoLocation else { return false }
        return driveCaptureCoordinator?.captureManualPhoto(location: location, speedKmh: currentSpeedKmh) == true
    }

    private var cameraPermissionMayBeRequested: Bool {
        // Preserve initial stationary setup before the first fix, without
        // prompting when the dashboard already reports movement.
        currentSpeedKmh == 0 && drivingControlsAllowed
    }

    var isPanoramaxRecordingActive: Bool {
        driveRecorderPanoramaxActive
    }

    var canProcessPanoramaxUploads: Bool {
        DriveRecorderPolicy.canProcessPanoramaxUploads(
            for: driveCaptureCoordinator?.state ?? driveRecorderState,
            purpose: driveCaptureCoordinator?.sessionPurpose
        )
    }

    var canToggleDriveRecorderModules: Bool {
        DriveRecorderPolicy.canToggleModules(for: driveRecorderState)
    }

    func toggleDriveRecorder() {
        if driveInteractionGate.didFinalizeForCurrentAction {
            // The main control was Stop when tapped, even if finalizing the
            // only camera consumer has already moved the recorder to idle.
            driveCaptureCoordinator?.stop()
            return
        }
        if driveRecorderStartPending {
            driveRecorderStartPending = false
            syncDriveRecorderState()
            return
        }
        if let driveCaptureCoordinator,
           driveCaptureCoordinator.isAutomaticCaptureSession,
           driveCaptureCoordinator.state == .preparing
                || driveCaptureCoordinator.state == .recording {
            driveRecorderStartPending = true
            syncDriveRecorderState()
            driveCaptureCoordinator.stop()
            return
        }
        if isDriveRecorderActive {
            guard driveRecorderState != .stopping else { return }
            driveCaptureCoordinator?.stop()
            return
        }
        startDriveRecorder()
    }

    private func startDriveRecorder() {
        guard !(panoramaxCaptureEnabled && panoramaxQueueMaintenanceInProgress) else {
            panoramaxLastCaptureDetail = "Panoramax-Speicher wird vorbereitet"
            return
        }
        if trafficSignRecognitionEnabled, trafficSignRuntime == nil {
            prepareTrafficSignRecognitionRuntime()
        }
        let configuration = DriveRecorderPolicy.mainControlStartConfiguration(
            trafficSignRecognitionEnabled: trafficSignRecognitionEnabled && cameraTSRDaylightAllowed,
            panoramaxEnabled: panoramaxCaptureEnabled
        )
        // The main recorder control owns the Dashcam start. Persist that
        // selection before the coordinator publishes `.preparing`, while
        // retaining the independently selected TSR and Panoramax consumers.
        dashcamRecordingEnabled = configuration.dashcamEnabled
        cancelPanoramaxUploadsForRecorderStart()
        driveCaptureCoordinator?.start(
            dashcamEnabled: configuration.dashcamEnabled,
            trafficSignRecognitionEnabled: configuration.trafficSignRecognitionEnabled,
            panoramaxEnabled: configuration.panoramaxEnabled,
            purpose: .driveRecording,
            manualPhotosEnabled: true,
            allowCameraPermissionRequest: cameraPermissionMayBeRequested
        )
    }

    func togglePanoramaxRecording() {
        toggleDriveRecorder()
    }

    static func trafficSignModelPackDirectoryURL(
        countryCode: String = "DE",
        bundle: Bundle = .main
    ) throws -> URL {
        #if DEBUG
        if let configuredPath = ProcessInfo.processInfo.environment["YOUSPEED_TSR_MODEL_PACK_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !configuredPath.isEmpty {
            return URL(fileURLWithPath: configuredPath, isDirectory: true)
        }
        #endif
        let normalizedCountry = TrafficSignModelPackSelection.availableCountryCode(countryCode)
            ?? countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let bundledPackURL = bundle.url(
            forResource: "\(normalizedCountry).panoramax-bootstrap",
            withExtension: "tsrmodelpack",
            subdirectory: "TSRModelPacks"
        ) {
            return bundledPackURL
        }
        throw TrafficSignRuntimeUnavailability(
            code: .modelPackDirectoryMissing,
            detail: "Traffic-sign recognition is unavailable because its bundled model is missing."
        )
    }

    /// Keeps lifecycle state in the same atomic snapshot as the map context.
    /// The camera queue never reaches into this MainActor-owned view model.
    func setTrafficSignApplicationActive(_ isActive: Bool) {
        if trafficSignApplicationIsActive != isActive { trafficSignBundleContextTracker.reset() }
        if trafficSignApplicationIsActive != isActive { invalidateUpcomingSpeedLimit(reason: "lifecycle_changed") }
        trafficSignApplicationIsActive = isActive
        if isActive && !isScreenshotMode {
            Task { [weak self] in await self?.refreshSelectedBundleAfterForeground() }
        }
        if isActive && !isScreenshotMode {
            drivingControlPostureMotion.start { [weak self] angle in
                self?.updateDrivingControlPosture(angleDegrees: angle)
            }
        } else {
            drivingControlPostureMotion.stop()
            // A permission/share sheet can make the scene inactive while the
            // phone remains flat. Keep its confirmed posture until live intake
            // resumes instead of dismissing the underlying navigation.
        }
        if !isActive {
            retainedTrafficSignSupplementaryText = nil
            cancelVisionDismissalVoice()
            endVisualRoadCalibration()
            secondaryTrafficSignSpeechGate.reset()
            resetTrafficSignSupplementaryText()
            cancelTrafficSignSpeech(secondaryOnly: true)
        }
        refreshCameraDaylight()
        refreshLaneDetectionActivity()
        updateTrafficSignWriteGate()
        refreshTrafficSignFrameSnapshot()
        reconcileAutomaticCapture(allowTerminalRetry: isActive)
    }

    /// Reconcile the persisted selection before retaining a background session's
    /// SQLite connection. Routing still resolves border/coverage choices on GPS.
    private func refreshSelectedBundleAfterForeground() async {
        guard startupDataState == .ready, !isScreenshotMode else { return }
        let generation = trafficSignContextGeneration
        do {
            guard let route = try await bundleManager.selectedLocalBundleRoute(),
                  trafficSignApplicationIsActive, generation == trafficSignContextGeneration,
                  route.dbPath != activeDBPath || route.bundleVersion != activeBundleVersion || route.dbSHA256 != activeBundleDBSHA256 else { return }
            // A different regional selection must not override a currently
            // routed foreign-country map merely because the app foregrounded.
            if let activeMapCountryCode, let selectedCountry = normalizedCountryCode(route.countryCode),
               activeMapCountryCode != selectedCountry { return }
            mapLookupWorker.cancel()
            invalidateTrafficSignOverrideForBaseSourceMutation()
            speedReference.boundary("bundle_changed")
            conditionalOCRLive.removeAll(); conditionalOCRLiveAliases.removeAll()
            speedLimitServicePool.removeAll()
            activeDBPath = route.dbPath; activeBundleVersion = route.bundleVersion; activeBundleDBSHA256 = route.dbSHA256
            speedLimitService = makeSpeedLimitService(dbPath: route.dbPath)
            await applyCountryContextForActiveBundle()
            appendTSRLog("active_bundle_reconciled version=\(route.bundleVersion) sha256=\(route.dbSHA256 ?? "unverified")",timestamp:Date())
        } catch { Self.logger.error("active bundle refresh failed: \(error.localizedDescription,privacy:.public)") }
    }

    /// Re-evaluate with wall-clock time, even without a new GPS fix (e.g. at sunset).
    private func refreshCameraDaylight(now: Date = Date()) {
        guard !isScreenshotMode else { return }
        let allowed = SolarDaylight.permitsCameraTSR(latitude: currentLatitude, longitude: currentLongitude, at: now)
        let reason=allowed ? "daylight" : currentLatitude == nil || currentLongitude == nil ? "unknown_location" : "night"
        let reasonChanged=lastLoggedCameraDaylightReason != reason
        if reasonChanged {
            lastLoggedCameraDaylightReason=reason
            appendTSRLog("camera_daylight allowed=\(allowed) reason=\(reason)", timestamp: now)
        }
        guard allowed != cameraTSRDaylightAllowed else {
            if reasonChanged { appendCaptureConfigurationDiagnostic(reason: "daylight_evaluated") }
            return
        }
        cameraTSRDaylightAllowed = allowed
        daylightTransitionGeneration += 1
        trafficSignOverridePolicy.clear()
        handleTrafficSignRecognitionSettingChange()
        if !allowed {
            // Existing authority-withdrawal event; the shared policy is unchanged.
            speedReference.pipelineAuthorityWithdrawn(evidenceID: "night-\(daylightTransitionGeneration)")
            let bundle = EffectiveSpeedLimitState.base(localValue: nil,
                bundledSpeedKmh: currentBundledSpeedLimitKmh, bundledUnlimited: currentBaseUnlimitedSpeedLimitActive)
            speedReference.bundle(id: "\(activeBundleVersion):\(limitWayID ?? "none")",
                value: limitWayID == nil ? nil : SpeedReferenceValue(bundle.value))
            publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
        }
    }

    private var trafficSignProcessingIsEnabled: Bool {
        trafficSignMutationIsEnabled
            && trafficSignApplicationIsActive
    }

    private func refreshLaneDetectionActivity(reason: String = "capture_state") {
        roadPathSession.configureCamera(clock: driveCaptureCoordinator?.session.synchronizationClock)
        if legacyLaneWorkloadPreview {
            laneDetectionRuntime.configure(
                enabled: showDetectedLanes,
                recording: driveCaptureCoordinator?.state == .recording
                    && driveCaptureCoordinator?.isDashcamModuleActive == true,
                appActive: trafficSignApplicationIsActive,
                sessionID: driveCaptureCoordinator?.activeCaptureSessionID,
                sourceClock: driveCaptureCoordinator?.session.synchronizationClock
            )
        } else {
            let forSigns = trafficSignProcessingIsEnabled
                && driveCaptureCoordinator?.isTrafficSignRecognitionModuleActive == true
            let requested = forSigns || (showDetectedLanes && driveCaptureCoordinator?.isDashcamModuleActive == true)
            let enabled = requested && trafficSignApplicationIsActive && driveCaptureCoordinator?.state == .recording
            if enabled { intelRoadPreview.prepare() }
            intelRoadPreview.setAnalysisRequired(enabled && forSigns)
            intelRoadPreview.configure(sessionID: enabled ? driveCaptureCoordinator?.activeCaptureSessionID : nil,
                                       sourceClock: driveCaptureCoordinator?.session.synchronizationClock)
            driveCaptureCoordinator?.setLaneAnalysisEnabled(enabled)
        }
        appendCaptureConfigurationDiagnostic(reason: reason)
    }

    private func appendCaptureConfigurationDiagnostic(reason: String) {
        guard debugLoggingEnabled else { return }
        var fields: [String: Any] = [
            "schemaVersion": 1,
            "photosSelected": panoramaxCaptureEnabled, "photosEnabled": driveRecorderPanoramaxActive,
            "dashcamEnabled": driveRecorderDashcamActive, "recognitionEnabled": trafficSignProcessingIsEnabled,
            "recognitionSelected": trafficSignRecognitionEnabled,
            "independentRecognitionSelected": trafficSignRecognitionIndependentEnabled,
            "recognitionRunning": driveRecorderTrafficSignRecognitionActive,
            "recognitionActivity": trafficSignCaptureActivity.rawValue,
            "daylightAllowed": cameraTSRDaylightAllowed,
            "photoCameraActive": photoCameraActive,
            "photoOutputAvailable": driveCaptureCoordinator?.isPhotoOutputAvailable == true,
            "applicationActive": trafficSignApplicationIsActive, "driving": isDriving,
            "showDetectedLanes": showDetectedLanes,
            "laneOverlaySource": "independent_preview",
            // Preview visibility is private UI state, not observable from this controller.
            "previewVisibilityAvailable": false, "previewVisible": NSNull()
        ]
        guard let signatureData = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let signature = String(data: signatureData, encoding: .utf8),
              signature != lastLoggedLaneCaptureConfiguration else { return }
        lastLoggedLaneCaptureConfiguration = signature
        fields["reason"] = reason
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        appendTSRLog("capture_configuration=\(json)", timestamp: Date())
    }

    private var trafficSignMutationIsEnabled: Bool {
        trafficSignRecognitionEnabled
            && cameraTSRDaylightAllowed
            && isDriving
            && driveCaptureCoordinator?.state == .recording
            && driveRecorderTrafficSignRecognitionActive
    }

    private var trafficSignGenerationToken: TrafficSignGenerationToken {
        TrafficSignGenerationToken(
            session: trafficSignRecorderGeneration,
            context: trafficSignContextGeneration
        )
    }

    private func updateTrafficSignWriteGate() {
        let token = trafficSignGenerationToken
        let enabled = trafficSignMutationIsEnabled
        trafficSignWriteGate.update(token: token, enabled: enabled)
        trafficSignProcessingGate.update(token: token, enabled: enabled)
    }

    private func handleTrafficSignRecognitionSettingChange() {
        cancelVisionDismissalVoice()
        trafficSignBundleContextTracker.reset()
        resetTrafficSignPictogram(preserveDisplay: true)
        trafficSignRecorderGeneration &+= 1
        trafficSignContextGeneration &+= 1
        trafficSignFeedbackGate.reset()
        trafficSignPassageUpdate = .idle
        _ = trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState())
        trafficSignTraversalTracker.reset()
        trafficSignRecognitionActiveOverride = nil
        updateTrafficSignWriteGate()
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
        refreshTrafficSignFrameSnapshot()
        reconcileAutomaticCapture(allowTerminalRetry: true)
        appendCaptureConfigurationDiagnostic(reason: "recognition_selection_or_gate")
    }

    private func reconcileAutomaticCapture(allowTerminalRetry: Bool = false) {
        guard let driveCaptureCoordinator, !isScreenshotMode else { return }
        if visualCalibrationActive { return }
        let wantsRecognition = trafficSignRecognitionEnabled && cameraTSRDaylightAllowed
            && isDriving && trafficSignApplicationIsActive
        if driveCaptureCoordinator.state == .recording,
           !driveCaptureCoordinator.isAutomaticCaptureSession,
           driveCaptureCoordinator.isTrafficSignRecognitionModuleActive != wantsRecognition,
           !wantsRecognition || driveCaptureCoordinator.isTrafficSignRecognitionOutputAvailable {
            _ = driveCaptureCoordinator.setTrafficSignRecognitionEnabledDuringRecording(wantsRecognition)
        }
        let recognition = DriveRecorderPolicy.shouldRunStandaloneTrafficSignRecognition(
            recognitionEnabled: trafficSignRecognitionEnabled && cameraTSRDaylightAllowed,
            independentRecognitionEnabled: trafficSignRecognitionIndependentEnabled,
            runtimeReady: trafficSignRuntime != nil,
            isDriving: isDriving,
            applicationIsActive: trafficSignApplicationIsActive
        )
        let photos = DriveRecorderPolicy.shouldRunAutomaticPhotos(
            enabled: panoramaxCaptureEnabled, driving: isDriving,
            applicationActive: trafficSignApplicationIsActive,
            storageReady: !panoramaxQueueMaintenanceInProgress && panoramaxQueueStore != nil
        )
        // Manual readiness never requests access, changes the user's automatic
        // photo preference, or starts before normal driving/onboarding gates.
        let manualPhotos = isDriving && showsDrivingPhotoButton && onboardingStateLoaded && !shouldPresentOnboarding
            && trafficSignApplicationIsActive
            && !panoramaxQueueMaintenanceInProgress && panoramaxQueueStore != nil
            && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        let shouldRun = recognition || photos || manualPhotos
        driveCaptureCoordinator.setManualPhotoMoving(showsDrivingPhotoButton)
        if driveCaptureCoordinator.state == .recording,
           driveCaptureCoordinator.requestedPanoramaxEnabled != photos {
            // Automatic and user-started sessions reserve a still output where
            // supported. Apply the saved selection to the retained session after
            // the normal button gate has finalized any movie.
            _ = driveCaptureCoordinator.setPanoramaxEnabledDuringRecording(photos)
        }
        if driveCaptureCoordinator.isAutomaticCaptureSession {
            if driveCaptureCoordinator.state == .recording || driveCaptureCoordinator.state == .preparing {
                if !shouldRun {
                    if !shouldRun, trafficSignApplicationIsActive, isDriving,
                       driveCaptureCoordinator.isManualPhotoInFlight { return }
                    driveCaptureCoordinator.stop()
                } else if driveCaptureCoordinator.state == .recording,
                          driveCaptureCoordinator.isTrafficSignRecognitionModuleActive != recognition {
                    _ = driveCaptureCoordinator.setTrafficSignRecognitionEnabledDuringRecording(recognition)
                }
                return
            }
        }
        guard shouldRun, !driveRecorderStartPending else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized || cameraPermissionMayBeRequested else { return }
        let canStart: Bool
        switch driveCaptureCoordinator.state {
        case .disabled: canStart = true
        case .denied, .unavailable, .failed: canStart = allowTerminalRetry
        default: canStart = false
        }
        guard canStart else { return }
        driveCaptureCoordinator.start(
            dashcamEnabled: false, trafficSignRecognitionEnabled: recognition,
            panoramaxEnabled: photos, purpose: .automaticCapture,
            manualPhotosEnabled: true,
            allowCameraPermissionRequest: (recognition || photos) && cameraPermissionMayBeRequested
        )
    }

    private func applySpeedReferenceBoundary(for passage: TrafficSignPassageEvent) {
        if passage.isUnconditional {
            switch passage.action {
            case .cityEntry:
                cameraTownLocality.observe(insideCity: true, at: passage.activationTimestampUTC,
                    countryCode: passage.countryCode ?? activeMapCountryCode)
                lastLookupInsideCity = true; lastLookupCitySource = CameraTownLocalityLatch.source
                speedReference.boundary("city_entry")
            case .cityExit:
                cameraTownLocality.observe(insideCity: false, at: passage.activationTimestampUTC,
                    countryCode: passage.countryCode ?? activeMapCountryCode)
                lastLookupInsideCity = false; lastLookupCitySource = CameraTownLocalityLatch.source
                speedReference.boundary("city_exit")
            case .maximumSpeedEnd, .allRestrictionsEnd, .zoneEnd, .pedestrianZoneEnd, .motorwayExit, .motorroadExit:
                speedReference.boundary("applicable_end")
            default: break
            }
        }
    }

    private func currentBaseEffectiveSpeedLimitState() -> EffectiveSpeedLimitState {
        let base = EffectiveSpeedLimitState.base(
            localValue: currentLocalCorrectionValue,
            bundledSpeedKmh: currentBundledSpeedLimitKmh,
            bundledUnlimited: currentBaseUnlimitedSpeedLimitActive,
            localIsUserCorrection: currentLocalCorrectionIsUser
        )
        guard staleBundleSpeedLimitActive,
              base.source == .bundle,
              case .numeric(let speed) = base.value else {
            return base
        }
        return EffectiveSpeedLimitState(
            value: .numeric(speed),
            source: .staleBundle,
            presentationReason: "stale_bundle_geometry_gap",
            hasCameraEvidenceMarker: false
        )
    }

    private func speedLimitFallbackAfterEnd(action: TrafficSignStructuralAction) -> EffectiveSpeedLimitValue? {
        guard currentBaseEffectiveSpeedLimitState().source != .staleBundle,
              let context = latestTrafficSignDetectionContext, context.matchedWayStable else { return nil }
        let country = countryPackSelection.activeCountry ?? activeMapCountryCode
        let highway: String?
        if case .cityEntry = action { highway = nil }
        else { highway = latestTrafficSignMapFix?.geometry.roadClass }
        let region = SpeedRegulationRegions.bundled?.region(latitude: context.latitude, longitude: context.longitude)
        let inside: Bool?
        switch action {
        case .cityEntry: inside = true
        case .cityExit: inside = false
        default:
            inside = lastLookupCitySource.hasPrefix("settlement:") && (lastLookupCitySource.hasSuffix(":high") || (PenaltyCountryCode.alpha2(country) == "FR" && lastLookupCitySource.hasSuffix(":low"))) ? lastLookupInsideCity : nil
        }
        if highway == "motorway", PenaltyCountryCode.alpha2(country) == "DE" { return .unlimited }
        return TrafficSignRoadDefaultPolicy.speedKmh(country: country, region: region, highway: highway, insideCity: inside).map { .numeric($0) }
    }

    private var currentCoordinateForTrafficSignEvaluation: TrafficSignCoordinate? {
        guard let latitude = currentLatitude,
              let longitude = currentLongitude,
              latitude.isFinite,
              longitude.isFinite else { return nil }
        return TrafficSignCoordinate(latitude: latitude, longitude: longitude)
    }

    private func invalidateUpcomingSpeedLimit(reason: String, newDrive: Bool = false) {
        upcomingSpeedLimitGeneration &+= 1
        upcomingSpeedLimitExpiryTask?.cancel()
        upcomingSpeedLimitExpiryTask = nil
        if newDrive { upcomingSpeedLimitTracker.reset() }
        else { upcomingSpeedLimitTracker.invalidate(reason: reason) }
        upcomingSpeedLimit = nil
        inactiveSpeedLimitPreview = nil
        activeConditionalRestrictionText = nil
    }

    private func refreshUpcomingSpeedLimit(now: Date = Date()) {
        let obscured = !isDriving || !trafficSignApplicationIsActive || mapLookupWorker.isPaused || isInSpeedCaptureMode
            || trafficSignPendingSpeedKmh != nil || trafficSignEndOverlayVisible || speedReference.machine?.pendingContext == true
        let camera = conditionalCameraPreview.flatMap { $0.scope == conditionalOCRAuthorityScope ? $0.value : nil }
        let evaluation = conditionalClockContext.flatMap { context in
            context.path == activeDBPath && context.way == limitWayID && context.generation == trafficSignContextGeneration
                && latestTrafficSignDetectionContext?.matchedWayStable == true ? conditionalBundleEvaluation : nil
        }
        let bundle = evaluation?.inactivePreview
        let active = !obscured && effectiveSpeedLimitState.source == .bundle
            && evaluation?.unresolved == false && evaluation?.kmh == effectiveSpeedLimitState.value.speedKmh
            && evaluation?.unlimited == (effectiveSpeedLimitState.value == .unlimited)
            ? evaluation?.activeRestrictionText.map(ConditionalSpeedRules.localizedRestrictionText) : nil
        let inactive = !obscured && !effectiveSpeedLimitState.source.isStale
            ? [camera, bundle].compactMap { $0 }.first { $0.speedKmh != effectiveSpeedLimitState.value.speedKmh }
            : nil
        if inactiveSpeedLimitPreview != inactive || activeConditionalRestrictionText != active {
            inactiveSpeedLimitPreview = inactive
            activeConditionalRestrictionText = active
            let fields: [String: Any] = ["schemaVersion": 1, "way": limitWayID ?? "none",
                "source": effectiveSpeedLimitState.source.rawValue,
                "selectedKmh": effectiveSpeedLimitState.value.speedKmh as Any? ?? NSNull(),
                "activeText": active as Any? ?? NSNull(),
                "inactiveText": inactive?.localizedRestrictionText as Any? ?? NSNull(), "obscured": obscured]
            if let data = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys),
               let json = String(data: data, encoding: .utf8) {
                appendTSRLog("conditional_speed_presentation_v1=\(json)", timestamp: now)
            }
        }
        let selected = upcomingSpeedLimitTracker.selection(currentKmh: effectiveSpeedLimitState.value.speedKmh,
            unlimited: effectiveSpeedLimitState.value == .unlimited,
            currentIsStale: effectiveSpeedLimitState.source.isStale,
            obscured: obscured, now: now)
        if upcomingSpeedLimit != selected { upcomingSpeedLimit = selected }
        let snapshot = upcomingSpeedLimitTracker.snapshot
        let signature = "\(selected?.identity ?? "none")|\(upcomingSpeedLimitTracker.reason)"
        if signature != upcomingSpeedLimitDiagnostic {
            upcomingSpeedLimitDiagnostic = signature
            appendTSRLog("upcoming_speed_limit reason=\(upcomingSpeedLimitTracker.reason) sign=\(selected?.signID ?? "none") direction=\(selected?.direction ?? 0) station_m=\(selected?.stationM ?? -1) distance_m=\(selected?.distanceM ?? -1) horizon_m=\(snapshot?.lookaheadDistanceM ?? 300) current=\(effectiveSpeedLimitState.value.speedKmh ?? -1) source=\(effectiveSpeedLimitState.source.rawValue) bundle=\(activeBundleDBSHA256 ?? activeBundleVersion) scope=\(snapshot?.relationGroupIDs.map(String.init).joined(separator: ",") ?? "none") path=\(snapshot?.path.map { $0.wayID + ":" + String($0.direction) }.joined(separator: ">") ?? "none") topology=\(snapshot?.topologyAvailable == true) query_ms=\(snapshot?.queryTimeMs ?? 0)", timestamp: now)
        }
    }

    private func consumeUpcomingSpeedLimit(_ snapshot: UpcomingSpeedLimitSnapshot?, location: CLLocation,
                                          requiresCertifiedContinuation: Bool = false) {
        let now = Date()
        let bundleIdentity = activeBundleDBSHA256 ?? (activeDBPath + "|" + activeBundleVersion)
        if requiresCertifiedContinuation && !upcomingSpeedLimitTracker.certifiesContinuation(snapshot, bundle: bundleIdentity) {
            upcomingSpeedLimitExpiryTask?.cancel()
            upcomingSpeedLimitTracker.invalidate(reason: "unstable_match")
            upcomingSpeedLimit = nil
            return
        }
        upcomingSpeedLimitTracker.consume(snapshot, bundle: bundleIdentity,
            at: location.timestamp, now: now)
        upcomingSpeedLimitExpiryTask?.cancel()
        guard let at = upcomingSpeedLimitTracker.fixTimestamp else { upcomingSpeedLimit = nil; return }
        let generation = upcomingSpeedLimitGeneration
        let delay = max(0, 3 - now.timeIntervalSince(at))
        upcomingSpeedLimitExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.upcomingSpeedLimitGeneration == generation,
                  self.upcomingSpeedLimitTracker.fixTimestamp == at else { return }
            self.upcomingSpeedLimitTracker.invalidate(reason: "stale_fix")
            self.refreshUpcomingSpeedLimit()
        }
    }

    private func publishEffectiveSpeedLimitState(_ state: EffectiveSpeedLimitState, producerEvent: TrafficSignRecognitionEvent? = nil) {
        var probeOfferOrigin: CameraSignPresentationOrigin?
        let presentedState: EffectiveSpeedLimitState
        if state.source == .camera || state.isUserCorrection || state.hasCameraEvidenceMarker {
            presentedState = state
        } else if let speedKmh = trafficSignOverridePolicy.cameraSpeedKmh(
            currentContext: latestTrafficSignDetectionContext
        ) {
            presentedState = EffectiveSpeedLimitState(
                value: .numeric(speedKmh),
                source: .camera,
                presentationReason: "camera_confirmed_frames",
                hasCameraEvidenceMarker: true
            )
        } else {
            presentedState = state
        }
        let presentationState: EffectiveSpeedLimitState
        if appScreenshotState == .cameraLimitActive {
            presentationState = EffectiveSpeedLimitState(
                value: .numeric(30),
                source: .camera,
                presentationReason: "screenshot_camera_limit_active",
                hasCameraEvidenceMarker: true
            )
        } else {
            if presentedState.hasCameraEvidenceMarker && presentedState.value == .unknown {
                speedReference.pipelineAuthorityWithdrawn(evidenceID: trafficSignEffectiveLimitResolver.activePassage?.physicalTrackID ?? presentedState.presentationReason)
            }
            if cameraTSRDaylightAllowed, presentedState.source == .camera, let value = SpeedReferenceValue(presentedState.value) {
                let passage = trafficSignEffectiveLimitResolver.activePassage
                let immediate = trafficSignOverridePolicy.activeOverride
                if let offer = TrafficSignCameraReferenceOffer.select(
                    presentationReason: presentedState.presentationReason,
                    presentedSpeedKmh: value.kind == "numeric" ? value.kmh : nil,
                    immediateTrackID: immediate?.trackId,
                    immediateSpeedKmh: immediate?.speedKmh,
                    passageTrackID: nil,
                    resolverTrackID: passage?.physicalTrackID,
                    resolverEnclosing: trafficSignEffectiveLimitResolver.hasActiveEnclosingSpeedRule
                ), !blocksUnverifiedOCRParent(offer.trackID),
                   let receipt = speedReference.camera(id: offer.evidenceID, value: value, enclosing: offer.enclosing) {
                    if CameraSignPresentationProvenance.enabled, offer.provenance == "immediate",
                       let producerEvent, producerEvent.candidate?.trackId == offer.trackID,
                       producerEvent.frameTimestampUtc == immediate?.detectedAt,
                       currentSignProbeOrigin?.frameID == producerEvent.frameId,
                       currentSignProbeOrigin?.captureSessionID == producerEvent.driveSessionId {
                        probeOfferOrigin = currentSignProbeOrigin
                    }
                    var fields = receipt.diagnosticFields
                    fields["provenance"] = offer.provenance
                    fields["presentationReason"] = presentedState.presentationReason
                    // Keep only one small snapshot; unchanged reconciles need no duplicate log.
                    if lastCameraReferenceOfferDiagnostic?.isEqual(to: fields) != true {
                        lastCameraReferenceOfferDiagnostic = fields as NSDictionary
                        let producerPassage = offer.provenance != "immediate" && passage?.physicalTrackID == offer.trackID ? passage : nil
                        let currentEvent = producerEvent ?? trafficSignRecognitionLastEvent
                        let joinedEvent = offer.provenance == "immediate" && currentEvent?.candidate?.trackId == offer.trackID &&
                            currentEvent?.frameTimestampUtc == immediate?.detectedAt ? currentEvent : nil
                        fields["producerCaptureTimestampUTC"] = (offer.provenance == "immediate" ? immediate.map { Self.trafficSignTimestamp($0.detectedAt) } : nil) as Any? ?? NSNull()
                        fields["producerFrameId"] = joinedEvent?.frameId as Any? ?? NSNull()
                        fields["producerSemanticKind"] = joinedEvent?.candidate?.semanticKind as Any? ?? NSNull()
                        fields["producerPassageEventId"] = producerPassage?.finalizedEventID as Any? ?? NSNull()
                        fields["producerPassageAction"] = producerPassage?.action.stableKey as Any? ?? NSNull()
                        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
                           let json = String(data: data, encoding: .utf8) {
                            appendTSRLog("speed_reference_camera_offer_v1=\(json)", timestamp: Date())
                        }
                    }
                }
            }
            speedReference.tick()
            presentationState = speedReference.output?.effectiveState ?? .none
        }
        effectiveSpeedLimitState = presentationState
        if CameraSignPresentationProvenance.enabled {
            let identity = presentationState.source == .camera ? "effective:\(presentationState.value)" : nil
            let origin = presentationState.value == presentedState.value ? probeOfferOrigin : nil
            if primarySignProbe.select(identity: identity, candidate: origin) {
                logSignProbeSource(surface: "primary_sign", identity: identity, origin: primarySignProbe.origin)
            }
        }
        switch presentationState.value {
        case .numeric(let speed):
            speedLimitKmh = speed
            speedLimitDisplayText = nil
            isUnlimitedSpeedLimitActive = false
            lastKnownSpeedLimitKmh = speed
        case .walk:
            speedLimitKmh = nil
            speedLimitDisplayText = "Schritt"
            isUnlimitedSpeedLimitActive = false
        case .unlimited:
            speedLimitKmh = nil
            speedLimitDisplayText = nil
            isUnlimitedSpeedLimitActive = true
        case .unknown:
            speedLimitKmh = nil
            speedLimitDisplayText = nil
            isUnlimitedSpeedLimitActive = false
        }
        refreshUpcomingSpeedLimit()
        updateVisionDismissalVoiceWindow()
    }

    private func conditionalBundleApplicability(_ rule:ConditionalSpeedRules.Reevaluation,selected:SpeedReferenceValue?,
                                                at:Date, evaluation: ConditionalSpeedRules.Result) -> [String:Any] {
        let ast = rule.rulesJSON.data(using:.utf8).flatMap { try? JSONSerialization.jsonObject(with:$0) } ?? [:]
        return ["status":selected == nil ? "unresolved":"applicable",
            "context_revision":speedReference.machine?.applicabilityRevision ?? 0,
            "conditions":["producer":"osm_bundle_conditional","rule_set":ast,
                "wetness_handling":"normal_reference_with_conditional_preview",
                "evaluation_reason":evaluation.reason,"conditional_unresolved":evaluation.unresolved,
                "evaluated_at":at.timeIntervalSince1970,"selected_limit":selected?.json ?? [:],
                "independent_base_kmh":rule.baseKmh as Any? ?? NSNull(),"independent_base_unlimited":rule.baseUnlimited]]
    }
    private func reevaluateConditionalClock(at now: Date = Date()) {
        let minute = Int(floor(now.timeIntervalSince1970 / 60))
        guard conditionalClockMinute != minute else { return }
        conditionalClockMinute = minute
        guard isDriving, let context = conditionalClockContext,
              context.path == activeDBPath, context.way == limitWayID,
              context.generation == trafficSignContextGeneration else {
            conditionalClockContext = nil
            conditionalBundleEvaluation = nil
            return
        }
        let result = context.rule.evaluate(at: now)
        conditionalBundleEvaluation = result
        currentBundledSpeedLimitKmh = result.kmh
        currentBundledUnlimitedSpeedLimitActive = result.unlimited
        // Re-publish only the bundle producer. Camera/driver observation origins,
        // route matching and GPS freshness are never advanced by a clock tick.
        let value = EffectiveSpeedLimitState.base(localValue: nil, bundledSpeedKmh: result.kmh, bundledUnlimited: result.unlimited).value
        speedReference.bundle(id:"\(activeBundleVersion):\(context.way)",value:SpeedReferenceValue(value),
            applicability:conditionalBundleApplicability(context.rule,selected:SpeedReferenceValue(value),at:now,evaluation:result))
        appendTSRLog("conditional_speed_clock way=\(context.way) unresolved=\(result.unresolved) reason=\(result.reason)", timestamp: now)
    }

    private func publishLegacyTrafficSignOverride(from state: EffectiveSpeedLimitState) {
        let presentedState: EffectiveSpeedLimitState
        if state.source == .camera {
            presentedState = state
        } else if let speedKmh = trafficSignOverridePolicy.cameraSpeedKmh(
            currentContext: latestTrafficSignDetectionContext
        ) {
            presentedState = EffectiveSpeedLimitState(
                value: .numeric(speedKmh),
                source: .camera,
                presentationReason: "camera_confirmed_frames",
                hasCameraEvidenceMarker: true
            )
        } else {
            presentedState = state
        }
        guard presentedState.source == .camera,
              case .numeric(let speed) = presentedState.value else {
            trafficSignRecognitionActiveOverride = nil
            return
        }
        if let passage = trafficSignEffectiveLimitResolver.activePassage {
            trafficSignRecognitionActiveOverride = TrafficSignTransientSpeedOverride(
                speedKmh: speed,
                detectedAt: passage.passageBoundaryTimestampUTC,
                packId: passage.packID,
                trackId: passage.physicalTrackID,
                context: passage.activationContext
            )
            return
        }
        guard let immediate = trafficSignOverridePolicy.activeOverride else {
            trafficSignRecognitionActiveOverride = nil
            return
        }
        trafficSignRecognitionActiveOverride = TrafficSignTransientSpeedOverride(
            speedKmh: speed,
            detectedAt: immediate.detectedAt,
            packId: immediate.packId,
            trackId: immediate.trackId,
            context: immediate.context
        )
    }

    private func prepareTrafficSignRecognitionRuntime(for requestedCountryCode: String? = nil) {
        guard trafficSignRuntime == nil, trafficSignRuntimeLoadTask == nil else { return }

        let countryCode = TrafficSignModelPackSelection.availableCountryCode(
            requestedCountryCode ?? countryPackSelection.activeCountry ?? activeMapCountryCode ?? Self.defaultTrafficSignCountryCode
        ) ?? Self.defaultTrafficSignCountryCode
        trafficSignRuntimeRequestedCountryCode = countryCode
        trafficSignPresentationCatalog = TrafficSignPresentationCatalog.bundled(countryCode: countryCode)

        let directoryURL: URL
        do {
            directoryURL = try Self.trafficSignModelPackDirectoryURL(countryCode: countryCode)
        } catch let reason as TrafficSignRuntimeUnavailability {
            handleTrafficSignRuntimeUnavailability(reason)
            return
        } catch {
            handleTrafficSignRuntimeUnavailability(TrafficSignRuntimeUnavailability(
                code: .modelPackDirectoryMissing,
                detail: "The local TSR model-pack directory is unavailable."
            ))
            return
        }

        let frameState = trafficSignFrameState
        let snapshotProvider: TrafficSignRuntime.SnapshotProvider = {
            frameState.snapshot()
        }
        let runtimeVersion = UIDevice.current.systemVersion
        let appVersion = (Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String) ?? "0.0.0"
        let eventHandler: TrafficSignRuntime.EventHandler = { [weak self] emission in
            Task { @MainActor [weak self] in
                self?.acceptTrafficSignRuntimeEmission(emission)
            }
        }
        let unavailableHandler: TrafficSignRuntime.UnavailabilityHandler = { [weak self] emission in
            Task { @MainActor [weak self] in
                self?.acceptTrafficSignRuntimeUnavailability(emission)
            }
        }
        let admissionMismatchHandler: TrafficSignRuntime.AdmissionMismatchHandler = { [weak self] detail in
            Task { @MainActor [weak self] in
                self?.noteTrafficSignDebugIssue(
                    issue: "generation_session_context_mismatch",
                    reason: "runtime_admission_rejected",
                    detail: detail
                )
            }
        }
        let processingGate = trafficSignProcessingGate
        let roadPathSession = self.roadPathSession

        let loadingLog = "lifecycle=loading country=\(countryCode) model_pack=\(directoryURL.lastPathComponent)"
        Self.tsrLogger.notice("timestamp=\(Self.trafficSignTimestamp(Date()), privacy: .public) \(loadingLog, privacy: .public)")
        appendTSRLog(loadingLog)
        trafficSignRecognitionUnavailableDetail = "Preparing traffic-sign recognition."
        let calibrationStore = visualCalibrationStore
        trafficSignRuntimeLoadTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) {
                TrafficSignRuntimeBootstrap.make(
                    modelPackDirectoryURL: directoryURL,
                    runtimeVersion: runtimeVersion,
                    appVersion: appVersion,
                    countryCode: countryCode,
                    snapshotProvider: snapshotProvider,
                    callbackQueue: .main,
                    eventHandler: eventHandler,
                    unavailabilityHandler: unavailableHandler,
                    admissionMismatchHandler: admissionMismatchHandler,
                    processingGate: processingGate,
                    roadPathSession: roadPathSession,
                    visualCalibrationProvider: { calibrationStore.snapshot() }
                )
            }.value

            guard let self else {
                if case .ready(let runtime) = result { runtime.stop() }
                return
            }
            // A cancelled A -> B -> A load must not clear the replacement
            // task just because its country matches the latest request again.
            guard !Task.isCancelled,
                  self.trafficSignRuntimeRequestedCountryCode == countryCode else {
                if case .ready(let runtime) = result { runtime.stop() }
                return
            }
            self.trafficSignRuntimeLoadTask = nil

            switch result {
            case .ready(let runtime):
                let roadRuntime = self.intelRoadPreview
                runtime.roadsideGeometryProvider = { request in roadRuntime.geometryForSigns(request) }
                self.trafficSignRuntime = runtime
                self.trafficSignRuntimeCountryCode = countryCode
                self.trafficSignDebugRuntimeUnhealthy = false
                self.trafficSignRecognitionModelPackID = runtime.verifiedPack.manifest.packId
                Self.tsrLogger.notice(
                    "timestamp=\(Self.trafficSignTimestamp(Date()), privacy: .public) lifecycle=ready pack=\(runtime.verifiedPack.manifest.packId, privacy: .public)"
                )
                self.appendTSRLog("lifecycle=ready pack=\(runtime.verifiedPack.manifest.packId)")
                self.trafficSignRecognitionUnavailableDetail = ""
                if let driveCaptureCoordinator = self.driveCaptureCoordinator {
                    driveCaptureCoordinator.setVideoFrameConsumer(runtime)
                    if self.trafficSignRecognitionEnabled, self.cameraTSRDaylightAllowed,
                       driveCaptureCoordinator.sessionPurpose != .calibration,
                       driveCaptureCoordinator.state == .recording {
                        _ = driveCaptureCoordinator
                            .setTrafficSignRecognitionEnabledDuringRecording(true)
                    }
                }
                if self.trafficSignRecognitionEnabled,
                   self.driveRecorderState != .recording {
                    self.trafficSignRecognitionState = .noRecognition
                }
                self.syncDriveRecorderState()
                self.reconcileAutomaticCapture(allowTerminalRetry: true)
            case .unavailable(let reason):
                self.handleTrafficSignRuntimeUnavailability(reason)
            }
        }
    }

    /// Replaces the complete TSR runtime only when the selected map bundle's
    /// country changes. Stopping the old consumer before loading the new pack
    /// prevents frames from crossing model generations.
    private func switchTrafficSignModelIfNeeded(for rawCountryCode: String?, reason: String) {
        guard let countryCode = TrafficSignModelPackSelection.availableCountryCode(rawCountryCode) else {
            return
        }
        let activeCountryCode = trafficSignRuntimeCountryCode
            ?? trafficSignRuntime?.verifiedPack.manifest.countries.first
        if activeCountryCode == countryCode,
           trafficSignRuntimeLoadTask == nil,
           trafficSignRuntime != nil {
            return
        }
        if trafficSignRuntimeRequestedCountryCode == countryCode,
           trafficSignRuntimeLoadTask != nil {
            return
        }

        trafficSignRuntimeLoadTask?.cancel()
        trafficSignRuntimeLoadTask = nil
        driveCaptureCoordinator?.setVideoFrameConsumer(nil)
        trafficSignRuntime?.stop()
        trafficSignRuntime = nil
        trafficSignRuntimeCountryCode = nil
        trafficSignRuntimeRequestedCountryCode = countryCode
        secondaryTrafficSignSpeechGate.reset()
        trafficSignRecognitionModelPackID = nil
        trafficSignPresentationCatalog = TrafficSignPresentationCatalog.bundled(countryCode: countryCode)
        invalidateTrafficSignOverrideForBaseSourceMutation()
        let detail = "lifecycle=switch country=\(countryCode) reason=\(reason)"
        Self.tsrLogger.notice(
            "timestamp=\(Self.trafficSignTimestamp(Date()), privacy: .public) \(detail, privacy: .public)"
        )
        appendTSRLog(detail)
        prepareTrafficSignRecognitionRuntime(for: countryCode)
    }

    private func handleTrafficSignRuntimeUnavailability(
        _ reason: TrafficSignRuntimeUnavailability
    ) {
        let context = latestTrafficSignDetectionContext
        let timestamp = Self.trafficSignTimestamp(Date())
        let wayID = context?.wayId ?? "none"
        let latitude = context.map { String(format: "%.6f", $0.latitude) } ?? "none"
        let longitude = context.map { String(format: "%.6f", $0.longitude) } ?? "none"
        let direction = context?.travelDirection.rawValue ?? "none"
        let captureSessionID = driveCaptureCoordinator?.activeCaptureSessionID ?? "none"
        let line = "lifecycle=unavailable code=\(reason.code.rawValue) way=\(wayID) lat=\(latitude) lon=\(longitude) direction=\(direction) capture_session=\(captureSessionID) detail=\(reason.detail)"
        Self.tsrLogger.fault("timestamp=\(timestamp, privacy: .public) \(line, privacy: .public)")
        appendTSRLog(line, timestamp: Date())
        trafficSignRuntime?.stop()
        trafficSignRuntime = nil
        trafficSignRecognitionModelPackID = nil
        trafficSignRecognitionUnavailableDetail = reason.detail
        driveCaptureCoordinator?.setVideoFrameConsumer(nil)
        if trafficSignRecognitionEnabled {
            trafficSignRecognitionState = .unavailable
        }
        noteTrafficSignDebugIssue(
            issue: "runtime_unhealthy",
            reason: "runtime_unavailable",
            detail: "code=\(reason.code.rawValue)"
        )
        syncDriveRecorderState()
    }

    private func acceptTrafficSignRuntimeUnavailability(
        _ emission: TrafficSignRuntimeUnavailabilityEmission
    ) {
        let isCurrent = Self.trafficSignRuntimeUnavailabilityIsCurrent(
            emission,
            activeRuntimeIdentity: trafficSignRuntime?.runtimeIdentity,
            activeToken: trafficSignGenerationToken,
            activeCaptureSessionID: driveCaptureCoordinator?.activeCaptureSessionID
        )
        guard isCurrent else {
            noteTrafficSignDebugIssue(
                issue: "generation_session_context_mismatch",
                reason: "runtime_unavailable_rejected",
                detail: "emission_session=\(emission.sessionGeneration):\(emission.contextGeneration) active=\(trafficSignRecorderGeneration):\(trafficSignContextGeneration) emission_capture=\(emission.captureSessionId ?? "none") active_capture=\(driveCaptureCoordinator?.activeCaptureSessionID ?? "none")"
            )
            return
        }
        handleTrafficSignRuntimeUnavailability(emission.reason)
    }

    nonisolated static func trafficSignRuntimeUnavailabilityIsCurrent(
        _ emission: TrafficSignRuntimeUnavailabilityEmission,
        activeRuntimeIdentity: String?,
        activeToken: TrafficSignGenerationToken,
        activeCaptureSessionID: String?
    ) -> Bool {
        guard emission.runtimeIdentity == activeRuntimeIdentity,
              emission.sessionGeneration == activeToken.session,
              emission.contextGeneration == activeToken.context else {
            return false
        }
        if let emissionCaptureSessionID = emission.captureSessionId {
            return emissionCaptureSessionID == activeCaptureSessionID
        }
        return activeCaptureSessionID == nil
    }

    nonisolated static func trafficSignPersistenceContinuationIsCurrent(
        expectedToken: TrafficSignGenerationToken,
        activeToken: TrafficSignGenerationToken,
        mutationEnabled: Bool
    ) -> Bool {
        mutationEnabled && expectedToken == activeToken
    }

    private func noteTrafficSignDebugIssue(
        issue: String,
        reason: String,
        detail: String
    ) {
        let signature = "\(issue)|\(reason)|\(detail)"
        let now = Date()
        if signature != lastTrafficSignDebugLogSignature
            || now.timeIntervalSince(lastTrafficSignDebugLogAt) >= 5 {
            lastTrafficSignDebugLogSignature = signature
            lastTrafficSignDebugLogAt = now
            let line = "event=debug_issue issue=\(issue) reason=\(reason) detail=\(detail) session_generation=\(trafficSignRecorderGeneration) context_generation=\(trafficSignContextGeneration) capture_session=\(driveCaptureCoordinator?.activeCaptureSessionID ?? "none")"
            Self.tsrLogger.warning(
                "timestamp=\(Self.trafficSignTimestamp(now), privacy: .public) \(line, privacy: .public)"
            )
            appendTSRLog(line, timestamp: now)
        }
        switch issue {
        case "runtime_unhealthy":
            trafficSignDebugRuntimeUnhealthy = true
        case "road_context_invalid":
            trafficSignDebugRoadContextInvalid = true
        case "generation_session_context_mismatch":
            trafficSignDebugGenerationSessionContextMismatch = true
        default:
            break
        }
    }

    nonisolated static func trafficSignDebugRoadContextShouldWarn(
        processingEnabled: Bool,
        frameContextIsCurrent: Bool,
        contextIsValid: Bool,
        matchedWayStable: Bool
    ) -> Bool {
        processingEnabled && frameContextIsCurrent && (!contextIsValid || !matchedWayStable)
    }

    private func refreshTrafficSignDebugRoadContextStatus() {
        let context = latestTrafficSignDetectionContext
        guard Self.trafficSignDebugRoadContextShouldWarn(
            processingEnabled: trafficSignProcessingIsEnabled,
            frameContextIsCurrent: trafficSignFrameContextIsCurrent,
            contextIsValid: context?.isValid == true,
            matchedWayStable: context?.matchedWayStable == true
        ) else {
            // A lookup temporarily makes the previous frame context
            // non-current. That is expected and must not flash the debug
            // indicator yellow while speed-limit state remains valid.
            trafficSignDebugRoadContextInvalid = false
            return
        }
        guard let context else {
            noteTrafficSignDebugIssue(
                issue: "road_context_invalid",
                reason: "missing",
                detail: "way=none"
            )
            return
        }
        noteTrafficSignDebugIssue(
            issue: "road_context_invalid",
            reason: context.wayId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "way_unmatched" : "way_unstable",
            detail: "way=\(context.wayId)"
        )
    }

    private func refreshTrafficSignFrameSnapshot() {
        refreshTrafficSignDebugRoadContextStatus()
        guard trafficSignProcessingIsEnabled,
              let latitude = currentLatitude,
              let longitude = currentLongitude,
              latitude.isFinite,
              longitude.isFinite else {
            trafficSignFrameState.update(nil)
            return
        }
        let context = trafficSignFrameContextIsCurrent
            ? latestTrafficSignDetectionContext.flatMap { $0.isValid ? $0 : nil }
            : nil
        let candidateRecentlySeen: Bool
        if let event = trafficSignRecognitionLastEvent {
            switch event.state {
            case .provisional, .confirmed, .unknown:
                candidateRecentlySeen = abs(event.frameTimestampUtc.timeIntervalSinceNow) <= 1.5
            case .noRecognition, .unavailable:
                candidateRecentlySeen = false
            }
        } else {
            candidateRecentlySeen = false
        }
        trafficSignFrameState.update(TrafficSignFrameSnapshot(
            context: context,
            applicabilityMapFix: context == nil ? nil : latestTrafficSignMapFix,
            coordinate: TrafficSignCoordinate(latitude: latitude, longitude: longitude),
            conditions: TrafficSignAnalysisConditions(
                speedKmh: currentSpeedKmh,
                candidateRecentlySeen: candidateRecentlySeen,
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                thermalState: Self.trafficSignThermalState(ProcessInfo.processInfo.thermalState),
                appIsActive: trafficSignApplicationIsActive
            ),
            sessionGeneration: trafficSignRecorderGeneration,
            contextGeneration: trafficSignContextGeneration,
            captureSessionId: driveCaptureCoordinator?.activeCaptureSessionID,
            // Selecting both local Dashcam recording and on-device TSR is the
            // explicit existing action that enables bounded local QA frames.
            // These files never enter the Panoramax queue.
            diagnosticCaptureEnabled: debugLoggingEnabled && driveRecorderState == .recording
                && driveRecorderDashcamActive
                && driveRecorderTrafficSignRecognitionActive,
            collectionPhoneRoadMatch: trafficSignFrameContextIsCurrent ? latestCollectionPhoneRoadMatch : nil,
            drivingCountryCode: penaltyCountrySelection.countryCode ?? countryPackSelection.activeCountry ?? activeMapCountryCode
        ))
    }

    private func beginTrafficSignContextLookup(fixID: Int) {
        latestTrafficSignLookupFixID = fixID
        // Pause new frame admission while the fix is being matched, but keep
        // the previous identity long enough to distinguish a coordinate-only
        // update from a real way/direction/source change. This prevents slow
        // inference from being starved by routine same-road GPS fixes.
        trafficSignFrameContextIsCurrent = false
        refreshTrafficSignFrameSnapshot()
    }

    /// Any newly committed base-source information invalidates frames captured
    /// under the previous OSM/local snapshot immediately. The next completed
    /// map match publishes a fresh coherent context.
    private func invalidateTrafficSignInferenceContext() {
        invalidateUpcomingSpeedLimit(reason: "context_invalidated")
        resetTrafficSignPictogram(resetSpeechGate: false, preserveDisplay: true)
        trafficSignContextGeneration &+= 1
        trafficSignDebugGenerationSessionContextMismatch = false
        trafficSignFrameContextIsCurrent = false
        latestTrafficSignDetectionContext = nil
        latestCollectionPhoneRoadMatch = nil
        trafficSignFrameState.update(nil)
        updateTrafficSignWriteGate()
    }

    /// Clears only the transient camera layer when a durable map/local input
    /// changes outside the normal GPS lookup. This prevents a stationary drive
    /// from retaining a detection after a bundle activation or a correction
    /// edit while leaving both durable sources untouched.
    private func invalidateTrafficSignOverrideForBaseSourceMutation() {
        cancelVisionDismissalVoice()
        trafficSignBundleContextTracker.reset()
        let hadPublishedTrafficSignState = currentTrafficSignSourceSignature != nil
            || latestTrafficSignDetectionContext != nil
            || trafficSignOverridePolicy.activeOverride != nil
            || trafficSignRecognitionLastEvent != nil
        // Always advance the epoch: a first lookup may already be running even
        // though no context has been published yet.
        currentTrafficSignSourceSignature = nil
        invalidateTrafficSignInferenceContext()
        trafficSignOverridePolicy.clear()
        trafficSignTraversalTracker.reset()
        trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState())
        trafficSignPassageUpdate = .idle
        guard hadPublishedTrafficSignState else { return }
        trafficSignRecognitionActiveOverride = nil
        trafficSignRecognitionLastEvent = nil
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
        if !trafficSignRecognitionEnabled {
            trafficSignRecognitionState = .disabled
        } else if trafficSignRuntime == nil {
            trafficSignRecognitionState = .unavailable
        } else {
            trafficSignRecognitionState = .noRecognition
        }
    }

    private func invalidateTrafficSignStateForBundledCityContextTransition(
        _ transition: TrafficSignBundleContextTransition,
        timestamp: Date
    ) {
        guard transition != .none else { return }
        speedReference.boundary(transition == .enteredCity ? "city_entry" : "city_exit")
        clearActiveLocalSpeedCorrection()
        resetTrafficSignPictogram(resetSpeechGate: false, preserveDisplay: true)
        let base = currentBaseEffectiveSpeedLimitState()
        trafficSignContextGeneration &+= 1
        trafficSignFrameContextIsCurrent = false
        latestTrafficSignDetectionContext = nil
        latestCollectionPhoneRoadMatch = nil
        trafficSignFrameState.update(nil)
        trafficSignOverridePolicy.clear()
        trafficSignTraversalTracker.reset()
        _ = trafficSignEffectiveLimitResolver.clear(base: base)
        trafficSignPassageUpdate = .idle
        trafficSignRecognitionActiveOverride = nil
        trafficSignRecognitionLastEvent = nil
        trafficSignFeedbackGate.reset()
        updateTrafficSignWriteGate()
        if !trafficSignRecognitionEnabled {
            trafficSignRecognitionState = .disabled
        } else if trafficSignRuntime == nil {
            trafficSignRecognitionState = .unavailable
        } else {
            trafficSignRecognitionState = .noRecognition
        }
        publishEffectiveSpeedLimitState(base)
        appendTSRLog(
            "assertion_invalidated reason=bundle_city_\(transition == .enteredCity ? "entry" : "exit") base_source=\(base.source.rawValue) base_kmh=\(base.value.speedKmh.map(String.init) ?? "non_numeric")",
            timestamp: timestamp
        )
    }

    private func consumeInventorySigns(_ result: SpeedLimitResult, location: CLLocation, speedKmh: Double,
                                       lookupCompletedAt: Date = Date()) {
        let bundle = activeBundleDBSHA256 ?? activeBundleVersion
        if inventoryBundleIdentity != bundle {
            inventorySignEncounters.finish(now: Date())
            inventoryBoundaryPassageTracker.reset()
            lastInventoryCancellationID = nil
            inventoryEstablishedCityContext = nil
            inventoryTownBoundaryWayID = nil
            inventoryEndResetScope = nil
            inventoryTownOrigin = nil
            inventoryEndOrigin = nil
            inventorySecondaryDisplay.reset()
            secondaryDisplayChangeReason="bundle_changed"
            inventorySecondarySign = nil
            lastInventoryDisplayDiagnostic = nil
            inventoryBundleIdentity = bundle
            lastInventoryEndEncounterID = nil
        }
        let lookup = result.inventorySigns
        let fresh = location.timestamp <= Date().addingTimeInterval(1)
            && Date().timeIntervalSince(location.timestamp) <= 3
        if fresh, inventoryEstablishedCityContext == nil, let inside=lookup?.activeRule?.insideCity {
            inventoryEstablishedCityContext=inside
            inventoryTownBoundaryWayID=lookup?.wayID
            if let rule=lookup?.activeRule, rule.isBoundary {
                inventoryTownOrigin=rule.provenance(wayID:lookup?.wayID)
            }
        }
        let positionUsable=fresh && location.horizontalAccuracy.isFinite && (0...25).contains(location.horizontalAccuracy)
        let crossedBoundaries = inventoryBoundaryPassageTracker.consume(fresh ? lookup : nil, bundle:bundle, at:location.timestamp,
            latitude:positionUsable ? location.coordinate.latitude : nil,longitude:positionUsable ? location.coordinate.longitude : nil)
        let cancellation = fresh ? lookup?.activeRule.flatMap { $0.isCancellation ? $0 : nil } : nil
        if let cancellation, let way=lookup?.wayID {
            inventoryEndResetScope=(way,cancellation.direction)
            inventoryEndOrigin=cancellation.provenance(wayID:way)
        }
        let cancellationID = cancellation.map { "\(bundle):\($0.signID):\($0.direction)" }
        let newCancellation = cancellationID != nil && cancellationID != lastInventoryCancellationID ? cancellation : nil
        lastInventoryCancellationID = cancellationID
        if let boundary = crossedBoundaries.last ?? newCancellation,
           !boundary.isBoundary || cameraTownLocality.supersedeByPhysicalBoundary(at: location.timestamp) {
            // Advance the full boundary epoch before any local correction can be re-offered.
            let immediateOffer: InventorySignRoadOffer
            if lookup?.activeRule != nil {
                immediateOffer = .init(speedKmh:result.speedLimitKmh,unlimited:result.isUnlimitedSpeedLimit == true)
            } else {
                immediateOffer = InventorySignRoadOffer.resolve(boundary,country:activeMapCountryCode ?? "DE",
                    highway:result.highway,settlementInsideCity:inventoryEstablishedCityContext ?? result.insideCity)
            }
            currentBundledSpeedLimitKmh = immediateOffer.speedKmh
            currentBundledUnlimitedSpeedLimitActive = immediateOffer.unlimited
            currentBaseUnlimitedSpeedLimitActive = immediateOffer.unlimited
            lastKnownLimitPresentation.reset()
            if boundary.isBoundary {
                inventoryEstablishedCityContext=boundary.insideCity
                inventoryTownBoundaryWayID=lookup?.wayID
                inventoryEndResetScope=nil
                inventoryTownOrigin=boundary.provenance(wayID:lookup?.wayID)
                inventoryEndOrigin=nil
                lastLookupInsideCity = boundary.insideCity
                lastLookupCitySource = "settlement:inventory:high"
                invalidateTrafficSignStateForBundledCityContextTransition(
                    boundary.insideCity == true ? .enteredCity : .exitedCity, timestamp: location.timestamp)
            } else if boundary.isCancellation {
                if let way=lookup?.wayID { inventoryEndResetScope=(way,boundary.direction) }
                inventoryEndOrigin=boundary.provenance(wayID:lookup?.wayID)
                let freshBase=EffectiveSpeedLimitState.base(localValue:nil,
                    bundledSpeedKmh:currentBundledSpeedLimitKmh,bundledUnlimited:currentBaseUnlimitedSpeedLimitActive)
                let end=trafficSignEffectiveLimitResolver.applyInventoryEnd(
                    action:boundary.code == "DE:282" ? .allRestrictionsEnd : .maximumSpeedEnd(boundary.expectedEndSpeedKmh),
                    base:freshBase)
                if end.applied {
                    // Match the existing unconditional camera-end path's local
                    // correction handling, while retaining the typed enclosure.
                    clearActiveLocalSpeedCorrection()
                    speedReference.boundary("applicable_end")
                    trafficSignOverridePolicy.clear()
                    invalidateTrafficSignInferenceContext()
                    publishEffectiveSpeedLimitState(end.effectiveState)
                    let sign = lookup?.signs.first { $0.signID == boundary.signID }
                        .flatMap { trafficSignPresentationCatalog?.sign(forInventory: $0) }
                        ?? trafficSignPresentationCatalog?.endSign(for: boundary.code)
                    if let sign { showTrafficSignEndOverlay(sign) }
                    trafficSignDisplayState.invalidate(at: location.timestamp)
                    trafficSignPictogram = trafficSignDisplayState.sign
                    inventorySecondaryDisplay.replacedByCamera(at: location.timestamp)
                }
            }
            appendTSRLog("inventory_boundary sign_id=\(boundary.signID) direction=\(boundary.direction)", timestamp:location.timestamp)
        }
        inventorySignEncounters.update(lookup, bundle:bundle, at:location.timestamp, now:Date(),
            cameraEnabled:trafficSignRecognitionEnabled,
            cameraAvailable:driveRecorderTrafficSignRecognitionActive && trafficSignRuntime != nil,
            classes:trafficSignPresentationCatalog?.classLabels ?? [],
            latitude:location.coordinate.latitude,longitude:location.coordinate.longitude,accuracy:location.horizontalAccuracy,
            bundleSHA256:activeBundleDBSHA256,bundleVersion:activeBundleVersion,
            heading:location.course.isFinite && (0..<360).contains(location.course) ? location.course : nil,
            headingAccuracy:location.courseAccuracy.isFinite && location.courseAccuracy >= 0 ? location.courseAccuracy : nil)
        if inventorySecondaryDisplay.invalidateMapillary(heading: location.course, now: Date(), at: location.timestamp) {
            secondaryDisplayChangeReason = "mapillary_heading_or_last_seen"
            inventorySecondarySign = inventorySecondaryDisplay.sign
            scheduleInventorySecondaryExpiry()
        }
        // A usable geofence fix admits a new card. Loss of GPS or leaving the
        // geofence ends live evidence, while the last admitted card remains.
        if positionUsable, let lookup {
            let endEncounter = inventorySignEncounters.visible.first { sign in
                sign.isSpeedEnd && sign.signID != lookup.activeRule?.signID
                    && !lookup.boundaries.contains { $0.signID == sign.signID }
            }
            if let endEncounter, endEncounter.signID != lastInventoryEndEncounterID,
               let pictogram = trafficSignPresentationCatalog?.sign(forInventory: endEncounter) {
                showTrafficSignEndOverlay(pictogram)
            }
            lastInventoryEndEncounterID = endEncounter?.signID
            let previousTriggerAt = inventorySecondaryDisplay.triggeredAt
            if let held=inventorySecondarySign,
               let live=lookup.signs.first(where: { $0.signID == held.signID }),
               live.secondaryFaceStatus(heading:location.course,
                    headingAccuracy:location.courseAccuracy) == "known_opposite_face",
               inventorySecondaryDisplay.invalidateOppositeFace(signID:live.signID,at:location.timestamp) {
                secondaryDisplayChangeReason="known_opposite_face"
            }
            if inventorySecondaryDisplay.consume(inventorySignEncounters.visible, at:location.timestamp) {
                secondaryDisplayChangeReason="inventory_trigger"
                trafficSignDisplayState.invalidate(at: location.timestamp)
                trafficSignPictogram = trafficSignDisplayState.sign
            }
            inventorySecondarySign = inventorySecondaryDisplay.sign
            if inventorySecondaryDisplay.triggeredAt != previousTriggerAt {
                scheduleInventorySecondaryExpiry()
            }
        }
        logInventoryDisplaySelection(lookup:lookup, location:location,
            queryMs:result.queryTimeMs, lookupCompletedAt:lookupCompletedAt)
        if panoramaxInventorySignsOnly, fresh {
            let ids = inventorySignEncounters.pendingCaptureIDs
            if !ids.isEmpty, driveCaptureCoordinator?.ingestInventorySigns(ids, location:location,
                speedMetersPerSecond:speedKmh/3.6) == true { inventorySignEncounters.captureRequested(ids) }
        }
    }

    private func scheduleInventorySecondaryExpiry() {
        inventorySecondaryExpiryTask?.cancel()
        inventorySecondaryExpiryTask = nil
        guard let sign = inventorySecondaryDisplay.sign, let triggeredAt = inventorySecondaryDisplay.triggeredAt else { return }
        var delay: TimeInterval?
        if SecondarySignDisplayPolicy.inventoryPresentation(sign) == .brief { delay = 3 }
        if sign.sourceID == "mapillary-eval", let expires = sign.mapillaryDisplayExpiresAt {
            let remaining = max(0, expires.addingTimeInterval(0.001).timeIntervalSinceNow)
            delay = min(delay ?? remaining, remaining)
        }
        guard let delay else { return }
        let signID = sign.signID
        inventorySecondaryExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self,
                  self.inventorySecondaryDisplay.expire(signID: signID, triggeredAt: triggeredAt) else { return }
            self.secondaryDisplayChangeReason = "secondary_timeout"
            self.inventorySecondarySign = nil
        }
    }

    private func updateCameraSecondaryExpiry(for sign: TrafficSignPresentationCatalog.Sign) -> Bool {
        let clock = ContinuousClock()
        let now = clock.now
        let presentation = SecondarySignDisplayPolicy.presentation(sign.classID, signCode: sign.signCode,
            country: trafficSignPresentationCatalog?.country ?? "DE")
        let deadline = presentation == .brief ? cameraSecondaryDisplayWindow.observe(sign.classID, at: now) : nil
        if let deadline, deadline <= now { return false }
        guard deadline != cameraSecondaryDeadline else { return true }
        cameraSecondaryDeadline = deadline
        cameraSecondaryExpiryTask?.cancel()
        cameraSecondaryExpiryTask = nil
        if cameraSecondaryExpired { cameraSecondaryExpired = false }
        guard let deadline else { return true }
        cameraSecondaryExpiryTask = Task { @MainActor [weak self] in
            try? await clock.sleep(until: deadline)
            guard !Task.isCancelled, let self else { return }
            self.secondaryDisplayChangeReason = "secondary_timeout"
            self.cameraSecondaryExpired = true
        }
        return true
    }

    private func logInventoryDisplaySelection(lookup: InventorySignLookup?, location: CLLocation,
                                             queryMs: Double, lookupCompletedAt: Date) {
        guard debugLoggingEnabled else { return }
        let selected=inventorySecondarySign
        let renderMode = !trafficSignPictogramEnabled ? "disabled"
            : selected == nil ? "none" : trafficSignPictogramForDisplay == nil ? "text" : "pictogram"
        let faceRejected=lookup?.signs.filter { $0.secondaryFaceStatus(heading:location.course,headingAccuracy:location.courseAccuracy) == "known_opposite_face" }.count ?? 0
        let faceUnknown=lookup?.signs.filter { $0.secondaryFaceStatus(heading:location.course,headingAccuracy:location.courseAccuracy) == "face_unknown" }.count ?? 0
        let signature="\(selected?.signID ?? "none")|\(lookup?.signs.count ?? 0)|\(inventorySignEncounters.visible.count)|\(faceRejected)|\(faceUnknown)|\(renderMode)|\(trafficSignApplicationIsActive)"
        guard signature != lastInventoryDisplayDiagnostic else { return }
        lastInventoryDisplayDiagnostic=signature
        let published=Date()
        let fields:[String:Any] = ["schema_version":1,
            "selected_sign_id":selected?.signID as Any? ?? NSNull(),
            "selected_code":selected?.code as Any? ?? NSNull(),
            "source_id":selected?.sourceID as Any? ?? NSNull(),
            "nearby_count":lookup?.signs.count ?? 0,"eligible_count":inventorySignEncounters.visible.count,
            "face_rejected_count":faceRejected,"face_unknown_count":faceUnknown,
            "secondary_eligible_count":inventorySignEncounters.visible.filter { $0.kind != "speed_limit" }.count,
            "held_outside_geofence":selected != nil && lookup?.signs.contains(where: { $0.signID == selected?.signID }) != true,
            "render_mode":renderMode,"application_active":trafficSignApplicationIsActive,
            "trigger_fix_at":inventorySecondaryDisplay.triggeredAt?.timeIntervalSince1970 as Any? ?? NSNull(),
            "current_fix_at":location.timestamp.timeIntervalSince1970,
            "lookup_completed_at":lookupCompletedAt.timeIntervalSince1970,"ui_published_at":published.timeIntervalSince1970,
            "fix_age_ms":published.timeIntervalSince(location.timestamp)*1000,"query_ms":queryMs,
            "selection_only":true,"paint_observed":false]
        if let data=try? JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys]),
           let json=String(data:data,encoding:.utf8) { appendTSRLog("inventory_display_selection=\(json)") }
    }

    private func applyInventoryCityLatch(_ result: inout SpeedLimitResult) {
        guard let inventory=result.inventorySigns else { return }
        let currentWay=inventory.wayID ?? result.wayID
        let endMask=inventoryEndResetScope.map { scope in
            currentWay == scope.way && (inventory.direction == nil || inventory.direction == scope.direction)
        } == true
        guard let inside=inventoryEstablishedCityContext else {
            if endMask, inventory.activeRule == nil {
                let end=InventoryTrafficRule(ruleID:"end-context",signID:"end-context",code:"DE:278",direction:1,
                    stationM:0,startM:0,endM:0,speedKmh:nil,insideCity:result.insideCity)
                let offer=InventorySignRoadOffer.resolve(end,country:activeMapCountryCode ?? "DE",
                    highway:result.highway,settlementInsideCity:result.insideCity)
                result.speedLimitKmh=offer.speedKmh
                result.isUnlimitedSpeedLimit=offer.unlimited ? true : nil
                result.speedSource="INVENTORY_RESET_CONTEXT"
                result.bundleSpeedProvenance=(inventoryEndOrigin ?? .init(kind:.inventoryResetContext))
                    .retainingOrigin(as:.inventoryResetContext,wayID:currentWay)
            }
            return
        }
        result.insideCity=inside
        result.citySource="settlement:inventory:high"
        let active=inventory.activeRule
        let oldContextRule = active?.insideCity != nil && active?.insideCity != inside
        let explicitFreshWay = currentWay != nil && currentWay != inventoryTownBoundaryWayID
            && (result.speedSource == "EXPLICIT_TAG" || result.speedSource == "EXPLICIT_UNLIMITED_TAG")
        if oldContextRule || (active == nil && (!explicitFreshWay || endMask)) {
            let contextRule=InventoryTrafficRule(ruleID:"town-context",signID:"town-context",code:"DE:310",direction:1,
                stationM:0,startM:0,endM:0,speedKmh:nil,insideCity:inside)
            let offer=InventorySignRoadOffer.resolve(contextRule,country:activeMapCountryCode ?? "DE",
                highway:result.highway,settlementInsideCity:inside)
            result.speedLimitKmh=offer.speedKmh
            result.isUnlimitedSpeedLimit=offer.unlimited ? true : nil
            result.speedSource="INVENTORY_TOWN_CONTEXT"
            let origin=endMask ? inventoryEndOrigin ?? inventoryTownOrigin : inventoryTownOrigin
            result.bundleSpeedProvenance=(origin ?? .init(kind:.inventoryTownContext))
                .retainingOrigin(as:endMask ? .inventoryResetContext : .inventoryTownContext,wayID:currentWay)
        }
    }

    private func applyBundledSettlementContext(
        insideCity: Bool?, source: String?, timestamp: Date, coordinate: TrafficSignCoordinate?
    ) {
        if let inside = cameraTownLocality.insideCity {
            // Camera locality is already a passed-boundary fact. A map refresh
            // must not replay a contrary town transition or clear its authority.
            lastLookupInsideCity = inside
            lastLookupCitySource = CameraTownLocalityLatch.source
            return
        }
        let transition = trafficSignBundleContextTracker.observeTransition(
            insideCity: insideCity, citySource: source, timestamp: timestamp, coordinate: coordinate
        )
        // Publish context before the new speed or alerts can consult its locality.
        lastLookupInsideCity = insideCity
        lastLookupCitySource = source ?? "n/a"
        invalidateTrafficSignStateForBundledCityContextTransition(transition, timestamp: timestamp)
    }

    func setSettingsPresented(_ presented: Bool) {
        mapLookupPauseState.settingsPresented = presented
        refreshMapLookupPause()
    }

    private func refreshMapLookupPause() {
        let paused = mapLookupPauseState.isPaused
        guard mapLookupWorker.isPaused != paused else { return }
        mapLookupWorker.setPaused(paused)
        if paused {
            localObservationRefreshRevision &+= 1
            // Frames and name queries captured before opening Settings cannot
            // publish against sources changed there, even after it closes.
            invalidateTrafficSignInferenceContext()
        } else {
            // A long Settings visit must not count as consecutive matcher fixes.
            resetWayMatchContinuity()
            resetTunnelModeTracking()
        }
    }

    private func clearActiveBundleSource() {
        guard speedLimitService != nil || !activeDBPath.isEmpty else { return }
        speedLimitService = nil
        activeDBPath = ""
        activeBundleVersion = "none"
        activeBundleDBSHA256 = nil
        activeMapCountryCode = nil
        localObservationStreetNames = [:]
        currentBundledSpeedLimitKmh = nil
        currentBundleSpeedProvenance = nil
        currentBundledUnlimitedSpeedLimitActive = false
        currentBaseUnlimitedSpeedLimitActive = false
        lastKnownBundleSpeedLimitKmh = nil
        lastKnownBundleSpeedLimitAt = nil
        lastKnownBundleSpeedLimitCoordinate = nil
        lastKnownBundleDBPath = nil
        staleBundleSpeedLimitActive = false
        lastKnownLimitPresentation.reset()
        clearActiveLocalSpeedCorrection()
        resetWayMatchContinuity()
        resetTunnelModeTracking()
        latestTrafficSignMapFix = nil
        limitWayID = nil
        limitStreetName = nil
        limitStreetBaseName = nil
        limitStreetRef = nil
        limitCityName = nil
        limitCityPlaceName = nil
        limitCityDistrictName = nil
        lastLookupInsideCity = nil
        lastLookupHighway = nil
        lastLookupCitySource = "n/a"
        lastLookupQueryMs = 0
        lastLookupCandidateCount = 0
        lastLookupSpeedCandidateCount = 0
        lastLookupNearestCandidateM = nil
        lastLookupNearestSpeedCandidateM = nil
        invalidateTrafficSignOverrideForBaseSourceMutation()
        speedReference.bundle(id: "none", value: nil)
        speedReference.context(way: nil, road: nil, relations: [], direction: "unknown", stable: false)
        publishEffectiveSpeedLimitState(.none)
    }

    private func invalidateTrafficSignOverrideIfBundleWillChange(
        bundleVersion: String,
        dbPath: String,
        dbSHA256: String?
    ) {
        let normalizedSHA = dbSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeSHA = activeBundleDBSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard bundleVersion != activeBundleVersion
                || dbPath != activeDBPath
                || normalizedSHA != activeSHA else { return }
        speedLimitServicePool.resetMapAmendmentPassages()
        invalidateTrafficSignOverrideForBaseSourceMutation()
    }

    private static func trafficSignThermalState(
        _ state: ProcessInfo.ThermalState
    ) -> TrafficSignThermalState {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }

    /// Frame consumers request this snapshot before dispatching asynchronous
    /// inference. The returned value is later embedded in the recognition
    /// event, so a callback can never borrow a newer way/location by accident.
    func trafficSignDetectionContextSnapshot() -> TrafficSignDetectionContext? {
        latestTrafficSignDetectionContext
    }

    var canDisregardVision: Bool {
        guard UserCorrectionAvailability.enabled else { return false }
        return trafficSignEffectiveLimitResolver.activePassage != nil || trafficSignOverridePolicy.activeOverride != nil ||
            speedReference.output?.source == "camera"
    }

    func disregardVision() { disregardVision(recordCollectionCorrection: true) }

    private func disregardVision(recordCollectionCorrection: Bool) {
        guard UserCorrectionAvailability.enabled else { return }
        if recordCollectionCorrection {
            let attempt = SignCollectionJSON.uuid()
            signCollection.freezeCorrection(attempt: attempt, presentation: trafficSignEffectiveLimitResolver.activePassage?.physicalTrackID ?? trafficSignOverridePolicy.activeOverride?.trackId)
            signCollection.correct(attempt: attempt, modality: "touch")
        }
        cancelVisionDismissalVoice()
        let now = Date()
        visionDismissalGate.dismiss(at: now, tracks: [
            trafficSignEffectiveLimitResolver.activePassage?.physicalTrackID,
            trafficSignOverridePolicy.activeOverride?.trackId,
            trafficSignRecognitionLastEvent?.candidate?.trackId
        ].compactMap { $0 })
        trafficSignOverridePolicy.clear()
        let base = currentBaseEffectiveSpeedLimitState()
        _ = trafficSignEffectiveLimitResolver.clear(base: base)
        trafficSignRecognitionActiveOverride = nil
        trafficSignRecognitionLastEvent = nil
        trafficSignPassageUpdate = .idle
        secondaryDisplayChangeReason="camera_dismissed"
        resetTrafficSignPictogram()
        speedReference.dismissCamera()
        publishEffectiveSpeedLimitState(base)
        appendTSRLog("vision_dismissed source=user", timestamp: now)
    }

    /// Permission dialogs are prepared only with a fresh, verified standstill.
    /// A detected sign never opens an authorization dialog while driving.
    func prepareVisionDismissalVoicePermissionsIfNeeded(isStationary: Bool) {
        guard UserCorrectionAvailability.enabled else { return }
        visionDismissalPermissionStationary = isStationary
        guard isStationary, trafficSignApplicationIsActive, trafficSignRecognitionEnabled,
              appScreenshotState == nil, visionDismissalPermissionTask == nil else { return }
        let needsMicrophone = AVAudioApplication.shared.recordPermission == .undetermined
        let needsSpeech = SFSpeechRecognizer.authorizationStatus() == .notDetermined
        guard needsMicrophone || needsSpeech else { return }
        visionDismissalPermissionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.visionDismissalPermissionTask = nil }
            if needsMicrophone {
                guard await self.requestMicrophonePermission() else { return }
            }
            guard self.visionDismissalPermissionStationary, self.drivingControlsAllowed,
                  self.trafficSignApplicationIsActive,
                  let observedAt = self.stationarySpeedObservedAt,
                  (0...3).contains(Date().timeIntervalSince(observedAt)) else { return }
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                _ = await self.requestSpeechRecognitionAuthorization()
            }
        }
    }

    private var currentVisionDismissalEvidenceID: String? {
        guard effectiveSpeedLimitState.source == .camera,
              case .numeric(let speed) = effectiveSpeedLimitState.value,
              let track = trafficSignEffectiveLimitResolver.activePassage?.physicalTrackID
                ?? trafficSignOverridePolicy.activeOverride?.trackId else { return nil }
        return "\(trafficSignRecorderGeneration)|\(track)|\(speed)"
    }

    private func updateVisionDismissalVoiceWindow() {
        guard UserCorrectionAvailability.enabled else { return }
        guard let identity = currentVisionDismissalEvidenceID else {
            cancelVisionDismissalVoice()
            return
        }
        let freshTrack = visionDismissalFreshTrack
        if let current = visionDismissalVoiceWindow.attempt, current.evidenceID != identity {
            cancelVisionDismissalVoice()
        }
        guard let freshTrack, identity.hasPrefix(freshTrack + "|") else { return }
        visionDismissalFreshTrack = nil
        // Recorder/mount restarts retain callback generation protection, but
        // must not offer the same physical sign a second time in this drive.
        let deduplicationID = identity.split(separator: "|", maxSplits: 1).last.map(String.init) ?? identity
        guard let attempt = visionDismissalVoiceWindow.offer(
            evidenceID: identity, deduplicationID: deduplicationID, language: Self.speedCaptureLanguageIdentifier(),
            now: ProcessInfo.processInfo.systemUptime
        ) else { return }
        guard trafficSignProcessingIsEnabled, !isInSpeedCaptureMode, appScreenshotState == nil,
              SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVAudioApplication.shared.recordPermission == .granted else {
            cancelVisionDismissalVoice()
            return
        }
        // A fresh correction window outranks secondary-sign speech. Numeric
        // sign feedback keeps its existing chance to finish before listening.
        cancelTrafficSignSpeech(secondaryOnly: true)
        visionDismissalVoiceTask = Task { @MainActor [weak self] in
            // Let the sign's own feedback finish before taking the microphone.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            while self.activeSpeechUtteranceID != nil || self.speechSynthesizer.isSpeaking
                || self.captureConfirmationTonePlayer.isPlaying {
                guard self.visionDismissalVoiceWindow.attempt?.token == attempt.token else { return }
                guard ProcessInfo.processInfo.systemUptime - attempt.detectedAt < VisionDismissalVoiceWindow.maximumStartDelay else {
                    self.cancelVisionDismissalVoice()
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { return }
            }
            guard self.trafficSignProcessingIsEnabled, !self.isInSpeedCaptureMode,
                  self.currentVisionDismissalEvidenceID == attempt.evidenceID,
                  self.visionDismissalVoiceWindow.start(token: attempt.token, now: ProcessInfo.processInfo.systemUptime) else {
                self.cancelVisionDismissalVoice()
                return
            }
            self.signCollection.freezeCorrection(attempt: attempt.token.uuidString.lowercased(), presentation: self.trafficSignEffectiveLimitResolver.activePassage?.physicalTrackID ?? self.trafficSignOverridePolicy.activeOverride?.trackId)
            let listener = VisionDismissalSpeechListener()
            self.visionDismissalSpeechListener = listener
            do {
                try listener.start(language: attempt.language) { [weak self] transcript, ended in
                    self?.handleVisionDismissalSpeech(token: attempt.token, transcript: transcript, ended: ended)
                }
                self.isVisionDismissalListening = true
                self.appendTSRLog("event=vision_dismissal_listening language=\(attempt.language) duration_s=4 preferred=builtInMic")
            } catch {
                self.appendTSRLog("event=vision_dismissal_unavailable reason=\(error.localizedDescription)")
                self.cancelVisionDismissalVoice()
                return
            }
            let deadline = self.visionDismissalVoiceWindow.attempt?.listeningUntil ?? ProcessInfo.processInfo.systemUptime
            let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled, self.visionDismissalVoiceWindow.attempt?.token == attempt.token else { return }
            listener.finishAudio()
            self.isVisionDismissalListening = false
            try? await Task.sleep(nanoseconds: UInt64(VisionDismissalVoiceWindow.recognitionDrainDuration * 1_000_000_000))
            guard !Task.isCancelled, self.visionDismissalVoiceWindow.attempt?.token == attempt.token else { return }
            self.cancelVisionDismissalVoice()
        }
    }

    private func handleVisionDismissalSpeech(token: UUID, transcript: String?, ended: Bool) {
        guard visionDismissalVoiceWindow.attempt?.token == token else { return }
        guard trafficSignProcessingIsEnabled, !isInSpeedCaptureMode,
              let identity = currentVisionDismissalEvidenceID else {
            cancelVisionDismissalVoice()
            return
        }
        if let transcript, visionDismissalVoiceWindow.accepts(
            token: token, evidenceID: identity, transcript: transcript,
            now: ProcessInfo.processInfo.systemUptime
        ) {
            signCollection.correct(attempt: token.uuidString.lowercased(), modality: "voice")
            disregardVision(recordCollectionCorrection: false)
            appendTSRLog("event=vision_dismissed source=voice")
        } else if ended {
            cancelVisionDismissalVoice()
        }
    }

    private func cancelVisionDismissalVoice() {
        // Invalidate ownership before stopping audio: cancellation may enqueue a
        // late recognition callback, which must not affect the next sign.
        visionDismissalVoiceWindow.cancel()
        visionDismissalFreshTrack = nil
        visionDismissalVoiceTask?.cancel()
        visionDismissalVoiceTask = nil
        visionDismissalSpeechListener?.stop()
        visionDismissalSpeechListener = nil
        isVisionDismissalListening = false
    }

    /// Accepts one immutable frame result. A generation-matched confirmed live
    /// frame may update presentation immediately; only a finalized passage
    /// reaches persistence and the durable camera assertion.
    private var conditionalOCRAuthorityScope: String { "\(trafficSignRecorderGeneration):\(trafficSignContextGeneration)" }

    private var conditionalOCRNow: Date {
#if DEBUG
        return testReferenceClock ?? Date()
#else
        return Date()
#endif
    }
    private func liveConditionalEntryID(_ id: String?) -> String? { id.map { conditionalOCRLiveAliases[$0] ?? $0 } }
    private func bundleLinksConditionalCamera(_ entry: LiveConditionalCamera, at: Date) -> Bool {
        guard let bundle = conditionalClockContext, bundle.path == activeDBPath,
              liveConditionalScopeIsCurrent(entry), let current = latestTrafficSignDetectionContext,
              bundle.generation == trafficSignContextGeneration, bundle.way == limitWayID,
              bundle.way == current.wayId, bundle.way == entry.context.wayId else { return false }
        return bundle.rule.containsConditionalLimit(entry.speed, at: at)
    }
    private func blocksUnverifiedOCRParent(_ id: String?) -> Bool {
        guard let id else { return false }
        if let key = liveConditionalEntryID(id), let entry = conditionalOCRLive[key],
           bundleLinksConditionalCamera(entry, at: conditionalOCRNow) { return true }
        if let key = liveConditionalEntryID(id), let entry = conditionalOCRLive[key], !entry.knownPlate, entry.plain, entry.plainEligible, !entry.superseded,
           liveConditionalScopeIsCurrent(entry), conditionalOCRNow.timeIntervalSince(entry.originAt) < 300,
           speedReference.traveledMeters-entry.originDistance < 5000 { return false }
        return conditionalOCRAuthorityGate.blocks(id, scope: conditionalOCRAuthorityScope)
    }
    private func liveConditionalScopeIsCurrent(_ entry: LiveConditionalCamera) -> Bool {
        guard entry.scope == conditionalOCRAuthorityScope, entry.referenceGeneration == speedReference.output?.generation,
              let now = latestTrafficSignDetectionContext, now.isValid, now.matchedWayStable,
              now.sourceSignature.bundleSHA256 == entry.context.sourceSignature.bundleSHA256,
              now.sourceSignature.localCorrectionRevision == entry.context.sourceSignature.localCorrectionRevision,
              now.traversalEpoch == entry.context.traversalEpoch else { return false }
        if now.wayId == entry.context.wayId {
            return now.travelDirection == .unknown || entry.context.travelDirection == .unknown
                || now.travelDirection == entry.context.travelDirection
        }
        if let road = entry.context.roadIdentity, road == now.roadIdentity { return true }
        let originalRelations = Set(entry.context.routeRelationMemberships.compactMap(\.sourceRelationID))
        return !originalRelations.intersection(now.routeRelationMemberships.compactMap(\.sourceRelationID)).isEmpty
    }
    /// Actual pixel evidence is interpreted before either immediate or passage
    /// authority. Cached presentation timestamps never become new observations.
    private func withholdUnverifiedOCRParent(from emission: TrafficSignRuntimeEmission) {
        let event = emission.event
        guard event.source == .liveFrame else { return }
        let eventIDs = Set([event.candidate?.trackId, event.applicabilityDecision?.trackId].compactMap { $0 })
        let proposed = emission.ocrAttemptAnnotation ?? emission.ocrAnnotation
        let actual = proposed.flatMap { annotation in
            eventIDs.contains(annotation.physicalSignID)
                && annotation.primaryClassID == event.candidate?.rawClassId
                && annotation.primarySpeedKmh == event.candidate?.value
                && annotation.frameID == event.frameId
                && annotation.sourceObservedAt == event.frameTimestampUtc
                && (0...3).contains(conditionalOCRNow.timeIntervalSince(annotation.sourceObservedAt))
                && annotation.primaryBoundingBox == event.candidate?.boundingBox ? annotation : nil
        }
        let ids = eventIDs
        let speed = event.candidate?.value
        let classID = event.candidate?.rawClassId ?? ""
        guard let speed, classID == "maxspeed:\(speed)", !ids.isEmpty else { return }
        let vehiclePlate = TrafficSignRestriction.cargoPlate(in: event.candidate?.restrictions ?? [])
        let positivePlate = vehiclePlate != nil || event.candidate?.conditionState != TrafficSignConditionState.none
            || event.candidate?.restrictions.isEmpty == false
            || actual?.assemblyEvidence?.scan.components.isEmpty == false
            || actual?.rawText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        for id in ids { _ = conditionalOCRAuthorityGate.observe(parentID:id,primaryClassID:classID,speedKmh:speed,
            rawText:actual?.rawText,scope:conditionalOCRAuthorityScope,knownPlate:positivePlate) }
        if conditionalOCRLiveScope != conditionalOCRAuthorityScope {
            conditionalOCRLive.removeAll(); conditionalOCRLiveAliases.removeAll(); conditionalOCRLiveScope = conditionalOCRAuthorityScope
        }
        let key = actual?.physicalSignID ?? event.applicabilityDecision?.trackId ?? event.candidate!.trackId!
        for id in ids { conditionalOCRLiveAliases[id] = key }
        speedReference.tick()
        if conditionalOCRLive[key] == nil, let context = event.roadContext, context.isValid,
           context.matchedWayStable, context.sourceSignature.hasVerifiedBundleLineage {
            if conditionalOCRLive.count >= 128 { conditionalOCRLive.removeAll(); conditionalOCRLiveAliases.removeAll() }
            let age = max(0,conditionalOCRNow.timeIntervalSince(event.frameTimestampUtc))
            conditionalOCRLive[key] = LiveConditionalCamera(originAt:event.frameTimestampUtc,
                originElapsed:max(0,speedReference.elapsedSeconds-age),originDistance:speedReference.traveledMeters,
                speed:speed,context:context,scope:conditionalOCRAuthorityScope,
                referenceGeneration:speedReference.output?.generation ?? 0)
            speedReference.preserveObservedCameraOrigin(id:key,elapsed:conditionalOCRLive[key]!.originElapsed,distance:conditionalOCRLive[key]!.originDistance)
        }
        if var entry = conditionalOCRLive[key], entry.speed == speed {
            entry.lastOCRStatus = actual?.readStatus.rawValue ?? emission.ocrPhase.rawValue
            entry.plainEligible = event.state == .confirmed && (event.candidate?.evidenceFrames ?? 0) >= 2
                && event.permitsApplicability("immediate")
                && (TSRApplicabilityConfiguration.defaultMode == "shadow" || event.applicabilityDecision.map {
                    $0.scope.generation == trafficSignRecorderGeneration && $0.scope.contextGeneration == trafficSignContextGeneration
                } == true)
            entry.authorityEligible = entry.plainEligible
                && event.applicabilityDecision.map { decision in
                    decision.classification == "LIKELY_EGO_CORRIDOR" && decision.immediateEligible
                        && decision.frameId == event.frameId && ids.contains(decision.trackId)
                        && decision.scope.sessionId == event.driveSessionId
                        && decision.scope.bundleId == event.roadContext?.sourceSignature.bundleSHA256
                        && decision.scope.traversalEpoch == event.roadContext?.traversalEpoch
                        && decision.scope.generation == trafficSignRecorderGeneration
                        && decision.scope.contextGeneration == trafficSignContextGeneration
                } == true
            if positivePlate {
                entry.knownPlate = true; entry.plain = false
            }
            if entry.vehiclePlate == nil, let vehiclePlate {
                entry.vehiclePlate = vehiclePlate
                appendTSRLog("event=vehicle_speed_sign_suppressed track=\(key) plate=\(vehiclePlate) speed=\(speed)", timestamp: event.frameTimestampUtc)
            }
            if entry.vehiclePlate != nil || speedReference.voice != nil {
                entry.tracker = .init(); entry.record = nil; entry.plain = false
                entry.freshAfterVoice = conditionalOCRNow; entry.lastVerdict = nil
            } else if let actual, ids.contains(actual.physicalSignID), actual.frameID == event.frameId,
                      actual.sourceObservedAt == event.frameTimestampUtc,
                      entry.freshAfterVoice.map({ actual.sourceObservedAt > $0 }) ?? true,
                      !entry.frames.contains(actual.frameID) {
                entry.frames.insert(actual.frameID)
                if actual.assemblyEvidence?.scan.components.isEmpty == false { entry.knownPlate = true }
                let assessment = ConditionalOCRInterpretation.assess(actual)
                if entry.authorityEligible || (entry.plainEligible && assessment == .plain) {
                    let result = entry.tracker.consume(actual,originAt:entry.originAt,originDistanceM:entry.originDistance,
                        country:countryPackSelection.activeCountry ?? activeMapCountryCode ?? "",scopeID:entry.scope,
                        generation:emission.contextGeneration,pipelineID:actual.engine+":"+actual.modelVersion,modelHash:event.artifactSha256)
                    entry.record = result.record; entry.plain = result.plain && !entry.knownPlate
                    if entry.knownPlate { entry.tracker.observeKnownPlate() }
                    entry.reason = result.reason
                    if result.verification != .verified { entry.lastVerdict = nil }
                } else {
                    // Even a blocked/unread real frame invalidates that parent's
                    // older proof. Later bare callbacks cannot resurrect it.
                    entry.tracker = .init(); entry.record = nil; entry.plain = false
                    entry.reason = entry.knownPlate ? "applicability_not_verified" : "auxiliary_unverified_nonblocking"; entry.lastVerdict = nil
                }
            }
            conditionalOCRLive[key] = entry
        }
        // A rejected parent may have owned a prior immediate preview or a
        // durable numeric claim. Withdraw only that parent, preserving independent
        // enclosing/map claims through the existing applicability-revision API.
        for id in ids where blocksUnverifiedOCRParent(id) {
            if trafficSignOverridePolicy.activeOverride?.trackId == id { trafficSignOverridePolicy.clear(); trafficSignRecognitionActiveOverride = nil }
            if trafficSignEffectiveLimitResolver.activePassage?.physicalTrackID == id { _ = trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState()) }
            if speedReference.cameraEvidenceIDs.contains(id), conditionalOCRLive[key]?.record?.verification != .verified {
                _ = speedReference.reevaluateObservedCamera(parentID:id,value:nil,
                    observedElapsedSeconds:conditionalOCRLive[key]?.originElapsed ?? speedReference.elapsedSeconds,
                    observedDistanceMeters:conditionalOCRLive[key]?.originDistance ?? speedReference.traveledMeters)
                if speedReference.voice == nil {
                    stopSpeechImmediately(); lastAnnouncedSpeechText = nil; lastSpokenTrafficSignSpeed = nil
                }
            }
        }
        reevaluateLiveCameraConditions(at:conditionalOCRNow)
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }

    private func reevaluateLiveCameraConditions(at now: Date) {
        var preview: ConditionalSpeedPreview?
        defer { conditionalCameraPreview = preview.map { (conditionalOCRAuthorityScope, $0) } }
        guard !conditionalOCRLive.isEmpty else { return }
        if speedReference.voice != nil {
            for key in conditionalOCRLive.keys {
                conditionalOCRLive[key]?.tracker = .init(); conditionalOCRLive[key]?.record = nil
                conditionalOCRLive[key]?.plain = false; conditionalOCRLive[key]?.freshAfterVoice = now
                conditionalOCRLive[key]?.lastVerdict = nil
            }
            return
        }
        let ordered = conditionalOCRLive.keys.sorted { conditionalOCRLive[$0]!.originAt > conditionalOCRLive[$1]!.originAt }
        for key in ordered {
            guard var entry = conditionalOCRLive[key] else { continue }
            if bundleLinksConditionalCamera(entry, at: now) {
                // The way rule owns time/wet applicability, including the independent
                // fallback. A camera number alone must not override that selection.
                entry.knownPlate = true; entry.plain = false; entry.lastVerdict = .unresolved
                let fields: [String: Any] = ["schemaVersion": 1, "track": key, "way": limitWayID ?? "none",
                    "recognizedKmh": entry.speed, "selectedKmh": conditionalBundleEvaluation?.kmh as Any? ?? NSNull(),
                    "selectedUnlimited": conditionalBundleEvaluation?.unlimited ?? false,
                    "activeText": conditionalBundleEvaluation?.activeRestrictionText as Any? ?? NSNull(),
                    "ocrStatus": entry.lastOCRStatus, "ocrVerification": entry.record?.verification.rawValue ?? "none"]
                if let data = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys),
                   let json = String(data: data, encoding: .utf8), entry.bundleLinkDiagnostic != json {
                    appendTSRLog("conditional_camera_bundle_link_v1=\(json)", timestamp: now)
                    entry.bundleLinkDiagnostic = json
                }
                for id in conditionalOCRLiveAliases.keys where liveConditionalEntryID(id) == key {
                    if trafficSignOverridePolicy.activeOverride?.trackId == id { trafficSignOverridePolicy.clear(); trafficSignRecognitionActiveOverride = nil }
                    if trafficSignEffectiveLimitResolver.activePassage?.physicalTrackID == id { _ = trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState()) }
                    if speedReference.cameraEvidenceIDs.contains(id) {
                        _ = speedReference.reevaluateObservedCamera(parentID:id,value:nil,
                            observedElapsedSeconds:entry.originElapsed,observedDistanceMeters:entry.originDistance)
                    }
                }
                entry.reason = "matched_way_bundle_conditional"
                conditionalOCRLive[key] = entry
                continue
            }
            if let ordinary = speedReference.machine?.claims["camera"], liveConditionalEntryID(ordinary.id) != key,
               ordinary.time > entry.originElapsed { entry.superseded = true }
            if conditionalOCRLive.contains(where: { otherKey, other in
                otherKey != key && other.originAt > entry.originAt && (other.plain || other.offered)
            }) { entry.superseded = true }
            // Auxiliary uncertainty alone never withdraws the independently admitted primary.
            if !entry.knownPlate || entry.plain { conditionalOCRLive[key] = entry; continue }
            let verdict: ConditionalOCRInterpretation.Verdict
            if entry.vehiclePlate != nil {
                verdict = .inapplicable
            } else if entry.authorityEligible, liveConditionalScopeIsCurrent(entry), let record = entry.record {
                verdict = record.verdict(at:now,distanceM:speedReference.traveledMeters,scopeID:entry.scope,
                    generation:trafficSignContextGeneration)
            } else { verdict = .unresolved }
            let eligible = !entry.superseded && visionDismissalGate.permits(track:key,observedAt:entry.originAt)
            if preview == nil, eligible, entry.authorityEligible, liveConditionalScopeIsCurrent(entry) {
                preview = entry.record?.inactivePreview(for: verdict, at: now, distanceM: speedReference.traveledMeters,
                    scopeID: entry.scope, generation: trafficSignContextGeneration)
            }
            let applicable = verdict == .applicable && eligible
            let owned = speedReference.cameraEvidenceIDs.contains(key)
            if applicable && (entry.lastVerdict != .applicable || !owned) {
                _ = speedReference.reevaluateObservedCamera(parentID:key,value:.init(kind:"numeric",kmh:entry.speed),
                    observedElapsedSeconds:entry.originElapsed,observedDistanceMeters:entry.originDistance,
                    evaluatedConditions:["producer":"live_camera_complete_assembly","status":"applicable",
                        "condition":entry.record?.parsed?.condition.ast ?? [:],
                        "verification":entry.record?.verification.rawValue ?? "candidate",
                        "parser_revision":entry.record?.parsed?.parserRevision ?? "",
                        "supporting_frame_ids":entry.record?.supportingFrameIDs ?? [],
                        "original_observed_elapsed_s":entry.originElapsed,"original_observed_distance_m":entry.originDistance])
                entry.offered = speedReference.cameraEvidenceIDs.contains(key)
                if entry.offered, let state = speedReference.output?.effectiveState {
                    maybeProvideTrafficSignFeedback(trackID:key,context:entry.context,timestamp:now,
                        firstSeen:entry.originAt,lastSeen:entry.record?.observation.capturedAt ?? entry.originAt,state:state)
                }
            } else if !applicable && owned {
                _ = speedReference.reevaluateObservedCamera(parentID:key,value:nil,
                    observedElapsedSeconds:entry.originElapsed,observedDistanceMeters:entry.originDistance)
                stopSpeechImmediately(); lastAnnouncedSpeechText = nil; lastSpokenTrafficSignSpeed = nil
            }
            if entry.lastVerdict != verdict {
                appendTSRLog("conditional_camera verdict=\(verdict.rawValue) track=\(key) reason=\(entry.reason) original_at=\(Self.trafficSignTimestamp(entry.originAt)) original_elapsed_s=\(entry.originElapsed) original_distance_m=\(entry.originDistance)",timestamp:now)
            }
            entry.lastVerdict = verdict
            conditionalOCRLive[key] = entry
        }
    }

    private func trafficSignPrimaryDisplayPermitted(_ emission: TrafficSignRuntimeEmission) -> Bool {
        emission.event.permitsApplicability("display") && (TSRApplicabilityConfiguration.defaultMode == "shadow" || (
            emission.event.applicabilityDecision?.scope.generation == trafficSignRecorderGeneration &&
            emission.event.applicabilityDecision?.scope.contextGeneration == trafficSignContextGeneration &&
            emission.event.roadContext?.traversalEpoch == latestTrafficSignDetectionContext?.traversalEpoch &&
            emission.event.roadContext?.sourceSignature.bundleSHA256 == latestTrafficSignDetectionContext?.sourceSignature.bundleSHA256))
    }

    private func trafficSignPrimaryDismissalPermitted(_ emission: TrafficSignRuntimeEmission, observedAt: Date? = nil) -> Bool {
        let at = observedAt ?? emission.event.frameTimestampUtc
        return visionDismissalGate.permits(track: emission.event.candidate?.trackId, observedAt: at)
            && visionDismissalGate.permits(track: emission.event.applicabilityDecision?.trackId, observedAt: at)
    }

    private func trafficSignDisplayPermitted(_ emission: TrafficSignRuntimeEmission) -> Bool {
        let observation = emission.displayObservation
        let track = observation?.applicabilityDecision?.trackId
            ?? (observation?.classID == emission.event.candidate?.rawClassId ? emission.event.candidate?.trackId : nil)
        guard visionDismissalGate.permits(track: track,
            observedAt: observation?.timestamp ?? emission.event.frameTimestampUtc) else { return false }
        guard let decision = emission.displayObservation?.applicabilityDecision else {
            if TSRApplicabilityConfiguration.defaultMode != "shadow",
               let observation = emission.displayObservation, observation.classID != emission.event.candidate?.rawClassId { return false }
            return trafficSignPrimaryDisplayPermitted(emission)
        }
        guard !TSRLiveSignAdmission.blocks(decision) else { return false }
        if TSRApplicabilityConfiguration.defaultMode == "shadow" { return true }
        guard decision.scope.generation == trafficSignRecorderGeneration,
              decision.scope.contextGeneration == trafficSignContextGeneration,
              decision.scope.sessionId == emission.event.driveSessionId,
              decision.scope.traversalEpoch == latestTrafficSignDetectionContext?.traversalEpoch,
              decision.scope.bundleId == latestTrafficSignDetectionContext?.sourceSignature.bundleSHA256,
              decision.frameId == emission.event.frameId else { return false }
        return TSRApplicabilityAuthority.allows(decision, scope: decision.scope, frameId: decision.frameId,
            trackId: decision.trackId, sink: "display", mode: TSRApplicabilityConfiguration.defaultMode)
    }

    private func trafficSignSupplementaryPresentationPermitted(_ emission: TrafficSignRuntimeEmission) -> Bool {
        let annotation = emission.ocrAnnotation ?? emission.ocrAttemptAnnotation ?? trafficSignSupplementaryText
        guard let annotation else { return trafficSignDisplayPermitted(emission) }
        guard visionDismissalGate.permits(track: annotation.physicalSignID,
            observedAt: annotation.sourceObservedAt) else { return false }
        if annotation.primarySpeedKmh != nil {
            return trafficSignPrimaryDisplayPermitted(emission)
                && trafficSignPrimaryDismissalPermitted(emission, observedAt: annotation.sourceObservedAt)
        }
        return trafficSignDisplayPermitted(emission)
    }

    private func recordTrafficSignJournal(_ emission: TrafficSignRuntimeEmission) {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(emission.event),
           let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            TripJournal.shared.tsrEvent(["event": event, "session_generation": emission.sessionGeneration,
                "context_generation": emission.contextGeneration,
                "supplementary_ocr_only": emission.supplementaryOCROnly,
                "capture_session_id": emission.captureSessionId ?? "",
                "received_at": Date().timeIntervalSince1970], at: emission.event.frameTimestampUtc)
        }
    }
    private func recordTrafficSignAuxiliarySinks(_ emission: TrafficSignRuntimeEmission) {
        if panoramaxRecognizedSignsOnly, trafficSignApplicationIsActive, emission.event.source == .liveFrame, let location = locationManager.location {
            let detections = emission.collectionDetections.filter { $0.boundingBox.isValid && $0.rawScore.isFinite && $0.rawScore >= $0.classThreshold }.map { d in
                SignCaptureFilter.Detection(key: emission.event.packId + ":" + d.rawLabel, label: d.rawLabel,
                    box: [d.boundingBox.x,d.boundingBox.y,d.boundingBox.width,d.boundingBox.height], score: d.rawScore, frameID: emission.event.frameId)
            }
            let evidence = panoramaxSignFilter.observe(at: emission.event.frameTimestampUtc, detections: detections)
            if driveCaptureCoordinator?.ingestRecognizedSigns(evidence, location: location, speedMetersPerSecond: emission.frameSpeedKmh.map { $0 / 3.6 }) == true {
                panoramaxSignFilter.captured(evidence, at: emission.event.frameTimestampUtc)
            }
        }
        signCollection.observe(emission, pack: trafficSignRuntime?.verifiedPack, location: locationManager.location)
        // Private discoveries are independent of contribution consent and include non-actionable classes.
        if emission.event.source == .liveFrame, !emission.supplementaryOCROnly {
            for detection in emission.collectionDetections where detection.boundingBox.isValid {
                var payload: [String: Any] = ["source": "camera", "evidence_source": "camera_observation",
                    "class_code": detection.rawClassId, "raw_label": detection.rawLabel,
                    "confidence": detection.classifierRawScore ?? detection.rawScore,
                    "detector_score": detection.detectorRawScore ?? detection.rawScore,
                    "pack_id": emission.event.packId, "frame_id": emission.event.frameId ?? "",
                    "threshold": detection.classThreshold,
                    "outcome": detection.rawScore >= detection.classThreshold ? "observed" : "uncertain"]
                if let value = detection.semantic.value { payload["numeric_value"] = value }
                if let location = locationManager.location, location.horizontalAccuracy >= 0,
                   abs(location.timestamp.timeIntervalSince(emission.event.frameTimestampUtc)) <= 10 {
                    payload["latitude"] = location.coordinate.latitude; payload["longitude"] = location.coordinate.longitude
                    payload["accuracy"] = location.horizontalAccuracy
                }
                TripJournal.shared.signEvent(payload, at: emission.event.frameTimestampUtc)
            }
        }
        if emission.event.source == .liveFrame, !emission.supplementaryOCROnly,
           let inventoryFrameID = emission.event.frameId, !inventoryFrameID.isEmpty,
           emission.contextGeneration == trafficSignContextGeneration,
           emission.sessionGeneration == trafficSignRecorderGeneration,
           emission.event.roadContext?.sourceSignature.bundleSHA256 == activeBundleDBSHA256,
           emission.event.roadContext?.matchedWayStable == true {
            let observations = emission.collectionDetections.filter {
                $0.boundingBox.isValid && ($0.classifierRawScore ?? $0.rawScore) >= max(0.9,$0.classThreshold)
                    && ($0.detectorRawScore ?? $0.rawScore) >= 0.25
            }.map { d in
                InventorySignEncounterRuntime.Observation(label:d.rawClassId,value:d.semantic.value,
                    score:d.classifierRawScore ?? d.rawScore,frameID:inventoryFrameID,
                    at:emission.event.frameTimestampUtc,box:[d.boundingBox.x,d.boundingBox.y,d.boundingBox.width,d.boundingBox.height],
                    packID:emission.event.packId,
                    checkpoint:emission.event.modelComponents.first { $0.role == "semantic_classifier" }?.artifactSHA256,
                    wayID:emission.event.roadContext?.wayId,
                    direction:emission.event.roadContext?.travelDirection == .forward ? 1 : emission.event.roadContext?.travelDirection == .reverse ? -1 : nil,
                    bundle:emission.event.roadContext?.sourceSignature.bundleSHA256)
            }
            inventorySignEncounters.observe(observations, now: Date(), frameID: emission.event.frameId,
                frameAt: emission.event.frameTimestampUtc,
                frameWayID:emission.event.roadContext?.wayId,
                frameDirection:emission.event.roadContext?.travelDirection == .forward ? 1 : emission.event.roadContext?.travelDirection == .reverse ? -1 : nil,
                frameBundle:emission.event.roadContext?.sourceSignature.bundleSHA256)
        }
    }

    private func acceptTrafficSignRuntimeEmission(_ emission: TrafficSignRuntimeEmission) {
        defer { recordTrafficSignJournal(emission) }
        guard trafficSignMutationIsEnabled else { return }
        let generationMatches = emission.sessionGeneration == trafficSignRecorderGeneration
        let contextMatches = emission.contextGeneration == trafficSignContextGeneration
        let captureSessionMatches = emission.captureSessionId == driveCaptureCoordinator?.activeCaptureSessionID
        guard generationMatches, contextMatches, captureSessionMatches else {
            noteTrafficSignDebugIssue(
                issue: "generation_session_context_mismatch",
                reason: "runtime_emission_rejected",
                detail: "emission=\(emission.sessionGeneration):\(emission.contextGeneration):\(emission.captureSessionId ?? "none") active=\(trafficSignRecorderGeneration):\(trafficSignContextGeneration):\(driveCaptureCoordinator?.activeCaptureSessionID ?? "none")"
            )
            return
        }
        // A current runtime emission proves that the active generation and
        // capture session are coherent again. Do not leave the debug badge
        // yellow because of a stale callback that arrived during a normal
        // context refresh.
        trafficSignDebugGenerationSessionContextMismatch = false
        consumeAdmittedTrafficSignRuntimeEmission(emission)
    }

    private func consumeAdmittedTrafficSignRuntimeEmission(_ emission: TrafficSignRuntimeEmission) {
        withholdUnverifiedOCRParent(from: emission)
        if let diagnostic = emission.ocrDiagnostic { appendTSRLog(diagnostic, timestamp: emission.event.frameTimestampUtc) }
        if emission.supplementaryOCROnly {
            // The immutable OCR source above has already reevaluated conditional
            // authority. Keep passage/capture feedback single-shot for this retry.
            if let actual = emission.ocrAttemptAnnotation { signCollection.updateSupplementaryOCR(actual) }
            guard trafficSignApplicationIsActive, trafficSignSupplementaryPresentationPermitted(emission),
                  (trafficSignRecognitionLastEvent?.frameTimestampUtc ?? .distantPast) <= emission.event.frameTimestampUtc else { return }
            acceptTrafficSignSupplementaryText(from: emission)
            maybeSpeakTrafficSignSupplementaryText()
            return
        }
        if CameraSignPresentationProvenance.enabled {
            currentSignProbeOrigin = emission.event.source == .liveFrame
                ? CameraSignPresentationOrigin(frameID: emission.event.frameId,
                    captureSessionID: emission.captureSessionId, captureHostSeconds: emission.captureHostSeconds) : nil
        }
        trafficSignPendingSpeedKmh = nil
        // Source collection is independent and runs after primary/secondary publication.
        defer { recordTrafficSignAuxiliarySinks(emission) }
        let primaryPermitted = trafficSignPrimaryDismissalPermitted(emission)
        let immediateOverrideChanged: Bool
        if primaryPermitted,
           !blocksUnverifiedOCRParent(emission.event.candidate?.trackId),
           !blocksUnverifiedOCRParent(emission.event.applicabilityDecision?.trackId),
           emission.event.permitsApplicability("immediate"),
           (TSRApplicabilityConfiguration.defaultMode == "shadow" || (
              emission.event.applicabilityDecision?.scope.generation == trafficSignRecorderGeneration &&
              emission.event.applicabilityDecision?.scope.contextGeneration == trafficSignContextGeneration)),
           emission.event.source == .liveFrame,
           let eventContext = emission.event.roadContext,
           eventContext.isValid,
           eventContext.matchedWayStable,
           eventContext.sourceSignature.hasVerifiedBundleLineage,
           let currentSourceSignature = currentTrafficSignSourceSignature,
           eventContext.sourceSignature == currentSourceSignature {
            immediateOverrideChanged = trafficSignOverridePolicy.ingestConfirmedDetection(
                emission.event,
                currentSourceSignature: currentSourceSignature
            )
        } else {
            immediateOverrideChanged = false
        }
        if immediateOverrideChanged {
            visionDismissalFreshTrack = emission.event.candidate?.trackId.map { "\(trafficSignRecorderGeneration)|\($0)" }
            let effective = trafficSignEffectiveLimitResolver.resolve(
                base: currentBaseEffectiveSpeedLimitState(),
                currentContext: latestTrafficSignDetectionContext,
                currentCoordinate: currentCoordinateForTrafficSignEvaluation,
                timestamp: emission.event.frameTimestampUtc
            )
            let currentPreviewSpeed = trafficSignOverridePolicy.cameraSpeedKmh(
                currentContext: latestTrafficSignDetectionContext
            )
            let immediate = trafficSignOverridePolicy.activeOverride
            let preview = TrafficSignCameraReferenceOffer.presentationForChangedOverride(
                effective, overrideChanged: immediateOverrideChanged,
                speedKmh: currentPreviewSpeed, trackID: immediate?.trackId
            )
            publishEffectiveSpeedLimitState(preview, producerEvent: emission.event)
            publishLegacyTrafficSignOverride(from: effective)
        }
        logTrafficSignRuntimeEmission(emission)
        let displayPermitted = trafficSignDisplayPermitted(emission)
        let supplementaryPermitted = trafficSignSupplementaryPresentationPermitted(emission)
        // Speech follows this exact admitted display stream. A speed passage
        // gets first use of the audio lane, and dismissed/inapplicable frames
        // cannot announce a previously retained pictogram of the same class.
        defer {
            if displayPermitted { maybeSpeakSecondaryTrafficSign(from: emission) }
            if supplementaryPermitted { maybeSpeakTrafficSignSupplementaryText() }
        }
        if displayPermitted, let observation = emission.displayObservation, observation.isSpeedLimitEnd {
            pendingTrafficSignEndDisplay = (observation.classID, emission.event.frameTimestampUtc)
        }
        if displayPermitted && trafficSignPictogramEnabled {
            let previous=trafficSignDisplayState.sign
            var display = trafficSignDisplayState
            let admitted = display.consume(emission.displayObservation, catalog: trafficSignPresentationCatalog) {
                updateCameraSecondaryExpiry(for: $0)
            }
            trafficSignDisplayState = display
            trafficSignPictogram = trafficSignDisplayState.sign
            if previous != trafficSignDisplayState.sign {
                secondaryDisplayChangeReason=trafficSignDisplayState.sign == nil ? "camera_unrenderable_sign" : "camera_sign"
            }
            if admitted, !cameraSecondaryExpired {
                if inventorySecondaryDisplay.replacedByCamera(at:emission.event.frameTimestampUtc) {
                    secondaryDisplayChangeReason="camera_sign"
                    inventorySecondarySign=inventorySecondaryDisplay.sign
                }
            }
        }
        if CameraSignPresentationProvenance.enabled {
            let descriptor = secondaryUIPresentationDescriptor
            let identity = descriptor?.sourceID == "camera" ? descriptor?.identity : nil
            // Only an admitted observation that actually selected this class can supply its origin.
            let origin = displayPermitted && emission.displayObservation?.classID == descriptor?.classID
                ? currentSignProbeOrigin : nil
            if secondarySignProbe.select(identity: identity, candidate: origin) {
                logSignProbeSource(surface: "secondary_sign", identity: identity, origin: secondarySignProbe.origin)
            }
        }
        if displayPermitted, let observation = emission.displayObservation {
            retainedTrafficSignSupplementaryText = TrafficSignSupplementaryPresentation.retainedForDisplay(
                retainedTrafficSignSupplementaryText, primaryClassID: observation.classID, now: Date())
        }
        if supplementaryPermitted, emission.event.source == .liveFrame {
            acceptTrafficSignSupplementaryText(from: emission)
        } else {
            resetTrafficSignSupplementaryText(resetSpeechGate: false)
        }
        driveCaptureCoordinator?.recordTrafficSignRecognition(emission)
        if primaryPermitted { publishTrafficSignRecognitionState(for: emission.event) }
        trafficSignPassageUpdate = emission.passageUpdate
        refreshTrafficSignFrameSnapshot()

        guard case .committed(let passage) = emission.passageUpdate, passage.permitsApplicability(),
              !blocksUnverifiedOCRParent(passage.physicalTrackID),
              !blocksUnverifiedOCRParent(passage.applicabilityDecision?.trackId),
              visionDismissalGate.permits(track: passage.physicalTrackID,
                                          observedAt: passage.firstSeenTimestampUTC) else { return }
        guard passage.sessionGeneration == trafficSignRecorderGeneration,
              passage.contextGeneration == trafficSignContextGeneration else {
            noteTrafficSignDebugIssue(
                issue: "generation_session_context_mismatch",
                reason: "passage_rejected",
                detail: "passage=\(passage.sessionGeneration):\(passage.contextGeneration) active=\(trafficSignRecorderGeneration):\(trafficSignContextGeneration)"
            )
            appendTSRLog(
                "passage_activation=rejected reason=generation_mismatch track=\(passage.physicalTrackID)",
                timestamp: emission.event.frameTimestampUtc
            )
            return
        }
        guard let frameSpeedKmh = emission.frameSpeedKmh,
              frameSpeedKmh.isFinite,
              frameSpeedKmh >= 1 else {
            appendTSRLog(
                "passage_activation=rejected reason=vehicle_not_moving track=\(passage.physicalTrackID)",
                timestamp: emission.event.frameTimestampUtc
            )
            return
        }
        guard passage.isCompatibleWithLatestRoadScope(
            trafficSignFrameContextIsCurrent ? latestTrafficSignDetectionContext : nil,
            coordinate: currentCoordinateForTrafficSignEvaluation,
            timestamp: emission.event.frameTimestampUtc
        ) else {
            noteTrafficSignDebugIssue(
                issue: "generation_session_context_mismatch",
                reason: "passage_road_scope_rejected",
                detail: "track=\(passage.physicalTrackID) current_way=\(latestTrafficSignDetectionContext?.wayId ?? "none")"
            )
            appendTSRLog(
                "passage_activation=rejected reason=latest_road_scope_incompatible track=\(passage.physicalTrackID)",
                timestamp: emission.event.frameTimestampUtc
            )
            return
        }

        if passage.isUnconditional && passage.permitsApplicability() {
            switch passage.action {
            case .cityEntry, .cityExit, .maximumSpeedEnd, .allRestrictionsEnd:
                clearActiveLocalSpeedCorrection()
            default: break
            }
        }
        let commit = trafficSignEffectiveLimitResolver.commit(
            passage,
            base: currentBaseEffectiveSpeedLimitState(),
            fallbackSpeedLimitAfterEnd: speedLimitFallbackAfterEnd(action: passage.action)
        )
        guard commit.applied else {
            appendTSRLog(
                "passage_activation=review_only reason=\(commit.persistence.reason) track=\(passage.physicalTrackID)",
                timestamp: emission.event.frameTimestampUtc
            )
            persistTrafficSignPassage(
                passage,
                decision: commit.persistence,
                expectedToken: trafficSignGenerationToken
            )
            return
        }
        switch passage.action {
        case .cityEntry, .cityExit, .maximumSpeedEnd, .allRestrictionsEnd,
             .zoneEnd, .pedestrianZoneEnd, .motorwayExit, .motorroadExit:
            trafficSignDisplayState.invalidate(at:emission.event.frameTimestampUtc)
            trafficSignPictogram=trafficSignDisplayState.sign
            if inventorySecondaryDisplay.replacedByCamera(at:emission.event.frameTimestampUtc) {
                secondaryDisplayChangeReason="applicable_end_or_town"
                inventorySecondarySign=inventorySecondaryDisplay.sign
            }
        default: break
        }
        applySpeedReferenceBoundary(for: passage)
        // Passage ownership replaces the frame preview. It must not resurrect
        // the same reading after the durable camera assertion expires.
        if trafficSignOverridePolicy.activeOverride?.trackId == passage.physicalTrackID {
            trafficSignOverridePolicy.clear()
        }
        if passage.action.isSpeedLimitEnd {
            let recent = pendingTrafficSignEndDisplay.flatMap {
                abs(passage.lastSeenTimestampUTC.timeIntervalSince($0.timestamp)) <= 0.25 ? $0.classID : nil
            }
            showTrafficSignEndOverlay(
                trafficSignPresentationCatalog?.endSign(for: passage.action, recognizedClassID: recent))
            pendingTrafficSignEndDisplay = nil
        }
        visionDismissalFreshTrack = "\(trafficSignRecorderGeneration)|\(passage.physicalTrackID)"
        let effective = trafficSignEffectiveLimitResolver.resolve(
            base: currentBaseEffectiveSpeedLimitState(),
            currentContext: latestTrafficSignDetectionContext,
            currentCoordinate: currentCoordinateForTrafficSignEvaluation,
            timestamp: emission.event.frameTimestampUtc
        )
        publishEffectiveSpeedLimitState(effective)
        publishLegacyTrafficSignOverride(from: effective)
        maybeProvideTrafficSignFeedback(for: passage, state: effective)
        persistTrafficSignPassage(
            passage,
            decision: commit.persistence,
            expectedToken: trafficSignGenerationToken
        )
        appendLookupEvent(
            "tsr-passage action=\(passage.action.stableKey) boundary_way=\(passage.passageBoundaryContext?.wayId ?? "unmatched") activation_way=\(passage.activationContext.wayId) effective_source=\(effective.source.rawValue) effective=\(effective.value.speedKmh.map(String.init) ?? "non_numeric")"
        )
        appendTSRLog(
            "passage_activation=applied reason=\(commit.persistence.reason) track=\(passage.physicalTrackID) effective_source=\(effective.source.rawValue) effective_kmh=\(effective.value.speedKmh.map(String.init) ?? "non_numeric")",
            timestamp: emission.event.frameTimestampUtc
        )
        maybeNotifyDrivingBanWarning()
        maybeSpeakOverspeedWarning()
    }

    private func persistTrafficSignPassage(
        _ passage: TrafficSignPassageEvent,
        decision: TrafficSignPassagePersistenceDecision,
        expectedToken: TrafficSignGenerationToken
    ) {
        guard !blocksUnverifiedOCRParent(passage.physicalTrackID),
              !blocksUnverifiedOCRParent(passage.applicabilityDecision?.trackId),
              let permit = trafficSignWriteGate.permit(for: expectedToken) else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.blocksUnverifiedOCRParent(passage.physicalTrackID),
                  !self.blocksUnverifiedOCRParent(passage.applicabilityDecision?.trackId) else { return }
            do {
                let result = try await localObservationStore.recordComputerVisionPassageIfNeeded(
                    event: passage,
                    decision: decision,
                    writePermit: permit
                )
                guard Self.trafficSignPersistenceContinuationIsCurrent(
                    expectedToken: expectedToken,
                    activeToken: trafficSignGenerationToken,
                    mutationEnabled: trafficSignMutationIsEnabled
                ) else { return }
                guard result.decision != .staleGeneration else { return }
                if result.decision == .inserted {
                    localObservationStatus = "Kamera-Beobachtung lokal gespeichert."
                }
                await refreshLocalObservations()
            } catch {
                guard Self.trafficSignPersistenceContinuationIsCurrent(
                    expectedToken: expectedToken,
                    activeToken: trafficSignGenerationToken,
                    mutationEnabled: trafficSignMutationIsEnabled
                ) else { return }
                localObservationStatus = "Kamera-Beobachtung konnte nicht gespeichert werden: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    private func maybeProvideTrafficSignFeedback(
        for passage: TrafficSignPassageEvent,
        state: EffectiveSpeedLimitState
    ) {
        maybeProvideTrafficSignFeedback(trackID:passage.physicalTrackID,context:passage.activationContext,
            timestamp:passage.passageBoundaryTimestampUTC,firstSeen:passage.firstSeenTimestampUTC,lastSeen:passage.lastSeenTimestampUTC,state:state)
    }
    private func maybeProvideTrafficSignFeedback(trackID:String,context:TrafficSignDetectionContext,
        timestamp:Date,firstSeen:Date,lastSeen:Date,state:EffectiveSpeedLimitState) {
        guard trafficSignFeedbackMode != .silent,
              state.source == .camera,
              case .numeric(let speedKmh) = state.value,
              !isInSpeedCaptureMode,
              !isVisionDismissalListening,
              trafficSignFeedbackGate.shouldEmit(
                  trackID: trackID,
                  speedKmh: speedKmh,
                  context: context,
                  timestamp: timestamp
              ) else { return }

        switch trafficSignFeedbackMode {
        case .spokenSpeed, .spokenSpeedAndSigns:
            prepareSpeechPlaybackAudioSession()
            let format = NSLocalizedString("tsr.feedback.spoken_speed_format", comment: "")
            var phrase = String(format: format, locale: Locale.current, speedKmh)
            if trafficSignFeedbackMode == .spokenSpeedAndSigns,
               let observation = trafficSignSupplementaryText,
               TrafficSignSupplementaryPresentation.matchesNumeric(
                observation, displayedSpeedKmh: speedKmh, cameraEvidence: true, now: Date()),
               observation.firstSeenAt <= lastSeen,
               observation.observedAt >= firstSeen,
               let signLanguage = TrafficSignOCRLanguageContext.speechLanguage(for: observation.rawText ?? observation.text ?? ""),
               signLanguage.prefix(2) == Self.trafficSignSpeechLanguageIdentifier().prefix(2) {
                phrase += ", " + TrafficSignSupplementaryPresentation.spokenPhrase(
                    for: observation, languageIdentifier: signLanguage)
                supplementaryTrafficSignSpeechGate.recordSpoken(
                    classID: TrafficSignSupplementaryPresentation.speechKey(for: observation),
                    observedAt: observation.observedAt, now: Date())
            }
            let utterance = AVSpeechUtterance(string: phrase)
            utterance.voice = AVSpeechSynthesisVoice(
                language: Self.trafficSignSpeechLanguageIdentifier()
            ) ?? AVSpeechSynthesisVoice(language: "en")
            utterance.rate = 0.48
            // The latest confirmed speed outranks secondary signs and replaces
            // old speech rather than building a stale driving-instruction queue.
            stopSpeechImmediately()
            trafficSignSpeechUtterance = utterance
            trafficSignSpeechIsSecondary = false
            lastSpokenTrafficSignSpeed = speedKmh
            lastSpokenTrafficSignSpeedAt = Date()
            speakTrackedUtterance(utterance)
        case .sound:
            captureConfirmationTonePlayer.play()
        case .silent:
            break
        }
    }

    private func maybeSpeakSecondaryTrafficSign(from emission: TrafficSignRuntimeEmission) {
        guard trafficSignFeedbackMode == .spokenSpeedAndSigns,
              trafficSignPictogramEnabled, trafficSignProcessingIsEnabled,
              appScreenshotState == nil, emission.event.source == .liveFrame,
              let observation = emission.displayObservation, !observation.affectsSpeed,
              let sign = trafficSignPictogram, sign.classID == observation.classID,
              let phrase = sign.spokenPhrase(language: Self.trafficSignSpeechLanguageIdentifier()),
              let voice = AVSpeechSynthesisVoice(language: Self.trafficSignSpeechLanguageIdentifier()),
              secondaryTrafficSignSpeechGate.shouldEmit(
                  classID: sign.classID, observedAt: observation.timestamp, now: Date(),
                  canSpeak: emission.frameSpeedKmh.map { $0.isFinite && $0 >= 1 } == true
                      && !isInSpeedCaptureMode && !isVisionDismissalListening
                      && visionDismissalVoiceTask == nil && !speechSynthesizer.isSpeaking
                      && activeSpeechUtteranceID == nil
              ) else { return }
        var spokenPhrase = phrase
        if let supplementary = trafficSignSupplementaryText,
           TrafficSignSupplementaryPresentation.matchesPictogram(supplementary, classID: sign.classID, now: Date()),
           let signLanguage = TrafficSignOCRLanguageContext.speechLanguage(for: supplementary.rawText ?? supplementary.text ?? ""),
           signLanguage.prefix(2) == Self.trafficSignSpeechLanguageIdentifier().prefix(2) {
            spokenPhrase += ", " + TrafficSignSupplementaryPresentation.spokenPhrase(
                for: supplementary, languageIdentifier: signLanguage)
            supplementaryTrafficSignSpeechGate.recordSpoken(
                classID: TrafficSignSupplementaryPresentation.speechKey(for: supplementary),
                observedAt: supplementary.observedAt, now: Date())
        }
        let utterance = AVSpeechUtterance(string: spokenPhrase)
        utterance.voice = voice
        utterance.rate = 0.48
        prepareSpeechPlaybackAudioSession()
        trafficSignSpeechUtterance = utterance
        trafficSignSpeechIsSecondary = true
        speakTrackedUtterance(utterance)
    }

    private func acceptTrafficSignSupplementaryText(from emission: TrafficSignRuntimeEmission) {
        guard let observation = emission.ocrAnnotation, observation.readStatus == .read,
              observation.text != nil else {
            let candidate = emission.event.candidate
            let numeric = trafficSignSupplementaryText?.primarySpeedKmh != nil
            let classID = emission.ocrAnnotation?.primaryClassID ?? (numeric
                ? candidate?.rawClassId ?? emission.displayObservation?.classID
                : emission.displayObservation?.classID ?? candidate?.rawClassId)
            let speed: Int?
            if let annotation = emission.ocrAnnotation {
                speed = annotation.primarySpeedKmh
            } else if let candidate, classID == candidate.rawClassId {
                speed = candidate.value
            } else {
                speed = trafficSignSupplementaryText?.primarySpeedKmh
            }
            let physicalID = emission.ocrAnnotation?.physicalSignID ?? (numeric
                ? emission.event.applicabilityDecision?.trackId ?? candidate?.trackId : nil)
            guard let retained = TrafficSignSupplementaryPresentation.retainedAnnotation(
                trafficSignSupplementaryText, primaryClassID: classID, primarySpeedKmh: speed,
                physicalSignID: physicalID, evidenceAt: emission.event.frameTimestampUtc, now: Date()) else {
                resetTrafficSignSupplementaryText(resetSpeechGate: false, resetPrimarySpeech: false)
                return
            }
            presentTrafficSignSupplementaryText(retained)
            return
        }
        guard TrafficSignSupplementaryPresentation.isFresh(observation, at: Date()),
              observation.primaryClassID == emission.event.candidate?.rawClassId ||
                observation.primaryClassID == emission.displayObservation?.classID else {
            resetTrafficSignSupplementaryText(resetSpeechGate: false, resetPrimarySpeech: false)
            return
        }
        presentTrafficSignSupplementaryText(observation)
    }

    private func presentTrafficSignSupplementaryText(_ observation: TrafficSignSupplementaryOCRAnnotation) {
        retainedTrafficSignSupplementaryText = TrafficSignSupplementaryPresentation.retainedForDisplay(
            retainedTrafficSignSupplementaryText, primaryClassID: observation.primaryClassID,
            read: observation, now: Date())
        guard trafficSignSupplementaryText != observation else { return }
        trafficSignSupplementaryText = observation
        trafficSignSupplementaryExpiryTask?.cancel()
        let delay = max(0, 3 - Date().timeIntervalSince(observation.observedAt))
        trafficSignSupplementaryExpiryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            guard let self, self.trafficSignSupplementaryText == observation else { return }
            self.trafficSignSupplementaryText = nil
            self.trafficSignSupplementaryExpiryTask = nil
        }
    }

    private func resetTrafficSignSupplementaryText(resetSpeechGate: Bool = true, resetPrimarySpeech: Bool = true) {
        trafficSignSupplementaryExpiryTask?.cancel()
        trafficSignSupplementaryExpiryTask = nil
        trafficSignSupplementaryText = nil
        trafficSignPendingSpeedKmh = nil
        if resetPrimarySpeech { lastSpokenTrafficSignSpeed = nil }
        if resetSpeechGate { supplementaryTrafficSignSpeechGate.reset() }
    }

    /// A late OCR result may follow a completed sign announcement while it is
    /// still fresh. It never queues behind a capture prompt or another speaker.
    private func maybeSpeakTrafficSignSupplementaryText() {
        guard let observation = trafficSignSupplementaryText else { return }
        func logDecision(_ reason: String) {
            let signature = "\(observation.physicalSignID):\(observation.text ?? ""):\(reason)"
            guard signature != lastSupplementarySpeechDiagnostic else { return }
            lastSupplementarySpeechDiagnostic = signature
            appendTSRLog("supplementary_speech decision=\(reason) class=\(observation.primaryClassID) track=\(observation.physicalSignID) frame=\(observation.frameID) mode=\(trafficSignFeedbackMode.rawValue)")
        }
        guard trafficSignFeedbackMode == .spokenSpeedAndSigns,
              trafficSignProcessingIsEnabled, appScreenshotState == nil,
              !isInSpeedCaptureMode, !isVisionDismissalListening,
              visionDismissalVoiceTask == nil, !speechSynthesizer.isSpeaking,
              activeSpeechUtteranceID == nil, currentSpeedKmh.isFinite, currentSpeedKmh >= 1,
              TrafficSignSupplementaryPresentation.isFresh(observation, at: Date()) else {
            logDecision("mode_motion_capture_freshness_or_audio_gate")
            return
        }
        let matchesNumeric = TrafficSignSupplementaryPresentation.matchesNumeric(
            observation, displayedSpeedKmh: speedLimitKmh,
            cameraEvidence: effectiveSpeedLimitState.source == .camera || effectiveSpeedLimitState.hasCameraEvidenceMarker,
            now: Date()) && lastSpokenTrafficSignSpeed == observation.primarySpeedKmh
            && lastSpokenTrafficSignSpeedAt >= observation.firstSeenAt
        let matchesPictogram = trafficSignPictogramEnabled && TrafficSignSupplementaryPresentation.matchesPictogram(
            observation, classID: trafficSignPictogram?.classID, now: Date())
        guard matchesNumeric || matchesPictogram else {
            logDecision("not_visible_or_primary_feedback_pending")
            return
        }
        guard
              let signLanguage = TrafficSignOCRLanguageContext.speechLanguage(for: observation.rawText ?? observation.text ?? ""),
              let voice = AVSpeechSynthesisVoice(language: signLanguage),
              voice.language.prefix(2) == signLanguage.prefix(2),
              supplementaryTrafficSignSpeechGate.shouldEmit(
                classID: TrafficSignSupplementaryPresentation.speechKey(for: observation),
                observedAt: observation.observedAt, now: Date(), canSpeak: true) else {
            logDecision("language_voice_or_dedup_gate")
            return
        }
        let utterance = AVSpeechUtterance(string: TrafficSignSupplementaryPresentation.spokenPhrase(
            for: observation, languageIdentifier: signLanguage))
        utterance.voice = voice
        utterance.rate = 0.48
        prepareSpeechPlaybackAudioSession()
        trafficSignSpeechUtterance = utterance
        trafficSignSpeechIsSecondary = true
        logDecision("submitted")
        speakTrackedUtterance(utterance)
    }

    private func speakTrackedUtterance(_ utterance: AVSpeechUtterance) {
        // AVSpeechSynthesizer may not report isSpeaking until the next run-loop
        // turn. Track every app utterance so lower-priority speech cannot queue.
        activeSpeechUtteranceID = ObjectIdentifier(utterance)
        appendTSRLog("speech_playback state=submitted secondary=\(trafficSignSpeechIsSecondary)")
        speechSynthesizer.speak(utterance)
    }

    private func stopSpeechImmediately() {
        activeSpeechUtteranceID = nil
        trafficSignSpeechUtterance = nil
        trafficSignSpeechIsSecondary = false
        speechSynthesizer.stopSpeaking(at: .immediate)
    }

    private func cancelTrafficSignSpeech(secondaryOnly: Bool = false) {
        guard trafficSignSpeechUtterance != nil,
              !secondaryOnly || trafficSignSpeechIsSecondary else { return }
        trafficSignSpeechUtterance = nil
        trafficSignSpeechIsSecondary = false
        stopSpeechImmediately()
    }

    private func logTrafficSignRuntimeEmission(_ emission: TrafficSignRuntimeEmission) {
        if let path = emission.roadPathDiagnostic { appendTSRLog("tsr_path_evidence_v1=\(path)", timestamp: emission.event.frameTimestampUtc) }
        if let diagnostic = emission.applicabilityDiagnostic,
           let data = try? JSONEncoder().encode(diagnostic), let json = String(data: data, encoding: .utf8) {
            appendTSRLog("tsr_applicability_v1=\(json)", timestamp: emission.event.frameTimestampUtc)
        }
        let event = emission.event
        let context = event.roadContext
        let shadowEvent = emission.shadowEventV2
        let captureID = shadowEvent?.diagnosticCapture.captureId
        let shadowSpeedKmh = shadowEvent?.assemblies.lazy.compactMap { assembly in
            switch assembly.primary.semantic.kind {
            case .maximumSpeed, .zoneStart:
                return assembly.primary.semantic.value
            case .maximumSpeedEnd, .zoneEnd, .restrictionEnd, .unknown:
                return nil
            }
        }.first
        let baseSpeedKmh = currentBaseEffectiveSpeedLimitState().value.speedKmh
        let shadowComparison: String
        if shadowEvent?.state == .confirmed,
           shadowEvent?.roadContext?.travelDirection != .unknown,
           let shadowSpeedKmh,
           let baseSpeedKmh {
            shadowComparison = shadowSpeedKmh == baseSpeedKmh ? "match" : "differs"
        } else {
            shadowComparison = "not_evaluable"
        }
        let passageLog = Self.trafficSignPassageLogValue(emission.passageUpdate)
        let candidateSpeed = event.candidate?.value.map { String($0) } ?? "none"
        let trackID = event.candidate?.trackId ?? "none"
        let shadowState = shadowEvent?.state.rawValue ?? "none"
        let shadowSpeed = shadowSpeedKmh.map { String($0) } ?? "none"
        let passageSignature = passageLog.signature
        let logComponents: [String] = [
            event.state.rawValue,
            candidateSpeed,
            trackID,
            shadowState,
            shadowSpeed,
            shadowComparison,
            captureID ?? "none",
            passageSignature,
        ]
        let logSignature = logComponents.joined(separator: ":")
        let now = Date()
        let minimumInterval: TimeInterval = event.state == .noRecognition ? 30 : 2
        guard logSignature != lastTrafficSignConsoleLogSignature
                || now.timeIntervalSince(lastTrafficSignConsoleLogAt) >= minimumInterval else {
            return
        }
        lastTrafficSignConsoleLogSignature = logSignature
        lastTrafficSignConsoleLogAt = now

        let timestamp = Self.trafficSignTimestamp(event.frameTimestampUtc)
        let eventID = emission.shadowEventV2?.eventId ?? "legacy"
        let speedText = event.candidate?.value.map(String.init) ?? "none"
        let confidenceText = event.candidate.map {
            String(format: "%.4f", $0.calibratedConfidence ?? $0.rawScore)
        } ?? "none"
        let wayID = context?.wayId ?? "none"
        let latitude = context.map { String(format: "%.6f", $0.latitude) } ?? "none"
        let longitude = context.map { String(format: "%.6f", $0.longitude) } ?? "none"
        let heading = context.map { String(format: "%.1f", $0.headingDegrees) } ?? "none"
        let direction = context?.travelDirection.rawValue ?? "none"
        let restrictionCount = event.candidate?.restrictions.count ?? 0
        let captureSessionID = emission.captureSessionId
        let imageReference: String
        let qaLogReference: String
        if emission.shadowEventV2 != nil, let captureSessionID {
            qaLogReference = "YouSpeed/TrafficSignQA/v2/\(captureSessionID)/events.ndjson"
            if let captureID {
                imageReference = "YouSpeed/TrafficSignQA/v2/\(captureSessionID)/captures/\(captureID).jpg"
            } else {
                imageReference = "none"
            }
        } else {
            qaLogReference = "none"
            imageReference = "none"
        }
        let latency = String(format: "%.1f", event.latencyMs)
        let baseSpeed = baseSpeedKmh.map(String.init) ?? "none"
        let line = "timestamp=\(timestamp) event_id=\(eventID) source=\(event.source.rawValue) state=\(event.state.rawValue) speed_kmh=\(speedText) confidence=\(confidenceText) track=\(trackID) restrictions=\(restrictionCount) way=\(wayID) lat=\(latitude) lon=\(longitude) heading=\(heading) direction=\(direction) passage=\(passageLog.value) shadow_state=\(shadowState) shadow_speed_kmh=\(shadowSpeed) base_speed_kmh=\(baseSpeed) shadow_comparison=\(shadowComparison) latency_ms=\(latency) qa_log=\(qaLogReference) image=\(imageReference)"
        appendTSRLogLine(line)
    }

    private static func trafficSignPassageLogValue(
        _ update: TrafficSignPassageFinalizerUpdate
    ) -> (value: String, signature: String) {
        switch update {
        case .idle:
            return ("idle", "idle")
        case .tracking(let support, let frames):
            return (
                "tracking,frames:\(frames),support:\(String(format: "%.4f", support))",
                "tracking"
            )
        case .armed(let support, let frames):
            return (
                "armed,frames:\(frames),support:\(String(format: "%.4f", support))",
                "armed"
            )
        case .lossPending(let timestamp, let negativeFrames):
            return (
                "loss_pending,negative_frames:\(negativeFrames),boundary:\(trafficSignTimestamp(timestamp))",
                "loss_pending"
            )
        case .discarded(let reason):
            return ("discarded,reason:\(reason)", "discarded:\(reason)")
        case .committed(let passage):
            return (
                "committed,action:\(passage.action.stableKey),track:\(passage.physicalTrackID)",
                "committed:\(passage.finalizedEventID)"
            )
        }
    }

    private static func trafficSignTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    private static func trafficSignSpeechLanguageIdentifier() -> String {
        let appLanguage = Bundle.main.preferredLocalizations.first
            ?? Locale.preferredLanguages.first
            ?? "en"
        let languageCode = appLanguage
            .split(separator: "-", maxSplits: 1)
            .first
            .map(String.init)
            ?? appLanguage
        return Locale.preferredLanguages.first {
            $0 == languageCode || $0.hasPrefix("\(languageCode)-")
        } ?? appLanguage
    }

    private func prepareSpeechPlaybackAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .ambient,
            mode: .default,
            options: [.duckOthers]
        )
        try? session.setActive(true)
    }

    private func publishTrafficSignRecognitionState(
        for event: TrafficSignRecognitionEvent
    ) {
        trafficSignRecognitionLastEvent = event
        switch event.state {
        case .noRecognition:
            trafficSignRecognitionState = .noRecognition
        case .provisional:
            if let value = event.candidate?.value {
                trafficSignRecognitionState = .provisional(value)
            } else {
                trafficSignRecognitionState = .unknown
            }
        case .confirmed:
            if let value = event.candidate?.value {
                trafficSignRecognitionState = .confirmed(value)
            } else {
                trafficSignRecognitionState = .unknown
            }
        case .unknown:
            trafficSignRecognitionState = .unknown
        case .unavailable:
            trafficSignRecognitionState = .unavailable
        }
    }

    private func resetTrafficSignPictogram(resetSpeechGate: Bool = true, resetSupplementaryText: Bool = true,
                                         preserveDisplay: Bool = false) {
        if !preserveDisplay { retainedTrafficSignSupplementaryText = nil }
        // A map-context change does not mean a continuously visible sign vanished.
        if resetSpeechGate { secondaryTrafficSignSpeechGate.reset() }
        if resetSupplementaryText || trafficSignSupplementaryText?.primarySpeedKmh == nil {
            resetTrafficSignSupplementaryText(resetSpeechGate: resetSpeechGate)
        }
        cancelTrafficSignSpeech(secondaryOnly: true)
        pendingTrafficSignEndDisplay = nil
        if !preserveDisplay {
            cameraSecondaryExpiryTask?.cancel()
            cameraSecondaryExpiryTask = nil
            cameraSecondaryDeadline = nil
            cameraSecondaryExpired = false
            cameraSecondaryDisplayWindow = SecondarySignDisplayWindow()
            trafficSignDisplayState.reset()
            trafficSignPictogram = nil
            if CameraSignPresentationProvenance.enabled { secondarySignProbe.select(identity: nil, candidate: nil) }
        }
        trafficSignEndOverlayTask?.cancel()
        trafficSignEndOverlayTask = nil
        trafficSignEndOverlayGeneration &+= 1
        trafficSignEndOverlayVisible = false
        trafficSignEndPictogram = nil
    }

    private func showTrafficSignEndOverlay(_ sign: TrafficSignPresentationCatalog.Sign?) {
        // Passage/end rendering may be triggered after its last exposure; do not borrow the latest frame.
        logSignProbeSource(surface: "primary_sign", identity: "end_overlay:\(sign?.classID ?? "unknown")", origin: nil)
        trafficSignEndPictogram = sign
        trafficSignEndOverlayGeneration &+= 1
        let generation = trafficSignEndOverlayGeneration
        trafficSignEndOverlayTask?.cancel()
        trafficSignEndOverlayVisible = true
        trafficSignEndOverlayTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.trafficSignEndOverlayDurationNanos)
            } catch {
                return
            }
            guard let self, self.trafficSignEndOverlayGeneration == generation else { return }
            self.trafficSignEndOverlayVisible = false
            self.trafficSignEndPictogram = nil
            self.trafficSignEndOverlayTask = nil
        }
    }

    /// Changes only the Dashcam consumer. The shared camera session, elapsed
    /// drive time, TSR, and Panoramax capture stay untouched.
    @discardableResult
    func toggleDriveRecorderDashcam() -> Bool {
        if driveInteractionGate.didFinalizeForCurrentAction { return true }
        guard canToggleDriveRecorderModules,
              !driveRecorderDashcamTransitioning,
              let driveCaptureCoordinator else { return false }

        if driveRecorderDashcamActive {
            dashcamRecordingEnabled = false
            if !driveRecorderPanoramaxActive && !driveRecorderTrafficSignRecognitionActive {
                driveCaptureCoordinator.stop()
                return true
            }
            guard driveCaptureCoordinator.setDashcamEnabledDuringRecording(false) else {
                dashcamRecordingEnabled = true
                return false
            }
            return true
        }

        guard driveCaptureCoordinator.setDashcamEnabledDuringRecording(true) else {
            return false
        }
        dashcamRecordingEnabled = true
        syncDriveRecorderState()
        return true
    }

    /// Changes only the model-backed TSR consumer. If its bundled runtime is
    /// still loading, the selection is retained and attached when ready.
    @discardableResult
    func toggleDriveRecorderTrafficSignRecognition() -> Bool {
        guard canToggleDriveRecorderModules,
              let driveCaptureCoordinator else { return false }

        if !cameraTSRDaylightAllowed && !isScreenshotMode {
            // Preserve the selection for sunrise while keeping the consumer paused.
            trafficSignRecognitionEnabled.toggle()
            syncDriveRecorderState()
            return true
        }

        if driveRecorderTrafficSignRecognitionActive {
            trafficSignRecognitionEnabled = false
            if !driveRecorderPanoramaxActive
                && !driveRecorderDashcamActive
                && !driveRecorderDashcamTransitioning {
                driveCaptureCoordinator.stop()
                return true
            }
            guard driveCaptureCoordinator.setTrafficSignRecognitionEnabledDuringRecording(false) else {
                trafficSignRecognitionEnabled = true
                return false
            }
            return true
        }

        if !driveRecorderTrafficSignRecognitionAvailable {
            prepareTrafficSignRecognitionRuntime()
            if trafficSignRecognitionEnabled {
                trafficSignRecognitionEnabled = false
                syncDriveRecorderState()
                return true
            }
            // Preserve an explicit selection while remaining honest about the
            // missing model. The chip shows selected + unavailable, and the
            // recorder continues with its other consumers.
            trafficSignRecognitionEnabled = true
            _ = driveCaptureCoordinator.setTrafficSignRecognitionEnabledDuringRecording(true)
            syncDriveRecorderState()
            return false
        }

        guard driveCaptureCoordinator.setTrafficSignRecognitionEnabledDuringRecording(true) else {
            return false
        }
        trafficSignRecognitionEnabled = true
        syncDriveRecorderState()
        return true
    }

    private func applyPanoramaxConfiguration() {
        let cadence = PanoramaxCadenceConfiguration(
            distanceMeters: panoramaxMinimumDistanceMeters,
            fallbackInterval: panoramaxMinimumIntervalSeconds,
            maxLocationAge: 10,
            maxAccuracyMeters: 50,
            triggerMode: panoramaxTriggerMode, recognizedSignsOnly: panoramaxRecognizedSignsOnly,
            inventorySignsOnly: panoramaxInventorySignsOnly
        )
        driveCaptureCoordinator?.updatePanoramaxConfiguration(
            cadence,
            storageLimitBytes: panoramaxUnlimitedStorage ? nil : Int64(panoramaxStorageLimitMB * 1_000_000)
        )
    }

    private func syncDriveRecorderState() {
        let previousState = driveRecorderState
        let previousCaptureState = previousDriveCaptureState
        let previousCapturePurpose = previousDriveCapturePurpose
        let previousDashcamURL = dashcamFileURL
        let previousDashcamActive = driveRecorderDashcamActive
        let previousTrafficSignActive = driveRecorderTrafficSignRecognitionActive
        let captureState = driveCaptureCoordinator?.state ?? .failed
        let capturePurpose = driveCaptureCoordinator?.sessionPurpose
        previousDriveCaptureState = captureState
        previousDriveCapturePurpose = capturePurpose
        driveRecorderState = DriveRecorderPolicy.presentedRecorderState(
            captureState: captureState,
            purpose: capturePurpose,
            driveStartPending: driveRecorderStartPending
        )
        driveRecorderStartedAt = capturePurpose == .driveRecording
            ? driveCaptureCoordinator?.startedAt
            : nil
        dashcamFileURL = driveCaptureCoordinator?.dashcamFileURL
        driveRecorderDashcamActive = driveCaptureCoordinator?.isDashcamModuleActive ?? false
        driveRecorderDashcamTransitioning = driveCaptureCoordinator?.dashcamTransitionInFlight ?? false
        driveRecorderDashcamAvailable = driveCaptureCoordinator?.isDashcamOutputAvailable ?? false
        driveRecorderTrafficSignRecognitionActive = driveCaptureCoordinator?.isTrafficSignRecognitionModuleActive ?? false
        driveRecorderTrafficSignRecognitionAvailable = driveCaptureCoordinator?.isTrafficSignRecognitionOutputAvailable ?? false
        driveRecorderPanoramaxActive = driveCaptureCoordinator?.isPanoramaxModuleActive ?? false
        signCollection.cameraChanged(active: driveRecorderTrafficSignRecognitionActive)
        refreshLaneDetectionActivity()
        // The model may finish loading while camera permission/session setup is
        // still in progress. Honor the persisted chip selection as soon as the
        // coordinator reaches recording instead of requiring a second tap.
        if captureState == .recording,
           capturePurpose != .calibration,
           capturePurpose == .driveRecording || trafficSignRecognitionIndependentEnabled,
           trafficSignRecognitionEnabled, cameraTSRDaylightAllowed,
           trafficSignRuntime != nil,
           !driveRecorderTrafficSignRecognitionActive,
           driveRecorderTrafficSignRecognitionAvailable,
           driveCaptureCoordinator?.setTrafficSignRecognitionEnabledDuringRecording(true) == true {
            // The coordinator notification re-enters this method with its
            // active state already committed; let that pass publish the rest.
            return
        }
        if previousTrafficSignActive != driveRecorderTrafficSignRecognitionActive
            || ((previousCaptureState == .recording) != (captureState == .recording)
                && previousCapturePurpose != .calibration && capturePurpose != .calibration) {
            cancelVisionDismissalVoice()
            resetTrafficSignPictogram(preserveDisplay: true)
            trafficSignRecorderGeneration &+= 1
            trafficSignFeedbackGate.reset()
            lastTrafficSignConsoleLogSignature = nil
            lastTrafficSignConsoleLogAt = .distantPast
            updateTrafficSignWriteGate()
            refreshTrafficSignFrameSnapshot()
        }
        if previousDashcamActive != driveRecorderDashcamActive {
            refreshTrafficSignFrameSnapshot()
        }
        if !trafficSignRecognitionEnabled {
            trafficSignRecognitionState = .disabled
        } else if driveRecorderTrafficSignRecognitionActive,
                  trafficSignRecognitionState == .unavailable {
            trafficSignRecognitionUnavailableDetail = ""
            trafficSignRecognitionState = .noRecognition
        } else if trafficSignRuntime == nil {
            trafficSignRecognitionState = .unavailable
        } else if captureState == .recording,
                  !driveRecorderTrafficSignRecognitionActive {
            trafficSignRecognitionState = .unavailable
            if trafficSignRecognitionUnavailableDetail.isEmpty {
                trafficSignRecognitionUnavailableDetail =
                    "The TSR camera output is unavailable for this recording configuration."
            }
        } else if trafficSignRecognitionState == .unavailable {
            trafficSignRecognitionState = .noRecognition
        }
        panoramaxCaptureState = driveRecorderPanoramaxActive ? captureState : .disabled
        panoramaxCaptureCount = driveCaptureCoordinator?.capturedImageCount ?? 0
        drivingPhotoCaptureFailed = driveCaptureCoordinator?.manualPhotoCaptureFailed ?? false
        panoramaxLastCaptureAt = driveCaptureCoordinator?.lastCaptureAt
        panoramaxLastCaptureDetail = driveCaptureCoordinator?.lastCaptureDetail ?? "Panoramax-Speicher nicht verfuegbar"
        panoramaxLastAccuracyMeters = driveCaptureCoordinator?.lastAccuracyMeters
        if previousState != driveRecorderState, canProcessPanoramaxUploads {
            refreshPanoramaxBatches()
        }
        let trafficSignSessionEnded = previousCaptureState == .recording
            && previousCapturePurpose != .calibration && captureState != .recording
        let trafficSignModuleBecameInactive = previousTrafficSignActive
            && !driveRecorderTrafficSignRecognitionActive
        if trafficSignSessionEnded
            || trafficSignModuleBecameInactive
            || !trafficSignRecognitionEnabled {
            trafficSignBundleContextTracker.reset()
            trafficSignOverridePolicy.clear()
            trafficSignTraversalTracker.reset()
            trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState())
            trafficSignPassageUpdate = .idle
            trafficSignRecognitionActiveOverride = nil
            trafficSignRecognitionLastEvent = nil
            updateTrafficSignWriteGate()
            publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
            if !trafficSignRecognitionEnabled {
                trafficSignRecognitionState = .disabled
            } else if trafficSignRuntime == nil {
                trafficSignRecognitionState = .unavailable
            } else if captureState == .recording,
                      !driveRecorderTrafficSignRecognitionActive {
                // A selected runtime can still be rejected by the concrete
                // multi-output capture graph. Do not present that as an active
                // recognizer which merely found no sign.
                trafficSignRecognitionState = .unavailable
            } else {
                trafficSignRecognitionState = .noRecognition
            }
        }
        if previousState != driveRecorderState
            || previousDashcamURL != dashcamFileURL
            || previousDashcamActive != driveRecorderDashcamActive {
            refreshDashcamRecordings()
        }
        if driveRecorderStartPending,
           captureState != .preparing,
           captureState != .recording,
           captureState != .stopping {
            driveRecorderStartPending = false
            startDriveRecorder()
            return
        }
        if visualCalibrationActive, captureState == .disabled { ensureVisualCalibrationCamera() }
        else { reconcileAutomaticCapture() }
    }

    private func restoreBaseSpeedLimitPresentation() {
        speedLimitKmh = currentLocalCorrectionSpeedKmh ?? currentBundledSpeedLimitKmh
        speedLimitDisplayText = currentBaseSpeedLimitDisplayText
        isUnlimitedSpeedLimitActive = currentBaseUnlimitedSpeedLimitActive
        if let speedLimitKmh {
            lastKnownSpeedLimitKmh = speedLimitKmh
        }
    }

    func refreshDashcamRecordings() {
        dashcamRecordings = DriveCaptureCoordinator.listDashcamRecordings()
    }

    /// Trip deletion reuses the existing library maintenance executor. Active or remotely owned work is protected.
    func deleteTripJournalMedia(photoIDs: Set<String>, videoIDs: Set<String>) async -> TripJournalMediaDeletionResult {
        var report = TripJournalMediaDeletionResult()
        guard drivingControlsAllowed, !isDriveRecorderActive else {
            report.protected = photoIDs.count + videoIDs.count; return report
        }
        if let store = panoramaxQueueStore, canProcessPanoramaxUploads {
            let loaded = await PanoramaxQueueMaintenanceExecutor.shared.loadBatches(store: store)
            guard loaded.batchLoadSucceeded else { report.failed = photoIDs.count + videoIDs.count; return report }
            var deletable = [String: Set<String>](), found = Set<String>()
            for batch in loaded.batches {
                for item in batch.items where photoIDs.contains(item.metadata.captureID) {
                    found.insert(item.metadata.captureID)
                    let owned = [.capturing, .creatingUploadSet, .uploading, .processing].contains(batch.state)
                        || activePanoramaxUploadBatchIDs.contains(batch.batchID)
                        || item.state == .uploading || (item.state == .accepted && batch.state != .complete)
                    if owned { report.protected += 1 }
                    else { deletable[batch.batchID, default: []].insert(item.itemID) }
                }
            }
            report.unavailable += photoIDs.subtracting(found).count
            for (batchID, ids) in deletable { panoramaxLocalDeletionIntents.mark(batchID: batchID, itemIDs: ids) }
            let generation = nextPanoramaxBatchPublicationGeneration()
            let result = await PanoramaxQueueMaintenanceExecutor.shared.deleteItems(store: store, itemIDsByBatch: deletable)
            reconcilePanoramaxLocalDeletionIntents(deletable, result: result)
            applyPanoramaxMaintenanceResult(result, publicationGeneration: generation)
            report.removed += result.deletion.deletedItemIDs.count
            report.failed += result.deletion.failedRelativePaths.count
        } else { report.protected += photoIDs.count }
        let available = Set(DriveCaptureCoordinator.listDashcamRecordings().map(\.id))
        for id in videoIDs {
            if !available.contains(id) { report.unavailable += 1 }
            else if DriveCaptureCoordinator.deleteDashcamRecording(id: id) { report.removed += 1 }
            else { report.failed += 1 }
        }
        refreshDashcamRecordings()
        return report
    }

    func deleteDashcamRecording(_ recording: DashcamRecording) {
        guard !isDriveRecorderActive else { return }
        _ = DriveCaptureCoordinator.deleteDashcamRecording(id: recording.id)
        refreshDashcamRecordings()
    }

    func deleteDashcamRecordings(ids: Set<String>) {
        guard !isDriveRecorderActive, !ids.isEmpty else { return }
        for id in ids {
            _ = DriveCaptureCoordinator.deleteDashcamRecording(id: id)
        }
        refreshDashcamRecordings()
    }

    func refreshPanoramaxBatches() {
        guard let store = panoramaxQueueStore else {
            panoramaxBatches = []
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let publicationGeneration = nextPanoramaxBatchPublicationGeneration()
            let result = await PanoramaxQueueMaintenanceExecutor.shared.loadBatches(store: store)
            applyPanoramaxMaintenanceResult(
                result,
                publicationGeneration: publicationGeneration
            )
        }
    }

    var panoramaxGalleryItems: [(batch: PanoramaxBatchRecord, item: PanoramaxItemRecord)] {
        panoramaxBatches.flatMap { batch in batch.items.map { (batch: batch, item: $0) } }
            .sorted { $0.item.metadata.capturedAt > $1.item.metadata.capturedAt }
    }

    func panoramaxThumbnailURL(for item: PanoramaxItemRecord) -> URL? {
        panoramaxQueueStore?.thumbnailURL(for: item)
    }

    func panoramaxOriginalURL(for item: PanoramaxItemRecord) -> URL? {
        panoramaxQueueStore?.originalURL(for: item)
    }

    func setPanoramaxItemIncluded(batchID: String, itemID: String, included: Bool) {
        guard canProcessPanoramaxUploads,
              !activePanoramaxUploadBatchIDs.contains(batchID), let store = panoramaxQueueStore else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                    _ = try store.mutateBatch(batchID) { batch in
                        guard DriveRecorderPolicy.canEditPanoramaxSelection(in: batch.state),
                              let index = batch.items.firstIndex(where: { $0.itemID == itemID }),
                              DriveRecorderPolicy.canSelectPanoramaxItem(in: batch.items[index].state) else { return }
                        batch.items[index].state = included ? .included : .excluded
                    }
                }
                refreshPanoramaxBatches()
            } catch { panoramaxLastCaptureDetail = "Bildstatus konnte nicht gespeichert werden" }
        }
    }

    func togglePanoramaxFavorite(batchID: String, itemID: String) {
        guard canProcessPanoramaxUploads,
              !activePanoramaxUploadBatchIDs.contains(batchID), let store = panoramaxQueueStore else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                    _ = try store.mutateBatch(batchID) { batch in
                        guard let index = batch.items.firstIndex(where: { $0.itemID == itemID }) else { return }
                        batch.items[index].isFavorite.toggle()
                    }
                }
                refreshPanoramaxBatches()
            } catch { panoramaxLastCaptureDetail = "Favorit konnte nicht gespeichert werden" }
        }
    }

    private func enforcePanoramaxStorageLimit() {
        panoramaxStorageLimitGeneration &+= 1
        let storageGeneration = panoramaxStorageLimitGeneration
        panoramaxStorageLimitTask?.cancel()
        guard !panoramaxUnlimitedStorage, let store = panoramaxQueueStore else {
            panoramaxStorageLimitTask = nil
            return
        }
        let maxBytes = Int64(panoramaxStorageLimitMB * 1_000_000)
        panoramaxStorageLimitTask = Task { @MainActor [weak self] in
            // Slider updates arrive in bursts. Debounce them so a transient
            // lower value cannot evict images after the user chose a larger
            // limit or switched to unlimited storage.
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            guard let self,
                  storageGeneration == panoramaxStorageLimitGeneration,
                  !panoramaxUnlimitedStorage else { return }
            let publicationGeneration = nextPanoramaxBatchPublicationGeneration()
            let result = await PanoramaxQueueMaintenanceExecutor.shared.enforceStorageLimit(
                store: store,
                maxBytes: maxBytes
            )
            guard !Task.isCancelled,
                  storageGeneration == panoramaxStorageLimitGeneration else { return }
            applyPanoramaxMaintenanceResult(
                result,
                publicationGeneration: publicationGeneration
            )
            panoramaxStorageLimitTask = nil
        }
    }

    func deletePanoramaxItem(batchID: String, itemID: String) {
        guard canProcessPanoramaxUploads,
              let store = panoramaxQueueStore else { return }
        let itemIDs: Set<String> = [itemID]
        panoramaxLocalDeletionIntents.mark(batchID: batchID, itemIDs: itemIDs)
        cancelPanoramaxUploadForLocalDeletion(
            batchID: batchID,
            itemIDs: itemIDs,
            store: store
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let publicationGeneration = nextPanoramaxBatchPublicationGeneration()
            let result = await PanoramaxQueueMaintenanceExecutor.shared.deleteItems(
                store: store,
                itemIDsByBatch: [batchID: [itemID]]
            )
            reconcilePanoramaxLocalDeletionIntents(
                [batchID: itemIDs],
                result: result
            )
            applyPanoramaxMaintenanceResult(
                result,
                publicationGeneration: publicationGeneration
            )
        }
    }

    func deletePanoramaxSelections(_ selections: [(batchID: String, itemID: String)]) {
        guard canProcessPanoramaxUploads, let store = panoramaxQueueStore else { return }
        let selectionsByBatch = Dictionary(grouping: selections, by: { $0.batchID })
        let deletable = selectionsByBatch.reduce(into: [String: Set<String>]()) { result, entry in
            result[entry.key] = Set(entry.value.map(\.itemID))
        }
        guard !deletable.isEmpty else { return }
        for (batchID, itemIDs) in deletable {
            panoramaxLocalDeletionIntents.mark(batchID: batchID, itemIDs: itemIDs)
            cancelPanoramaxUploadForLocalDeletion(
                batchID: batchID,
                itemIDs: itemIDs,
                store: store
            )
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let publicationGeneration = nextPanoramaxBatchPublicationGeneration()
            let result = await PanoramaxQueueMaintenanceExecutor.shared.deleteItems(
                store: store,
                itemIDsByBatch: deletable
            )
            reconcilePanoramaxLocalDeletionIntents(deletable, result: result)
            applyPanoramaxMaintenanceResult(
                result,
                publicationGeneration: publicationGeneration
            )
        }
    }

    private func reconcilePanoramaxLocalDeletionIntents(
        _ requestedItemIDsByBatch: [String: Set<String>],
        result: PanoramaxQueueMaintenanceResult
    ) {
        // Keep intents when a durable record could not be read. Upload remains
        // blocked until an explicit successful deletion can reconcile them.
        guard result.batchLoadSucceeded else { return }
        for (batchID, requestedItemIDs) in requestedItemIDsByBatch {
            let remaining = Set(result.batches.first { $0.batchID == batchID }?.items.map(\.itemID) ?? [])
            panoramaxLocalDeletionIntents.reconcile(
                batchID: batchID, requestedItemIDs: requestedItemIDs, remainingItemIDs: remaining
            )
        }
    }

    private func cancelPanoramaxUploadForLocalDeletion(
        batchID: String,
        itemIDs: Set<String>,
        store: PanoramaxQueueStore
    ) {
        let batchState = panoramaxBatches.first { $0.batchID == batchID }?.state
        guard PanoramaxGalleryDeletionPolicy.cancelUploadTaskIfNeeded(
            panoramaxUploadTasks[batchID],
            deleting: itemIDs,
            inFlightItemID: panoramaxInFlightItemIDByBatch[batchID],
            batchState: batchState
        ) else { return }
        if let progress = panoramaxUploadProgressByBatch[batchID] {
            panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
                completedItems: progress.completedItems,
                totalItems: progress.totalItems,
                phase: .stopping
            )
        }
        panoramaxUploadStatusByBatch[batchID] = NSLocalizedString(
            "panoramax.gallery.status_deleting_active_upload",
            comment: ""
        )
    }

    private func notePanoramaxCleanupFailures(_ failedPaths: [String]) {
        guard !failedPaths.isEmpty else { return }
        panoramaxMaintenanceIssue = String(
            format: NSLocalizedString("panoramax.gallery.cleanup_failed", comment: ""),
            failedPaths.count
        )
    }

    private func startPanoramaxQueueMaintenance() {
        panoramaxQueueMaintenanceInProgress = true
        panoramaxQueueMaintenanceGeneration &+= 1
        let generation = panoramaxQueueMaintenanceGeneration
        let deleteCompletedUploads = panoramaxDeleteUploadedImages
        panoramaxQueueMaintenanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let store: PanoramaxQueueStore
            do {
                if let existing = panoramaxQueueStore { store = existing }
                else { store = try await PanoramaxQueueMaintenanceExecutor.shared.makeStore() }
            } catch {
                panoramaxQueueMaintenanceInProgress = false
                panoramaxQueueMaintenanceTask = nil
                notePanoramaxCleanupFailures(["batches"])
                return
            }
            panoramaxQueueStore = store
            let publicationGeneration = nextPanoramaxBatchPublicationGeneration()
            let result = await PanoramaxQueueMaintenanceExecutor.shared.runStartup(
                store: store,
                deleteCompletedUploads: deleteCompletedUploads
            )
            applyPanoramaxMaintenanceResult(
                result,
                publicationGeneration: publicationGeneration
            )
            if generation == panoramaxQueueMaintenanceGeneration {
                panoramaxQueueMaintenanceInProgress = false
                panoramaxQueueMaintenanceTask = nil
                if !isScreenshotMode { driveCaptureCoordinator?.setQueueStore(store) }
                reconcileAutomaticCapture(allowTerminalRetry: true)
            }
        }
    }

    /// Applies or retries the opt-in retention policy to batches whose remote
    /// processing already completed. Disk scanning/deletion runs on the shared
    /// serial maintenance actor, never on SwiftUI's main actor.
    private func retryCompletedPanoramaxRetention() {
        guard panoramaxDeleteUploadedImages, let store = panoramaxQueueStore else { return }
        panoramaxQueueMaintenanceInProgress = true
        panoramaxQueueMaintenanceGeneration &+= 1
        let generation = panoramaxQueueMaintenanceGeneration
        panoramaxQueueMaintenanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let publicationGeneration = nextPanoramaxBatchPublicationGeneration()
            let result = await PanoramaxQueueMaintenanceExecutor.shared.retryCompletedRetention(store: store)
            applyPanoramaxMaintenanceResult(
                result,
                publicationGeneration: publicationGeneration
            )
            if generation == panoramaxQueueMaintenanceGeneration {
                panoramaxQueueMaintenanceInProgress = false
                panoramaxQueueMaintenanceTask = nil
                reconcileAutomaticCapture(allowTerminalRetry: true)
            }
        }
    }

    private func nextPanoramaxBatchPublicationGeneration() -> UInt64 {
        panoramaxBatchPublicationGeneration &+= 1
        return panoramaxBatchPublicationGeneration
    }

    private func applyPanoramaxMaintenanceResult(
        _ result: PanoramaxQueueMaintenanceResult,
        publicationGeneration: UInt64
    ) {
        if let startup = result.startupCleanup, startup.hasFailures {
            notePanoramaxCleanupFailures(startup.failedRelativePaths)
        }
        notePanoramaxCleanupFailures(result.deletion.failedRelativePaths)
        guard publicationGeneration == panoramaxBatchPublicationGeneration,
              result.batchDirectoryReadSucceeded else { return }
        panoramaxBatches = result.batches
    }

    func approvePanoramaxBatch(batchID: String) {
        guard canProcessPanoramaxUploads else {
            panoramaxUploadStatusByBatch[batchID] = "Upload erst nach Ende der Aufnahme bearbeiten"
            return
        }
        guard let store = panoramaxQueueStore else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let batch = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                    try store.mutateBatch(batchID) { batch in
                        guard batch.state == .awaitingReview else { return }
                        batch.items = batch.items.map { item in
                            guard item.state == .captured else { return item }
                            var included = item
                            included.state = .included
                            return included
                        }
                        if batch.items.contains(where: { $0.state == .included || $0.state == .retryableError }) {
                            batch.state = .approved
                        }
                    }
                }
                if batch.state == .awaitingReview { panoramaxUploadStatusByBatch[batchID] = "Keine Bilder ausgewaehlt" }
                refreshPanoramaxBatches()
            } catch { panoramaxLastCaptureDetail = "Batch konnte nicht freigegeben werden" }
        }
    }

    func panoramaxUploadStatus(for batchID: String) -> String? {
        panoramaxUploadStatusByBatch[batchID]
    }

    var panoramaxAggregateUploadProgress: PanoramaxUploadProgress? {
        let active = activePanoramaxUploadBatchIDs.compactMap { panoramaxUploadProgressByBatch[$0] }
        guard !active.isEmpty else { return nil }
        let completed = active.reduce(0) { $0 + $1.completedItems }
        let total = active.reduce(0) { $0 + $1.totalItems }
        let phase: PanoramaxUploadProgress.Phase
        if active.contains(where: { $0.phase == .stopping }) {
            phase = .stopping
        } else if active.contains(where: { $0.phase == .uploading }) {
            phase = .uploading
        } else if active.contains(where: { $0.phase == .processing }) {
            phase = .processing
        } else {
            phase = .preparing
        }
        return PanoramaxUploadProgress(completedItems: completed, totalItems: total, phase: phase)
    }

    var panoramaxUploadIsReady: Bool {
        panoramaxAccount.isConnected && panoramaxAccount.tokenForUpload() != nil
    }

    func validatePanoramaxConnection() async -> Bool {
        await panoramaxAccount.validateConnectionAndWait()
    }

    /// Applies the gallery selection to each affected batch, then starts the existing
    /// upload-set workflow. Unselected, non-terminal items are explicitly excluded.
    func uploadPanoramaxSelections(_ selections: [(batchID: String, itemID: String)]) {
        guard canProcessPanoramaxUploads else {
            for batchID in Set(selections.map(\.batchID)) {
                panoramaxUploadStatusByBatch[batchID] = "Upload erst nach Ende der Aufnahme starten"
            }
            return
        }
        guard panoramaxUploadIsReady else { return }
        for (batchID, selected) in Dictionary(grouping: selections, by: { $0.batchID }) {
            uploadPanoramaxBatch(batchID: batchID, selectedItemIDs: Set(selected.map(\.itemID)))
        }
    }

    func uploadPanoramaxBatch(batchID: String) {
        uploadPanoramaxBatch(batchID: batchID, selectedItemIDs: nil)
    }

    private func uploadPanoramaxBatch(batchID: String, selectedItemIDs: Set<String>?) {
        guard canProcessPanoramaxUploads else {
            panoramaxUploadStatusByBatch[batchID] = "Upload erst nach Ende der Aufnahme starten"
            return
        }
        let origin = panoramaxAccount.normalizedOrigin
        guard let token = panoramaxAccount.tokenForUpload() else {
            panoramaxUploadStatusByBatch[batchID] = "Panoramax-Konto verbinden und bestaetigen"
            return
        }
        guard let store = panoramaxQueueStore else {
            panoramaxUploadStatusByBatch[batchID] = "Batch zuerst fuer Upload freigeben"
            return
        }
        guard panoramaxUploadTasks[batchID] == nil else {
            panoramaxUploadStatusByBatch[batchID] = "Upload fuer diesen Batch laeuft bereits"
            return
        }
        panoramaxUploadStatusByBatch[batchID] = "Upload wird vorbereitet"
        panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(completedItems: 0, totalItems: 0, phase: .preparing)
        activePanoramaxUploadBatchIDs.insert(batchID)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                panoramaxUploadTasks[batchID] = nil
                panoramaxInFlightItemIDByBatch[batchID] = nil
                activePanoramaxUploadBatchIDs.remove(batchID)
                panoramaxUploadProgressByBatch[batchID] = nil
            }
            do {
                try requirePanoramaxProcessingAllowed()
                let batch = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                    try Task.checkCancellation()
                    return try store.mutateBatch(batchID) { batch in
                        if let selectedItemIDs {
                            guard DriveRecorderPolicy.canEditPanoramaxSelection(in: batch.state) else {
                                throw PanoramaxProcessingError.invalidSelection
                            }
                            let editableIDs = Set(batch.items.filter { DriveRecorderPolicy.canSelectPanoramaxItem(in: $0.state) }.map(\.itemID))
                            let selected = selectedItemIDs.intersection(editableIDs)
                            guard !selected.isEmpty else { throw PanoramaxProcessingError.emptySelection }
                            for index in batch.items.indices where editableIDs.contains(batch.items[index].itemID) {
                                batch.items[index].state = selected.contains(batch.items[index].itemID) ? .queued : .excluded
                            }
                            batch.state = .approved
                        }
                        guard DriveRecorderPolicy.canStartPanoramaxUpload(for: batch.state) else {
                            throw PanoramaxProcessingError.invalidSelection
                        }
                        if let batchOrigin = batch.instanceOrigin,
                           batchOrigin.trimmingCharacters(in: CharacterSet(charactersIn: "/")) != origin.absoluteString {
                            throw PanoramaxProcessingError.instanceMismatch
                        }
                        let hasSelected = batch.items.contains { $0.state == .queued || $0.state == .included || $0.state == .retryableError }
                        let canResume = DriveRecorderPolicy.canResumePanoramaxRemoteSet(
                            batchState: batch.state, remoteUploadSetID: batch.remoteUploadSetID, itemStates: batch.items.map(\.state)
                        )
                        guard hasSelected || canResume || batch.state == .processing else { throw PanoramaxProcessingError.emptySelection }
                        if batch.state != .processing { batch.state = batch.remoteUploadSetID == nil ? .creatingUploadSet : .uploading }
                        batch.instanceOrigin = batch.instanceOrigin ?? origin.absoluteString
                    }
                }
                try requirePanoramaxProcessingAllowed()
                let selected = batch.items.filter { $0.state == .queued || $0.state == .included || $0.state == .retryableError }
                let previouslyUploadedCount = batch.items.filter { $0.state == .uploaded || $0.state == .accepted || $0.state == .duplicate }.count
                panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
                    completedItems: previouslyUploadedCount, totalItems: previouslyUploadedCount + selected.count, phase: .preparing
                )
                refreshPanoramaxBatches()
                try await performPanoramaxUpload(
                    batchID: batchID,
                    initialBatch: batch,
                    selected: selected,
                    previouslyUploadedCount: previouslyUploadedCount,
                    origin: origin,
                    token: token,
                    store: store
                )
            } catch {
                await handlePanoramaxUploadFailure(batchID: batchID, error: error, store: store)
            }
        }
        panoramaxUploadTasks[batchID] = task
    }

    func isPanoramaxUploadActive(batchID: String) -> Bool {
        activePanoramaxUploadBatchIDs.contains(batchID)
    }

    private func performPanoramaxUpload(
        batchID: String,
        initialBatch: PanoramaxBatchRecord,
        selected: [PanoramaxItemRecord],
        previouslyUploadedCount: Int,
        origin: URL,
        token: String,
        store: PanoramaxQueueStore
    ) async throws {
        let client = PanoramaxUploadClient(origin: origin, token: token)
        let localDeletionIntents = panoramaxLocalDeletionIntents
        var uploadSetID = initialBatch.remoteUploadSetID

        if initialBatch.state == .processing {
            guard let uploadSetID else { throw PanoramaxProcessingError.missingRemoteUploadSet }
            panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
                completedItems: previouslyUploadedCount,
                totalItems: previouslyUploadedCount,
                phase: .processing
            )
            try requirePanoramaxProcessingAllowed()
            do {
                _ = try await client.pollUntilReady(uploadSetID: uploadSetID)
                try await finishPanoramaxUpload(batchID: batchID, store: store)
            } catch PanoramaxUploadClient.UploadError.timedOut {
                panoramaxUploadStatusByBatch[batchID] = "Upload uebertragen – Verarbeitung laeuft weiter"
            }
            return
        }

        try await PanoramaxUploadClient.validateLocalOriginals(
            store: store,
            batchID: batchID,
            selectedItemIDs: Set(selected.map(\.itemID)),
            localDeletionIntents: localDeletionIntents
        )

        if uploadSetID == nil {
            try requirePanoramaxProcessingAllowed()
            let title = "YouSpeed \(initialBatch.createdAt.formatted(date: .abbreviated, time: .shortened))"
            let uploadSet = try await client.createUploadSet(
                title: title,
                estimatedFileCount: max(selected.count, 1)
            )
            uploadSetID = uploadSet.id
            _ = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                try store.mutateBatch(batchID) { current in
                    current.remoteUploadSetID = uploadSet.id
                    current.state = .uploading
                }
            }
            refreshPanoramaxBatches()
            // Persist a server ID that was already created even if a drive-start
            // cancellation arrived while the response was in flight. The next
            // network boundary remains blocked, and retry will reuse this set.
            try requirePanoramaxProcessingAllowed()
        }

        guard let uploadSetID else { throw PanoramaxProcessingError.missingRemoteUploadSet }
        var total = previouslyUploadedCount + selected.count
        panoramaxUploadStatusByBatch[batchID] = "\(previouslyUploadedCount)/\(total) Bilder werden uebertragen"
        var uploaded = previouslyUploadedCount
        panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
            completedItems: uploaded,
            totalItems: total,
            phase: .uploading
        )
        for item in selected {
            try requirePanoramaxProcessingAllowed()
            let preparedOriginal = try await PanoramaxQueueMaintenanceExecutor.shared.prepareOriginalForUpload(
                store: store,
                batchID: batchID,
                itemID: item.itemID,
                localDeletionIntents: localDeletionIntents
            )
            // The recorder may have started while serialized disk work ran.
            try requirePanoramaxProcessingAllowed()
            guard let fileURL = preparedOriginal else {
                total = max(uploaded, total - 1)
                panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
                    completedItems: uploaded,
                    totalItems: total,
                    phase: .uploading
                )
                continue
            }

            panoramaxInFlightItemIDByBatch[batchID] = item.itemID
            do {
                defer {
                    if panoramaxInFlightItemIDByBatch[batchID] == item.itemID {
                        panoramaxInFlightItemIDByBatch[batchID] = nil
                    }
                }
                do {
                    try await client.upload(
                        file: fileURL,
                        uploadSetID: uploadSetID,
                        fileName: "\(item.itemID).jpg",
                        beforeRequest: {
                            try Task.checkCancellation()
                            guard !localDeletionIntents.contains(
                                batchID: batchID,
                                itemID: item.itemID
                            ) else {
                                throw PanoramaxProcessingError.locallyDeletedItem
                            }
                            // Persist the in-flight marker only after multipart
                            // preparation and limiter waiting, immediately before
                            // the transport can put bytes on the wire. A local
                            // deletion makes this atomic update fail, so a queued
                            // stale snapshot never reaches the transport.
                            try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                                try Task.checkCancellation()
                                guard !localDeletionIntents.contains(batchID: batchID, itemID: item.itemID) else {
                                    throw PanoramaxProcessingError.locallyDeletedItem
                                }
                                _ = try store.updateItem(batchID: batchID, itemID: item.itemID, state: .uploading)
                            }
                        }
                    )
                } catch {
                    if localDeletionIntents.contains(batchID: batchID, itemID: item.itemID) {
                        total = max(uploaded, total - 1)
                        refreshPanoramaxBatches()
                        continue
                    }
                    let durableItemAfterFailure: PanoramaxItemRecord?
                    do {
                        durableItemAfterFailure = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                            try store.getBatch(batchID)?.items.first(where: { $0.itemID == item.itemID })
                        }
                    } catch {
                        throw error
                    }
                    // Local deletion wins over any stale queued snapshot or
                    // transport failure. The record is gone, so there is no
                    // retry state to write and no reason to stop other items.
                    guard let durableItemAfterFailure else {
                        total = max(uploaded, total - 1)
                        refreshPanoramaxBatches()
                        continue
                    }
                    // A preparation/permit cancellation never reached the
                    // before-request hook, so its queued item must stay retryable.
                    if durableItemAfterFailure.state == .uploading {
                        let failureState = PanoramaxUploadClient.durableItemStateAfterUploadFailure(error, taskIsCancelled: Task.isCancelled)
                        _ = try? await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                            try store.updateItem(batchID: batchID, itemID: item.itemID, state: failureState)
                        }
                    }
                    refreshPanoramaxBatches()
                    throw error
                }
                // A successful response is durable evidence that this original
                // was accepted, unless authoritative local deletion removed it
                // while the response was in flight. `updateItem` never recreates
                // a missing item.
                guard !localDeletionIntents.contains(batchID: batchID, itemID: item.itemID) else {
                    total = max(uploaded, total - 1)
                    refreshPanoramaxBatches()
                    continue
                }
                do {
                    _ = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { store in
                        try store.updateItem(batchID: batchID, itemID: item.itemID, state: .uploaded)
                    }
                } catch PanoramaxQueueStore.QueueError.unknownItem {
                    total = max(uploaded, total - 1)
                    refreshPanoramaxBatches()
                    continue
                }
            }
            uploaded += 1
            panoramaxUploadStatusByBatch[batchID] = "\(uploaded)/\(total) Bilder uebertragen"
            panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
                completedItems: uploaded,
                totalItems: total,
                phase: .uploading
            )
            refreshPanoramaxBatches()
            try requirePanoramaxProcessingAllowed()
        }

        guard let current = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store, { try $0.getBatch(batchID) }) else { return }
        let remaining = current.items.filter {
            $0.state == .queued || $0.state == .included || $0.state == .retryableError
        }
        if !remaining.isEmpty {
            _ = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { try $0.transitionBatch(batchID, to: .partial) }
            refreshPanoramaxBatches()
            panoramaxUploadStatusByBatch[batchID] = "\(uploaded)/\(total) uebertragen – erneut versuchen"
            return
        }

        try requirePanoramaxProcessingAllowed()
        _ = try await client.complete(uploadSetID: uploadSetID)
        _ = try await PanoramaxQueueMaintenanceExecutor.shared.perform(store: store) { try $0.transitionBatch(batchID, to: .processing) }
        refreshPanoramaxBatches()
        panoramaxUploadStatusByBatch[batchID] = "Panoramax verarbeitet den Batch"
        panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
            completedItems: uploaded,
            totalItems: total,
            phase: .processing
        )
        // Completion has already reached the server. Persist that transition
        // before cancellation, then prohibit the next polling request.
        try requirePanoramaxProcessingAllowed()
        do {
            _ = try await client.pollUntilReady(uploadSetID: uploadSetID)
            try await finishPanoramaxUpload(batchID: batchID, store: store)
        } catch PanoramaxUploadClient.UploadError.timedOut {
            panoramaxUploadStatusByBatch[batchID] = "Upload uebertragen – Verarbeitung laeuft weiter"
        }
    }

    /// Finalizes the remote set before applying local retention. This ordering
    /// preserves the accepted-item ledger for resume until Panoramax confirms
    /// that server-side processing is complete.
    private func finishPanoramaxUpload(batchID: String, store: PanoramaxQueueStore) async throws {
        let publicationGeneration = nextPanoramaxBatchPublicationGeneration()
        let result = try await PanoramaxQueueMaintenanceExecutor.shared.finalizeRemoteCompletion(
            store: store,
            batchID: batchID,
            deleteUploadedImages: panoramaxDeleteUploadedImages
        )
        let cleanupFailures = result.deletion.failedRelativePaths
        applyPanoramaxMaintenanceResult(
            result,
            publicationGeneration: publicationGeneration
        )
        panoramaxUploadStatusByBatch[batchID] = cleanupFailures.isEmpty
            ? "Upload abgeschlossen"
            : "Upload abgeschlossen – lokale Dateien konnten nicht vollstaendig entfernt werden"
    }

    private func requirePanoramaxProcessingAllowed() throws {
        guard !Task.isCancelled, canProcessPanoramaxUploads else {
            throw CancellationError()
        }
    }

    private func handlePanoramaxUploadFailure(
        batchID: String,
        error: Error,
        store: PanoramaxQueueStore
    ) async {
        let wasCancelled = Task.isCancelled
            || error is CancellationError
            || (error as? URLError)?.code == .cancelled
        do {
            // This also handles a persistence failure after a successful
            // server response: any item still durably `.uploading` has an
            // unknown remote outcome and must be quarantined immediately,
            // regardless of the error that brought us here.
            try await PanoramaxQueueMaintenanceExecutor.shared.abandonInFlightItems(store: store, batchID: batchID)
            refreshPanoramaxBatches()
        } catch PanoramaxQueueStore.QueueError.unknownBatch {
            // Authoritative deletion of the final local item may remove the
            // batch while a cancelled request is unwinding. Nothing remains to
            // quarantine or resurrect.
            panoramaxUploadStatusByBatch[batchID] = nil
            refreshPanoramaxBatches()
            return
        } catch {
            panoramaxUploadStatusByBatch[batchID] =
                "Upload beendet; sicherer Status konnte nicht gespeichert werden"
            refreshPanoramaxBatches()
            return
        }
        panoramaxUploadStatusByBatch[batchID] = wasCancelled
            ? "Upload gestoppt; wartende Bilder bleiben vorgemerkt"
            : "Upload fehlgeschlagen: \(error.localizedDescription)"
        refreshPanoramaxBatches()
    }

    func stopPanoramaxUploads() {
        stopPanoramaxUploads(status: "Upload wird gestoppt")
    }

    private func cancelPanoramaxUploadsForRecorderStart() {
        stopPanoramaxUploads(status: "Upload fuer die Fahrtaufnahme pausiert")
    }

    private func stopPanoramaxUploads(status: String) {
        for (batchID, task) in panoramaxUploadTasks {
            // Stop the transport immediately without waiting for a JPEG/queue
            // lock on MainActor. The upload's failure handler durably recovers
            // its queue before the task leaves the active/stopping state.
            task.cancel()
            if let progress = panoramaxUploadProgressByBatch[batchID] {
                panoramaxUploadProgressByBatch[batchID] = PanoramaxUploadProgress(
                    completedItems: progress.completedItems,
                    totalItems: progress.totalItems,
                    phase: .stopping
                )
            }
            panoramaxUploadStatusByBatch[batchID] = status
        }
        refreshPanoramaxBatches()
    }

    private enum PanoramaxProcessingError: LocalizedError {
        case missingRemoteUploadSet
        case locallyDeletedItem
        case invalidSelection
        case emptySelection
        case instanceMismatch

        var errorDescription: String? {
            switch self {
            case .missingRemoteUploadSet: return "Panoramax-Upload-ID fehlt"
            case .locallyDeletedItem: return "Lokales Bild wurde gelöscht"
            case .invalidSelection: return "Batch zuerst fuer Upload freigeben"
            case .emptySelection: return "Keine Bilder ausgewaehlt"
            case .instanceMismatch: return NSLocalizedString("panoramax.account.batch_instance_mismatch", comment: "")
            }
        }
    }

    var onboardingScreenshotStep: Int? {
#if DEBUG
        guard Bundle.main.bundleIdentifier?.hasSuffix(".TestHost") == true,
              isScreenshotMode,
              let raw = ProcessInfo.processInfo.environment["YOUSPEED_ONBOARDING_SCREENSHOT_STEP"],
              let step = Int(raw), (0...FirstRunOnboardingPolicy.lastStep).contains(step) else { return nil }
        return step
#else
        return nil
#endif
    }

    var isScreenshotMode: Bool {
        appScreenshotState != nil
    }

    var isSyncingNow: Bool {
        startupTask != nil || syncTask != nil || syncStatus == "syncing" || syncStatus == "bootstrapping"
    }

    var configuredManifestEndpointCount: Int {
        manifestEndpoints.count
    }

    var configuredManifestCountryCodes: String {
        let codes = Set(
            manifestEndpoints
                .map { $0.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
                .filter { !$0.isEmpty && $0 != "UNK" }
        )
        if codes.isEmpty {
            return "n/a"
        }
        return codes.sorted().joined(separator: ", ")
    }

    var activeDatabaseFileName: String {
        guard !activeDBPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "n/a"
        }
        return URL(fileURLWithPath: activeDBPath).lastPathComponent
    }

    var activeDatabaseOriginLabel: String {
        guard !activeDBPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "none"
        }
        if activeBundleVersion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "seed" {
            return "seed"
        }
        if activeDBPath.contains("/bundles/") {
            return "downloaded"
        }
        return "embedded"
    }

    func isBundleDownloaded(_ option: BundleDownloadOption) -> Bool {
        installedBundleRegion(for: option) != nil
    }

    func downloadedBundleStatusText(_ option: BundleDownloadOption) -> String {
        let primaryRegion = normalizedManifestRegion(option.endpoint.manifestRegion)
        let countryRegion = countryManifestRegionToken(for: option)

        let count: Int
        let latest: String
        if downloadedBundleCountByRegion[primaryRegion, default: 0] > 0 {
            count = downloadedBundleCountByRegion[primaryRegion, default: 0]
            latest = downloadedBundleLatestVersionByRegion[primaryRegion] ?? "n/a"
        } else if countryRegion != primaryRegion, downloadedBundleCountByRegion[countryRegion, default: 0] > 0 {
            count = downloadedBundleCountByRegion[countryRegion, default: 0]
            latest = downloadedBundleLatestVersionByRegion[countryRegion] ?? "n/a"
        } else {
            let size = bundleSizeText(for: option)
            return size.isEmpty ? "" : "Dateigroesse: \(size)"
        }

        if count == 1 {
            return "Installiert (\(latest))"
        }
        return "Installiert (\(count)x, neueste \(latest))"
    }

    func bundleSizeText(for option: BundleDownloadOption) -> String {
        let primaryRegion = normalizedManifestRegion(option.endpoint.manifestRegion)
        let countryRegion = countryManifestRegionToken(for: option)
        if let bytes = expectedBundleBytesByRegion[primaryRegion], bytes > 0 {
            return formatBytes(bytes)
        }
        if countryRegion != primaryRegion, let bytes = expectedBundleBytesByRegion[countryRegion], bytes > 0 {
            return formatBytes(bytes)
        }
        return ""
    }

    var hasActiveBundleDownload: Bool {
        guard let activeDownloadOptionID,
              !activeDownloadOptionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return syncStatus == "syncing" || syncTask != nil
    }

    func isActiveBundleDownload(_ option: BundleDownloadOption) -> Bool {
        hasActiveBundleDownload && activeDownloadOptionID == option.id
    }

    func activeBundleDownloadProgress(_ option: BundleDownloadOption) -> Double? {
        guard isActiveBundleDownload(option) else {
            return nil
        }
        let total = max(syncProgressTotalBytes, 0)
        guard total > 0 else {
            return nil
        }
        let completed = min(max(syncProgressCompletedBytes, 0), total)
        return Double(completed) / Double(total)
    }

    func activeBundleDownloadBytesText(_ option: BundleDownloadOption) -> String {
        guard isActiveBundleDownload(option) else {
            return ""
        }
        let completed = max(syncProgressCompletedBytes, 0)
        let total = max(syncProgressTotalBytes, 0)
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        if total > 0 {
            return "\(formatter.string(fromByteCount: completed)) / \(formatter.string(fromByteCount: total))"
        }
        if completed > 0 {
            return formatter.string(fromByteCount: completed)
        }
        return ""
    }

    func downloadSelectedBundle(_ option: BundleDownloadOption, firstLocationSetup: Bool = false) {
        guard !isDeletingBundle else { return }
        bundleDownloadErrors.removeValue(forKey: option.id)
        bundleDownloadQueue.enqueue(BundleDownloadRequest(option: option, firstLocationSetup: firstLocationSetup),
                                    activeID: activeDownloadOptionID)
        startNextBundleDownload()
    }

    private func startBundleDownload(_ option: BundleDownloadOption, firstLocationSetup: Bool) {
        guard startupTask == nil else {
            let message = "Download blockiert: Startup-Datenvorbereitung laeuft noch."
            syncProgressDetail = message
            maintenanceMessage = message
            Self.logger.notice("download_selected blocked reason=startup_task_running bundle=\(option.displayName, privacy: .public)")
            return
        }
        guard syncTask == nil else {
            let message = "Download blockiert: Es laeuft bereits eine Synchronisierung."
            syncProgressDetail = message
            maintenanceMessage = message
            Self.logger.notice("download_selected blocked reason=sync_already_running bundle=\(option.displayName, privacy: .public)")
            return
        }
        activeDownloadOptionID = option.id
        syncTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            beginSyncBackgroundTask()
            defer {
                endSyncBackgroundTask()
                activeDownloadOptionID = nil
                syncTask = nil
                startNextBundleDownload()
            }
            do {
                lastError = ""
                syncProgressStage = "preparing"
                syncProgressDetail = "Preparing sync"
                syncProgressCompletedBytes = 0
                syncProgressTotalBytes = 0
                syncProgressBytesPerSecond = 0
                syncProgressETASeconds = nil
                syncPartDownloads = []
                maintenanceMessage = "Download gestartet: \(option.displayName)"
                Self.logger.notice(
                    "download_selected start bundle=\(option.displayName, privacy: .public) region=\(option.endpoint.manifestRegion, privacy: .public) url=\(option.endpoint.manifestURL.absoluteString, privacy: .public)"
                )

                syncStatus = "syncing"

                let sync: BundleSyncResult
                let downloadManager: V3BundleManager
                downloadManager = bundleManager
                sync = try await downloadManager.syncFromManifestURL(option.endpoint.manifestURL) { progress in
                    Task { @MainActor [weak self] in
                        self?.applySyncProgress(progress)
                    }
                }
                invalidateTrafficSignOverrideIfBundleWillChange(
                    bundleVersion: sync.bundleVersion,
                    dbPath: sync.dbPath,
                    dbSHA256: sync.dbSHA256
                )
                activeBundleVersion = sync.bundleVersion
                activeDBPath = sync.dbPath
                activeBundleDBSHA256 = sync.dbSHA256
                speedLimitService = makeSpeedLimitService(
                    dbPath: sync.dbPath,
                    preferredCountryCode: option.countryCode
                )
                await applyCountryContextForActiveBundle(
                    preferredCountryCode: option.countryCode,
                    modelSelectionReason: "bundle_download_selection"
                )
                syncStatus = "ready_\(sync.mode.rawValue)"
                syncProgressStage = "completed"
                syncProgressDetail = "Sync completed"
                syncProgressBytesPerSecond = 0
                syncProgressETASeconds = 0
                syncPartDownloads = []
                maintenanceMessage = "Bundle geladen: \(option.displayName) (\(sync.bundleVersion))"
                await refreshDownloadedBundleInventory()
                if missingCoverageDownloadOptionID == option.id { missingCoverageDownloadOptionID = nil }
                if firstLocationSetup {
                    firstLocationPackStatus = String(format: NSLocalizedString("first_location.ready", comment: ""), option.displayName)
                }
            } catch {
                if firstLocationSetup {
                    firstLocationPackStatus = NSLocalizedString("first_location.failed", comment: "")
                }
                syncStatus = "sync_failed"
                syncProgressStage = "failed"
                syncProgressETASeconds = nil
                syncPartDownloads = []
                lastError = error.localizedDescription
                bundleDownloadErrors[option.id] = error.localizedDescription
                maintenanceMessage = "Download fehlgeschlagen: \(option.displayName) (\(error.localizedDescription))"
                Self.logger.error(
                    "download_selected failed bundle=\(option.displayName, privacy: .public) region=\(option.endpoint.manifestRegion, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
                )
                if !activeDBPath.isEmpty {
                    speedLimitService = makeSpeedLimitService(dbPath: activeDBPath)
                    await applyCountryContextForActiveBundle()
                }
            }
        }
    }

    func deleteSelectedBundle(_ option: BundleDownloadOption, expectedManifestRegion: String? = nil) {
        guard !isDeletingBundle, !bundleInventoryError,
              !queuedBundleDownloadIDs.contains(option.id) else { return }
        if let expectedManifestRegion, installedBundleRegion(for: option) != expectedManifestRegion {
            maintenanceMessage = NSLocalizedString("data_manager.delete_changed", comment: "")
            return
        }
        guard startupTask == nil else {
            maintenanceMessage = "Startup-Datenvorbereitung laeuft noch."
            return
        }
        guard syncTask == nil else {
            maintenanceMessage = "Synchronisierung laeuft bereits."
            return
        }
        mapLookupPauseState.beginBundleRemoval()
        refreshMapLookupPause()
        let deletionScopeName = installedBundleScopeName(for: option) ?? option.displayName
        isDeletingBundle = true
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            defer {
                mapLookupPauseState.finishBundleRemoval()
                refreshMapLookupPause()
                isDeletingBundle = false
                startNextBundleDownload()
            }
            do {
                let primaryRegion = normalizedManifestRegion(option.endpoint.manifestRegion)
                let countryRegion = countryManifestRegionToken(for: option)
                var removed = try await bundleManager.removeDownloadedBundles(forManifestRegion: expectedManifestRegion ?? primaryRegion)
                if expectedManifestRegion == nil, removed == 0, countryRegion != primaryRegion {
                    removed = try await bundleManager.removeDownloadedBundles(forManifestRegion: countryRegion)
                }
                if removed > 0 {
                    speedLimitServicePool.removeAll()
                    if !activeDBPath.isEmpty, !FileManager.default.fileExists(atPath: activeDBPath) {
                        clearActiveBundleSource()
                    }
                    let activeURL = try await bundleManager.activeDatabaseURL()
                    let activeExists = activeURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                    if !activeExists {
                        let bootstrap = try await bundleManager.bootstrapSeedIfNeeded()
                        invalidateTrafficSignOverrideIfBundleWillChange(
                            bundleVersion: bootstrap.bundleVersion,
                            dbPath: bootstrap.dbPath,
                            dbSHA256: bootstrap.dbSHA256
                        )
                        activeBundleVersion = bootstrap.bundleVersion
                        activeDBPath = bootstrap.dbPath
                        activeBundleDBSHA256 = bootstrap.dbSHA256
                        await applyCountryContextForActiveBundle()
                        speedLimitService = bootstrap.dbPath.isEmpty ? nil : makeSpeedLimitService(dbPath: bootstrap.dbPath)
                        syncStatus = "ready_\(bootstrap.mode.rawValue)"
                    }
                    maintenanceMessage = String(format: NSLocalizedString("data_manager.deleted", comment: ""), deletionScopeName)
                } else {
                    maintenanceMessage = "Kein heruntergeladenes Bundle gefunden: \(option.displayName)"
                }
                await refreshDownloadedBundleInventory()
            } catch {
                // Removal can unlink the database before reading active state
                // fails. Never restore lookup admission to that retained handle.
                if !activeDBPath.isEmpty, !FileManager.default.fileExists(atPath: activeDBPath) {
                    speedLimitServicePool.removeAll()
                    clearActiveBundleSource()
                }
                let text = "Bundle konnte nicht geloescht werden: \(error.localizedDescription)"
                maintenanceMessage = text
                lastError = text
            }
        }
    }

    var isInSpeedCaptureMode: Bool {
        if case .idle = speedCaptureMode {
            return false
        }
        return true
    }

    var isTunnelModeActive: Bool {
        tunnelModeTracker.isTunnelModeActive
    }

    var isLowSpeedMatchingRuleActive: Bool {
        lastSelectionTrace.contains { $0.step == "low_speed_rule" }
    }

    var speedCaptureSignText: String? {
        switch speedCaptureMode {
        case .idle:
            return nil
        case .speakingPrompt, .listening, .evaluating, .saving:
            return "?"
        }
    }

    var speedCapturePrimaryMetricText: String? {
        switch speedCaptureMode {
        case .idle:
            return nil
        case .speakingPrompt, .listening:
            return NSLocalizedString("speed_capture.prompt.primary", comment: "")
        case .evaluating:
            return NSLocalizedString("speed_capture.evaluating.primary", comment: "")
        case .saving:
            return NSLocalizedString("speed_capture.saving.primary", comment: "")
        }
    }

    var speedCaptureSecondaryMetricText: String? {
        switch speedCaptureMode {
        case .idle:
            return nil
        case .speakingPrompt, .listening:
            return NSLocalizedString("speed_capture.prompt.secondary", comment: "")
        case .evaluating:
            return NSLocalizedString("speed_capture.evaluating.secondary", comment: "")
        case .saving:
            return NSLocalizedString("speed_capture.saving.secondary", comment: "")
        }
    }

    func bootstrapAndSync() {
        guard startupTask == nil else {
            let message = "Synchronisierung blockiert: Startup-Datenvorbereitung laeuft noch."
            syncProgressDetail = message
            maintenanceMessage = message
            Self.logger.notice("sync_request rejected reason=startup_task_running")
            return
        }
        guard syncTask == nil else {
            let message = "Synchronisierung laeuft bereits."
            syncProgressDetail = message
            maintenanceMessage = message
            Self.logger.notice("sync_request ignored reason=sync_already_running")
            return
        }
        activeDownloadOptionID = nil
        Self.logger.notice("sync begin")
        syncTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            beginSyncBackgroundTask()
            defer {
                endSyncBackgroundTask()
                syncTask = nil
                startNextBundleDownload()
            }
            do {
                lastError = ""
                syncProgressStage = "preparing"
                syncProgressDetail = "Preparing sync"
                syncProgressCompletedBytes = 0
                syncProgressTotalBytes = 0
                syncProgressBytesPerSecond = 0
                syncProgressETASeconds = nil
                syncPartDownloads = []
                lastDownloadProgressAt = nil
                lastDownloadProgressBytes = nil
                syncStatus = "bootstrapping"
                let bootstrap = try await bundleManager.bootstrapSeedIfNeeded()
                invalidateTrafficSignOverrideIfBundleWillChange(
                    bundleVersion: bootstrap.bundleVersion,
                    dbPath: bootstrap.dbPath,
                    dbSHA256: bootstrap.dbSHA256
                )
                activeBundleVersion = bootstrap.bundleVersion
                activeDBPath = bootstrap.dbPath
                activeBundleDBSHA256 = bootstrap.dbSHA256
                Self.logger.notice(
                    "sync bootstrap_ready version=\(bootstrap.bundleVersion, privacy: .public) db=\(bootstrap.dbPath, privacy: .public)"
                )

                await refreshBundleTargets()
                let endpoints = manifestEndpoints
                guard !endpoints.isEmpty else {
                    syncStatus = "seed_only"
                    if !activeDBPath.isEmpty {
                        await applyCountryContextForActiveBundle()
                        speedLimitService = makeSpeedLimitService(dbPath: activeDBPath)
                    }
                    Self.logger.notice("sync seed_only no_manifest_endpoint")
                    return
                }

                syncStatus = "syncing"
                let preferredCountryCode = activeMapCountryCode
                    ?? inferCountryCodeFromDBPath(activeDBPath)
                    ?? "DEU"
                Self.logger.notice(
                    "sync endpoints run preferred_country=\(preferredCountryCode, privacy: .public) endpoint_count=\(endpoints.count, privacy: .public)"
                )
                let sync = try await bundleManager.syncFromManifestEndpoints(
                    endpoints,
                    preferredCountryCode: preferredCountryCode
                ) { progress in
                    Task { @MainActor [weak self] in
                        self?.applySyncProgress(progress)
                    }
                }
                invalidateTrafficSignOverrideIfBundleWillChange(
                    bundleVersion: sync.bundleVersion,
                    dbPath: sync.dbPath,
                    dbSHA256: sync.dbSHA256
                )
                activeBundleVersion = sync.bundleVersion
                activeDBPath = sync.dbPath
                activeBundleDBSHA256 = sync.dbSHA256
                await applyCountryContextForActiveBundle()
                speedLimitService = makeSpeedLimitService(dbPath: sync.dbPath)
                syncStatus = "ready_\(sync.mode.rawValue)"
                syncProgressStage = "completed"
                syncProgressDetail = "Sync completed"
                syncProgressBytesPerSecond = 0
                syncProgressETASeconds = 0
                syncPartDownloads = []
                lastError = ""
                await refreshDownloadedBundleInventory()
                Self.logger.notice(
                    "sync success mode=\(sync.mode.rawValue, privacy: .public) version=\(sync.bundleVersion, privacy: .public) db=\(sync.dbPath, privacy: .public)"
                )
            } catch {
                syncStatus = "sync_failed"
                syncProgressStage = "failed"
                syncProgressETASeconds = nil
                syncPartDownloads = []
                lastError = error.localizedDescription
                if !activeDBPath.isEmpty {
                    await applyCountryContextForActiveBundle()
                    speedLimitService = makeSpeedLimitService(dbPath: activeDBPath)
                }
                Self.logger.error("sync failed error=\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func flushLocalContributionsAndResync() {
        guard startupTask == nil else {
            syncProgressDetail = "Startup data preparation is still running"
            Self.logger.notice("maintenance_flush rejected reason=startup_task_running")
            return
        }
        guard syncTask == nil else {
            syncProgressDetail = "Sync already in progress"
            Self.logger.notice("maintenance_flush rejected reason=sync_already_running")
            return
        }

        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                let removed = try await bundleManager.flushLocalContributionState()
                resetWayMatchContinuity()
                let currentWayID = latestTrafficSignDetectionContext?.wayId
                    ?? limitWayID?.trimmingCharacters(in: .whitespacesAndNewlines)
                let removedCurrentRoadCorrection = currentWayID.map {
                    self.localSpeedOverridesByWayID[$0] != nil
                        || self.localSpeedOverrideValuesByWayID[$0] != nil
                        || self.localSpeedOverrideRevisionsByWayID[$0] != nil
                } ?? false
                localSpeedOverridesByWayID.removeAll(keepingCapacity: false)
                localSpeedOverrideValuesByWayID.removeAll(keepingCapacity: false)
                localSpeedOverrideRevisionsByWayID.removeAll(keepingCapacity: false)
                activeLocalSpeedCorrection = nil
                if removedCurrentRoadCorrection {
                    currentLocalCorrectionSpeedKmh = nil
                    currentLocalCorrectionValue = nil
                    currentBaseSpeedLimitDisplayText = nil
                    currentBaseUnlimitedSpeedLimitActive =
                        currentBundledUnlimitedSpeedLimitActive
                    let effective = trafficSignEffectiveLimitResolver.resolve(
                        base: currentBaseEffectiveSpeedLimitState(),
                        currentContext: latestTrafficSignDetectionContext,
                        currentCoordinate: currentCoordinateForTrafficSignEvaluation,
                        timestamp: Date()
                    )
                    publishEffectiveSpeedLimitState(effective)
                }
                maintenanceMessage = removed > 0
                    ? "Lokale Korrekturen geloescht (\(removed) Eintraege). Starte Synchronisierung."
                    : "Keine lokalen Korrekturen gefunden. Starte Synchronisierung."
                Self.logger.notice("maintenance_flush success removed=\(removed, privacy: .public)")
                bootstrapAndSync()
            } catch {
                let text = "Lokale Korrekturen konnten nicht geloescht werden: \(error.localizedDescription)"
                maintenanceMessage = text
                lastError = text
                Self.logger.error("maintenance_flush failed error=\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func deleteDownloadedBundlesKeepingSeed() {
        guard !isDeletingBundle, !bundleInventoryError, queuedBundleDownloadIDs.isEmpty else { return }
        guard startupTask == nil else {
            maintenanceMessage = "Startup-Datenvorbereitung laeuft noch."
            return
        }
        guard syncTask == nil else {
            maintenanceMessage = "Synchronisierung laeuft bereits."
            return
        }

        mapLookupPauseState.beginBundleRemoval()
        refreshMapLookupPause()
        isDeletingBundle = true
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            defer {
                mapLookupPauseState.finishBundleRemoval()
                refreshMapLookupPause()
                isDeletingBundle = false
                startNextBundleDownload()
            }
            do {
                let removed = try await bundleManager.removeDownloadedBundlesKeepingSeed()
                speedLimitServicePool.removeAll()
                if !activeDBPath.isEmpty, !FileManager.default.fileExists(atPath: activeDBPath) {
                    clearActiveBundleSource()
                }
                let bootstrap = try await bundleManager.bootstrapSeedIfNeeded()
                invalidateTrafficSignOverrideIfBundleWillChange(
                    bundleVersion: bootstrap.bundleVersion,
                    dbPath: bootstrap.dbPath,
                    dbSHA256: bootstrap.dbSHA256
                )
                activeBundleVersion = bootstrap.bundleVersion
                activeDBPath = bootstrap.dbPath
                activeBundleDBSHA256 = bootstrap.dbSHA256
                await applyCountryContextForActiveBundle()
                speedLimitService = bootstrap.dbPath.isEmpty ? nil : makeSpeedLimitService(dbPath: bootstrap.dbPath)
                syncStatus = "ready_\(bootstrap.mode.rawValue)"
                lastError = ""
                await refreshDownloadedBundleInventory()
                maintenanceMessage = removed > 0
                    ? "Heruntergeladene Datenbanken geloescht (\(removed)). Seed ist aktiv."
                    : "Keine heruntergeladene Datenbank gefunden. Seed ist aktiv."
                Self.logger.notice("maintenance delete_downloaded_bundles removed=\(removed, privacy: .public)")
            } catch {
                if !activeDBPath.isEmpty, !FileManager.default.fileExists(atPath: activeDBPath) {
                    speedLimitServicePool.removeAll()
                    clearActiveBundleSource()
                }
                let text = "Heruntergeladene Datenbanken konnten nicht geloescht werden: \(error.localizedDescription)"
                maintenanceMessage = text
                lastError = text
                Self.logger.error("maintenance delete_downloaded_bundles failed error=\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func ensureSeedBootstrapIfNeeded() {
        beginStartupDataLoadIfNeeded()
    }

    func retryStartupDataPreparation() {
        Self.logger.notice("startup retry requested")
        beginStartupDataLoadIfNeeded(force: true)
    }

    func checkStartupLogs(clear: Bool = false) {
        guard startupLogTask == nil, startupLogReviewState != .complete else { return }
        startupLogRetryClears = clear
        startupLogError = ""
        startupLogReviewState = clear ? .clearing : .checking
        startupLogTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { startupLogTask = nil }
            do {
                let directory = try V3BundleManager.applicationSupportDirectory(fileManager: .default)
                let bytes = try await Task.detached(priority: .utility) {
                    if clear { try StartupLogStore.clear(in: directory) }
                    return try StartupLogStore.totalBytes(in: directory)
                }.value
                if clear {
                    hasPreparedGPSLogFile = false
                    resetPreparedMatchLogFile()
                    resetPreparedTSRLogFile()
                    prepareDrivingLogsOnAppLaunch()
                }
                if !clear && StartupLogStore.requiresReview(bytes: bytes) {
                    startupLogReviewState = .choice
                } else {
                    finishStartupLogReview()
                }
            } catch {
                startupLogError = error.localizedDescription
                startupLogReviewState = .failed
            }
        }
    }

    func retryStartupLogReview() {
        checkStartupLogs(clear: startupLogRetryClears)
    }

    func keepStartupLogs() {
        guard startupLogReviewState == .choice || startupLogReviewState == .failed else { return }
        // A failed cleanup may already have removed the GPS file.
        hasPreparedGPSLogFile = false
        prepareDrivingLogsOnAppLaunch()
        finishStartupLogReview()
    }

    private func finishStartupLogReview() {
        startupLogReviewState = .complete
        beginStartupDataLoadIfNeeded()
    }

    private func beginStartupDataLoadIfNeeded(force: Bool = false) {
        guard startupLogReviewState == .complete else { return }
        guard force || startupTask == nil else {
            Self.logger.notice("startup begin skipped reason=task_already_running")
            return
        }
        guard force || (speedLimitService == nil && activeDBPath.isEmpty) else {
            startupDataState = .ready
            startupProgress = 1
            startupDetail = "Lokale Daten sind bereit"
            Self.logger.notice("startup begin skipped reason=already_ready")
            return
        }

        startupTask?.cancel()
        Self.logger.notice("startup begin force=\(force, privacy: .public)")
        startupTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            defer {
                startupTask = nil
                if startupDataState == .ready {
                    prepareOnboardingAfterStartup()
                    beginFirstLocationSetup()
                }
                continueFirstLocationSetup()
                startNextBundleDownload()
            }

            startupDataState = .loading
            startupProgress = 0.02
            startupDetail = "Lokale Daten werden vorbereitet"
            if force {
                syncProgressDetail = ""
            }

            do {
                lastError = ""
                let recovered = try await bundleManager.recoverLocalDataAtStartup { detail, fraction in
                    Task { @MainActor [weak self] in
                        guard let self else {
                            return
                        }
                        startupDetail = detail
                        startupProgress = max(startupProgress, min(max(fraction, 0), 0.9))
                        if fraction >= 0.99 {
                            Self.logger.notice("startup progress detail=\(detail, privacy: .public) fraction=\(fraction, privacy: .public)")
                        }
                    }
                }

                let startupResult: BundleSyncResult
                if let recovered {
                    startupResult = recovered
                    Self.logger.notice(
                        "startup recovered_local mode=\(recovered.mode.rawValue, privacy: .public) version=\(recovered.bundleVersion, privacy: .public)"
                    )
                } else {
                    startupDetail = "Pruefe lokale Datenbank"
                    startupProgress = max(startupProgress, Self.startupSeedActivationFloorProgress)
                    Self.logger.notice("startup no_local_data_fallback=none")
                    startupResult = try await bundleManager.bootstrapSeedIfNeeded()
                }

                invalidateTrafficSignOverrideIfBundleWillChange(
                    bundleVersion: startupResult.bundleVersion,
                    dbPath: startupResult.dbPath,
                    dbSHA256: startupResult.dbSHA256
                )
                activeBundleVersion = startupResult.bundleVersion
                activeDBPath = startupResult.dbPath
                activeBundleDBSHA256 = startupResult.dbSHA256
                if startupResult.dbPath.isEmpty {
                    speedLimitService = nil
                    speedLimitServicePool.removeAll()
                    syncStatus = "not_synced"
                    await refreshDownloadedBundleInventory()
                    startupProgress = 1
                    startupDetail = "Daten-Download erforderlich"
                    startupDataState = .ready
                    Self.logger.notice("startup ready no_local_database download_required=true")
                    return
                }
                await applyCountryContextForActiveBundle()
                speedLimitService = makeSpeedLimitService(dbPath: startupResult.dbPath)
                syncStatus = "ready_\(startupResult.mode.rawValue)"
                await refreshDownloadedBundleInventory()
                startupProgress = 1
                startupDetail = "Datenbank ist bereit"
                startupDataState = .ready
                Self.logger.notice(
                    "startup ready mode=\(startupResult.mode.rawValue, privacy: .public) version=\(startupResult.bundleVersion, privacy: .public) db=\(startupResult.dbPath, privacy: .public)"
                )
            } catch {
                startupDataState = .failed
                startupProgress = min(startupProgress, 0.98)
                startupDetail = "Lokale Daten konnten nicht geladen werden"
                lastError = error.localizedDescription
                syncStatus = "sync_failed"
                Self.logger.error("startup failed error=\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func configureForScreenshotMode(_ screenshotState: AppScreenshotState) {
        let fixture = screenshotState.fixture
        var demonstrationSpeed = fixture.currentSpeedKmh
#if DEBUG
        // Store captures can show motion without changing the stationary test fixture.
        if let value = ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_SPEED_KMH"],
           let speed = Double(value), speed.isFinite, (0...300).contains(speed) {
            demonstrationSpeed = speed
        }
#endif
        if screenshotState != .countryPenalty { applyBundledPenaltyRules(countryCode: "DEU") }
        appScreenshotState = screenshotState
        // Exercise the real recorder layout in simulator screenshots without
        // starting a camera or writing a recording. The preview uses the idle
        // session already owned by the capture coordinator.
        if ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_DASHCAM"] == "1" {
            driveCaptureCoordinator?.onChange = nil
            driveRecorderState = .recording
            driveRecorderDashcamActive = true
            driveRecorderStartedAt = Date()
        }
        driveStatus = "running"
        invalidateTrafficSignOverrideIfBundleWillChange(
            bundleVersion: "screenshot",
            dbPath: screenshotState.rawValue,
            dbSHA256: nil
        )
        activeBundleVersion = "screenshot"
        activeDBPath = screenshotState.rawValue
        activeBundleDBSHA256 = nil
        currentSpeedKmh = demonstrationSpeed
        // Deterministic fixtures stay flat unless a test selects a mounted posture.
        drivingControlAngleDegrees = 0
#if DEBUG
        if ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_MOUNTED"] == "1" {
            drivingControlAngleDegrees = 90
        }
#endif
        speedControlsAllowed = demonstrationSpeed <= DrivingControlAvailability.controlsSpeedThresholdKmh
        refreshDrivingControlAvailability()
        stationarySpeedObservedAt = demonstrationSpeed == 0 ? Date() : nil
        speedLimitKmh = fixture.speedLimitKmh
        speedLimitDisplayText = fixture.speedLimitDisplayText
        limitWayID = fixture.wayID
        limitStreetName = fixture.streetName
        limitCityName = fixture.cityName
        limitCityPlaceName = fixture.cityName
        limitCityDistrictName = nil
        if screenshotState == .cameraLimitActive {
            limitCityDistrictName = "Landkreis Calw"
        }
        lastError = ""
        currentLatitude = fixture.latitude
        currentLongitude = fixture.longitude
        gpsHorizontalAccuracyM = fixture.gpsHorizontalAccuracyM
        gpsSignalBars = fixture.gpsSignalBars
        lastLookupInsideCity = fixture.insideCity
        lastLookupCitySource = "settlement:maxspeed_type:high"
        gpsFixCount = 24
        startupDataState = .ready
        startupProgress = 1
        startupDetail = "Screenshot mode"
        syncStatus = "ready_screenshot"
        syncProgressStage = "completed"
        syncProgressDetail = "Screenshot mode"
        isUnlimitedSpeedLimitActive = fixture.isUnlimitedSpeedLimitActive
        audioAlertsEnabled = false
        speedLimitService = nil
        speedLimitServicePool.removeAll()
        bundleDownloadSections = buildBundleDownloadSections()
        downloadedBundleCountByRegion = [:]
        downloadedBundleLatestVersionByRegion = [:]
        expectedBundleBytesByRegion = [:]
        if ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_MISSING_COVERAGE"] == "1" {
            currentLatitude = 43.2965
            currentLongitude = 5.3698
            missingCoverageDownloadOptionID = regionalPackCatalog?.recommendedDownloadID(
                longitude: 5.3698, latitude: 43.2965, hasInstalledCoverage: false,
                availableDownloadIDs: Set(bundleDownloadSections.flatMap(\.options).map(\.id)))
        }
        // The effective state drives the sign. Populate its backing fields as
        // well so later runtime-ready callbacks preserve the screenshot limit.
        currentBundledSpeedLimitKmh = fixture.speedLimitKmh
        currentBaseUnlimitedSpeedLimitActive = fixture.isUnlimitedSpeedLimitActive
        currentLocalCorrectionValue = fixture.speedLimitDisplayText == "Schritt" ? "walk" : nil
        // Replay fixture inputs through the existing reference runtime so its
        // startup callbacks retain the demonstrated map, walking or unlimited
        // value. Publishing a display alone does not establish map authority.
        speedReference.context(way: fixture.wayID, road: nil, relations: [], direction: "unknown", stable: true)
        speedReference.bundle(id: "screenshot", value: SpeedReferenceValue(fixture.baseEffectiveSpeedLimitState.value))
        publishEffectiveSpeedLimitState(fixture.baseEffectiveSpeedLimitState)
        if screenshotState == .cameraLimitActive {
            publishEffectiveSpeedLimitState(
                EffectiveSpeedLimitState(
                    value: .numeric(30),
                    source: .camera,
                    presentationReason: "screenshot_camera_limit_active",
                    hasCameraEvidenceMarker: true
                )
            )
        }
        if screenshotState == .trafficSignPictogram {
            currentBundledSpeedLimitKmh = fixture.speedLimitKmh
            publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
            trafficSignPictogramEnabled = true
            let classes = (ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_SIGNS"] ?? "give_way")
                .split(separator: ",").map(String.init)
            let directory = try? Self.trafficSignModelPackDirectoryURL(bundle: .main)
            let manifest = directory.flatMap { try? Data(contentsOf: $0.appendingPathComponent("manifest.json")) }
                .flatMap { try? TrafficSignPackJSON.decoder().decode(TrafficSignModelPackManifest.self, from: $0) }
            for (index, classID) in classes.enumerated() {
                let mapping = manifest?.classMapping.first { $0.classId == classID }
                let detection = TrafficSignDetection(rawClassId: classID, rawLabel: classID,
                    semantic: mapping?.semantic ?? .init(kind: .unknown, value: nil, unit: nil),
                    rawScore: 0.95, calibratedConfidence: nil, detectorRawScore: 0.95, classifierRawScore: 0.95,
                    boundingBox: .init(x: 0.2, y: 0.2, width: 0.1, height: 0.1), classThreshold: 0.7)
                trafficSignDisplayState.consume(TrafficSignDisplayObservation.accepted(
                    from: [detection], timestamp: Date(timeIntervalSince1970: Double(index + 1)),
                    classifierCheckpointSHA256: manifest?.classifier?.sourceCheckpoint.sha256
                ), catalog: trafficSignPresentationCatalog)
            }
            trafficSignPictogram = trafficSignDisplayState.sign
            let report: [String: Any] = ["kind": "synthetic classifier-output replay; not model inference",
                "input_classes": classes, "displayed_class": trafficSignPictogram?.classID as Any? ?? NSNull(),
                "posted_limit_kmh": speedLimitKmh as Any? ?? NSNull(), "city_entry_model_available": trafficSignCityEntryRecognitionAvailable]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
               let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                try? data.write(to: documents.appendingPathComponent("sign-review.json"), options: .atomic)
            }
        }
        if screenshotState == .mobidataSigns || screenshotState == .osmInventorySigns {
            let source = screenshotState == .mobidataSigns ? "mobidata-bw-vzk" : "osm-settlement"
            currentBundleSpeedProvenance = .init(kind: .inventorySign, sourceID: source)
            trafficSignPictogramEnabled = true
            inventorySecondarySign = .init(signID: "screenshot-inventory", sourceID: source, recordKey: "fixture",
                snapshotSHA256: "fixture", code: "DE:205", kind: "secondary", numericValue: nil, unit: nil,
                parameterStatus: "not_applicable", latitude: fixture.latitude, longitude: fixture.longitude,
                radiusM: 10, pictogramCode: "DE:205", pictogramPath: "tsr/sign-pictograms/png/de-205.png",
                modelClasses: [], distanceM: 2)
        }
#if DEBUG
        if ProcessInfo.processInfo.environment["YOUSPEED_SCREENSHOT_UPCOMING"] == "1" {
            trafficSignPictogramEnabled = true
            inventorySecondarySign = .init(signID: "screenshot-upcoming-secondary", sourceID: "synthetic-fixture", recordKey: "fixture",
                snapshotSHA256: "fixture", code: "DE:205", kind: "secondary", numericValue: nil, unit: nil,
                parameterStatus: "not_applicable", latitude: fixture.latitude, longitude: fixture.longitude,
                radiusM: 10, pictogramCode: "DE:205", pictogramPath: "tsr/sign-pictograms/png/de-205.png",
                modelClasses: [], distanceM: 2)
            refreshUpcomingSpeedLimit()
        }
#endif
        if screenshotState == .countryPenalty {
            lastLookupHighway = CountryPenaltyScreenshotInput.current().highway
            currentBundledSpeedLimitKmh = fixture.speedLimitKmh
            currentBaseUnlimitedSpeedLimitActive = false
            currentLocalCorrectionValue = nil
            publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
            let input = CountryPenaltyScreenshotInput.current()
            let timestamp = Date().timeIntervalSince1970
            updatePenaltyCountry(latitude: fixture.latitude, longitude: fixture.longitude, accuracy: 5, timestamp: timestamp, now: timestamp)
            let notice = currentPenaltyNotice
            let report: [String: Any] = [
                "country": activePenaltyRules.countryCode, "requested_country": input.countryCode,
                "country_resolved": penaltyRulesAreApplicable, "locale": Bundle.main.preferredLocalizations.first ?? "en",
                "delta_kmh": input.deltaKmh, "posted_limit_kmh": input.postedLimitKmh, "inside_city": input.insideCity,
                "highway": lastLookupHighway as Any? ?? NSNull(),
                "advisory_caption": notice?.advisoryCaption as Any? ?? NSNull(),
                "rules_file": activePenaltyRulesFile, "penalty_present": notice != nil,
                "title": notice?.title ?? "", "details": notice?.details ?? "",
                "money_fine_eur": notice?.moneyFineEUR as Any? ?? NSNull(),
                "penalty_points": notice?.penaltyPoints as Any? ?? NSNull(),
                "driving_ban_months": notice?.drivingBanMonths as Any? ?? NSNull(),
                "conditional_driving_ban_months": notice?.conditionalDrivingBanMonths as Any? ?? NSNull(),
                "enforcement_class": notice?.enforcementClass as Any? ?? NSNull()
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
               let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                try? data.write(to: documents.appendingPathComponent("country-review.json"), options: .atomic)
            }
        }
#if DEBUG && targetEnvironment(simulator)
        configureManualPhotoTestFixtureIfRequested()
#endif
    }

#if DEBUG && targetEnvironment(simulator)
    private func manualPhotoFixtureLocation(at now: Date) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: 49, longitude: 8),
                   altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                   course: 90, speed: currentSpeedKmh / 3.6, timestamp: now)
    }

    private func configureManualPhotoTestFixtureIfRequested() {
        guard isScreenshotMode,
              let fixture = ProcessInfo.processInfo.environment["YOUSPEED_MANUAL_PHOTO_TEST"] else { return }
        manualPhotoTestFixture = true
        currentSpeedKmh = Double(ProcessInfo.processInfo.environment["YOUSPEED_MANUAL_PHOTO_SPEED"] ?? "30") ?? 30
        speedControlsAllowed = currentSpeedKmh <= DrivingControlAvailability.controlsSpeedThresholdKmh
        refreshDrivingControlAvailability()
        stationarySpeedObservedAt = currentSpeedKmh == 0 ? Date() : nil
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manual-photo-ui-\(UUID().uuidString)", isDirectory: true)
        guard let store = try? PanoramaxQueueStore(root: root) else { return }
        let coordinator = DriveCaptureCoordinator(queueStore: store)
        driveCaptureCoordinator = coordinator
        coordinator.setScreenOrientation(screenOrientation)
        coordinator.updatePanoramaxConfiguration(PanoramaxCadenceConfiguration(recognizedSignsOnly: true), storageLimitBytes: 100_000_000)
        coordinator.onChange = { [weak self] in self?.syncDriveRecorderState() }
        try? coordinator.testPrepareManualPhotoSession(outputAvailable: fixture == "ready") { [weak coordinator] uniqueID, _ in
            Task { @MainActor in
                // Keeps the in-flight state observable in simulator UI tests.
                try? await Task.sleep(for: .seconds(1))
                let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
                let jpeg = renderer.jpegData(withCompressionQuality: 0.8) { context in
                    UIColor.darkGray.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
                }
                coordinator?.testCompletePhoto(data: jpeg, uniqueID: uniqueID)
            }
        }
    }
#endif

    private func beginSyncBackgroundTask() {
        guard syncBackgroundTaskID == .invalid else {
            return
        }
        syncBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SpeedConsumerSync") { [weak self] in
            Task { @MainActor in
                guard let self else {
                    return
                }
                self.syncProgressDetail = "Background sync time expired"
                self.endSyncBackgroundTask()
            }
        }
    }

    private func endSyncBackgroundTask() {
        guard syncBackgroundTaskID != .invalid else {
            return
        }
        UIApplication.shared.endBackgroundTask(syncBackgroundTaskID)
        syncBackgroundTaskID = .invalid
    }

    private func applySyncProgress(_ progress: BundleSyncProgress) {
        let now = Date()
        let isTerminal = progress.stage == .completed
        let stageChanged = syncProgressStage != progress.stage.rawValue
        if !isTerminal, !stageChanged, now.timeIntervalSince(lastProgressUIUpdate) < 0.1 {
            return
        }
        lastProgressUIUpdate = now
        if stageChanged {
            let bytesPerSecond: Int64 = 2 * 1024 * 1024 * 1024
            let totalBytes = max(0, progress.totalBytes)
            let estimatedSeconds = 2 + totalBytes / bytesPerSecond
            validationDeadline = progress.stage == .validating
                ? now.addingTimeInterval(Double(estimatedSeconds))
                : nil
        }
        syncProgressStage = progress.stage.rawValue
        syncProgressDetail = progress.stage == .validating
            ? NSLocalizedString("bundle.validation.checking", comment: "") : progress.detail
        syncProgressCompletedBytes = max(0, progress.completedBytes)
        syncProgressTotalBytes = progress.stage == .validating ? 0 : max(0, progress.totalBytes)
        syncPartDownloads = progress.partDownloads
        if progress.stage != .downloading && progress.stage != .assembling {
            syncPartDownloads = []
        }
        let signature = "\(progress.stage.rawValue)|\(progress.detail)"
        if signature != lastLoggedSyncProgressSignature {
            lastLoggedSyncProgressSignature = signature
            Self.logger.notice(
                "sync progress stage=\(progress.stage.rawValue, privacy: .public) detail=\(progress.detail, privacy: .public) completed=\(progress.completedBytes, privacy: .public) total=\(progress.totalBytes, privacy: .public)"
            )
        }
        updateDownloadRateAndETA(progress: progress, now: now)
    }

    private func updateDownloadRateAndETA(progress: BundleSyncProgress, now: Date) {
        guard progress.stage == .downloading else {
            lastDownloadProgressAt = nil
            lastDownloadProgressBytes = nil
            if progress.stage == .completed {
                syncProgressBytesPerSecond = 0
                syncProgressETASeconds = 0
            } else {
                syncProgressETASeconds = nil
            }
            return
        }

        let completed = max(0, progress.completedBytes)
        let total = max(0, progress.totalBytes)
        defer {
            lastDownloadProgressAt = now
            lastDownloadProgressBytes = completed
        }

        guard let previousAt = lastDownloadProgressAt,
              let previousBytes = lastDownloadProgressBytes else {
            syncProgressETASeconds = nil
            return
        }

        let deltaTime = now.timeIntervalSince(previousAt)
        let deltaBytes = completed - previousBytes
        guard deltaTime > 0.05 else {
            return
        }
        guard deltaBytes >= 0 else {
            syncProgressBytesPerSecond = 0
            syncProgressETASeconds = nil
            return
        }

        if deltaBytes > 0 {
            let instantaneousRate = Double(deltaBytes) / deltaTime
            if syncProgressBytesPerSecond <= 0 {
                syncProgressBytesPerSecond = instantaneousRate
            } else {
                syncProgressBytesPerSecond = (syncProgressBytesPerSecond * 0.75) + (instantaneousRate * 0.25)
            }
        }

        guard total > 0,
              syncProgressBytesPerSecond > 1,
              completed <= total else {
            syncProgressETASeconds = nil
            return
        }
        let remainingBytes = total - completed
        syncProgressETASeconds = Double(remainingBytes) / syncProgressBytesPerSecond
    }

    private func beginFirstLocationSetup() {
        guard AppScreenshotState.current() == nil else { return }
        refreshOnboardingLocationPermission()
        if hasOnboardingMap {
            firstLocationPackStatus = NSLocalizedString("first_location.complete", comment: "")
        }
        // The walkthrough explains location before the user requests it.
        // A suggested map is never downloaded without pressing Download.
    }

    func retryFirstLocationSetup() {
        firstLocationRegion = nil
        recommendedBundleOptionID = nil
        requestOnboardingLocation()
    }

    private func discoverPacks(for location: CLLocation) {
        updatePenaltyCountry(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                             accuracy: location.horizontalAccuracy, timestamp: location.timestamp.timeIntervalSince1970,
                             now: Date().timeIntervalSince1970)
        guard FirstLocationPackPolicy.acceptsFix(
            latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy, timestamp: location.timestamp.timeIntervalSince1970,
            now: Date().timeIntervalSince1970
        ) else { return }
        guard let regionalPackCatalog else {
            firstLocationPackStatus = NSLocalizedString("first_location.catalog_missing", comment: "")
            return
        }
        let matches = regionalPackCatalog.matches(longitude: location.coordinate.longitude, latitude: location.coordinate.latitude)
        let country = countryPackSelection.update(countries: Set(matches.map(\.country)), timestamp: location.timestamp.timeIntervalSince1970)
        // Bundled national classifiers do not require downloading that country's
        // map. Keep the last confirmed selection through border ambiguity and
        // reject stale/poor fixes above; map refreshes must not undo a crossing.
        switchTrafficSignModelIfNeeded(for: country, reason: "location_country")
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let state = countryPackRegistry?.decision(
            country: country, platform: "ios", appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            runtimeVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", now: Int(Date().timeIntervalSince1970)
        ).state
        countryModelPackStatus = String(format: NSLocalizedString("first_location.model_country", comment: ""), country ?? "—",
                                       NSLocalizedString(state == "country_unresolved" ? "first_location.model_unresolved" : "first_location.model_unavailable", comment: ""))
        guard isDriving || hasRequestedOnboardingLocation else { return }
        firstLocationRegion = matches.first
        if firstLocationRegion == nil {
            recommendedBundleOptionID = nil
            firstLocationPackStatus = NSLocalizedString("first_location.no_coverage", comment: "")
        }
        continueFirstLocationSetup()
    }

    private func continueFirstLocationSetup() {
        guard AppScreenshotState.current() == nil,
              let region = firstLocationRegion else { return }
        guard let option = bundleDownloadSections.flatMap(\.options).first(where: { $0.id == region.id }) else {
            recommendedBundleOptionID = nil
            firstLocationPackStatus = NSLocalizedString("first_location.no_endpoint", comment: "")
            return
        }
        recommendedBundleOptionID = option.id
        firstLocationPackStatus = String(format: NSLocalizedString("onboarding.map.suggested", comment: ""), option.displayName)
    }

    /// The dashboard can already be mounted while asynchronous map/onboarding
    /// setup finishes. Readiness, rather than appearance alone, starts GPS.
    var canStartDrivingFromDashboard: Bool {
        driveStatus == "stopped" && !isDriving && startupLogReviewState == .complete
            && (isScreenshotMode || (startupDataState == .ready
                && onboardingStateLoaded && !shouldPresentOnboarding))
    }

#if DEBUG
    var testStartLocationUpdates: (() -> Void)?

    func testPrepareDrivingStartup(ready: Bool, hasMap: Bool = true, completed: Bool = true) async {
        // Let initialization finish before replacing its result with a fixture.
        // Cancelling a parent cannot stop its detached disk read from returning.
        await startupLogTask?.value
        await startupTask?.value
        startupLogReviewState = .complete
        startupDataState = ready ? .ready : .loading
        downloadedBundleLatestVersionByRegion = hasMap ? ["startup-test": "validated-fixture"] : [:]
        onboardingStateLoaded = ready
        onboardingCompleted = completed
    }
#endif

    /// A returning driver's private recording can start while road bundles are loading.
    /// It reuses existing location authorization and never starts camera or changes onboarding.
    func startJournalDrivingUseIfAuthorized() {
        guard !isScreenshotMode, startupLogReviewState == .complete,
              UserDefaults.standard.bool(forKey: "youspeed.onboarding.completed") else { return }
        TripJournal.shared.start()
        let authorization = locationManager.authorizationStatus
        if authorization == .authorizedAlways || authorization == .authorizedWhenInUse {
            locationManager.startUpdatingLocation()
        }
    }

    func startDriving() {
        if !isScreenshotMode { TripJournal.shared.start() }
        guard startupLogReviewState == .complete else { return }
        guard isScreenshotMode || (onboardingStateLoaded && !shouldPresentOnboarding) else { return }
        mapLookupWorker.cancel()
        if !isDriving {
            speedLimitServicePool.resetMapAmendmentPassages()
            cameraTownLocality.reset()
            invalidateUpcomingSpeedLimit(reason: "drive_started", newDrive: true)
            roadPathSession.resetTrajectory()
            lanePreviewSession.resetTrajectory()
            cancelVisionDismissalVoice()
            visionDismissalVoiceWindow = VisionDismissalVoiceWindow()
            lastKnownLimitPresentation.reset()
            visionDismissalGate = VisionDismissalGate()
            speedReference.reset()
            lastCameraReferenceOfferDiagnostic = nil
            speedReferenceLastLocation = nil
        }
        speedReference.onTransition = { [weak self] reference in
            guard let self else { return }
            self.appendTSRLog("speed_reference policy=\(self.speedReference.policyIdentity) transition=\(reference.transition) state=\(reference.state) reason=\(self.speedReference.lastEventReason) elapsed_s=\(self.speedReference.elapsedSeconds) distance_m=\(self.speedReference.traveledMeters) evidence=\(reference.evidenceID ?? "none") generation=\(reference.generation) expiry=\(reference.expiryReasons.joined(separator: ","))", timestamp: Date())
        }
        appendTSRLog("speed_reference_policy policy=\(speedReference.policyIdentity)", timestamp: Date())
        speedReferenceTickTask?.cancel()
        speedReferenceTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.isDriving else { return }
                self.refreshCameraDaylight()
                self.refreshDrivingControlAvailability()
                self.reevaluateConditionalClock()
                self.reevaluateLiveCameraConditions(at: Date())
                self.speedReference.tick()
                self.publishEffectiveSpeedLimitState(self.effectiveSpeedLimitState)
            }
        }
        trafficSignBundleContextTracker.reset()
        resetTrafficSignPictogram()
        if speedLimitService == nil && startupDataState != .ready {
            ensureSeedBootstrapIfNeeded()
        }
        // A drive is a hard TSR lifecycle boundary. Advance both tokens before
        // enabling the gate so a frame captured while the recorder happened to
        // run outside driving mode can never become valid after Start.
        trafficSignRecorderGeneration &+= 1
        trafficSignContextGeneration &+= 1
        trafficSignFrameContextIsCurrent = false
        latestTrafficSignDetectionContext = nil
        latestCollectionPhoneRoadMatch = nil
        currentTrafficSignSourceSignature = nil
        trafficSignTraversalTracker.reset()
        trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState())
        trafficSignPassageUpdate = .idle
        isDriving = true
        updateTrafficSignWriteGate()
        refreshTrafficSignFrameSnapshot()
        isUnlimitedSpeedLimitActive = false
        resetDerivedSpeedTracking()
        resetTunnelModeTracking()
        driveStatus = "requesting_location"
        startDrivingLocationUpdates()
        reconcileAutomaticCapture(allowTerminalRetry: true)
    }

    private func startDrivingLocationUpdates() {
#if DEBUG
        if let testStartLocationUpdates {
            testStartLocationUpdates()
            driveStatus = "running"
            return
        }
#endif
        let auth = locationManager.authorizationStatus
        if auth == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if auth == .authorizedWhenInUse || auth == .authorizedAlways {
            locationManager.startUpdatingLocation()
            driveStatus = "running"
        } else {
            driveStatus = "location_denied"
            lastError = "Location permission denied"
        }
    }

    func stopDriving() {
        invalidateUpcomingSpeedLimit(reason: "drive_ended", newDrive: true)
        TripJournal.shared.stop(at: driveInteractionIntentAt ?? Date())
        inventorySignEncounters.finish(now: Date())
        inventorySecondaryDisplay.reset()
        secondaryDisplayChangeReason="drive_ended"
        inventorySecondarySign = nil
        inventoryBoundaryPassageTracker.reset()
        speedLimitServicePool.resetMapAmendmentPassages()
        inventoryBundleIdentity = nil
        lastInventoryCancellationID = nil
        inventoryEstablishedCityContext = nil
        cameraTownLocality.reset()
        inventoryTownBoundaryWayID = nil
        inventoryEndResetScope = nil
        inventoryTownOrigin = nil
        inventoryEndOrigin = nil
        currentBundleSpeedProvenance = nil
        signCollection.endSession()
        if isDriving { roadPathSession.resetTrajectory(); lanePreviewSession.resetTrajectory() }
        cancelVisionDismissalVoice()
        mapLookupWorker.cancel()
        speedReferenceTickTask?.cancel()
        speedReferenceTickTask = nil
        visionDismissalGate = VisionDismissalGate()
        speedReference.reset()
        speedReferenceLastLocation = nil
        lastKnownLimitPresentation.reset()
        trafficSignBundleContextTracker.reset()
        resetTrafficSignPictogram()
        isDriving = false
        latestManualPhotoLocation = nil
        driveCaptureCoordinator?.stop()
        locationManager.stopUpdatingLocation()
        latestTrafficSignDetectionContext = nil
        latestCollectionPhoneRoadMatch = nil
        currentTrafficSignSourceSignature = nil
        trafficSignFrameContextIsCurrent = false
        latestTrafficSignLookupFixID = 0
        trafficSignContextGeneration &+= 1
        trafficSignFrameState.update(nil)
        trafficSignOverridePolicy.clear()
        trafficSignTraversalTracker.reset()
        trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState())
        trafficSignPassageUpdate = .idle
        trafficSignRecognitionActiveOverride = nil
        trafficSignRecognitionLastEvent = nil
        updateTrafficSignWriteGate()
        if trafficSignRecognitionEnabled {
            trafficSignRecognitionState = trafficSignRuntime == nil
                ? .unavailable
                : .noRecognition
        }
        resetDerivedSpeedTracking()
        driveStatus = "stopped"
        cancelSpeedCapture(reason: nil)
        isUnlimitedSpeedLimitActive = false
        resetTunnelModeTracking()
        lastAudioFeedbackAt = .distantPast
        lastAnnouncedSpeechText = nil
        wasDrivingBanWarningActive = false
        lastDrivingBanWarningAt = .distantPast
        resetWayMatchContinuity()
        activeLocalSpeedCorrection = nil
        limitStreetBaseName = nil
        limitStreetRef = nil
        stopSpeechImmediately()
    }

    private func syncTunnelModePublishedState() {
        if tunnelModeState != tunnelModeTracker.state {
            tunnelModeState = tunnelModeTracker.state
        }
    }

    private func resetTunnelModeTracking() {
        tunnelModeTracker.reset()
        syncTunnelModePublishedState()
    }

    func resetDiagnostics() {
        trafficSignBundleContextTracker.reset()
        lookupEventLog.removeAll(keepingCapacity: false)
        gpsFixCount = 0
        gpsHorizontalAccuracyM = nil
        gpsSignalBars = 0
        lastCandidateTraces.removeAll(keepingCapacity: false)
        lastSelectionTrace.removeAll(keepingCapacity: false)
        resetWayMatchContinuity()
        activeLocalSpeedCorrection = nil
        limitStreetBaseName = nil
        limitStreetRef = nil
        lastLookupStatus = "idle"
        lastLookupQueryMs = 0
        lastLookupCandidateCount = 0
        lastLookupSpeedCandidateCount = 0
        lastLookupNearestCandidateM = nil
        lastLookupNearestSpeedCandidateM = nil
        lastLookupInsideCity = nil
        lastLookupHighway = nil
        lastLookupCitySource = "n/a"
        lastLookupCityResolveMs = 0
        lastLookupCityCandidateBoundaries = 0
        lastLookupCityContainingBoundaries = 0
        lastLookupCityPlaceCandidates = 0
        isUnlimitedSpeedLimitActive = false
        resetTunnelModeTracking()

        guard let logURL = prepareGPSLogFileIfNeeded() else {
            return
        }
        do {
            try Data(Self.gpsLogCSVHeader.utf8).write(to: logURL, options: .atomic)
            resetPreparedMatchLogFile()
            if let matchLogURL = prepareMatchLogFileIfNeeded() {
                try Data().write(to: matchLogURL, options: .atomic)
            }
            resetPreparedTSRLogFile()
            if let tsrLogURL = prepareTSRLogFileIfNeeded() {
                try Data().write(to: tsrLogURL, options: .atomic)
            }
        } catch {
            lastError = "gps log reset failed: \(error.localizedDescription)"
        }
    }

    func clearDrivingLogs() {
        do {
            if let gpsLogURL = prepareGPSLogFileIfNeeded() {
                try Data(Self.gpsLogCSVHeader.utf8).write(to: gpsLogURL, options: .atomic)
            }
            resetPreparedMatchLogFile()
            if let matchLogURL = prepareMatchLogFileIfNeeded() {
                try Data().write(to: matchLogURL, options: .atomic)
            }
            resetPreparedTSRLogFile()
            if let tsrLogURL = prepareTSRLogFileIfNeeded() {
                try Data().write(to: tsrLogURL, options: .atomic)
            }
            lastError = ""
        } catch {
            lastError = "driving log clear failed: \(error.localizedDescription)"
        }
    }

    func setDebugLoggingEnabled(_ enabled: Bool) {
        DebugLogPersistence.shared.setEnabled(enabled)
        debugLoggingEnabled = enabled
        if enabled { prepareDrivingLogsOnAppLaunch() }
        refreshTrafficSignFrameSnapshot()
    }

    private func prepareDrivingLogsOnAppLaunch() {
        // Startup is not a user request to discard the previous drive. GPS
        // appends to its existing file; matcher and TSR use new session files.
        _ = prepareGPSLogFileIfNeeded()
        _ = prepareMatchLogFileIfNeeded()
        _ = prepareTSRLogFileIfNeeded()
    }

    private func currentWayMatchContext() -> WayMatchContext? {
        guard previousMatchedWayID != nil ||
                !recentMatchedWayIDs.isEmpty ||
                !recentMatchedStreetRefs.isEmpty ||
                previousMatchedStreetName != nil ||
                !recentNearbyTunnelWayIDs.isEmpty ||
                !recentNearbyTunnelRefs.isEmpty ||
                !recentTunnelApproachWayIDs.isEmpty ||
                !recentTunnelApproachRefs.isEmpty ||
                tunnelApproachFixCount > 0 ||
                motorwayModeActive ||
                activeCorridorState != nil ||
                approachCorridorState != nil ||
                approachCorridorStartDepthM != nil ||
                approachCorridorStartDepthNodes != nil ||
                !recentMatchHypotheses.isEmpty ||
                !recentObservedFixes.isEmpty ||
                hadRecentGPSSignalLoss else {
            return nil
        }
        return WayMatchContext(
            preferredWayID: previousMatchedWayID,
            preferredHighway: previousMatchedHighway,
            preferredEndpointProximityM: previousMatchedEndpointProximityM,
            recentWayIDs: recentMatchedWayIDs,
            recentFixes: recentObservedFixes,
            sameRefUrbanReleaseStreak: sameRefUrbanReleaseStreak,
            preferredStreetRef: recentMatchedStreetRefs.first,
            activeStreetRef: previousMatchedStreetRef,
            preferredStreetName: previousMatchedStreetName,
            recentStreetRefs: recentMatchedStreetRefs,
            consecutiveNoRefMatchCount: consecutiveNoRefMatchCount,
            recentTunnelCandidateWayIDs: recentNearbyTunnelWayIDs,
            recentTunnelCandidateRefs: recentNearbyTunnelRefs,
            recentTunnelApproachWayIDs: recentTunnelApproachWayIDs,
            recentTunnelApproachRefs: recentTunnelApproachRefs,
            tunnelApproachFixCount: tunnelApproachFixCount,
            tunnelApproachBaselineAccuracyM: tunnelApproachBaselineAccuracyM,
            tunnelApproachBaselineSignalBars: tunnelApproachBaselineSignalBars,
            recentHypotheses: recentMatchHypotheses,
            matchedFixCount: matchedFixCount,
            hadRecentGPSSignalLoss: hadRecentGPSSignalLoss,
            isInTunnelMode: tunnelModeTracker.isTunnelModeActive,
            isInMotorwayMode: motorwayModeActive,
            activeCorridorState: activeCorridorState,
            approachCorridorState: approachCorridorState,
            approachCorridorFixCount: approachCorridorFixCount,
            approachCorridorStartDepthM: approachCorridorStartDepthM,
            approachCorridorStartDepthNodes: approachCorridorStartDepthNodes
        )
    }

    private func recordWayMatch(
        result: SpeedLimitResult,
        lat: Double,
        lon: Double,
        headingDeg: Double?,
        headingAccuracyDeg: Double?,
        speedKmh: Double?,
        horizontalAccuracyM: Double,
        gpsSignalBars: Int
    ) {
        recentObservedFixes.insert(
            WayMatchRecentFix(
                lat: lat,
                lon: lon,
                headingDeg: headingDeg,
                headingAccuracyDeg: headingAccuracyDeg,
                speedKmh: speedKmh,
                horizontalAccuracyM: horizontalAccuracyM,
                gpsSignalBars: gpsSignalBars
            ),
            at: 0
        )
        if recentObservedFixes.count > Self.recentMatchedFixHistoryLimit {
            recentObservedFixes.removeLast(recentObservedFixes.count - Self.recentMatchedFixHistoryLimit)
        }

        guard let wayID = normalizedWayID(result.wayID) else {
            return
        }
        matchedFixCount += 1
        previousMatchedWayID = wayID
        previousMatchedHighway = result.highway
        previousMatchedEndpointProximityM = result.matchedEndpointProximityM
        previousMatchedStreetRef = result.streetRef
        previousMatchedStreetName = result.streetBaseName ?? result.streetName
        pushUniqueFront(
            wayID,
            into: &recentMatchedWayIDs,
            limit: Self.recentMatchedWayHistoryLimit
        )
        sameRefUrbanReleaseStreak = updatedSameRefUrbanReleaseStreak(after: result)
        let normalizedStreetRefs = V3SpeedLimitService.normalizedRefTokens(result.streetRef)
        if normalizedStreetRefs.isEmpty {
            consecutiveNoRefMatchCount = min(consecutiveNoRefMatchCount + 1, 8)
        } else {
            consecutiveNoRefMatchCount = 0
        }
        for refToken in normalizedStreetRefs {
            pushUniqueFront(
                refToken,
                into: &recentMatchedStreetRefs,
                limit: Self.recentMatchedStreetRefHistoryLimit
            )
        }
        for tunnelWayID in result.nearbyTunnelCandidateWayIDs {
            pushUniqueFront(
                tunnelWayID,
                into: &recentNearbyTunnelWayIDs,
                limit: Self.recentMatchedWayHistoryLimit
            )
        }
        for refToken in result.nearbyTunnelCandidateRefs {
            pushUniqueFront(
                refToken,
                into: &recentNearbyTunnelRefs,
                limit: Self.recentMatchedStreetRefHistoryLimit
            )
        }
        updateTunnelApproachState(
            result: result,
            horizontalAccuracyM: horizontalAccuracyM,
            gpsSignalBars: gpsSignalBars
        )
        updateApproachCorridorState(result: result)
        activeCorridorState = result.activeCorridorState
        let resultHighway = result.highway?.lowercased()
        if resultHighway == "motorway" {
            motorwayModeActive = true
        } else if resultHighway == "motorway_link" {
            motorwayModeActive = motorwayModeActive || result.activeCorridorState?.kind == "motorway"
        } else {
            motorwayModeActive = false
        }
        recentMatchHypotheses = result.matchHypotheses
        hadRecentGPSSignalLoss = false
    }

    private func resetWayMatchContinuity() {
        previousMatchedWayID = nil
        previousMatchedHighway = nil
        previousMatchedEndpointProximityM = nil
        previousMatchedStreetRef = nil
        previousMatchedStreetName = nil
        recentMatchedWayIDs.removeAll(keepingCapacity: false)
        recentObservedFixes.removeAll(keepingCapacity: false)
        sameRefUrbanReleaseStreak = 0
        recentMatchedStreetRefs.removeAll(keepingCapacity: false)
        consecutiveNoRefMatchCount = 0
        recentNearbyTunnelWayIDs.removeAll(keepingCapacity: false)
        recentNearbyTunnelRefs.removeAll(keepingCapacity: false)
        resetTunnelApproachState()
        resetApproachCorridorState()
        motorwayModeActive = false
        activeCorridorState = nil
        recentMatchHypotheses.removeAll(keepingCapacity: false)
        matchedFixCount = 0
        hadRecentGPSSignalLoss = false
    }

    private func resetTunnelApproachState() {
        recentTunnelApproachWayIDs.removeAll(keepingCapacity: false)
        recentTunnelApproachRefs.removeAll(keepingCapacity: false)
        tunnelApproachFixCount = 0
        tunnelApproachBaselineAccuracyM = nil
        tunnelApproachBaselineSignalBars = nil
    }

    private func updatedSameRefUrbanReleaseStreak(after result: SpeedLimitResult) -> Int {
        if let streakCount = result.selectionTrace.last(where: { $0.step == "simple_same_ref_urban_release_streak" }).flatMap({ Int($0.detail) }) {
            return max(streakCount, 0)
        }
        return 0
    }

    private func resetApproachCorridorState() {
        approachCorridorState = nil
        approachCorridorFixCount = 0
        approachCorridorStartDepthM = nil
        approachCorridorStartDepthNodes = nil
    }

    private func updateTunnelApproachState(
        result: SpeedLimitResult,
        horizontalAccuracyM: Double,
        gpsSignalBars: Int
    ) {
        let approachTraces = result.candidateTraces.filter(Self.isTunnelApproachCandidateTrace)
        guard !result.isTunnelSegment, !approachTraces.isEmpty else {
            resetTunnelApproachState()
            return
        }

        tunnelApproachFixCount += 1
        if horizontalAccuracyM.isFinite, horizontalAccuracyM >= 0 {
            if let baseline = tunnelApproachBaselineAccuracyM {
                tunnelApproachBaselineAccuracyM = min(baseline, horizontalAccuracyM)
            } else {
                tunnelApproachBaselineAccuracyM = horizontalAccuracyM
            }
        }
        tunnelApproachBaselineSignalBars = max(tunnelApproachBaselineSignalBars ?? gpsSignalBars, gpsSignalBars)

        recentTunnelApproachWayIDs.removeAll(keepingCapacity: false)
        recentTunnelApproachRefs.removeAll(keepingCapacity: false)
        for trace in approachTraces {
            if let wayID = normalizedWayID(trace.wayID) {
                pushUniqueFront(
                    wayID,
                    into: &recentTunnelApproachWayIDs,
                    limit: Self.recentMatchedWayHistoryLimit
                )
            }
            for refToken in V3SpeedLimitService.normalizedRefTokens(trace.streetRef) {
                pushUniqueFront(
                    refToken,
                    into: &recentTunnelApproachRefs,
                    limit: Self.recentMatchedStreetRefHistoryLimit
                )
            }
        }
    }

    private func updateApproachCorridorState(result: SpeedLimitResult) {
        guard result.activeCorridorState == nil else {
            resetApproachCorridorState()
            return
        }
        let corridorTrace = result.candidateTraces.first(where: { trace in
            guard trace.corridorKind != nil,
                  trace.corridorID != nil,
                  trace.corridorSideNodeKey != nil,
                  trace.corridorDepthM != nil,
                  trace.corridorRemainingM != nil,
                  trace.corridorDepthNodes != nil,
                  trace.corridorRemainingNodes != nil else {
                return false
            }
            guard trace.corridorKind == "tunnel" || trace.corridorKind == "motorway" else {
                return false
            }
            return trace.corridorEntryZone == true
        }) ?? approachCorridorState.flatMap { currentState in
            result.candidateTraces.first(where: { trace in
                guard trace.corridorKind == currentState.kind,
                      trace.corridorID == currentState.corridorID,
                      trace.corridorSideNodeKey == currentState.sideNodeKey,
                      let depthM = trace.corridorDepthM,
                      trace.corridorRemainingM != nil,
                      trace.corridorDepthNodes != nil,
                      trace.corridorRemainingNodes != nil else {
                    return false
                }
                return depthM + 6.0 >= currentState.depthM
            })
        }
        guard let trace = corridorTrace,
              let corridorKind = trace.corridorKind,
              let corridorID = trace.corridorID,
              let sideNodeKey = trace.corridorSideNodeKey,
              let depthM = trace.corridorDepthM,
              let remainingM = trace.corridorRemainingM,
        let depthNodes = trace.corridorDepthNodes,
        let remainingNodes = trace.corridorRemainingNodes else {
            resetApproachCorridorState()
            return
        }

        let nextState = CorridorMatchState(
            kind: corridorKind,
            corridorID: corridorID,
            sideNodeKey: sideNodeKey,
            depthM: depthM,
            spanM: depthM + remainingM,
            depthNodes: depthNodes,
            spanNodes: depthNodes + remainingNodes
        )
        if let currentState = approachCorridorState,
           currentState.kind == nextState.kind,
           currentState.corridorID == nextState.corridorID,
           currentState.sideNodeKey == nextState.sideNodeKey,
           nextState.depthM + 6.0 >= currentState.depthM {
            approachCorridorFixCount += 1
            let startDepthM = approachCorridorStartDepthM ?? currentState.depthM
            approachCorridorStartDepthM = min(startDepthM, nextState.depthM)
            let startDepthNodes = approachCorridorStartDepthNodes ?? currentState.depthNodes
            approachCorridorStartDepthNodes = min(startDepthNodes, nextState.depthNodes)
        } else {
            approachCorridorFixCount = 1
            approachCorridorStartDepthM = nextState.depthM
            approachCorridorStartDepthNodes = nextState.depthNodes
        }
        approachCorridorState = nextState
    }

    private static func isTunnelApproachCandidateTrace(_ trace: MatchCandidateTrace) -> Bool {
        let isTunnel = (trace.tunnel ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "yes"
        return isTunnel && trace.portalEligible == true
    }

    private func normalizedWayID(_ raw: String?) -> String? {
        let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalized, !normalized.isEmpty else {
            return nil
        }
        return normalized
    }

    private func pushUniqueFront(_ value: String, into values: inout [String], limit: Int) {
        values.removeAll(where: { $0 == value })
        values.insert(value, at: 0)
        if values.count > limit {
            values.removeLast(values.count - limit)
        }
    }

    func beginSpeedLimitCapture() {
        guard UserCorrectionAvailability.enabled else { return }
        guard drivingControlsAllowed, !isInSpeedCaptureMode else {
            return
        }
        stopSpeechImmediately()
        cancelVisionDismissalVoice()
        let attemptID = prepareSpeedCaptureAttempt()
#if DEBUG
        if ProcessInfo.processInfo.environment["YOUSPEED_GUIDE_ASSUME_SPEECH"] == "1" {
            speedCaptureMode = .listening
            return
        }
#endif
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                let recognizer = try await self.prepareSpeedCaptureRecognizer()
                guard self.speedCaptureAttemptID == attemptID, self.speedCaptureMode == .speakingPrompt else { return }
                self.speedCaptureRecognizer = recognizer
                self.startSpeedCaptureListening()
            } catch {
                guard self.speedCaptureAttemptID == attemptID else { return }
                self.cancelSpeedCapture(reason: "Spracherfassung nicht verfuegbar: \(error.localizedDescription)")
            }
        }
    }

    // Each attempt owns its asynchronous callbacks. Cancellation from a previous
    // recognizer must never end a new correction or discard its transcript.
    private func prepareSpeedCaptureAttempt() -> UUID {
        speedCaptureAttemptID = UUID()
        awaitingSpeedCapturePromptCompletion = false
        speedCapturePromptFallbackTask?.cancel()
        speedCapturePromptFallbackTask = nil
        speedCaptureStartListeningTask?.cancel()
        speedCaptureStartListeningTask = nil
        speedCaptureMode = .speakingPrompt
        localObservationStatus = "Jetzt sprechen."
        speedCaptureLatestTranscript = ""
        speedCaptureDidResolve = false
        return speedCaptureAttemptID
    }

    func deleteLocalObservation(_ observationID: String) {
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                try await localObservationStore.deleteObservation(observationID: observationID)
                localObservationStatus = "Eintrag geloescht."
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Loeschen fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func deleteAllLocalObservations() {
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                let removed = try await localObservationStore.deleteAllObservations()
                localObservationStatus = removed > 0
                    ? "\(removed) lokale Erfassungen geloescht."
                    : "Keine lokalen Erfassungen vorhanden."
                localObservationShareURL = nil
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Alle Eintraege loeschen fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func exportAllLocalObservations() {
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                let result = try await localObservationStore.exportAllLocalObservationsAsOsc()
                localObservationShareURL = result.changesFile
                lastExportDirectoryPath = result.packageDirectory.path
                localObservationStatus = "Export erstellt (\(result.includedCount) Wege): changes.osc"
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Export fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func clearLocalObservationShareURL() {
        localObservationShareURL = nil
    }

    func captureVoiceObservationDraft() {
        let command = observationDraftVoiceCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            localObservationStatus = "Bitte Sprachbefehl eingeben."
            return
        }
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                let observation = try await localObservationStore.captureVoiceCommand(
                    command: command,
                    context: currentObservationCaptureContext()
                )
                observationDraftVoiceCommand = ""
                localObservationStatus = "Beobachtung erfasst: \(observation.intentType.rawValue) (\(observation.state.rawValue))."
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Erfassung fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func lockCurrentSpeedAsObservation() {
        let speed = Int(round(currentSpeedKmh))
        guard speed > 0 else {
            localObservationStatus = "Lock current speed nur mit Geschwindigkeit > 0 km/h."
            return
        }
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                let observation = try await localObservationStore.lockCurrentSpeed(
                    speedKmh: speed,
                    context: currentObservationCaptureContext()
                )
                localObservationStatus = "Speed-Lock erfasst: \(observation.value ?? "?") km/h."
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Speed-Lock fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func approveObservation(_ observationID: String) {
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                _ = try await localObservationStore.reviewAndApproveProposal(observationID: observationID)
                localObservationStatus = "Beobachtung freigegeben fuer Export."
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Freigabe fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func discardObservation(_ observationID: String) {
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                _ = try await localObservationStore.discardObservation(observationID: observationID)
                localObservationStatus = "Beobachtung verworfen."
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Verwerfen fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func exportFirstApprovedObservation() {
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                let approved = try await localObservationStore.fetchObservations(states: [.approvedForExport], limit: 1)
                guard let first = approved.first else {
                    localObservationStatus = "Keine freigegebene Beobachtung fuer Export vorhanden."
                    return
                }
                let export = try await localObservationStore.exportProposalAsOscPackage(observationID: first.id)
                lastExportDirectoryPath = export.packageDirectory.path
                localObservationStatus = "Export erstellt: \(export.packageDirectory.lastPathComponent)"
                await refreshLocalObservations()
            } catch {
                localObservationStatus = "Export fehlgeschlagen: \(error.localizedDescription)"
                lastError = localObservationStatus
            }
        }
    }

    func refreshLocalObservations() async {
        localObservationRefreshRevision &+= 1
        let refreshRevision = localObservationRefreshRevision
        do {
            let observations = try await localObservationStore.fetchObservations(limit: 500)
            guard refreshRevision == localObservationRefreshRevision else { return }
            let resolvedNumeric = Self.resolveLocalSpeedOverrides(from: observations)
            let resolvedValues = Self.resolveLocalSpeedOverrideValues(from: observations)
            let resolvedRevisions = Self.resolveLocalSpeedOverrideRevisions(from: observations)
            localObservations = observations
            localSpeedOverridesByWayID = resolvedNumeric
            localSpeedOverrideValuesByWayID = resolvedValues
            localSpeedOverrideRevisionsByWayID = resolvedRevisions
            if let id = activeLocalSpeedCorrection?.observationID,
               observations.contains(where: { $0.id == id && $0.state == .discarded }) {
                clearActiveLocalSpeedCorrection()
                publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
            }
            if let names = await resolveStreetNames(for: observations),
               refreshRevision == localObservationRefreshRevision {
                localObservationStreetNames = names
            }

        } catch {
            guard refreshRevision == localObservationRefreshRevision else { return }
            localObservationStatus = "Lokale Beobachtungen konnten nicht geladen werden: \(error.localizedDescription)"
            lastError = localObservationStatus
        }
    }

    private nonisolated static func localObservationDirectionScope(
        _ direction: TrafficSignTravelDirection
    ) -> LocalObservationDirectionScope {
        switch direction {
        case .forward: return .forward
        case .reverse: return .backward
        case .unknown: return .unknown
        }
    }

    static func resolveLocalSpeedOverrides(from observations: [LocalObservation]) -> [String: Int] {
        var resolved: [String: Int] = [:]
        for observation in observations.filter({ $0.modality != .computer_vision }) + observations.filter({ $0.modality == .computer_vision }) {
            guard isWayWideRuntimeCorrection(observation) else {
                continue
            }
            guard let wayID = observation.roadCandidateIDs.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !wayID.isEmpty else {
                continue
            }
            let speedCandidate = observation.newSpeedKmh ?? observation.value.flatMap(Int.init)
            guard let speedCandidate, speedCandidate > 0 else {
                continue
            }
            if resolved[wayID] == nil {
                resolved[wayID] = speedCandidate
            }
        }
        return resolved
    }

    static func resolveLocalSpeedOverrideValues(from observations: [LocalObservation]) -> [String: String] {
        var resolved: [String: String] = [:]
        for observation in observations.filter({ $0.modality != .computer_vision }) + observations.filter({ $0.modality == .computer_vision }) {
            guard isWayWideRuntimeCorrection(observation) else {
                continue
            }
            guard let wayID = observation.roadCandidateIDs.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !wayID.isEmpty else {
                continue
            }
            guard let maxspeedValue = observation.value?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
                  !maxspeedValue.isEmpty else {
                continue
            }
            if resolved[wayID] == nil {
                resolved[wayID] = maxspeedValue
            }
        }
        return resolved
    }

    static func resolveLocalSpeedOverrideRevisions(
        from observations: [LocalObservation]
    ) -> [String: String] {
        var resolved: [String: String] = [:]
        for observation in observations.filter({ $0.modality != .computer_vision }) + observations.filter({ $0.modality == .computer_vision }) {
            guard isWayWideRuntimeCorrection(observation),
                  let wayID = observation.roadCandidateIDs.first?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !wayID.isEmpty,
                  let value = observation.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  resolved[wayID] == nil else { continue }
            resolved[wayID] = localSpeedCorrectionRevisionToken(for: observation)
        }
        return resolved
    }

    /// The legacy in-memory cache is direction-blind, so it may only contain
    /// way-wide corrections. Directional camera observations are selected by
    /// the store's indexed matched-way/direction query instead.
    private static func isWayWideRuntimeCorrection(_ observation: LocalObservation) -> Bool {
        // Export supersession is package/approval state only. Retain older
        // runtime-safe history so it becomes effective again if the newer
        // correction is later discarded.
        guard observation.state != .discarded else { return false }
        let hasTypedSemantics = observation.runtimeApplicable != nil
            || observation.operation != nil
            || observation.directionScope != nil
            || observation.applicability != nil
        if hasTypedSemantics {
            guard observation.runtimeApplicable == true,
                  observation.operation == .setMaxspeed,
                  observation.directionScope == .wayWide,
                  observation.applicability == .permanent else { return false }
        } else {
            guard observation.intentType == .set_maxspeed else { return false }
        }
        let normalized = observation.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized == "walk" || normalized == "none" { return true }
        return normalized.flatMap(Int.init).map { (5...200).contains($0) } == true
    }

    private static func localSpeedCorrectionRevisionToken(
        for observation: LocalObservation
    ) -> String {
        "id:\(observation.id)|updated:\(observation.updatedAtUTC)|state:\(observation.state.rawValue)|source:\(observation.sourceVersion)"
    }

    static func speedLimitDisplayText(for maxspeedValue: String?) -> String? {
        switch maxspeedValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "walk":
            return "Schritt"
        default:
            return nil
        }
    }

    private func resolveStreetNames(for observations: [LocalObservation]) async -> [String: String]? {
        guard !mapLookupWorker.isPaused else { return nil }
        let wayIDs = observations
            .compactMap { $0.roadCandidateIDs.first?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !wayIDs.isEmpty else {
            return [:]
        }

        let resolver: V3SpeedLimitService?
        if let speedLimitService {
            resolver = speedLimitService
        } else if !activeDBPath.isEmpty {
            resolver = makeSpeedLimitService(dbPath: activeDBPath)
        } else {
            resolver = nil
        }

        guard let resolver else {
            return [:]
        }
        let lookupPath = activeDBPath
        let lookupBundleSHA = activeBundleDBSHA256
        let lookupGeneration = trafficSignContextGeneration
        do {
            let names = try await Task.detached(priority: .utility) {
                try resolver.lookupStreetNames(forWayIDs: wayIDs)
            }.value
            guard !mapLookupWorker.isPaused,
                  lookupPath == activeDBPath, lookupBundleSHA == activeBundleDBSHA256,
                  lookupGeneration == trafficSignContextGeneration else { return nil }
            return names
        } catch {
            guard !mapLookupWorker.isPaused,
                  lookupPath == activeDBPath, lookupBundleSHA == activeBundleDBSHA256,
                  lookupGeneration == trafficSignContextGeneration else { return nil }
            Self.logger.warning("streetname lookup for local observations failed: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    private func currentObservationCaptureContext() -> LocalObservationCaptureContext {
        let source = activeBundleVersion.isEmpty ? "none" : activeBundleVersion
        let roadCandidates = limitWayID.map { [$0] } ?? []
        let confidence: Double?
        if speedLimitKmh != nil || speedLimitDisplayText != nil {
            confidence = 0.85
        } else if lastLookupNearestCandidateM != nil {
            confidence = 0.55
        } else {
            confidence = nil
        }
        return LocalObservationCaptureContext(
            lat: currentLatitude,
            lon: currentLongitude,
            headingDeg: nil,
            roadCandidateIDs: roadCandidates,
            cityContext: limitCityName,
            streetContext: limitStreetName,
            confidenceCalibrated: confidence,
            sourceVersion: source
        )
    }

    private func startSpeedCapturePromptSpeech() {
        stopSpeechImmediately()
        awaitingSpeedCapturePromptCompletion = true
        speedCaptureMode = .speakingPrompt
        let languageIdentifier = Self.speedCaptureLanguageIdentifier()
        let utterance = AVSpeechUtterance(string: Self.speedCapturePromptText(for: languageIdentifier))
        utterance.voice = AVSpeechSynthesisVoice(language: languageIdentifier)
            ?? AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first ?? languageIdentifier)
        utterance.rate = 0.46
        speedCapturePromptUtteranceID = ObjectIdentifier(utterance)
        trafficSignSpeechUtterance = nil
        prepareSpeechPlaybackAudioSession()
        speakTrackedUtterance(utterance)

        speedCapturePromptFallbackTask?.cancel()
        let attemptID = speedCaptureAttemptID
        speedCapturePromptFallbackTask = Task { [weak self] in
            let fallbackDelayNanos = 3_800_000_000 as UInt64
            try? await Task.sleep(nanoseconds: fallbackDelayNanos)
            guard !Task.isCancelled else {
                return
            }
            await MainActor.run {
                guard let self, self.speedCaptureAttemptID == attemptID, self.awaitingSpeedCapturePromptCompletion else {
                    return
                }
                self.awaitingSpeedCapturePromptCompletion = false
                self.scheduleSpeedCaptureListeningStart()
            }
        }
    }

    private func scheduleSpeedCaptureListeningStart() {
        speedCaptureStartListeningTask?.cancel()
        let attemptID = speedCaptureAttemptID
        speedCaptureStartListeningTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.speedCaptureStartDelayNanos)
            guard !Task.isCancelled else {
                return
            }
            await MainActor.run {
                guard let self else {
                    return
                }
                guard self.speedCaptureAttemptID == attemptID, self.speedCaptureMode == .speakingPrompt else {
                    return
                }
                self.startSpeedCaptureListening()
            }
        }
    }

    private func startSpeedCaptureListening() {
        guard UserCorrectionAvailability.enabled else { return }
        guard !speedCaptureDidResolve else {
            return
        }
        guard speedCaptureMode == .speakingPrompt else {
            return
        }
        guard let recognizer = speedCaptureRecognizer else {
            cancelSpeedCapture(reason: Self.speedCaptureFailureText())
            return
        }
        stopActiveSpeedCaptureRecognition(keepStatus: true)
        speedCaptureLatestTranscript = ""
        speedCaptureDidResolve = false
        speedCaptureMode = .listening
        let languageIdentifier = Self.speedCaptureLanguageIdentifier()
        localObservationStatus = Self.speedCaptureListeningStatus(for: languageIdentifier)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .confirmation
        request.addsPunctuation = false
        request.contextualStrings = Self.speedCaptureContextualStrings(for: languageIdentifier)
        speedCaptureRecognitionRequest = request

        do {
            let audioSession = AVAudioSession.sharedInstance()
            speedCaptureOwnsAudioSession = true
            try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try audioSession.setActive(true)
            // This correction was started on the phone. Do not let an attached
            // CarPlay/headset route silently choose the vehicle microphone.
            // Input preference must be set after category/mode and activation.
            guard let phoneMicrophone = audioSession.availableInputs?.first(where: {
                $0.portType == .builtInMic
            }) else {
                throw ConsumerAppError.io("The iPhone microphone is unavailable.")
            }
            try audioSession.setPreferredInput(phoneMicrophone)
            let inputPorts = audioSession.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
            appendTSRLog("event=voice_capture_audio_route preferred=builtInMic inputs=\(inputPorts)")
            let engine = AVAudioEngine()
            speedCaptureAudioEngine = engine
            let inputNode = engine.inputNode
            inputNode.removeTap(onBus: 0)
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw ConsumerAppError.io("The iPhone microphone has no active audio input.")
            }
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            cancelSpeedCapture(reason: "\(Self.speedCaptureFailureText()) \(error.localizedDescription)")
            return
        }

        let attemptID = speedCaptureAttemptID
        speedCaptureRecognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                self?.handleSpeedCaptureRecognition(
                    attemptID: attemptID,
                    transcript: result?.bestTranscription.formattedString,
                    isFinal: result?.isFinal == true,
                    errorDescription: error?.localizedDescription
                )
            }
        }

        speedCaptureListeningTimeoutTask?.cancel()
        speedCaptureListeningTimeoutTask = Task { [weak self] in
            let timeout = (Self.speedCaptureListeningWindowSeconds * 1_000_000_000) + Self.speedCaptureTimeoutPaddingNanos
            try? await Task.sleep(nanoseconds: timeout)
            guard !Task.isCancelled else {
                return
            }
            await MainActor.run {
                self?.finishSpeedCaptureListening(source: "timeout", attemptID: attemptID)
            }
        }
    }

    private func handleSpeedCaptureRecognition(attemptID: UUID, transcript: String?, isFinal: Bool, errorDescription: String?) {
        guard speedCaptureAttemptID == attemptID, speedCaptureMode == .listening, !speedCaptureDidResolve else { return }
        if let transcript, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            speedCaptureLatestTranscript = transcript
        }
        if let errorDescription {
            if !speedCaptureLatestTranscript.isEmpty {
                finishSpeedCaptureListening(source: "recognition_error_with_transcript", attemptID: attemptID)
            } else {
                cancelSpeedCapture(reason: "\(Self.speedCaptureFailureText()) \(errorDescription)")
            }
        } else if isFinal {
            finishSpeedCaptureListening(source: "final_result", attemptID: attemptID)
        }
    }

    private func finishSpeedCaptureListening(source: String, attemptID: UUID) {
        guard speedCaptureAttemptID == attemptID, speedCaptureMode == .listening, !speedCaptureDidResolve else {
            return
        }
        speedCaptureDidResolve = true
        speedCaptureMode = .evaluating
        speedCaptureListeningTimeoutTask?.cancel()
        speedCaptureListeningTimeoutTask = nil
        stopActiveSpeedCaptureRecognition(keepStatus: true)

        let transcript = speedCaptureLatestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else {
            cancelSpeedCapture(reason: Self.speedCaptureNoSpeechText())
            return
        }
        guard let selection = Self.resolveSpeedCaptureSelection(from: transcript) else {
            Self.logger.notice("capture_speech unmatched transcript=\(transcript, privacy: .private(mask: .hash)) source=\(source, privacy: .public)")
            cancelSpeedCapture(reason: Self.speedCaptureUnmatchedText())
            return
        }
        Self.logger.notice(
            "capture_speech matched transcript=\(transcript, privacy: .private(mask: .hash)) maxspeed=\(selection.value, privacy: .public) source=\(source, privacy: .public)"
        )
        commitSpeedCaptureObservation(selection: selection)
    }

    private func commitSpeedCaptureObservation(selection: SpeedCaptureWhitelistEntry) {
        speedCaptureMode = .saving
        let oldSpeed = speedLimitKmh
        let attemptID = speedCaptureAttemptID
        Task { @MainActor [weak self] in
            guard let self, self.speedCaptureAttemptID == attemptID else {
                return
            }
            do {
                let captureContext = currentObservationCaptureContext()
                let wayID = captureContext.roadCandidateIDs.first ?? "n/a"
                Self.logger.notice(
                    "capture_speech persist begin maxspeed=\(selection.value, privacy: .public) old=\(oldSpeed?.description ?? "n/a", privacy: .public) way=\(wayID, privacy: .public) source=\(captureContext.sourceVersion, privacy: .public)"
                )
                let observation = try await localObservationStore.recordSpeedLimitChange(
                    oldSpeedKmh: oldSpeed,
                    newMaxspeedValue: selection.value,
                    context: captureContext
                )
                guard speedCaptureAttemptID == attemptID else { return }
                // Establish the reference before publishing saved numeric or walking/unlimited input.
                activateLocalSpeedCorrectionIfPossible(selection: selection, observation: observation)
                if let wayID = observation.roadCandidateIDs.first,
                   !wayID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    localSpeedOverrideValuesByWayID[wayID] = selection.value
                    localSpeedOverrideRevisionsByWayID[wayID] =
                        Self.localSpeedCorrectionRevisionToken(for: observation)
                }
                if let numericSpeed = observation.newSpeedKmh,
                   let wayID = observation.roadCandidateIDs.first,
                   !wayID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    localSpeedOverridesByWayID[wayID] = numericSpeed
                    if limitWayID == wayID {
                        currentLocalCorrectionSpeedKmh = numericSpeed
                        currentLocalCorrectionValue = selection.value
                        currentBaseSpeedLimitDisplayText = nil
                        currentBaseUnlimitedSpeedLimitActive = false
                    }
                }
                if let wayID = observation.roadCandidateIDs.first,
                   limitWayID == wayID {
                    if observation.newSpeedKmh == nil {
                        currentLocalCorrectionSpeedKmh = nil
                    }
                    currentLocalCorrectionValue = selection.value
                    currentLocalCorrectionIsUser = true
                    let displayText = Self.speedLimitDisplayText(for: selection.value)
                    currentBaseSpeedLimitDisplayText = displayText
                    currentBaseUnlimitedSpeedLimitActive = false
                    let effective = trafficSignEffectiveLimitResolver.resolve(
                        base: currentBaseEffectiveSpeedLimitState(),
                        currentContext: latestTrafficSignDetectionContext,
                        currentCoordinate: currentCoordinateForTrafficSignEvaluation,
                        timestamp: Date()
                    )
                    publishEffectiveSpeedLimitState(effective)
                }
                let way = observation.roadCandidateIDs.first ?? "n/a"
                localObservationStatus = "Erfasst: way \(way), alt \(oldSpeed?.description ?? "n/a"), neu \(selection.displayLabel)."
                Self.logger.notice(
                    "capture_speech persist saved id=\(observation.id, privacy: .public) way=\(way, privacy: .public) value=\(observation.value ?? "n/a", privacy: .public) state=\(observation.state.rawValue, privacy: .public)"
                )
                await refreshLocalObservations()
                guard speedCaptureAttemptID == attemptID else { return }
                cancelSpeedCapture(reason: nil)
                playSpeedCaptureConfirmationTone()
            } catch {
                guard speedCaptureAttemptID == attemptID else { return }
                let message = "Erfassung fehlgeschlagen: \(error.localizedDescription)"
                localObservationStatus = message
                lastError = message
                Self.logger.error("capture_speech persist failed error=\(error.localizedDescription, privacy: .public)")
                cancelSpeedCapture(reason: message)
            }
        }
    }

    private func playSpeedCaptureConfirmationTone() {
#if DEBUG
        if let testSpeedCaptureConfirmationTone {
            testSpeedCaptureConfirmationTone()
            return
        }
#endif
        captureConfirmationTonePlayer.play()
        Self.logger.notice("capture_speech confirmation_tone played freq_hz=432")
    }

    private func activateLocalSpeedCorrectionIfPossible(selection: SpeedCaptureWhitelistEntry, observation: LocalObservation) {
        let wayID = observation.roadCandidateIDs.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !wayID.isEmpty else {
            activeLocalSpeedCorrection = nil
            return
        }

        activeLocalSpeedCorrection = ActiveLocalSpeedCorrection(
            wayID: wayID,
            maxspeedValue: selection.value,
            numericSpeedKmh: observation.newSpeedKmh ?? Int(selection.value),
            roadIdentity: latestTrafficSignDetectionContext?.roadIdentity,
            direction: latestTrafficSignDetectionContext?.travelDirection ?? .unknown,
            observationID: observation.id
        )
        if wayID == (latestTrafficSignDetectionContext?.wayId ?? limitWayID), let value = SpeedReferenceValue(EffectiveSpeedLimitState.base(localValue: selection.value, bundledSpeedKmh: nil, bundledUnlimited: false).value) {
            speedReference.context(way: wayID, road: latestTrafficSignDetectionContext?.roadIdentity,
                relations: [], direction: latestTrafficSignDetectionContext?.travelDirection.rawValue ?? "unknown", stable: true)
            speedReference.voice(id: observation.id, value: value)
        }
        trafficSignOverridePolicy.clear()

        Self.logger.notice(
            "capture_corr session_started way=\(wayID, privacy: .public) value=\(selection.value, privacy: .public)"
        )
    }

    private func clearActiveLocalSpeedCorrection() {
        activeLocalSpeedCorrection = nil
        currentLocalCorrectionValue = nil
        currentLocalCorrectionSpeedKmh = nil
        currentLocalCorrectionIsUser = false
        currentBaseSpeedLimitDisplayText = nil
        currentBaseUnlimitedSpeedLimitActive = currentBundledUnlimitedSpeedLimitActive
        trafficSignOverridePolicy.clear()
    }

    private func applyActiveLocalSpeedCorrectionIfNeeded(for result: SpeedLimitResult, lat _: Double, lon _: Double, timestamp: Date = Date(), direction: TrafficSignTravelDirection = .unknown, horizontalAccuracyM:Double? = nil) -> String? {
        let referenceGeneration = speedReference.output?.generation
        let selectedValue = SpeedReferenceValue(EffectiveSpeedLimitState.base(localValue:nil,
            bundledSpeedKmh:result.speedLimitKmh,bundledUnlimited:isBundledExplicitUnlimitedMatch(result:result,localOverrideValue:nil)).value)
        let selectedDistance = result.candidateTraces.first { $0.isSelected && $0.wayID == result.wayID }?.distanceM
        let bundleFix = horizontalAccuracyM.flatMap { accuracy in selectedDistance.map { distance in
            SpeedReferenceBundleFix(sourceTime:timestamp.timeIntervalSince1970,ageSeconds:Date().timeIntervalSince(timestamp),
                accuracyMetres:accuracy,matchDistanceMetres:distance,applicable:selectedValue != nil)
        }}
        speedReference.context(way: result.wayID,
            road: DrivingRoadIdentity.key(ref: result.streetRef, name: result.streetBaseName, highway: result.highway),
            relations: Set((result.routeRelationMemberships ?? []).compactMap { $0.sourceRelationID.map(String.init) }),
            direction: direction.rawValue, stable: result.wayID != nil, bundleFix:bundleFix)
        if speedReference.output?.generation != referenceGeneration,
           ["direction_reversal", "road_relation_exit"].contains(speedReference.lastEventReason) {
            // Retire producer assertions as well, so their old physical IDs
            // cannot be re-offered under the newly confirmed road scope.
            conditionalOCRLive.removeAll(); conditionalOCRLiveAliases.removeAll()
            invalidateTrafficSignOverrideForBaseSourceMutation()
        }
        guard let value = speedReference.voice else { clearActiveLocalSpeedCorrection(); return nil }
        switch value.kind { case "numeric": return value.kmh.map(String.init); case "walk": return "walk"; case "unlimited": return "none"; default: return nil }
    }

    private func makeTrafficSignSourceSignature(
        result: SpeedLimitResult,
        localOverrideValue: String?,
        travelDirection: TrafficSignTravelDirection
    ) -> TrafficSignRuntimeSourceSignature {
        let bundle = activeBundleVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let way = result.wayID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "none"
        let osmValue: String
        if result.isUnlimitedSpeedLimit == true {
            osmValue = "unlimited"
        } else {
            osmValue = result.speedLimitKmh.map(String.init) ?? "none"
        }
        let bundleSHA = activeBundleDBSHA256?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let osmRevision = "bundle:\(bundle.isEmpty ? "none" : bundle)|sha256:\(bundleSHA ?? "unverified")|way:\(way.isEmpty ? "none" : way)|direction:\(travelDirection.rawValue)|maxspeed:\(osmValue)"
        let localRevision = localOverrideValue.map { value in
            let correctionRevision = localSpeedOverrideRevisionsByWayID[way]
                ?? "unversioned"
            return "way:\(way.isEmpty ? "none" : way)|maxspeed:\(value)|revision:\(correctionRevision)"
        }
        return TrafficSignRuntimeSourceSignature(
            osmRevision: osmRevision,
            localCorrectionRevision: localRevision,
            bundleSHA256: bundleSHA
        )
    }

    private func makeTrafficSignDetectionContext(
        result: SpeedLimitResult,
        latitude: Double,
        longitude: Double,
        headingDegrees: Double?,
        travelDirection: TrafficSignTravelDirection,
        sourceSignature: TrafficSignRuntimeSourceSignature,
        traversal: TrafficSignTraversalUpdate
    ) -> TrafficSignDetectionContext? {
        guard let wayId = result.wayID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !wayId.isEmpty,
              let headingDegrees,
              headingDegrees.isFinite,
              headingDegrees >= 0,
              headingDegrees < 360 else {
            return nil
        }
        let context = TrafficSignDetectionContext(
            wayId: wayId,
            latitude: latitude,
            longitude: longitude,
            headingDegrees: headingDegrees,
            travelDirection: travelDirection,
            sourceSignature: sourceSignature,
            routeContinuityAvailable: result.routeContinuityAvailable == true,
            // Each frame freezes the raw memberships of the recognized way.
            // Assertion narrowing begins only after passage commit; using the
            // traversal tracker's already-narrowed set here loses valid groups.
            routeRelationMemberships: result.routeRelationMemberships ?? [],
            traversalEpoch: traversal.epoch,
            matchedWayStable: matchedFixCount >= 1
                && (previousMatchedWayID == wayId || traversal.continuouslyRelated),
            roadIdentity: DrivingRoadIdentity.key(ref: result.streetRef, name: result.streetBaseName, highway: result.highway)
        )
        return context.isValid ? context : nil
    }

    private static func hasSameTrafficSignRoadIdentity(
        _ lhs: TrafficSignDetectionContext?,
        _ rhs: TrafficSignDetectionContext?
    ) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.traversalEpoch == rhs.traversalEpoch
                && lhs.sourceSignature.bundleRevision == rhs.sourceSignature.bundleRevision
        case (.some, nil), (nil, .some):
            return false
        }
    }

    nonisolated static func trafficSignTravelDirection(
        for result: SpeedLimitResult,
        headingDegrees: Double?
    ) -> TrafficSignTravelDirection {
        guard let headingDegrees,
              headingDegrees.isFinite,
              headingDegrees >= 0,
              headingDegrees < 360,
              let rawWayID = result.wayID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawWayID.isEmpty else { return .unknown }
        let wayHeading: Double
        if let tangent = result.applicabilityGeometry?.localTangentDeg {
            // A curved way's endpoints need not describe its direction at this fix.
            guard result.applicabilityGeometry?.wayId == rawWayID,
                  tangent.isFinite, (0..<360).contains(tangent) else { return .unknown }
            wayHeading = tangent
        } else {
            // Older serialized results may not include local geometry.
            guard let hypothesis = result.matchHypotheses.first(where: { $0.wayID == rawWayID }),
                  let startLat = hypothesis.startLat, let startLon = hypothesis.startLon,
                  let endLat = hypothesis.endLat, let endLon = hypothesis.endLon,
                  let bearing = initialBearingDegrees(startLatitude: startLat, startLongitude: startLon,
                    endLatitude: endLat, endLongitude: endLon) else { return .unknown }
            wayHeading = bearing
        }
        let clockwise = (headingDegrees - wayHeading + 360).truncatingRemainder(dividingBy: 360)
        let difference = min(clockwise, 360 - clockwise)
        return difference <= 90 ? .forward : .reverse
    }

    nonisolated static func reliableReferenceTravelDirection(
        for result: SpeedLimitResult, location: CLLocation, now: Date = Date()
    ) -> TrafficSignTravelDirection {
        let ageMs = now.timeIntervalSince(location.timestamp) * 1000
        // Reuse the existing road-context accuracy/freshness bounds and the
        // road-path trajectory's minimum moving speed. Stationary GPS course
        // noise and coordinate-derived headings are not reversal evidence.
        guard ageMs.isFinite, (0...TSRApplicabilityConfiguration.maxContextAgeMs).contains(ageMs),
              location.speed.isFinite, location.speed >= 1,
              location.horizontalAccuracy.isFinite,
              (0...TSRApplicabilityConfiguration.maxGpsAccuracyM).contains(location.horizontalAccuracy),
              location.courseAccuracy.isFinite,
              (0...TSRApplicabilityConfiguration.maxCourseAccuracyDeg).contains(location.courseAccuracy),
              location.course.isFinite, (0..<360).contains(location.course) else { return .unknown }
        return trafficSignTravelDirection(for: result, headingDegrees: location.course)
    }

    nonisolated static func authoritativeLookupStatus(
        wayID: String?, state: EffectiveSpeedLimitState
    ) -> String {
        if state.source.isStale { return "matched_last_known" }
        if state.value == .unlimited { return "matched_unlimited" }
        if state.value == .unknown { return wayID == nil ? "no_match" : "matched_no_speed" }
        if state.source == .camera { return "matched_camera_override" }
        if state.source == .localCorrection { return "matched_local_override" }
        return "matched"
    }

    nonisolated static func trafficSignHeading(
        reportedCourseDegrees: Double?,
        previousCoordinate: CLLocationCoordinate2D?,
        currentCoordinate: CLLocationCoordinate2D
    ) -> Double? {
        if let reportedCourseDegrees,
           reportedCourseDegrees.isFinite,
           reportedCourseDegrees >= 0,
           reportedCourseDegrees < 360 {
            return reportedCourseDegrees
        }
        guard let previousCoordinate else { return nil }
        return initialBearingDegrees(
            startLatitude: previousCoordinate.latitude,
            startLongitude: previousCoordinate.longitude,
            endLatitude: currentCoordinate.latitude,
            endLongitude: currentCoordinate.longitude
        )
    }

    nonisolated private static func initialBearingDegrees(
        startLatitude: Double,
        startLongitude: Double,
        endLatitude: Double,
        endLongitude: Double
    ) -> Double? {
        let latitude1 = startLatitude * .pi / 180
        let latitude2 = endLatitude * .pi / 180
        let longitudeDelta = (endLongitude - startLongitude) * .pi / 180
        let y = sin(longitudeDelta) * cos(latitude2)
        let x = cos(latitude1) * sin(latitude2)
            - sin(latitude1) * cos(latitude2) * cos(longitudeDelta)
        guard x.isFinite, y.isFinite, abs(x) + abs(y) > 1e-12 else { return nil }
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    private func cancelSpeedCapture(reason: String?) {
        speedCaptureAttemptID = UUID()
        stopActiveSpeedCaptureRecognition(keepStatus: true)
        speedCaptureStartListeningTask?.cancel()
        speedCaptureStartListeningTask = nil
        speedCapturePromptFallbackTask?.cancel()
        speedCapturePromptFallbackTask = nil
        speedCaptureListeningTimeoutTask?.cancel()
        speedCaptureListeningTimeoutTask = nil
        awaitingSpeedCapturePromptCompletion = false
        speedCaptureLatestTranscript = ""
        speedCaptureDidResolve = false
        speedCaptureMode = .idle
        if let reason, !reason.isEmpty {
            localObservationStatus = reason
        }
    }

    private func stopActiveSpeedCaptureRecognition(keepStatus: Bool) {
        speedCaptureRecognitionTask?.cancel()
        speedCaptureRecognitionTask = nil
        speedCaptureRecognitionRequest?.endAudio()
        speedCaptureRecognitionRequest = nil
        if let engine = speedCaptureAudioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
        }
        speedCaptureAudioEngine = nil
        if speedCaptureOwnsAudioSession {
            speedCaptureOwnsAudioSession = false
            let session = AVAudioSession.sharedInstance()
            try? session.setPreferredInput(nil)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        if !keepStatus {
            localObservationStatus = ""
        }
    }

    private func prepareSpeedCaptureRecognizer() async throws -> SFSpeechRecognizer {
        guard UserCorrectionAvailability.enabled else {
            throw ConsumerAppError.io("User voice corrections are disabled.")
        }
        let speechAuth = await requestSpeechRecognitionAuthorization()
        guard speechAuth == .authorized else {
            throw ConsumerAppError.io(Self.speechAuthorizationDescription(speechAuth))
        }
        let hasMicPermission = await requestMicrophonePermission()
        guard hasMicPermission else {
            throw ConsumerAppError.io("Mikrofonberechtigung wurde nicht erteilt.")
        }
        let languageIdentifier = Self.speedCaptureLanguageIdentifier()
        guard let locale = Self.resolvePreferredSpeechLocale() else {
            throw ConsumerAppError.io("\(Self.speedCaptureLanguageDisplayName(languageIdentifier)) on-device speech recognition is not available.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw ConsumerAppError.io("SFSpeechRecognizer konnte nicht erstellt werden.")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw ConsumerAppError.io("On-Device-Spracherkennung fuer \(locale.identifier) nicht verfuegbar.")
        }
        return recognizer
    }

    private func requestSpeechRecognitionAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        guard UserCorrectionAvailability.enabled else { return false }
        return await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission(completionHandler: { granted in
                continuation.resume(returning: granted)
            })
        }
    }

    private static func resolvePreferredSpeechLocale() -> Locale? {
        let supported = SFSpeechRecognizer.supportedLocales()
        let languageIdentifier = speedCaptureLanguageIdentifier()
        let preferred = Locale(identifier: languageIdentifier)
        if supported.contains(where: { $0.identifier.caseInsensitiveCompare(preferred.identifier) == .orderedSame }) {
            return preferred
        }
        let languageCode = languageIdentifier.split(separator: "-", maxSplits: 1).first.map(String.init) ?? languageIdentifier
        return supported.first { $0.identifier.lowercased().hasPrefix(languageCode.lowercased()) }
    }

    private static func speechAuthorizationDescription(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "Spracherkennung ist noch nicht freigegeben."
        case .denied:
            return "Spracherkennung in iOS-Einstellungen aktivieren."
        case .restricted:
            return "Spracherkennung ist auf diesem Geraet eingeschraenkt."
        case .authorized:
            return "Spracherkennung autorisiert."
        @unknown default:
            return "Unbekannter Spracherkennungsstatus."
        }
    }

    private static func resolveSpeedCaptureSelection(from transcript: String) -> SpeedCaptureWhitelistEntry? {
        let normalized = normalizeSpeedCaptureTranscript(transcript)
        guard !normalized.isEmpty else {
            return nil
        }

        var candidates = Set<String>()
        let nsRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        let languageIdentifier = speedCaptureLanguageIdentifier()
        let whitelist = speedCaptureWhitelistByPriority(for: languageIdentifier)
        let valueSet = Set(whitelist.map(\.value))
        if let regex = try? NSRegularExpression(pattern: #"\b([0-9]{2,3})\b"#) {
            for match in regex.matches(in: normalized, range: nsRange) {
                guard let range = Range(match.range(at: 1), in: normalized) else {
                    continue
                }
                let token = String(normalized[range])
                if valueSet.contains(token) {
                    candidates.insert(token)
                }
            }
        }

        for (phrase, value) in speedCapturePhraseToValue(for: languageIdentifier) {
            if normalized.contains(phrase) {
                candidates.insert(value)
            }
        }

        guard !candidates.isEmpty else {
            return nil
        }

        for entry in whitelist where candidates.contains(entry.value) {
            return entry
        }
        return nil
    }

    private static func normalizeSpeedCaptureTranscript(_ raw: String) -> String {
        raw
            .lowercased()
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "ß", with: "ss")
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func routeDatabaseForCoordinate(
        lat: Double,
        lon: Double,
        speedKmh: Double,
        headingDegrees: Double?,
        headingAccuracyDegrees: Double?,
        horizontalAccuracyM: Double,
        fixTimestamp: String,
        locationTimestamp: Date,
        fixID: Int,
        requestToken: LatestPendingLookupWorker.Token
    ) async {
        guard requestToken.isCurrent, isDriving, !mapLookupWorker.isPaused else { return }
        let routingContextGeneration = trafficSignContextGeneration
        do {
            let routes = try await bundleManager.resolveLocalBundleRoutes(
                lat: lat,
                lon: lon,
                fallbackDBPath: nil
            )
            guard requestToken.isCurrent, isDriving else { return }
            // Only actual covering bundles count for the download recommendation.
            if fixID == latestTrafficSignLookupFixID {
                let validFix = FirstLocationPackPolicy.acceptsFix(latitude: lat, longitude: lon,
                    accuracy: horizontalAccuracyM, timestamp: locationTimestamp.timeIntervalSince1970,
                    now: Date().timeIntervalSince1970)
                let covered = !routes.isEmpty
                missingCoverageDownloadOptionID = validFix ? regionalPackCatalog?.recommendedDownloadID(
                    longitude: lon, latitude: lat, hasInstalledCoverage: covered,
                    availableDownloadIDs: Set(bundleDownloadSections.flatMap(\.options).map(\.id))
                ) : nil
            }
            guard requestToken.isCurrent, isDriving, fixID == latestTrafficSignLookupFixID else { return }
            guard !routes.isEmpty else {
                clearActiveBundleSource()
                return
            }

            let route: LocalBundleRoute
            if routes.count == 1 {
                route = routes[0]
            } else {
                let probeRoutes = routes
                let probeRadiusM = Self.lookupRadius(forHorizontalAccuracy: horizontalAccuracyM)
                let probeMaxCandidates = lookupMaxCandidates
                let matchingModel = matcherDebugProfile.matchingModel
                let servicePool = speedLimitServicePool
                let probes = await Task.detached(priority: .utility) {
                    probeRoutes.compactMap { candidate -> BundleRouteProbe? in
                        do {
                            let service = servicePool.service(
                                dbPath: candidate.dbPath,
                                bundleIdentity: candidate.dbSHA256,
                                countryCode: candidate.countryCode,
                                matchingModel: matchingModel,
                                regulationRegion: { SpeedRegulationRegions.bundled?.region(latitude: $0, longitude: $1) }
                            )
                            let result = try service.lookupSpeedLimit(
                                lat: lat,
                                lon: lon,
                                radiusM: probeRadiusM,
                                maxCandidates: probeMaxCandidates,
                                headingDeg: headingDegrees,
                                headingAccuracyDeg: headingAccuracyDegrees,
                                speedKmh: speedKmh,
                                horizontalAccuracyM: horizontalAccuracyM
                            )
                            let counts = try service.bundleRouteFeatureCounts(lat: lat, lon: lon,
                                radiusM: probeRadiusM, maxCandidates: probeMaxCandidates)
                            return BundleRouteProbe(
                                route: candidate,
                                hasWayMatch: result.wayID != nil,
                                hasSpeedMatch: result.speedLimitKmh != nil || result.isUnlimitedSpeedLimit == true,
                                nearestCandidateDistanceM: result.nearestCandidateDistanceM,
                                nearestSpeedCandidateDistanceM: result.nearestSpeedCandidateDistanceM,
                                candidateCount: counts.candidateCount,
                                speedCandidateCount: counts.speedCandidateCount
                            )
                        } catch {
                            return nil
                        }
                    }
                }.value
                route = BundleRouteSelection.choose(probes: probes, currentDBPath: activeDBPath, coveringRoutes: routes) ?? routes[0]
            }
            guard !mapLookupWorker.isPaused,
                  requestToken.isCurrent, isDriving, fixID == latestTrafficSignLookupFixID,
                  routingContextGeneration == trafficSignContextGeneration else { return }
            let routeCountryCode = normalizedCountryCode(route.countryCode)
            let routeChanged = route.dbPath != activeDBPath
                || route.bundleVersion != activeBundleVersion
                || route.dbSHA256?.lowercased() != activeBundleDBSHA256?.lowercased()
            let mapCountryChanged = routeCountryCode != nil && routeCountryCode != activeMapCountryCode
            guard routeChanged || mapCountryChanged else {
                return
            }
            if routeChanged {
                invalidateTrafficSignOverrideIfBundleWillChange(
                    bundleVersion: route.bundleVersion,
                    dbPath: route.dbPath,
                    dbSHA256: route.dbSHA256
                )
                activeDBPath = route.dbPath
                activeBundleVersion = route.bundleVersion
                activeBundleDBSHA256 = route.dbSHA256
            }

            // The country selected by the resolved map route is the common
            // transition key for the map service, penalty rules, model pack,
            // and presentation catalog. A country change must rebuild the
            // service even when two adjacent routes happen to share a DB.
            if mapCountryChanged {
                cameraTownLocality.selectCountry(routeCountryCode)
                inventoryEstablishedCityContext=nil;inventoryTownBoundaryWayID=nil;inventoryEndResetScope=nil
                inventoryTownOrigin=nil;inventoryEndOrigin=nil
                inventorySecondaryDisplay.reset();inventorySecondarySign=nil
                secondaryDisplayChangeReason="country_changed"
                resetTrafficSignPictogram()
            }
            activeMapCountryCode = routeCountryCode ?? activeMapCountryCode
            if routeChanged || mapCountryChanged {
                if routeChanged && !mapCountryChanged {
                    inventorySecondaryDisplay.reset();inventorySecondarySign=nil
                    secondaryDisplayChangeReason="bundle_changed"
                    resetTrafficSignPictogram()
                }
                speedLimitService = makeSpeedLimitService(
                    dbPath: route.dbPath,
                    preferredCountryCode: route.countryCode
                )
                await applyCountryContextForActiveBundle(
                    preferredCountryCode: route.countryCode,
                    modelSelectionReason: routeChanged ? "bundle_route_switch" : "first_location_bundle_selection"
                )
            }
            if routeChanged {
                resetWayMatchContinuity()
                appendLookupEvent(
                    "\(fixTimestamp) fix=\(fixID) db_switch region=\(route.region) version=\(route.bundleVersion) db=\(URL(fileURLWithPath: route.dbPath).lastPathComponent) country=\(route.countryCode ?? "unknown")"
                )
            }
        } catch {
            if requestToken.isCurrent, isDriving, fixID == latestTrafficSignLookupFixID {
                missingCoverageDownloadOptionID = nil
                clearActiveBundleSource()
            }
            Self.logger.warning("regional db route failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func updateSpeedLimit(
        for location: CLLocation,
        fixID: Int,
        requestToken: LatestPendingLookupWorker.Token,
        speedKmh: Double,
        headingDegrees: Double?,
        headingAccuracyDegrees: Double?
    ) async {
        guard requestToken.isCurrent, isDriving, !mapLookupWorker.isPaused,
              fixID == latestTrafficSignLookupFixID else { return }
        let fixTimestamp = Self.lookupTimestampFormatter.string(from: location.timestamp)
        let fixTimestampISO = Self.isoFormatter.string(from: location.timestamp)
        let lat = location.coordinate.latitude
        let lon = location.coordinate.longitude
        let hAcc = location.horizontalAccuracy
        let vAcc = location.verticalAccuracy
        let rawCourse = location.course
        let course = headingDegrees
        let courseAccuracy = headingAccuracyDegrees

        await routeDatabaseForCoordinate(
            lat: lat,
            lon: lon,
            speedKmh: speedKmh,
            headingDegrees: course,
            headingAccuracyDegrees: courseAccuracy,
            horizontalAccuracyM: hAcc,
            fixTimestamp: fixTimestamp,
            locationTimestamp: location.timestamp,
            fixID: fixID,
            requestToken: requestToken
        )

        guard requestToken.isCurrent, isDriving, !mapLookupWorker.isPaused,
              fixID == latestTrafficSignLookupFixID else { return }

        guard let service = speedLimitService else {
            speedReference.context(way: nil, road: nil, relations: [], direction: "unknown", stable: false)
            wasDrivingBanWarningActive = false
            publishEffectiveSpeedLimitState(.none)
            resetTunnelModeTracking()
            matchedFixCount = 0
            hadRecentGPSSignalLoss = true
            appendLookupEvent(
                "\(fixTimestamp) fix=\(fixID) lat=\(String(format: "%.5f", lat)) lon=\(String(format: "%.5f", lon)) speed_kmh=\(String(format: "%.1f", speedKmh)) hacc_m=\(String(format: "%.1f", hAcc)) status=no_service"
            )
            appendGPSFixCSV(
                fixID: fixID,
                timestampISO: fixTimestampISO,
                lat: lat,
                lon: lon,
                speedKmh: speedKmh,
                horizontalAccM: hAcc,
                verticalAccM: vAcc,
                courseDeg: rawCourse,
                status: "no_service",
                result: nil,
                errorText: nil
            )
            return
        }
        let radiusM = Self.lookupRadius(forHorizontalAccuracy: hAcc)
        let maxCandidates = lookupMaxCandidates
        let matchContext = currentWayMatchContext()
        let gpsBars = gpsSignalBars
        let lookupContextGeneration = trafficSignContextGeneration
        let upcomingGeneration = upcomingSpeedLimitGeneration
        // Freeze identity of the database used by this lookup before leaving the owner actor.
        let collectionBundleVersion = activeBundleVersion
        let collectionBundleSHA256 = activeBundleDBSHA256
        await Task.detached(priority: .utility) {
            do {
                let rawResult = try service.lookupSpeedLimit(
                    lat: lat,
                    lon: lon,
                    radiusM: radiusM,
                    maxCandidates: maxCandidates,
                    matchContext: matchContext,
                    headingDeg: course,
                    headingAccuracyDeg: courseAccuracy,
                    speedKmh: speedKmh,
                    horizontalAccuracyM: hAcc,
                    gpsSignalBars: gpsBars,
                    inventoryFixUsable: location.timestamp <= Date().addingTimeInterval(1)
                        && Date().timeIntervalSince(location.timestamp) <= 3,
                    observationTimestamp: location.timestamp
                )
                let lookupCompletedAt=Date()
                let travelDirection = Self.trafficSignTravelDirection(
                    for: rawResult,
                    headingDegrees: course
                )
                await MainActor.run {
                    var result=rawResult
                    guard !self.mapLookupWorker.isPaused,
                          requestToken.isCurrent, self.isDriving, fixID == self.latestTrafficSignLookupFixID,
                          lookupContextGeneration == self.trafficSignContextGeneration else {
                        self.appendLookupEvent(
                            "\(fixTimestamp) fix=\(fixID) status=stale_lookup_or_source_discarded"
                        )
                        return
                    }
                    if upcomingGeneration == self.upcomingSpeedLimitGeneration {
                        self.consumeUpcomingSpeedLimit(result.upcomingSpeedLimits, location: location,
                            requiresCertifiedContinuation: result.inventorySigns?.direction == nil)
                    }
                    self.consumeInventorySigns(result, location: location, speedKmh: speedKmh, lookupCompletedAt:lookupCompletedAt)
                    self.applyInventoryCityLatch(&result)
                    result = self.cameraTownLocality.applying(to: result, countryCode: self.activeMapCountryCode,
                        region: SpeedRegulationRegions.bundled?.region(latitude: lat, longitude: lon))
                    let referenceDirection = Self.reliableReferenceTravelDirection(for: result, location: location)
                    let propagatedOverrideValue = self.applyActiveLocalSpeedCorrectionIfNeeded(for: result, lat: lat, lon: lon, timestamp: location.timestamp, direction: referenceDirection, horizontalAccuracyM:hAcc)
                    let localOverrideValue = propagatedOverrideValue
                    let localOverride = localOverrideValue.flatMap(Int.init)
                    let sourceSignature = self.makeTrafficSignSourceSignature(
                        result: result,
                        localOverrideValue: localOverrideValue,
                        travelDirection: travelDirection
                    )
                    let geometryGap = result.wayID == nil
                        && result.candidateCount == 0
                        && result.speedCandidateCount == 0
                    if result.wayID != nil {
                        if let speed = result.speedLimitKmh {
                            self.lastKnownBundleSpeedLimitKmh = speed
                            self.lastKnownBundleSpeedLimitAt = location.timestamp
                            self.lastKnownBundleSpeedLimitCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                            self.lastKnownBundleDBPath = self.activeDBPath
                        } else {
                            self.lastKnownBundleSpeedLimitKmh = nil
                            self.lastKnownBundleSpeedLimitAt = nil
                            self.lastKnownBundleSpeedLimitCoordinate = nil
                            self.lastKnownBundleDBPath = nil
                        }
                        self.staleBundleSpeedLimitActive = false
                    } else if geometryGap,
                              let lastSpeed = self.lastKnownBundleSpeedLimitKmh,
                              self.lastKnownBundleDBPath == self.activeDBPath,
                              let lastAt = self.lastKnownBundleSpeedLimitAt,
                              let lastCoordinate = self.lastKnownBundleSpeedLimitCoordinate,
                              location.timestamp.timeIntervalSince(lastAt) >= 0,
                              location.timestamp.timeIntervalSince(lastAt) <= Self.staleBundleSpeedLimitMaxAge,
                              CLLocation(latitude: lat, longitude: lon).distance(
                                from: CLLocation(latitude: lastCoordinate.latitude, longitude: lastCoordinate.longitude)
                              ) <= Self.staleBundleSpeedLimitMaxDistanceM {
                        self.currentBundledSpeedLimitKmh = lastSpeed
                        self.staleBundleSpeedLimitActive = true
                    } else {
                        self.staleBundleSpeedLimitActive = false
                        self.currentBundledSpeedLimitKmh = result.speedLimitKmh
                    }
                    if !self.staleBundleSpeedLimitActive {
                        self.currentBundledSpeedLimitKmh = result.speedLimitKmh
                        self.currentBundleSpeedProvenance=result.bundleSpeedProvenance
                            ?? BundleSpeedProvenance.legacy(speedSource:result.speedSource,wayID:result.wayID)
                    }
                    self.currentLocalCorrectionSpeedKmh = localOverride
                    self.currentLocalCorrectionValue = localOverrideValue
                    self.currentLocalCorrectionIsUser = propagatedOverrideValue != nil
                    let baseSpeedLimitDisplayText = Self.speedLimitDisplayText(
                        for: localOverrideValue
                    )
                    let bundledUnlimitedMatch = self.isBundledExplicitUnlimitedMatch(
                        result: result,
                        localOverrideValue: nil
                    )
                    let baseUnlimitedMatch = localOverrideValue == nil
                        && bundledUnlimitedMatch
                    self.currentBaseSpeedLimitDisplayText = baseSpeedLimitDisplayText
                    self.currentBundledUnlimitedSpeedLimitActive = bundledUnlimitedMatch
                    self.currentBaseUnlimitedSpeedLimitActive = baseUnlimitedMatch
                    if result.inventorySigns?.activeRule?.isCancellation == true {
                        // An end interval cannot turn a derived settlement
                        // change into a full boundary reset of a known zone.
                        self.lastLookupInsideCity=result.insideCity
                        self.lastLookupCitySource=result.citySource ?? "n/a"
                    } else {
                        self.applyBundledSettlementContext(
                            insideCity: result.insideCity, source: result.citySource, timestamp: location.timestamp,
                            coordinate: TrafficSignCoordinate(latitude: lat, longitude: lon)
                        )
                    }
                    self.currentTrafficSignSourceSignature = sourceSignature
                    let nextTrafficSignContext: TrafficSignDetectionContext?
                    let journalPlaceMatchStable: Bool
                    if let wayID = result.wayID?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !wayID.isEmpty {
                        let traversal = self.trafficSignTraversalTracker.update(
                            wayID: wayID,
                            direction: travelDirection,
                            continuityAvailable: result.routeContinuityAvailable == true,
                            memberships: result.routeRelationMemberships ?? [],
                            roadIdentity: DrivingRoadIdentity.key(ref: result.streetRef, name: result.streetBaseName, highway: result.highway)
                        )
                        journalPlaceMatchStable = self.matchedFixCount >= 1
                            && (self.previousMatchedWayID == wayID || traversal.continuouslyRelated)
                        nextTrafficSignContext = self.makeTrafficSignDetectionContext(
                            result: result,
                            latitude: lat,
                            longitude: lon,
                            headingDegrees: course,
                            travelDirection: travelDirection,
                            sourceSignature: sourceSignature,
                            traversal: traversal
                        )
                    } else {
                        nextTrafficSignContext = nil
                        journalPlaceMatchStable = false
                    }
                    self.limitWayID = result.wayID
                    self.lastLookupHighway = result.wayID == nil ? nil : result.highway
                    self.limitStreetName = result.streetName
                    self.limitStreetBaseName = result.streetBaseName
                    self.limitStreetRef = result.streetRef
                    self.limitCityName = result.cityName
                    self.limitCityPlaceName = result.cityPlaceName
                    self.limitCityDistrictName = result.cityDistrictName
                    if journalPlaceMatchStable,
                       location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 50,
                       (-1...3).contains(Date().timeIntervalSince(location.timestamp)) {
                        TripJournal.shared.matchedPlace(at: location.timestamp,
                            streetName: result.streetName, cityName: result.cityName,
                            latitude: lat, longitude: lon, accuracy: location.horizontalAccuracy)
                    }
                    // Ordinary matcher transitions, including a definite
                    // relation exit, do not advance the hard async generation.
                    // The traversal epoch drives fusion splitting and resolver
                    // clearing; generations are reserved for lifecycle/bundle
                    // invalidation so a first missing frame cannot go stale.
                    self.currentTrafficSignTravelDirection = travelDirection
                    self.latestTrafficSignMapFix = result.applicabilityGeometry.map {
                        TSRMapFix(geometry: $0, timestampMs: location.timestamp.timeIntervalSince1970 * 1000,
                            accuracyM: hAcc, courseDeg: course, courseAccuracyDeg: courseAccuracy,
                            stable: nextTrafficSignContext?.matchedWayStable == true)
                    }
                    self.latestCollectionPhoneRoadMatch = SignCollectionPhoneRoadMatch(
                        osmWayID: result.wayID, bundleVersion: collectionBundleVersion, bundleDBSHA256: collectionBundleSHA256,
                        matchedFixAt: location.timestamp, travelDirection: travelDirection.rawValue,
                        matchedWayStable: nextTrafficSignContext?.matchedWayStable == true)
                    self.latestTrafficSignDetectionContext = nextTrafficSignContext
                    if let rule = result.conditionalRuleContext, let way = result.wayID,
                       !(result.speedSource?.hasPrefix("INVENTORY_") ?? false) {
                        self.conditionalClockContext = (rule, way, self.activeDBPath, self.trafficSignContextGeneration)
                    } else { self.conditionalClockContext = nil }
                    self.conditionalClockMinute = Int(floor(Date().timeIntervalSince1970 / 60))
                    self.trafficSignFrameContextIsCurrent = true
                    self.updateTrafficSignWriteGate()
                    let bundleValue = EffectiveSpeedLimitState.base(localValue: nil,
                        bundledSpeedKmh: result.speedLimitKmh, bundledUnlimited: bundledUnlimitedMatch).value
                    let selectedBundleValue = result.wayID == nil ? nil : SpeedReferenceValue(bundleValue)
                    self.conditionalBundleEvaluation = nil
                    let evaluatedBundle = self.conditionalClockContext.map { context in
                        let now = Date()
                        let evaluation = context.rule.evaluate(at: now)
                        self.conditionalBundleEvaluation = evaluation
                        return self.conditionalBundleApplicability(context.rule, selected: selectedBundleValue, at: now,
                            evaluation: evaluation)
                    }
                    self.speedReference.bundle(id:"\(self.activeBundleVersion):\(result.wayID ?? "none")",
                        value:selectedBundleValue,applicability:evaluatedBundle)
                    self.reevaluateLiveCameraConditions(at: Date())
                    let effectiveState = self.trafficSignEffectiveLimitResolver.resolve(
                        base: self.currentBaseEffectiveSpeedLimitState(),
                        currentContext: nextTrafficSignContext,
                        currentCoordinate: TrafficSignCoordinate(latitude: lat, longitude: lon),
                        timestamp: location.timestamp
                    )
                    self.publishEffectiveSpeedLimitState(effectiveState)
                    self.publishLegacyTrafficSignOverride(from: effectiveState)
                    let effectiveSpeedLimit = self.effectiveSpeedLimitState.value.speedKmh
                    self.refreshTrafficSignFrameSnapshot()
                    self.tunnelModeTracker.consumeFix(isTunnelSegment: result.isTunnelSegment)
                    self.syncTunnelModePublishedState()
                    self.recordWayMatch(
                        result: result,
                        lat: lat,
                        lon: lon,
                        headingDeg: course,
                        headingAccuracyDeg: courseAccuracy,
                        speedKmh: speedKmh,
                        horizontalAccuracyM: hAcc,
                        gpsSignalBars: gpsBars
                    )
                    self.maybeNotifyDrivingBanWarning()
                    self.maybeSpeakOverspeedWarning()
                    let lookupStatus = Self.authoritativeLookupStatus(
                        wayID: result.wayID, state: self.effectiveSpeedLimitState)
                    self.lastLookupStatus = lookupStatus
                    self.lastLookupQueryMs = result.queryTimeMs
                    self.lastLookupCandidateCount = result.candidateCount
                    self.lastLookupSpeedCandidateCount = result.speedCandidateCount
                    self.lastLookupNearestCandidateM = result.nearestCandidateDistanceM
                    self.lastLookupNearestSpeedCandidateM = result.nearestSpeedCandidateDistanceM
                    self.lastLookupCityResolveMs = result.cityResolveMs
                    self.lastLookupCityCandidateBoundaries = result.cityCandidateBoundaries
                    self.lastLookupCityContainingBoundaries = result.cityContainingBoundaries
                    self.lastLookupCityPlaceCandidates = result.cityPlaceCandidates
                    self.lastCandidateTraces = result.candidateTraces
                    self.lastSelectionTrace = result.selectionTrace
                    let speedText = effectiveSpeedLimit.map(String.init) ?? "nil"
                    let wayText = result.wayID ?? "nil"
                    let streetText = result.streetName ?? "nil"
                    let cityText = result.cityName ?? "nil"
                    let insideCityText = result.insideCity.map { $0 ? "1" : "0" } ?? "nil"
                    let citySourceText = result.citySource ?? "nil"
                    let nearestText = result.nearestCandidateDistanceM.map { String(format: "%.1f", $0) } ?? "nil"
                    let nearestSpeedText = result.nearestSpeedCandidateDistanceM.map { String(format: "%.1f", $0) } ?? "nil"
                    let tunnelSegmentText = result.isTunnelSegment ? "1" : "0"
                    let tunnelModeText = self.tunnelModeState.rawValue
                    let localOverrideText = localOverrideValue ?? "nil"
                    self.appendLookupEvent(
                        "\(fixTimestamp) fix=\(fixID) lat=\(String(format: "%.5f", lat)) lon=\(String(format: "%.5f", lon)) speed_kmh=\(String(format: "%.1f", speedKmh)) hacc_m=\(String(format: "%.1f", hAcc)) speed=\(speedText) local_override=\(localOverrideText) way=\(wayText) street=\(streetText) city=\(cityText) inside_city=\(insideCityText) city_src=\(citySourceText) city_ms=\(String(format: "%.3f", result.cityResolveMs)) q_ms=\(String(format: "%.3f", result.queryTimeMs)) rows=\(result.candidateCount) speed_rows=\(result.speedCandidateCount) nearest_m=\(nearestText) nearest_speed_m=\(nearestSpeedText) tunnel_seg=\(tunnelSegmentText) tunnel_mode=\(tunnelModeText)"
                    )
                    self.appendGPSFixCSV(
                        fixID: fixID,
                        timestampISO: fixTimestampISO,
                        lat: lat,
                        lon: lon,
                        speedKmh: speedKmh,
                        horizontalAccM: hAcc,
                        verticalAccM: vAcc,
                        courseDeg: rawCourse,
                        status: lookupStatus,
                        result: result,
                        speedLimitOverrideKmh: effectiveSpeedLimit,
                        errorText: nil
                    )
                    self.appendMatchLog(
                        fixID: fixID,
                        timestampISO: fixTimestampISO,
                        lat: lat,
                        lon: lon,
                        speedKmh: speedKmh,
                        horizontalAccM: hAcc,
                        verticalAccM: vAcc,
                        courseDeg: rawCourse,
                        status: lookupStatus,
                        gpsSignalBars: self.gpsSignalBars,
                        tunnelModeState: self.tunnelModeState.rawValue,
                        result: result,
                        speedLimitOverrideKmh: effectiveSpeedLimit,
                        errorText: nil
                    )
                }
            } catch {
                await MainActor.run {
                    guard !self.mapLookupWorker.isPaused,
                          requestToken.isCurrent, self.isDriving, fixID == self.latestTrafficSignLookupFixID,
                          lookupContextGeneration == self.trafficSignContextGeneration else { return }
                    self.invalidateUpcomingSpeedLimit(reason: "lookup_error")
                    self.trafficSignFrameContextIsCurrent = false
                    self.trafficSignFrameState.update(nil)
                    self.isUnlimitedSpeedLimitActive = false
                    self.speedReference.context(way: nil, road: nil, relations: [], direction: "unknown", stable: false)
                    self.publishEffectiveSpeedLimitState(.none)
                    self.lastLookupStatus = "error"
                    self.lastError = error.localizedDescription
                    self.wasDrivingBanWarningActive = false
                    self.resetTunnelModeTracking()
                    self.lastCandidateTraces = []
                    self.lastSelectionTrace = []
                    self.appendLookupEvent(
                        "\(fixTimestamp) fix=\(fixID) lat=\(String(format: "%.5f", lat)) lon=\(String(format: "%.5f", lon)) speed_kmh=\(String(format: "%.1f", speedKmh)) hacc_m=\(String(format: "%.1f", hAcc)) lookup_error=\(error.localizedDescription)"
                    )
                    self.appendGPSFixCSV(
                        fixID: fixID,
                        timestampISO: fixTimestampISO,
                        lat: lat,
                        lon: lon,
                        speedKmh: speedKmh,
                        horizontalAccM: hAcc,
                        verticalAccM: vAcc,
                        courseDeg: rawCourse,
                        status: "lookup_error",
                        result: nil,
                        errorText: error.localizedDescription
                    )
                    self.appendMatchLog(
                        fixID: fixID,
                        timestampISO: fixTimestampISO,
                        lat: lat,
                        lon: lon,
                        speedKmh: speedKmh,
                        horizontalAccM: hAcc,
                        verticalAccM: vAcc,
                        courseDeg: rawCourse,
                        status: "lookup_error",
                        gpsSignalBars: self.gpsSignalBars,
                        tunnelModeState: self.tunnelModeState.rawValue,
                        result: nil,
                        errorText: error.localizedDescription
                    )
                }
            }
        }.value
    }

    private static func lookupRadius(forHorizontalAccuracy horizontalAccuracyM: Double) -> Double {
        guard horizontalAccuracyM.isFinite, horizontalAccuracyM >= 0 else {
            return fallbackLookupRadiusM
        }
        let radius = (horizontalAccuracyM * lookupRadiusAccuracyMultiplier) + 20.0
        return min(max(radius, minLookupRadiusM), maxLookupRadiusM)
    }

    private static func gpsSignalBars(horizontalAccuracyM: Double) -> Int {
        guard horizontalAccuracyM.isFinite, horizontalAccuracyM >= 0 else {
            return 0
        }
        switch horizontalAccuracyM {
        case ..<8:
            return 4
        case ..<15:
            return 3
        case ..<30:
            return 2
        case ..<60:
            return 1
        default:
            return 0
        }
    }

    private func resetDerivedSpeedTracking() {
        recentSpeedSampleLocations.removeAll(keepingCapacity: true)
        currentSpeedKmh = 0
        stationarySpeedObservedAt = nil
    }

    private func updateCurrentSpeed(from location: CLLocation) -> Double {
        if let last = recentSpeedSampleLocations.last,
           location.timestamp <= last.timestamp {
            recentSpeedSampleLocations.removeAll(keepingCapacity: true)
        }

        recentSpeedSampleLocations.append(location)
        // Keep a short history so low-speed fallback can use recent displacement.
        recentSpeedSampleLocations.removeAll {
            location.timestamp.timeIntervalSince($0.timestamp) > Self.derivedSpeedComputationMaxWindowSeconds
        }

        let gpsSpeedKmh = max(0, location.speed) * 3.6
        let speedAccuracyKmh = location.speedAccuracy >= 0 ? location.speedAccuracy * 3.6 : nil
        let fallbackDerivedSpeedKmh: Double
        if let referenceLocation = recentSpeedSampleLocations.first {
            let elapsedSeconds = location.timestamp.timeIntervalSince(referenceLocation.timestamp)
            let accuracyAllowanceM = max(0, max(referenceLocation.horizontalAccuracy, location.horizontalAccuracy))
            if elapsedSeconds >= Self.derivedSpeedComputationMinWindowSeconds {
                fallbackDerivedSpeedKmh = Self.derivedSpeedKmh(
                    distanceM: location.distance(from: referenceLocation),
                    elapsedSeconds: elapsedSeconds,
                    accuracyAllowanceM: accuracyAllowanceM
                )
            } else {
                fallbackDerivedSpeedKmh = 0
            }
        } else {
            fallbackDerivedSpeedKmh = 0
        }

        let previousDisplaySpeedKmh = currentSpeedKmh
        currentSpeedKmh = Self.filteredDisplaySpeedKmh(
            rawSpeedKmh: gpsSpeedKmh,
            fallbackDerivedSpeedKmh: fallbackDerivedSpeedKmh,
            speedAccuracyKmh: speedAccuracyKmh,
            previousDisplaySpeedKmh: previousDisplaySpeedKmh
        )
        updateDrivingControlAvailability(from: location)
        return currentSpeedKmh
    }

    private func updateDrivingControlAvailability(from location: CLLocation) {
        drivingControlObservedAt = location.timestamp
        drivingControlAccuracy = location.horizontalAccuracy
        let next = DrivingControlAvailability.updated(
            previouslyAllowed: speedControlsAllowed, rawSpeedMetersPerSecond: location.speed,
            displayedSpeedKmh: currentSpeedKmh, horizontalAccuracyMeters: location.horizontalAccuracy,
            observedAt: location.timestamp, now: Date()
        )
        speedControlsAllowed = next.controlsAllowed
        stationarySpeedObservedAt = next.stationaryObservedAt
        refreshDrivingControlAvailability()
    }

    private func updateDrivingControlPosture(angleDegrees: Double?) {
        drivingControlAngleDegrees = angleDegrees
        refreshDrivingControlAvailability()
    }

    private func refreshDrivingControlAvailability() {
        phoneIsFlat = DrivingControlPosturePolicy.isFlat(angleDegrees: drivingControlAngleDegrees)
        drivingControlHasSignal = isScreenshotMode || DrivingControlPosturePolicy.hasSignal(
            observedAt: drivingControlObservedAt, accuracy: drivingControlAccuracy, now: Date())
        let allowed = DrivingControlPosturePolicy.controlsAllowed(
            speedControlsAllowed: speedControlsAllowed, angleDegrees: drivingControlAngleDegrees,
            speedKmh: currentSpeedKmh, hasSignal: drivingControlHasSignal)
        guard drivingControlsAllowed != allowed else { return }
        drivingControlsAllowed = allowed
        if !drivingControlsAllowed {
            cancelPendingDriveInteraction()
            endVisualRoadCalibration()
            if isInSpeedCaptureMode { cancelSpeedCapture(reason: nil) }
            visionDismissalPermissionStationary = false
        }
    }

    nonisolated static func derivedSpeedKmh(
        distanceM: Double,
        elapsedSeconds: TimeInterval,
        accuracyAllowanceM: Double = 0
    ) -> Double {
        guard distanceM.isFinite,
              distanceM > 0,
              elapsedSeconds.isFinite,
              elapsedSeconds > 0 else {
            return 0
        }
        let adjustedDistanceM = max(0, distanceM - max(0, accuracyAllowanceM))
        guard adjustedDistanceM > 0 else {
            return 0
        }
        return (adjustedDistanceM / elapsedSeconds) * 3.6
    }

    nonisolated static func filteredDisplaySpeedKmh(
        rawSpeedKmh: Double,
        fallbackDerivedSpeedKmh: Double = 0,
        speedAccuracyKmh: Double?,
        previousDisplaySpeedKmh: Double
    ) -> Double {
        let normalizedRawSpeedKmh = rawSpeedKmh.isFinite && rawSpeedKmh > 0 ? rawSpeedKmh : 0
        let normalizedFallbackDerivedSpeedKmh = fallbackDerivedSpeedKmh.isFinite && fallbackDerivedSpeedKmh > 0
            ? fallbackDerivedSpeedKmh
            : 0
        if normalizedRawSpeedKmh < Self.lowSpeedDerivedFallbackThresholdKmh {
            return normalizedFallbackDerivedSpeedKmh
        }
        return normalizedRawSpeedKmh
    }

    private func appendLookupEvent(_ line: String) {
        lookupEventLog.insert(line, at: 0)
        if lookupEventLog.count > 200 {
            lookupEventLog.removeLast(lookupEventLog.count - 200)
        }
    }

    private func appendGPSFixCSV(
        fixID: Int,
        timestampISO: String,
        lat: Double,
        lon: Double,
        speedKmh: Double,
        horizontalAccM: Double,
        verticalAccM: Double,
        courseDeg: Double,
        status: String,
        result: SpeedLimitResult?,
        speedLimitOverrideKmh: Int? = nil,
        errorText: String?
    ) {
        guard let logURL = prepareGPSLogFileIfNeeded() else {
            return
        }

        let wayID = result?.wayID ?? ""
        let streetName = result?.streetName ?? ""
        let cityName = result?.cityName ?? ""
        let insideCity = result?.insideCity.map { $0 ? "1" : "0" } ?? ""
        let citySource = result?.citySource ?? ""
        let cityResolveMs = result.map { String(format: "%.3f", $0.cityResolveMs) } ?? ""
        let cityCandidateBoundaries = result.map { String($0.cityCandidateBoundaries) } ?? ""
        let cityContainingBoundaries = result.map { String($0.cityContainingBoundaries) } ?? ""
        let cityPlaceCandidates = result.map { String($0.cityPlaceCandidates) } ?? ""
        let speedLimit = speedLimitOverrideKmh.map(String.init) ?? result?.speedLimitKmh.map(String.init) ?? ""
        let queryMs = result.map { String(format: "%.3f", $0.queryTimeMs) } ?? ""
        let candidateCount = result.map { String($0.candidateCount) } ?? ""
        let speedCandidateCount = result.map { String($0.speedCandidateCount) } ?? ""
        let nearestCandidate = result?.nearestCandidateDistanceM.map { String(format: "%.2f", $0) } ?? ""
        let nearestSpeedCandidate = result?.nearestSpeedCandidateDistanceM.map { String(format: "%.2f", $0) } ?? ""

        let row: [String] = [
            "\(fixID)",
            timestampISO,
            String(format: "%.7f", lat),
            String(format: "%.7f", lon),
            String(format: "%.2f", speedKmh),
            String(format: "%.2f", horizontalAccM),
            String(format: "%.2f", verticalAccM),
            String(format: "%.2f", courseDeg),
            status,
            wayID,
            streetName,
            cityName,
            insideCity,
            citySource,
            cityResolveMs,
            cityCandidateBoundaries,
            cityContainingBoundaries,
            cityPlaceCandidates,
            speedLimit,
            queryMs,
            candidateCount,
            speedCandidateCount,
            nearestCandidate,
            nearestSpeedCandidate,
            errorText ?? "",
        ]
        let escaped = row.map(csvEscape).joined(separator: ",") + "\n"
        let payload = Data(escaped.utf8)

        do {
            let handle = try FileHandle(forWritingTo: logURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: payload)
            try handle.close()
        } catch {
            // Keep lookup flow unaffected if file logging fails.
        }
    }

    private func appendMatchLog(
        fixID: Int,
        timestampISO: String,
        lat: Double,
        lon: Double,
        speedKmh: Double,
        horizontalAccM: Double,
        verticalAccM: Double,
        courseDeg: Double,
        status: String,
        gpsSignalBars: Int,
        tunnelModeState: String,
        result: SpeedLimitResult?,
        speedLimitOverrideKmh: Int? = nil,
        errorText: String?
    ) {
        guard let logURL = prepareMatchLogFileIfNeeded() else {
            return
        }
        let entry = DriveMatchLogEntry(
            fixID: fixID,
            timestampUTC: timestampISO,
            lat: lat,
            lon: lon,
            speedKmh: speedKmh,
            horizontalAccM: horizontalAccM,
            verticalAccM: verticalAccM,
            courseDeg: courseDeg,
            gpsSignalBars: gpsSignalBars,
            status: status,
            speedLimitOverrideKmh: speedLimitOverrideKmh,
            tunnelModeState: tunnelModeState,
            result: result,
            error: errorText,
            effectiveSpeedLimitSource: effectiveSpeedLimitState.source.rawValue,
            effectiveSpeedLimitReason: effectiveSpeedLimitState.presentationReason,
            effectiveSpeedLimitKind: {
                switch effectiveSpeedLimitState.value {
                case .numeric: return "numeric"
                case .walk: return "walk"
                case .unlimited: return "unlimited"
                case .unknown: return "unknown"
                }
            }(),
            effectiveSpeedLimitCurrent: !effectiveSpeedLimitState.source.isStale && effectiveSpeedLimitState.value != .unknown
        )
        do {
            let payload = try JSONEncoder().encode(entry) + Data("\n".utf8)
            let handle = try FileHandle(forWritingTo: logURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: payload)
            try handle.close()
        } catch {
            // Keep lookup flow unaffected if file logging fails.
        }
    }

    private func csvEscape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return field
    }

    private func prepareGPSLogFileIfNeeded() -> URL? {
        guard debugLoggingEnabled else { return nil }
        do {
            let base = try V3BundleManager.applicationSupportDirectory(fileManager: .default)
            if !FileManager.default.fileExists(atPath: base.path) {
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            }
            let logURL = base.appendingPathComponent("gps_fix_log.csv")
            gpsLogPath = logURL.path

            if !hasPreparedGPSLogFile {
                if !FileManager.default.fileExists(atPath: logURL.path) {
                    try Data(Self.gpsLogCSVHeader.utf8).write(to: logURL, options: .atomic)
                }
                hasPreparedGPSLogFile = true
            }

            return logURL
        } catch {
            lastError = "gps log init failed: \(error.localizedDescription)"
            return nil
        }
    }

    private func prepareMatchLogFileIfNeeded() -> URL? {
        guard debugLoggingEnabled else { return nil }
        do {
            let base = try V3BundleManager.applicationSupportDirectory(fileManager: .default)
            if !FileManager.default.fileExists(atPath: base.path) {
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            }
            let logURL: URL
            if let preparedMatchLogURL {
                logURL = preparedMatchLogURL
            } else {
                logURL = makeTimestampedMatchLogURL(in: base)
                preparedMatchLogURL = logURL
            }
            matchLogPath = logURL.path
            if !FileManager.default.fileExists(atPath: logURL.path) {
                try Data().write(to: logURL, options: .atomic)
            }
            return logURL
        } catch {
            lastError = "match log init failed: \(error.localizedDescription)"
            return nil
        }
    }

    private func resetPreparedMatchLogFile() {
        preparedMatchLogURL = nil
        matchLogPath = ""
    }

    private func appendTSRLog(_ fields: String, timestamp: Date = Date()) {
        appendTSRLogLine("timestamp=\(Self.trafficSignTimestamp(timestamp)) \(fields)")
    }

    private func appendTSRLogLine(_ line: String) {
        guard startupLogReviewState != .clearing else { return }
        guard let logURL = prepareTSRLogFileIfNeeded() else { return }
        do {
            let handle = try FileHandle(forWritingTo: logURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        } catch {
            // Diagnostics must never interrupt recognition or recording.
        }
    }

    private func prepareTSRLogFileIfNeeded() -> URL? {
        guard debugLoggingEnabled else { return nil }
        do {
            let base = try V3BundleManager.applicationSupportDirectory(fileManager: .default)
            if !FileManager.default.fileExists(atPath: base.path) {
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            }
            let logURL: URL
            if let preparedTSRLogURL {
                logURL = preparedTSRLogURL
            } else {
                logURL = makeTimestampedTSRLogURL(in: base)
                preparedTSRLogURL = logURL
            }
            tsrLogPath = logURL.path
            if !FileManager.default.fileExists(atPath: logURL.path) {
                try Data().write(to: logURL, options: .atomic)
            }
            return logURL
        } catch {
            lastError = "TSR log init failed: \(error.localizedDescription)"
            return nil
        }
    }

    private func resetPreparedTSRLogFile() {
        preparedTSRLogURL = nil
        tsrLogPath = ""
    }

    private func makeTimestampedMatchLogURL(in base: URL) -> URL {
        let prefix = Self.exportTimestampFormatter.string(from: Date())
        for suffix in 0...999 {
            let filename: String
            if suffix == 0 {
                filename = "\(prefix)_drive_match_log.ndjson"
            } else {
                filename = "\(prefix)_\(suffix)_drive_match_log.ndjson"
            }
            let url = base.appendingPathComponent(filename)
            if !FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return base.appendingPathComponent("\(prefix)_\(UUID().uuidString.lowercased())_drive_match_log.ndjson")
    }

    private func makeTimestampedTSRLogURL(in base: URL) -> URL {
        let prefix = Self.exportTimestampFormatter.string(from: Date())
        for suffix in 0...999 {
            let suffixText = suffix == 0 ? "" : "_\(suffix)"
            let url = base.appendingPathComponent("\(prefix)\(suffixText)_tsr_log.ndjson")
            if !FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return base.appendingPathComponent("\(prefix)_\(UUID().uuidString.lowercased())_tsr_log.ndjson")
    }

    var currentOverspeedKmh: Int {
        guard !effectiveSpeedLimitState.source.isStale,
              !isUnlimitedSpeedLimitActive,
              let speedLimitKmh else {
            return 0
        }
        return max(0, Int(round(currentSpeedKmh)) - speedLimitKmh)
    }

    var currentPenaltyNotice: SpeedPenaltyNotice? {
        guard penaltyRulesAreApplicable, !isTunnelModeActive, !isUnlimitedSpeedLimitActive else {
            return nil
        }
        return SpeedPenaltyRuleEngine.resolveNotice(
            overspeedKmh: currentOverspeedKmh,
            rules: activePenaltyRules,
            insideCity: lastLookupCitySource.hasPrefix("settlement:") && lastLookupCitySource.hasSuffix(":high")
                ? lastLookupInsideCity : nil,
            postedLimitKmh: speedLimitKmh,
            isMotorway: limitWayID == nil ? nil : PenaltyRoadArea.matchedMotorway(highway: lastLookupHighway)
        )
    }

    private func maybeSpeakOverspeedWarning() {
        guard driveStatus == "running" else {
            return
        }
        guard !isInSpeedCaptureMode, visionDismissalVoiceWindow.attempt == nil else {
            return
        }
        guard !captureConfirmationTonePlayer.isPlaying else {
            return
        }
        guard audioAlertsEnabled else {
            lastAnnouncedSpeechText = nil
            return
        }
        let overspeed = currentOverspeedKmh
        let threshold = audioAlertThresholdKmh
        guard threshold > 0, overspeed >= threshold, let notice = currentPenaltyNotice else {
            lastAnnouncedSpeechText = nil
            return
        }
        if let drivingBanMonths = notice.drivingBanMonths, drivingBanMonths > 0 {
            return
        }

        let speechText: String
        switch notice.severity {
        case .moneyOnly:
            let currency = activePenaltyRules.currencyCode
            if let fineEUR = notice.moneyFineEUR {
                speechText = "\(fineEUR) \(currency)"
            } else {
                speechText = currency
            }
        case .pointsAndFine:
            if let points = notice.penaltyPoints {
                speechText = points == 1 ? NSLocalizedString("penalty.speech.point.one", comment: "") : String(format: NSLocalizedString("penalty.speech.points", comment: ""), points)
            } else {
                speechText = NSLocalizedString("penalty.points.many", comment: "")
            }
        }

        let now = Date()
        let changedSignificantly = speechText != lastAnnouncedSpeechText
        let minimumInterval: TimeInterval = 8
        guard changedSignificantly || now.timeIntervalSince(lastAudioFeedbackAt) >= minimumInterval else {
            return
        }
        guard !speechSynthesizer.isSpeaking, activeSpeechUtteranceID == nil else {
            return
        }

        let utterance = AVSpeechUtterance(string: speechText)
        if let preferredLanguage = Locale.preferredLanguages.first {
            utterance.voice = AVSpeechSynthesisVoice(language: preferredLanguage)
        }
        utterance.rate = 0.48
        trafficSignSpeechUtterance = nil
        prepareSpeechPlaybackAudioSession()
        speakTrackedUtterance(utterance)
        lastAudioFeedbackAt = now
        lastAnnouncedSpeechText = speechText
    }

    private func maybeNotifyDrivingBanWarning() {
        guard driveStatus == "running" else {
            wasDrivingBanWarningActive = false
            return
        }
        guard !isInSpeedCaptureMode, visionDismissalVoiceWindow.attempt == nil else {
            return
        }
        guard let notice = currentPenaltyNotice,
              let drivingBanMonths = notice.drivingBanMonths,
              drivingBanMonths > 0 else {
            wasDrivingBanWarningActive = false
            return
        }

        let now = Date()
        let enteringWarning = !wasDrivingBanWarningActive
        let enoughTimeElapsed = now.timeIntervalSince(lastDrivingBanWarningAt) >= Self.drivingBanWarningReminderInterval
        guard enteringWarning || enoughTimeElapsed else {
            return
        }

        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.warning)

        let speechText = Self.drivingBanSpeechText(months: drivingBanMonths)
        if audioAlertsEnabled,
           !speechSynthesizer.isSpeaking,
           activeSpeechUtteranceID == nil,
           !captureConfirmationTonePlayer.isPlaying {
            let utterance = AVSpeechUtterance(string: speechText)
            if let preferredLanguage = Locale.preferredLanguages.first {
                utterance.voice = AVSpeechSynthesisVoice(language: preferredLanguage)
            }
            utterance.rate = 0.46
            trafficSignSpeechUtterance = nil
            prepareSpeechPlaybackAudioSession()
            speakTrackedUtterance(utterance)
        }

        wasDrivingBanWarningActive = true
        lastDrivingBanWarningAt = now
    }

    private static func drivingBanSpeechText(months: Int) -> String {
        let language = trafficSignSpeechLanguageIdentifier().lowercased()
        if language.hasPrefix("fr") {
            return months == 1
                ? "Attention. Un mois de suspension du permis est possible."
                : "Attention. Une suspension du permis de \(months) mois est possible."
        }
        if language.hasPrefix("nl") {
            return months == 1
                ? "Let op. Een rijverbod van één maand is mogelijk."
                : "Let op. Een rijverbod van \(months) maanden is mogelijk."
        }
        if language.hasPrefix("de") {
            return months == 1
                ? "Achtung. Ein Monat Fahrverbot moeglich."
                : "Achtung. \(months) Monate Fahrverbot moeglich."
        }
        return months == 1
            ? "Warning. A one-month driving ban is possible."
            : "Warning. A \(months)-month driving ban is possible."
    }
}

#if DEBUG
extension DriveSessionViewModel {
    func testPresentTrafficSignSupplementaryText(_ observation: TrafficSignSupplementaryOCRAnnotation) {
        presentTrafficSignSupplementaryText(observation)
    }
    var testLookupServiceIdentity: ObjectIdentifier? { speedLimitService.map(ObjectIdentifier.init) }
    var testLookupResourceStatistics: V3LookupResources.Statistics? { speedLimitService?.resourceStatistics }
    var testMapCountryCode: String? { activeMapCountryCode }
    var testMapContextGeneration: UInt64 { trafficSignContextGeneration }
    func testApplyTurnaroundLookup(way:String,direction:TrafficSignTravelDirection,at:Date,seedCamera:Bool=false,roadRef:String="L 340",verifiedBundle:Bool=false) throws {
        testReferenceClock=at
        if seedCamera {
            speedReference=SpeedReferenceRuntime(now:{[weak self] in self?.testReferenceClock?.timeIntervalSinceReferenceDate ?? 0})
            isDriving=true;trafficSignApplicationIsActive=true;cameraTSRDaylightAllowed=true
        }
        let candidates:[[String:Any]]=verifiedBundle ? [["rank":1,"wayID":way,"distanceM":1.0,"score":1.0,"continuityClass":"none","tunnelSelectable":true,"isSelected":true]] : []
        let row:[String:Any]=["wayID":way,"highway":"secondary","streetBaseName":"turnaround-test","streetRef":roadRef,"speedLimitKmh":60,
            "isTunnelSegment":false,"cityResolveMs":0,"cityCandidateBoundaries":0,"cityContainingBoundaries":0,"cityPlaceCandidates":0,
            "queryTimeMs":0,"candidateCount":1,"speedCandidateCount":1,"nearbyTunnelCandidateWayIDs":[String](),"nearbyTunnelCandidateRefs":[String](),
            "usedMiniHMM":false,"miniHMMCandidateCount":0,"matchHypotheses":[Any](),"candidateTraces":candidates,"selectionTrace":[Any]()]
        let result=try JSONDecoder().decode(SpeedLimitResult.self,from:JSONSerialization.data(withJSONObject:row))
        currentBundledSpeedLimitKmh=60;currentBundledUnlimitedSpeedLimitActive=false
        _=applyActiveLocalSpeedCorrectionIfNeeded(for:result,lat:0,lon:0,timestamp:at,direction:direction,horizontalAccuracyM:verifiedBundle ? 4.7 : nil)
        speedReference.bundle(id:"turnaround-map",value:.init(kind:"numeric",kmh:60))
        if seedCamera {_=speedReference.camera(id:"turnaround-old-camera",value:.init(kind:"numeric",kmh:100))}
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }

    func testRunGPSLookup(latitude: Double, longitude: Double, headingDegrees: Double = 90,
        speedKmh: Double = 0, headingAccuracyDegrees: Double = 5) async {
        isDriving = true
        currentLatitude = latitude
        currentLongitude = longitude
        latestTrafficSignLookupFixID += 1
        let fixID = latestTrafficSignLookupFixID
        let location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
            course: headingDegrees, courseAccuracy: headingAccuracyDegrees,
            speed: speedKmh / 3.6, speedAccuracy: 0.1, timestamp: Date())
        mapLookupWorker.submit { [weak self] token in
            await self?.updateSpeedLimit(for: location, fixID: fixID, requestToken: token,
                speedKmh: speedKmh, headingDegrees: headingDegrees, headingAccuracyDegrees: headingAccuracyDegrees)
        }
        await mapLookupWorker.waitUntilIdle()
    }

    func testReevaluateConditionalBundle(at timestamp: Date) {
        testReferenceClock = timestamp
        conditionalClockMinute = nil
        reevaluateConditionalClock(at: timestamp)
        reevaluateLiveCameraConditions(at: timestamp)
        publishEffectiveSpeedLimitState(effectiveSpeedLimitState)
    }

    func testUseConditionalBundleRule(_ rule: ConditionalSpeedRules.Reevaluation) {
        isDriving = true; trafficSignApplicationIsActive = true
        conditionalClockContext = (rule, limitWayID ?? "", activeDBPath, trafficSignContextGeneration)
        conditionalClockMinute = nil
        reevaluateConditionalClock(at: conditionalOCRNow)
        reevaluateLiveCameraConditions(at: conditionalOCRNow)
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }

    func testRefreshBundleInventory() async { await refreshDownloadedBundleInventory() }

    var testHasActiveTrafficSignPassage: Bool { trafficSignEffectiveLimitResolver.activePassage != nil }

    var testRequestedTrafficSignModelCountryCode: String? { trafficSignRuntimeRequestedCountryCode }
    var testTrafficSignCatalogCountryCode: String? { trafficSignPresentationCatalog?.country }
    var testTrafficSignRuntimeIdentity: ObjectIdentifier? { trafficSignRuntime.map(ObjectIdentifier.init) }

    func testRefreshActiveBundleCountry(preferredCountryCode: String? = nil) async {
        await applyCountryContextForActiveBundle(preferredCountryCode: preferredCountryCode)
    }

    func testDiscoverPacks(for location: CLLocation) { discoverPacks(for: location) }

    func testRefreshCameraDaylight(latitude: Double?, longitude: Double?, at date: Date) {
        currentLatitude = latitude
        currentLongitude = longitude
        refreshCameraDaylight(now: date)
    }

    func testSetDrivingControlAngle(_ degrees: Double?) {
        updateDrivingControlPosture(angleDegrees: degrees)
    }

    func testObserveDrivingControlSpeed(rawMetersPerSecond: Double, displayedKmh: Double,
                                       timestamp: Date = Date()) {
        currentSpeedKmh = displayedKmh
        updateDrivingControlAvailability(from: CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 49, longitude: 8), altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 5, course: 90,
            speed: rawMetersPerSecond, timestamp: timestamp))
    }

    func testAttachPanoramaxCaptureCoordinator(_ coordinator: DriveCaptureCoordinator,
                                              store: PanoramaxQueueStore) {
        driveCaptureCoordinator?.onChange = nil
        driveCaptureCoordinator = coordinator
        panoramaxQueueStore = store
        panoramaxQueueMaintenanceInProgress = false
        isDriving = true
        currentSpeedKmh = 36
        coordinator.onChange = { [weak self] in self?.syncDriveRecorderState() }
    }

    func testWaitForTrafficSignModelLoad(timeout: TimeInterval = 30) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while trafficSignRuntimeLoadTask != nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard trafficSignRuntimeLoadTask == nil, trafficSignRuntime != nil else {
            throw ConsumerAppError.io("TSR model did not load: \(trafficSignRecognitionUnavailableDetail)")
        }
    }

    func testApplySettlementContextAndEvaluateDrivingBan(insideCity: Bool?, source: String?) -> Bool {
        applyBundledSettlementContext(insideCity: insideCity, source: source, timestamp: Date(),
            coordinate: currentCoordinateForTrafficSignEvaluation)
        maybeNotifyDrivingBanWarning()
        return wasDrivingBanWarningActive
    }

    @discardableResult
    func testConsumeInventoryResult(_ result: SpeedLimitResult, location: CLLocation) -> Bool {
        let previousGeneration = trafficSignContextGeneration
        consumeInventorySigns(result, location:location, speedKmh:36)
        return previousGeneration != trafficSignContextGeneration
    }

    func testInventoryContextualResult(_ result: SpeedLimitResult, location: CLLocation) -> SpeedLimitResult {
        consumeInventorySigns(result,location:location,speedKmh:36)
        var contextual=result
        applyInventoryCityLatch(&contextual)
        return cameraTownLocality.applying(to: contextual, countryCode: activeMapCountryCode ?? "DE")
    }

    func testObserveCameraTownBoundary(insideCity: Bool, at: Date, country: String = "DE") {
        cameraTownLocality.observe(insideCity: insideCity, at: at, countryCode: country)
        lastLookupInsideCity = insideCity; lastLookupCitySource = CameraTownLocalityLatch.source
    }

    func testApplySettlementContext(
        insideCity: Bool?, source: String?, timestamp: Date, coordinate: TrafficSignCoordinate?
    ) -> Bool {
        let previousGeneration = trafficSignContextGeneration
        applyBundledSettlementContext(insideCity: insideCity, source: source, timestamp: timestamp,
            coordinate: coordinate)
        return trafficSignContextGeneration != previousGeneration
    }

    func testWaitForStartupDataLoad(timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while startupDataState == .loading, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard startupDataState != .loading else {
            throw ConsumerAppError.io("Timed out waiting for test startup data load")
        }
    }

    func testResetLocalObservationStore() async throws {
        _ = try await localObservationStore.deleteAllObservations()
        await refreshLocalObservations()
        localObservationStatus = ""
        lastError = ""
        localObservationShareURL = nil
        lastExportDirectoryPath = ""
    }

    func testStoredLocalObservations(limit: Int = 50) async throws -> [LocalObservation] {
        try await localObservationStore.fetchObservations(limit: limit)
    }

    func testLatestRuntimeCorrection(
        wayID: String,
        direction: LocalObservationDirectionScope
    ) async throws -> LocalObservation? {
        try await localObservationStore.fetchLatestRuntimeApplicableCorrection(
            wayID: wayID,
            direction: direction
        )
    }

    func testConfigureCurrentTrafficSignBase(
        context: TrafficSignDetectionContext,
        bundledSpeedKmh: Int?
    ) {
        latestTrafficSignDetectionContext = context
        trafficSignFrameContextIsCurrent = true
        currentTrafficSignTravelDirection = context.travelDirection
        limitWayID = context.wayId
        currentBundledSpeedLimitKmh = bundledSpeedKmh
        currentBundledUnlimitedSpeedLimitActive = false
        currentLocalCorrectionSpeedKmh = nil
        currentLocalCorrectionValue = nil
        currentBaseUnlimitedSpeedLimitActive = false
        trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState())
        speedReference.context(way: context.wayId, road: context.roadIdentity,
            relations: Set(context.routeRelationMemberships.compactMap { $0.sourceRelationID.map(String.init) }), direction: context.travelDirection.rawValue, stable: true)
        cameraTSRDaylightAllowed = true
        speedReference.bundle(id: "test-bundle", value: bundledSpeedKmh.map { SpeedReferenceValue(kind: "numeric", kmh: $0) })
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }

    func testSeedConditionalOCRReference(cameraID: String, ownCorrection: Int? = nil) {
        currentBundledSpeedLimitKmh = 80
        currentBundledUnlimitedSpeedLimitActive = false
        limitWayID = "101"
        speedReference.reset()
        speedReference.context(way: "101", road: nil, relations: [], direction: "forward", stable: true)
        speedReference.bundle(id: "ocr-test-map", value: .init(kind: "numeric", kmh: 80))
        _ = speedReference.camera(id: cameraID, value: .init(kind: "numeric", kmh: 30))
        if let ownCorrection { speedReference.voice(id: "ocr-test-voice", value: .init(kind: "numeric", kmh: ownCorrection)) }
        publishEffectiveSpeedLimitState(.none)
    }

    func testConfigureLiveConditionalOCR(at timestamp: Date, context: TrafficSignDetectionContext) {
        testReferenceClock = timestamp
        speedReference = SpeedReferenceRuntime(now: { [weak self] in self?.testReferenceClock?.timeIntervalSinceReferenceDate ?? 0 })
        activeMapCountryCode = "DEU"
        testConfigureCurrentTrafficSignBase(context: context, bundledSpeedKmh: 50)
    }
    func testConditionalOCRParentIsBlocked(_ id:String) -> Bool { blocksUnverifiedOCRParent(id) }
    var testConditionalOCRDiagnostics: String {
        conditionalOCRLive.map { key,entry in
            "\(key):eligible=\(entry.authorityEligible),reason=\(entry.reason),proof=\(entry.record?.verification.rawValue ?? "nil"),verdict=\(entry.lastVerdict?.rawValue ?? "nil"),scope=\(liveConditionalScopeIsCurrent(entry)),generation=\(entry.referenceGeneration)/\(speedReference.output?.generation ?? -1),clock=\(conditionalOCRNow),origin=\(entry.originAt),rejection=\(speedReference.output?.rejection ?? "nil")"
        }.joined(separator:"; ")
    }
    func testReevaluateLiveConditionalOCR(at timestamp: Date, distance: Double = 0) {
        testReferenceClock = timestamp; speedReference.tick(distance: distance)
        reevaluateLiveCameraConditions(at: timestamp)
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }
    func testOfferIndependentCamera(id: String, speed: Int, enclosing: Bool = false) {
        _ = speedReference.camera(id: id, value: .init(kind: "numeric", kmh: speed), enclosing: enclosing)
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }
    func testOfferConditionalVoice(speed: Int) {
        speedReference.voice(id: "conditional-test-own", value: .init(kind: "numeric", kmh: speed))
        reevaluateLiveCameraConditions(at: conditionalOCRNow)
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }
    func testMaskConditionalOCRParent(_ emission: TrafficSignRuntimeEmission) {
        withholdUnverifiedOCRParent(from: emission)
    }
    func testDismissTrafficSignTracks(_ tracks: [String], at timestamp: Date) {
        visionDismissalGate.dismiss(at: timestamp, tracks: tracks)
    }
    func testConsumeAdmittedTrafficSignRuntimeEmission(_ emission: TrafficSignRuntimeEmission) {
        trafficSignApplicationIsActive = true
        consumeAdmittedTrafficSignRuntimeEmission(emission)
    }

    func testRefreshRoadPreservingTrafficSignAssertion() {
        speedReference.bundle(id: "refreshed-test-map", value: currentBundledSpeedLimitKmh.map { SpeedReferenceValue(kind: "numeric", kmh: $0) })
        let effective = trafficSignEffectiveLimitResolver.resolve(base: currentBaseEffectiveSpeedLimitState(),
            currentContext: latestTrafficSignDetectionContext, currentCoordinate: currentCoordinateForTrafficSignEvaluation,
            timestamp: Date())
        publishEffectiveSpeedLimitState(effective)
    }

    func testApplyTrafficSignPassage(
        _ passage: TrafficSignPassageEvent
    ) -> TrafficSignPassagePersistenceDecision {
        let commit = trafficSignEffectiveLimitResolver.commit(
            passage,
            base: currentBaseEffectiveSpeedLimitState()
        )
        if commit.applied { applySpeedReferenceBoundary(for: passage) }
        let effective = trafficSignEffectiveLimitResolver.resolve(
            base: currentBaseEffectiveSpeedLimitState(),
            currentContext: latestTrafficSignDetectionContext,
            currentCoordinate: currentCoordinateForTrafficSignEvaluation,
            timestamp: passage.passageBoundaryTimestampUTC
        )
        publishEffectiveSpeedLimitState(effective)
        return commit.persistence
    }

    func testPersistTrafficSignPassage(
        _ passage: TrafficSignPassageEvent,
        decision: TrafficSignPassagePersistenceDecision
    ) async throws -> LocalObservationComputerVisionRecordResult {
        let token = TrafficSignGenerationToken(session: 1, context: 1)
        let gate = TrafficSignWriteGate()
        gate.update(token: token, enabled: true)
        guard let permit = gate.permit(for: token) else {
            throw ConsumerAppError.io("Could not create test passage write permit")
        }
        let result = try await localObservationStore.recordComputerVisionPassageIfNeeded(
            event: passage,
            decision: decision,
            writePermit: permit
        )
        await refreshLocalObservations()
        return result
    }

    func testClearTrafficSignAssertionKeepingCurrentBase() {
        speedReference.boundary("applicable_end")
        cameraTSRDaylightAllowed = true
        speedReference.bundle(id: "test-bundle", value: currentBundledSpeedLimitKmh.map { SpeedReferenceValue(kind: "numeric", kmh: $0) })
        trafficSignEffectiveLimitResolver.clear(base: currentBaseEffectiveSpeedLimitState())
        publishEffectiveSpeedLimitState(currentBaseEffectiveSpeedLimitState())
    }

    func testSetTripStopPreviewMoving(_ moving:Bool) {
        currentSpeedKmh = moving ? 20 : 0
        stationarySpeedObservedAt = moving ? nil : Date()
        speedControlsAllowed = !moving
        refreshDrivingControlAvailability()
    }
    var testUpcomingGeneration: UInt64 { upcomingSpeedLimitGeneration }
    var testUpcomingDiagnosticState: [String: String] {
        let snapshot = upcomingSpeedLimitTracker.snapshot
        return [
            "reason": upcomingSpeedLimitTracker.reason,
            "raw_way": snapshot?.wayID ?? "none",
            "raw_direction": String(snapshot?.direction ?? 0),
            "raw_chainage_m": String(snapshot?.chainageM ?? -1),
            "reference_pending_context": String(speedReference.machine?.pendingContext == true),
            "matched_way_stable": String(latestTrafficSignDetectionContext?.matchedWayStable == true),
            "matched_direction": latestTrafficSignDetectionContext?.travelDirection.rawValue ?? "unknown"
        ]
    }
    func testPrepareUpcomingReference(bundleLimit: Int, cameraLimit: Int? = nil) {
        isDriving = true
        trafficSignApplicationIsActive = true
        cameraTSRDaylightAllowed = true
        speedReference.reset()
        speedReference.context(way: "101", road: nil, relations: ["10"], direction: "forward", stable: true)
        speedReference.bundle(id: "upcoming-test-map", value: .init(kind: "numeric", kmh: bundleLimit))
        if let cameraLimit { _ = speedReference.camera(id: "upcoming-test-camera", value: .init(kind: "numeric", kmh: cameraLimit), enclosing: false) }
        publishEffectiveSpeedLimitState(.base(localValue: nil, bundledSpeedKmh: bundleLimit, bundledUnlimited: false))
    }
    func testSetUpcomingBundleIdentity(_ identity: String) {
        activeBundleDBSHA256 = identity
    }
    func testSetUpcomingPendingRoadContext() {
        speedReference.context(way: "other-road", road: nil, relations: [], direction: "forward", stable: false)
        publishEffectiveSpeedLimitState(effectiveSpeedLimitState)
    }
    func testCommitUpcomingSnapshot(_ snapshot: UpcomingSpeedLimitSnapshot?, timestamp: Date, generation: UInt64,
                                   requiresCertifiedContinuation: Bool = false) {
        guard generation == upcomingSpeedLimitGeneration else { return }
        let location = CLLocation(coordinate: .init(latitude: 0, longitude: 0), altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: timestamp)
        consumeUpcomingSpeedLimit(snapshot, location: location, requiresCertifiedContinuation: requiresCertifiedContinuation)
        refreshUpcomingSpeedLimit()
    }

    func testAdvanceSpeedReferenceDistance(_ meters: Double) {
        speedReference.tick(distance: meters)
        publishEffectiveSpeedLimitState(effectiveSpeedLimitState)
    }

    func testSimulateRecognizedSpeedCapture(transcript: String, source: String = "unit_test") async throws {
        let attemptID = testBeginSpeedCaptureListening()
        speedCaptureLatestTranscript = transcript
        finishSpeedCaptureListening(source: source, attemptID: attemptID)
        try await waitForTestSpeedCaptureToBecomeIdle()
    }

    func testBeginSpeedCaptureListening() -> UUID {
        // State-machine unit fixtures must not depend on a simulator audio
        // device. Live captures continue to use the actual confirmation tone.
        if testSpeedCaptureConfirmationTone == nil { testSpeedCaptureConfirmationTone = {} }
        let attemptID = prepareSpeedCaptureAttempt()
        speedCaptureMode = .listening
        return attemptID
    }

    func testDeliverSpeedCaptureRecognition(attemptID: UUID, transcript: String? = nil, isFinal: Bool = false, error: String? = nil) {
        handleSpeedCaptureRecognition(attemptID: attemptID, transcript: transcript, isFinal: isFinal, errorDescription: error)
    }

    func testDeliverSpeedCaptureTimeout(attemptID: UUID) {
        finishSpeedCaptureListening(source: "timeout", attemptID: attemptID)
    }

    func testCancelSpeedCapture() {
        cancelSpeedCapture(reason: nil)
    }

    func testSetActiveLocalSpeedCorrection(wayID: String, value: String, numericSpeedKmh: Int?, roadIdentity: String? = nil, startedAt: Date = Date()) {
        testReferenceClock = startedAt
        speedReference = SpeedReferenceRuntime(now: { [weak self] in self?.testReferenceClock?.timeIntervalSinceReferenceDate ?? 0 })
        speedReference.context(way: wayID, road: roadIdentity, relations: [], direction: "unknown", stable: true)
        if let typed = SpeedReferenceValue(EffectiveSpeedLimitState.base(localValue: value, bundledSpeedKmh: nil, bundledUnlimited: false).value) {
            speedReference.voice(id: "test-voice", value: typed)
        }
        activeLocalSpeedCorrection = ActiveLocalSpeedCorrection(
            wayID: wayID,
            maxspeedValue: value,
            numericSpeedKmh: numericSpeedKmh, roadIdentity: roadIdentity, startedAt: startedAt, lastMatchedAt: startedAt
        )
    }

    func testApplyActiveLocalSpeedCorrection(wayID: String?, ref: String? = nil, timestamp: Date = Date()) -> String? {
        if testReferenceClock != nil { testReferenceClock = timestamp }
        let result = SpeedLimitResult(
            speedLimitKmh: 50,
            isUnlimitedSpeedLimit: false,
            wayID: wayID,
            highway: nil,
            service: nil,
            tunnel: nil,
            bridge: nil,
            covered: nil,
            location: nil,
            layer: nil,
            level: nil,
            isTunnelSegment: false,
            streetName: nil,
            streetBaseName: nil,
            streetRef: ref,
            matchedEndpointProximityM: nil,
            cityName: nil,
            cityPlaceName: nil,
            cityDistrictName: nil,
            insideCity: nil,
            citySource: nil,
            cityResolveMs: 0,
            cityCandidateBoundaries: 0,
            cityContainingBoundaries: 0,
            cityPlaceCandidates: 0,
            queryTimeMs: 0,
            candidateCount: 0,
            speedCandidateCount: 0,
            nearestCandidateDistanceM: nil,
            nearestSpeedCandidateDistanceM: nil,
            nearbyTunnelCandidateWayIDs: [],
            nearbyTunnelCandidateRefs: [],
            usedMiniHMM: false,
            miniHMMCandidateCount: 0,
            matchHypotheses: [],
            candidateTraces: [],
            selectionTrace: [],
            activeCorridorState: nil,
            routeContinuityAvailable: nil,
            routeRelationMemberships: nil
        )
        return applyActiveLocalSpeedCorrectionIfNeeded(for: result, lat: 0, lon: 0, timestamp: timestamp)
    }

    var testSpeedCaptureDidResolve: Bool {
        speedCaptureDidResolve
    }

    var testSpeedCaptureLatestTranscript: String {
        speedCaptureLatestTranscript
    }

    var testActiveLocalSpeedCorrectionWayID: String? {
        activeLocalSpeedCorrection?.wayID
    }

    func waitForTestSpeedCaptureToBecomeIdle(timeoutNanoseconds: UInt64 = 2_000_000_000) async throws {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        while DispatchTime.now().uptimeNanoseconds - startedAt < timeoutNanoseconds {
            if speedCaptureMode == .idle {
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw ConsumerAppError.io("Timed out waiting for speed capture to become idle")
    }
}
#endif

extension DriveSessionViewModel: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.activeSpeechUtteranceID == utteranceID { self.activeSpeechUtteranceID = nil }
            let completedTrafficSignSpeech = self.trafficSignSpeechUtterance.map(ObjectIdentifier.init) == utteranceID
            self.appendTSRLog("speech_playback state=finished sign_speech=\(completedTrafficSignSpeech)")
            if completedTrafficSignSpeech {
                self.trafficSignSpeechUtterance = nil
                self.trafficSignSpeechIsSecondary = false
            }
            if completedTrafficSignSpeech { self.maybeSpeakTrafficSignSupplementaryText() }
            guard self.awaitingSpeedCapturePromptCompletion,
                  self.speedCapturePromptUtteranceID == utteranceID else { return }
            self.speedCapturePromptUtteranceID = nil
            self.awaitingSpeedCapturePromptCompletion = false
            self.scheduleSpeedCaptureListeningStart()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.appendTSRLog("speech_playback state=interrupted")
            if self.activeSpeechUtteranceID == utteranceID { self.activeSpeechUtteranceID = nil }
            if self.trafficSignSpeechUtterance.map(ObjectIdentifier.init) == utteranceID {
                self.trafficSignSpeechUtterance = nil
                self.trafficSignSpeechIsSecondary = false
            }
            guard self.awaitingSpeedCapturePromptCompletion,
                  self.speedCapturePromptUtteranceID == utteranceID else { return }
            self.speedCapturePromptUtteranceID = nil
            self.awaitingSpeedCapturePromptCompletion = false
            self.scheduleSpeedCaptureListeningStart()
        }
    }
}

extension DriveSessionViewModel: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refreshOnboardingLocationPermission()
        guard isDriving else {
            if hasRequestedOnboardingLocation,
               manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
                manager.requestLocation()
            }
            return
        }
        let auth = manager.authorizationStatus
        if auth == .authorizedWhenInUse || auth == .authorizedAlways {
            resetDerivedSpeedTracking()
            manager.startUpdatingLocation()
            driveStatus = "running"
        } else if auth == .denied || auth == .restricted {
            driveStatus = "location_denied"
            lastError = "Location permission denied"
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !locations.isEmpty else {
            return
        }
        for location in locations {
            signCollection.recordLocation(location)
            TripJournal.shared.location(location)
            discoverPacks(for: location)
            guard isDriving else { continue }
            if lastDepartureFixUTC.map({ location.timestamp > $0 }) ?? true {
                let fixAge = Date().timeIntervalSince(location.timestamp)
                if (0...2).contains(fixAge) {
                    lastDepartureFixUTC = location.timestamp
                    let fixHostTime = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) - fixAge
                    let validAccuracy = (0...30).contains(location.horizontalAccuracy)
                        && CLLocationCoordinate2DIsValid(location.coordinate)
                    laneDepartureMotionHistory.recordFix(timeSeconds: fixHostTime,
                        speed: validAccuracy ? location.speed : .nan,
                        course: location.course, courseAccuracy: location.courseAccuracy)
                } else { laneDepartureMotionHistory.reset() }
            }
            latestManualPhotoLocation = location
            roadPathSession.recordLocation(time: location.timestamp.timeIntervalSince1970,
                latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, course: location.course,
                speed: location.speed, accuracy: location.horizontalAccuracy, courseAccuracy: location.courseAccuracy)
            lanePreviewSession.recordLocation(time: location.timestamp.timeIntervalSince1970,
                latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, course: location.course,
                speed: location.speed, accuracy: location.horizontalAccuracy, courseAccuracy: location.courseAccuracy)
            if location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 50 {
                if let previous = speedReferenceLastLocation {
                    let elapsed = location.timestamp.timeIntervalSince(previous.timestamp)
                    let traveled = location.distance(from: previous)
                    if elapsed > 0 && traveled <= max(160, elapsed * 70) {
                        speedReference.tick(distance: traveled)
                        reevaluateLiveCameraConditions(at: location.timestamp)
                    }
                }
                if speedReferenceLastLocation.map({ location.timestamp > $0.timestamp }) ?? true { speedReferenceLastLocation = location }
            }
            publishEffectiveSpeedLimitState(effectiveSpeedLimitState)
            let displaySpeedKmh = updateCurrentSpeed(from: location)
            let previousLocation = recentSpeedSampleLocations.dropLast().last(where: {
                location.timestamp > $0.timestamp && location.distance(from: $0) > 0.1
            })
            let headingDegrees = Self.trafficSignHeading(
                reportedCourseDegrees: location.course,
                previousCoordinate: previousLocation?.coordinate,
                currentCoordinate: location.coordinate
            )
            let headingAccuracyDegrees = location.course >= 0
                && location.course < 360
                && location.courseAccuracy >= 0
                ? location.courseAccuracy
                : nil
            currentLatitude = location.coordinate.latitude
            currentLongitude = location.coordinate.longitude
            gpsHorizontalAccuracyM = location.horizontalAccuracy >= 0 ? location.horizontalAccuracy : nil
            gpsSignalBars = Self.gpsSignalBars(horizontalAccuracyM: location.horizontalAccuracy)
            refreshCameraDaylight()
            reconcileAutomaticCapture()
            driveCaptureCoordinator?.ingest(location: location, speedMetersPerSecond: displaySpeedKmh / 3.6)
            gpsFixCount += 1
            maybeSpeakOverspeedWarning()
            let fixID = gpsFixCount
            beginTrafficSignContextLookup(fixID: fixID)
            mapLookupWorker.submit { [weak self] requestToken in
                guard let self, requestToken.isCurrent else { return }
                await self.updateSpeedLimit(
                    for: location,
                    fixID: fixID,
                    requestToken: requestToken,
                    speedKmh: displaySpeedKmh,
                    headingDegrees: headingDegrees,
                    headingAccuracyDegrees: headingAccuracyDegrees
                )
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        invalidateUpcomingSpeedLimit(reason: "location_error")
        missingCoverageDownloadOptionID = nil
        if !isDriving {
            firstLocationPackStatus = NSLocalizedString("first_location.location_failed", comment: "")
            return
        }
        driveStatus = "location_error"
        lastError = error.localizedDescription
    }
}
