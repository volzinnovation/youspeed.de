import XCTest
import CoreImage
import ImageIO
import UIKit
import CoreML
@testable import SpeedConsumer

final class TrafficSignDetectorInputTests: XCTestCase {
    private let context = CIContext(options: [.cacheIntermediates: false])

    func testGuidedSingleWindowUsesRightLowerFullHDDefaultRegardlessCountry() throws {
        let frame = RoadsideSignFrame(scopeID: "test", captureSessionID: "capture", captureHostSeconds: 10,
            imageWidth: 1920, imageHeight: 1080, rotationDegrees: 0, calibrationRevision: nil,
            drivesOnLeft: false, roadContextReliable: false)
        let guidance = try XCTUnwrap(RoadsideSignGuidance.resolve(frame: frame, calibration: nil, geometry: nil))
        for country in ["DE", "UK"] {
            let selection = TrafficSignRoadsideWindow(countryCode: country, calibration: nil, guidance: guidance)
            XCTAssertEqual(selection.bounds(width: 1920, height: 1080), CGRect(x: 896, y: 0, width: 1024, height: 1024))
            XCTAssertEqual(selection.bounds(width: 3840, height: 2160), CGRect(x: 1792, y: 0, width: 2048, height: 2048))
            let roi = selection.normalizedBounds(width: 1920, height: 1080)
            XCTAssertEqual(roi.minX, 896.0 / 1920, accuracy: 0.000001)
            XCTAssertEqual(roi.minY, 56.0 / 1080, accuracy: 0.000001)
            XCTAssertEqual(roi.maxX, 1)
            XCTAssertEqual(roi.maxY, 1)
            // Deliberate right-only coverage: the former left-town exception cannot add a second crop.
            XCTAssertFalse(roi.contains(CGPoint(x: 0.39, y: 0.67)))
            XCTAssertTrue(roi.contains(CGPoint(x: 0.77, y: 0.55)))
        }
    }

    func testLiveD4EngineBoundarySelectsOneRightWindowWithoutSupplier() {
        for legacyTwoWindows in [false, true] {
            let windows = TrafficSignDetectorGeometry.inferenceWindows(width: 1920, height: 1080,
                live: true, usesGermanD4: true, usesTwoDetectorWindows: legacyTwoWindows, roadside: nil)
            XCTAssertEqual(windows, [CGRect(x: 896, y: 0, width: 1024, height: 1024)])
        }
        // Preserve the established non-live selection behavior.
        XCTAssertEqual(TrafficSignDetectorGeometry.inferenceWindows(width: 1920, height: 1080,
            live: false, usesGermanD4: true, usesTwoDetectorWindows: true, roadside: nil).count, 2)
        XCTAssertEqual(TrafficSignDetectorGeometry.inferenceWindows(width: 1920, height: 1080,
            live: false, usesGermanD4: false, usesTwoDetectorWindows: false, roadside: nil),
            [CGRect(x: 0, y: 0, width: 1920, height: 1080)])
    }

    func testDefaultGuidanceCannotOverrideExactRightFallbackWithCustomFields() {
        let guidance = RoadsideSignGuidance(leftAnchorX: 0.46, rightAnchorX: 0.54, horizonY: 0.42,
            roadBottomY: 0.92, source: "default", detectorTop: 0.4, detectorBottom: 0.8,
            detectorLeft: 0.7, detectorRight: 0.9)
        let selection = TrafficSignRoadsideWindow(countryCode: "DE", calibration: nil, guidance: guidance)
        XCTAssertEqual(TrafficSignDetectorGeometry.inferenceWindows(width: 1920, height: 1080,
            live: true, usesGermanD4: true, usesTwoDetectorWindows: true, roadside: selection),
            [CGRect(x: 896, y: 0, width: 1024, height: 1024)])
    }

    func testGuidedRightWindowShrinksAndPreservesFullSourceCoordinates() throws {
        var calibration = VisualRoadCalibration.defaults(width: 1920, height: 1080, orientationKey: "rear:exif:1")
        calibration.rightTopX = 0.74; calibration.horizonY = 0.56; calibration.roadBottomY = 0.90
        let frame = RoadsideSignFrame(scopeID: "test", captureSessionID: "capture", captureHostSeconds: 10,
            imageWidth: 1920, imageHeight: 1080, rotationDegrees: 0, calibrationRevision: calibration.revision,
            drivesOnLeft: false, roadContextReliable: false)
        let guidance = try XCTUnwrap(RoadsideSignGuidance.resolve(frame: frame, calibration: calibration, geometry: nil))
        let selection = TrafficSignRoadsideWindow(countryCode: "DE", calibration: calibration, guidance: guidance)
        let window = selection.bounds(width: 1920, height: 1080)
        XCTAssertEqual(window.maxX, 1920)
        XCTAssertGreaterThan(window.minX, 896)
        XCTAssertGreaterThan(window.minY, 0)
        XCTAssertLessThan(window.width * window.height, 1024 * 1024)
        let geometry = TrafficSignDetectorGeometry(sourceWidth: 1920, sourceHeight: 1080, sourceWindow: window)
        let expected = CGRect(x: 0.77, y: 0.25, width: 0.04, height: 0.06) // Vision/source bottom-left.
        let detector = CGRect(x: ((expected.minX * 1920 - window.minX) * geometry.scale + geometry.left) / 1024,
            y: ((expected.minY * 1080 - window.minY) * geometry.scale + geometry.bottom) / 1024,
            width: expected.width * 1920 * geometry.scale / 1024,
            height: expected.height * 1080 * geometry.scale / 1024)
        let actual = try XCTUnwrap(geometry.sourceRegion(for: detector))
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.000001)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.000001)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.000001)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.000001)
        let roi = selection.normalizedBounds(width: 1920, height: 1080)
        XCTAssertEqual(roi.minY, 1 - window.maxY / 1080, accuracy: 0.000001)
    }

    func testNearFieldRoadRowsDoNotCropApproachingSignHeadroom() throws {
        let frame = RoadsideSignFrame(scopeID: "test", captureSessionID: "capture", captureHostSeconds: 10,
            imageWidth: 1920, imageHeight: 1080, rotationDegrees: 0, calibrationRevision: nil,
            drivesOnLeft: false, roadContextReliable: false)
        let road = RoadsideSignGeometry(captureSessionID: "capture", captureHostSeconds: 9.9,
            imageWidth: 1920, imageHeight: 1080, rotationDegrees: 0, calibrationRevision: "default",
            rows: (0..<6).map { .init(y: 0.727 + Double($0) * 0.02, leftX: 0.3, rightX: 0.7) }, reliable: true)
        let guidance = try XCTUnwrap(RoadsideSignGuidance.resolve(frame: frame, calibration: nil, geometry: road))
        XCTAssertEqual(guidance.source, "lane")
        XCTAssertEqual(guidance.horizonY, 0.727, accuracy: 0.000001)
        XCTAssertEqual(guidance.detectorTop, 0.22, accuracy: 0.000001)
        let selection = TrafficSignRoadsideWindow(countryCode: "DE", calibration: nil, guidance: guidance)
        let windows = TrafficSignDetectorGeometry.inferenceWindows(width: 1920, height: 1080,
            live: true, usesGermanD4: true, usesTwoDetectorWindows: true, roadside: selection)
        XCTAssertEqual(windows.count, 1)
        let window = try XCTUnwrap(windows.first)
        // A board beginning at source y=.40 must survive a road mask starting at .727.
        let board = CGRect(x: 0.65 * 1920, y: (1 - 0.40 - 0.11) * 1080,
            width: 0.06 * 1920, height: 0.11 * 1080)
        XCTAssertTrue(window.contains(board))
        XCTAssertEqual(window.maxX, 1920)
    }

    func testUnavailableLiveGuidanceUsesOneRightDefaultWindow() {
        let frame = RoadsideSignFrame(scopeID: "test", captureSessionID: "capture", captureHostSeconds: 10,
            imageWidth: 1920, imageHeight: 1080, rotationDegrees: 0, calibrationRevision: "saved",
            drivesOnLeft: false, roadContextReliable: false)
        let guidance = RoadsideSignGuidance.resolve(frame: frame, calibration: nil, geometry: nil)
        XCTAssertNil(guidance)
        for country in ["DE", "UK"] {
            let selection = TrafficSignRoadsideWindow(countryCode: country, calibration: nil, guidance: guidance)
            XCTAssertEqual(selection.bounds(width: 1920, height: 1080), CGRect(x: 896, y: 0, width: 1024, height: 1024))
            XCTAssertEqual(selection.bounds(width: 1080, height: 1920), CGRect(x: 56, y: 0, width: 1024, height: 1024))
            XCTAssertTrue(TrafficSignROICensor.hasInternalBoundary(selection.normalizedBounds(width: 1920, height: 1080)))
        }
    }

    func testCropLossCensorsInternalEdgesButPreservesFullCameraLoss() {
        let roi = CGRect(x: 0, y: 0.2, width: 1, height: 0.6)
        func sample(_ y: Double, _ time: Double = 1000) -> TrafficSignCropObservation {
            .init(box: CGRect(x: 0.6, y: y, width: 0.04, height: 0.04), capturedAtMs: time)
        }
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.205)], currentAtMs: 1200, roi: roi))
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.76)], currentAtMs: 1200, roi: roi))
        XCTAssertFalse(TrafficSignROICensor.lossIsCensored(samples: [sample(0.4)], currentAtMs: 1200, roi: roi))
        XCTAssertFalse(TrafficSignROICensor.lossIsCensored(samples: [sample(0.98)], currentAtMs: 1200,
            roi: CGRect(x: 0, y: 0, width: 1, height: 1)))
    }

    func testCropLossPredictionAndMissingHistoryCannotBecomePassageEvidence() {
        let roi = CGRect(x: 0, y: 0.2, width: 1, height: 0.6)
        func sample(_ y: Double, _ time: Double) -> TrafficSignCropObservation {
            .init(box: CGRect(x: 0.6, y: y, width: 0.04, height: 0.04), capturedAtMs: time)
        }
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.35, 1000), sample(0.30, 1200)],
            currentAtMs: 1600, roi: roi))
        XCTAssertFalse(TrafficSignROICensor.lossIsCensored(samples: [sample(0.30, 1000), sample(0.35, 1200)],
            currentAtMs: 1400, roi: roi))
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [], currentAtMs: 1200, roi: roi))
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.4, 1000)], currentAtMs: 1600, roi: roi))
    }

    func testCropLossCensorsHorizontalEdgesAndWindowMotion() {
        let rightWindow = CGRect(x: 0.46, y: 0.05, width: 0.54, height: 0.95)
        func sample(_ x: Double, _ time: Double = 1_000) -> TrafficSignCropObservation {
            .init(box: CGRect(x: x, y: 0.5, width: 0.04, height: 0.04), capturedAtMs: time)
        }
        XCTAssertTrue(TrafficSignROICensor.hasInternalBoundary(rightWindow))
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.47)], currentAtMs: 1_200, roi: rightWindow))
        XCTAssertFalse(TrafficSignROICensor.lossIsCensored(samples: [sample(0.94)], currentAtMs: 1_200, roi: rightWindow))
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.59, 1_000), sample(0.55, 1_200)],
            currentAtMs: 1_600, roi: rightWindow))
        // A lane-following move can itself sweep the crop edge past the old sign.
        let moved = CGRect(x: 0.60, y: 0.05, width: 0.35, height: 0.90)
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.55)], currentAtMs: 1_200, roi: moved))
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: [sample(0.93)], currentAtMs: 1_200, roi: moved))
        XCTAssertFalse(TrafficSignROICensor.lossIsCensored(samples: [sample(0.75)], currentAtMs: 1_200, roi: moved))
    }

    private func roadRequest(_ time: Double = 10.15, revision: String? = nil) -> RoadsideSignFrame {
        .init(scopeID: "test", captureSessionID: "capture", captureHostSeconds: time,
            imageWidth: 1920, imageHeight: 1080, rotationDegrees: 0, calibrationRevision: revision,
            drivesOnLeft: false, roadContextReliable: false)
    }

    private func roadResult(_ time: Double, outcome: String = "observed", session: String = "capture",
                            revision: String? = nil) -> IntelRoadPreviewFrame {
        let rows = (0..<6).map { index in
            RoadMaskOutline.Row(left: .init(x: 0.3, y: 0.6 + Double(index) * 0.04),
                                right: .init(x: 0.7, y: 0.6 + Double(index) * 0.04))
        }
        return .init(overlay: outcome == "observed" ? .init(outline: .init(rows: rows), centerMarkings: []) : nil,
            captureSessionID: session, captureHostSeconds: time, completedHostSeconds: time + 0.05,
            rawWidth: 1920, rawHeight: 1080, rotationDegrees: 0, calibrationRevision: revision, outcome: outcome)
    }

    func testCropLossUsesArmedSignAWhileNewSignBRemainsVisible() {
        var association = TrafficSignPassageCropAssociation()
        XCTAssertFalse(association.record(passageTrackID: "fusion-A", physicalTrackID: "physical-A", activePassageTrackID: nil))
        XCTAssertFalse(association.record(passageTrackID: "fusion-B", physicalTrackID: "physical-B", activePassageTrackID: "fusion-A"))
        let active = association.physicalTrackID(activePassageTrackID: "fusion-A", liveAdmissionTrackID: "physical-B")
        XCTAssertEqual(active, "physical-A")
        let a = TrafficSignCropObservation(box: CGRect(x: 0.6, y: 0.15, width: 0.05, height: 0.08), capturedAtMs: 1_000)
        let b = TrafficSignCropObservation(box: CGRect(x: 0.6, y: 0.50, width: 0.05, height: 0.08), capturedAtMs: 1_200)
        let rows = ["physical-A": [a], "physical-B": [b]]
        let samples = active.flatMap { rows[$0] } ?? []
        let cropped = CGRect(x: 0, y: 0.12, width: 1, height: 0.80)
        XCTAssertTrue(TrafficSignROICensor.lossIsCensored(samples: samples, currentAtMs: 1_200, roi: cropped))
        XCTAssertFalse(TrafficSignROICensor.lossIsCensored(samples: [b], currentAtMs: 1_200, roi: cropped))
        XCTAssertFalse(TrafficSignROICensor.lossIsCensored(samples: samples, currentAtMs: 1_200,
            roi: CGRect(x: 0, y: 0, width: 1, height: 1)))
        // If B is later promoted, its previously recorded association is still available.
        XCTAssertEqual(association.physicalTrackID(activePassageTrackID: "fusion-B", liveAdmissionTrackID: "physical-B"), "physical-B")
    }

    func testPassageCropIdentityRebindingAndScopeResetCannotBorrowNewSign() {
        var association = TrafficSignPassageCropAssociation()
        association.record(passageTrackID: "semantic-fusion", physicalTrackID: "physical-A", activePassageTrackID: nil)
        XCTAssertTrue(association.record(passageTrackID: "semantic-fusion", physicalTrackID: "physical-B", activePassageTrackID: "semantic-fusion"))
        XCTAssertTrue(association.record(passageTrackID: "semantic-fusion", physicalTrackID: nil, activePassageTrackID: "semantic-fusion"))
        association.reset()
        // An unknown active association must not fall back to the latest visible B.
        XCTAssertNil(association.physicalTrackID(activePassageTrackID: "semantic-fusion", liveAdmissionTrackID: "physical-B"))
        XCTAssertEqual(association.physicalTrackID(activePassageTrackID: nil, liveAdmissionTrackID: "physical-B"), "physical-B")
        association.record(passageTrackID: "old", physicalTrackID: "old-physical", activePassageTrackID: nil)
        association.record(passageTrackID: "current", physicalTrackID: "current-physical", activePassageTrackID: nil)
        XCTAssertNil(association.physicalTrackID(activePassageTrackID: "old", liveAdmissionTrackID: nil))
    }

    func testCausalRoadLookupUsesOlderCompatibleFrameRatherThanFutureLatest() throws {
        let geometry = try XCTUnwrap(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(),
            history: [roadResult(10), roadResult(10.2)], nowHostSeconds: 10.25))
        XCTAssertEqual(geometry.captureHostSeconds, 10)
        XCTAssertEqual(geometry.calibrationRevision, "default")
        XCTAssertTrue(geometry.reliable)
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(), history: [roadResult(10.2)], nowHostSeconds: 10.25))
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(), history: [roadResult(10)], nowHostSeconds: 10.14))
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(10), history: [roadResult(10)], nowHostSeconds: 10.04))
    }

    func testCausalRoadLookupRetainsNoRoadAndRejectsStaleOrMismatchedEvidence() {
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(),
            history: [roadResult(10), roadResult(10.1, outcome: "no_road")], nowHostSeconds: 10.25))
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(), history: [roadResult(10)], nowHostSeconds: 10.36))
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(), history: [roadResult(10, session: "other")], nowHostSeconds: 10.25))
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(revision: "saved"), history: [roadResult(10)], nowHostSeconds: 10.25))
        XCTAssertNil(IntelRoadPreviewRuntime.causalGeometry(for: roadRequest(),
            history: [roadResult(10)] + (1...6).map { roadResult(10.15 + Double($0) * 0.01) }, nowHostSeconds: 10.25))
    }

    func testClassifierCropChecksAspectInSourcePixels() {
        let extent = CGRect(x: 0, y: 0, width: 400, height: 200)
        let narrow = CGRect(x: 0.25, y: 0.25, width: 79.0 / 400, height: 0.5)
        XCTAssertNil(TrafficSignClassifierInput.sourceCrop(for: narrow, in: extent))
        let boundary = CGRect(x: 0.25, y: 0.25, width: 0.2, height: 0.5)
        XCTAssertEqual(TrafficSignClassifierInput.sourceCrop(for: boundary, in: extent),
                       CGRect(x: 100, y: 50, width: 80, height: 100))
    }

    func testClassifierCropFitsNarrowByHeightAndWideByWidth() throws {
        let extent = CGRect(x: 0, y: 0, width: 400, height: 200)
        let face = CGRect(x: 100, y: 50, width: 80, height: 100)
        let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: face)
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1))
            .cropped(to: CGRect(x: 40, y: 50, width: 20, height: 100))
        let yellow = CIImage(color: CIColor(red: 1, green: 1, blue: 0))
            .cropped(to: CGRect(x: 220, y: 50, width: 20, height: 100))
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: extent)
        let source = green.composited(over: blue.composited(over: yellow.composited(over: red)))
        let padded = try XCTUnwrap(TrafficSignClassifierInput.image(source: source, crop: face, context: context))
        XCTAssertEqual(padded.width, 224)
        XCTAssertEqual(padded.height, 224)
        assertPixel(padded, x: 20, y: 112, rgb: [0, 0, 0])
        assertPixel(padded, x: 204, y: 112, rgb: [0, 0, 0])
        assertPixel(padded, x: 112, y: 1, rgb: [0, 255, 0])
        assertPixel(padded, x: 112, y: 222, rgb: [0, 255, 0])

        let wide = CGRect(x: 40, y: 50, width: 200, height: 100)
        let fitted = try XCTUnwrap(TrafficSignClassifierInput.image(source: source, crop: wide, context: context))
        assertPixel(fitted, x: 8, y: 112, rgb: [0, 0, 255])
        assertPixel(fitted, x: 215, y: 112, rgb: [255, 255, 0])
        assertPixel(fitted, x: 112, y: 48, rgb: [0, 0, 0])
        assertPixel(fitted, x: 112, y: 175, rgb: [0, 0, 0])
        assertPixel(fitted, x: 112, y: 58, rgb: [0, 255, 0])
        assertPixel(fitted, x: 112, y: 165, rgb: [0, 255, 0])

        let s1 = try XCTUnwrap(TrafficSignClassifierInput.image(
            source: source, crop: wide, context: context, usesS1: true))
        XCTAssertEqual(s1.width, 96)
        XCTAssertEqual(s1.height, 96)
        assertPixel(s1, x: 5, y: 48, rgb: [0, 0, 255])
        assertPixel(s1, x: 93, y: 48, rgb: [255, 255, 0])
        assertPixel(s1, x: 48, y: 5, rgb: [0, 255, 0])
        assertPixel(s1, x: 48, y: 90, rgb: [0, 255, 0])
    }

    @MainActor
    func testBundledTownExitRecoveryOnDevice() throws {
        let packURL = try DriveSessionViewModel.trafficSignModelPackDirectoryURL(bundle: .main)
        let pack = try TrafficSignModelPackDirectoryLoader.load(from: packURL,
            runtimeVersion: UIDevice.current.systemVersion, appVersion: "1.5", countryCode: "DE")
        XCTAssertTrue(pack.usesGermanD4)
        XCTAssertEqual(pack.detectorArtifact.sha256, "73a2818194be58673ba63fa7c92f6c12f9d0ef046f39649bd97d89e65578c026")
        XCTAssertEqual(pack.classifierArtifact?.sha256, "7144840905046eaf9184b3189ffa31d6d7ee5c2729226c9e534727cccd52a549")
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "bad-herrenalb-exit", withExtension: "png",
                                                           subdirectory: "tsr-town-face"))
        let exit = try XCTUnwrap(CIImage(contentsOf: url))
        // Preserve the real pixels while adding a crop margin that suppresses the original gate.
        let extent = exit.extent.insetBy(dx: 0, dy: -13)
        let sample = exit.composited(over: CIImage(color: .black).cropped(to: extent))
        let box = CGRect(x: 0, y: 0, width: 1, height: 1)
        XCTAssertFalse(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
            source: sample, context: context, box: box, townExit: true))
        XCTAssertTrue(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
            source: sample, context: context, box: box, townExit: true, recoverRejectedExit: true))
    }

    // The road footage stays outside the app bundle. Place reviewed Full HD JPEGs in this test host's Documents.
    @MainActor
    func testPhysicalIPhoneTownDriveFrames() throws {
        let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let directory = documents.appendingPathComponent("TownTrialFrames", isDirectory: true)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: directory.path), "No staged replay frames")
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(urls.isEmpty)
        let packURL = try DriveSessionViewModel.trafficSignModelPackDirectoryURL(bundle: .main)
        let baseline = try TrafficSignModelPackDirectoryLoader.load(from: packURL,
            runtimeVersion: UIDevice.current.systemVersion, appVersion: "1.5", countryCode: "DE")
        XCTAssertTrue(baseline.usesGermanD4)
        let backend = try TrafficSignVisionTwoStageCoreMLBackend(verifiedPack: baseline)
        var rows: [[String: Any]] = []
        for url in urls {
            try autoreleasepool {
                let image = try XCTUnwrap(CIImage(contentsOf: url))
                XCTAssertEqual(image.extent.size, CGSize(width: 1920, height: 1080))
                let start = ProcessInfo.processInfo.systemUptime
                let result = try backend.shadowInference(source: image, orientation: .up, context: context)
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                let detections: [[String: Any]] = result.legacyDetections.map { sign in
                    let box = sign.boundingBox
                    return ["label": sign.rawClassId, "score": sign.rawScore, "classThreshold": sign.classThreshold,
                            "xywh": [box.x, box.y, box.width, box.height]]
                }
                rows.append(["frame": url.deletingPathExtension().lastPathComponent, "detections": detections,
                             "elapsed_ms": elapsed, "detector_ms": result.detectorLatencyMs,
                             "classifier_ms": result.classifierLatencyMs])
            }
        }
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
            .write(to: documents.appendingPathComponent("town-trial-results.json"), options: .atomic)
    }

    func testTownTrialNormalizes4KBeforeApplying32PixelCropGate() {
        typealias Backend = TrafficSignVisionTwoStageCoreMLBackend
        let small = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let hd = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let ultra = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        XCTAssertTrue(Backend.phoneAnalysisSource(small) === small)
        XCTAssertTrue(Backend.phoneAnalysisSource(hd) === hd)
        let scaled = Backend.phoneAnalysisSource(ultra)
        XCTAssertEqual(scaled.extent, hd.extent)
        let portrait = TrafficSignDetectorInput.upright(source: ultra, orientation: .right)
        XCTAssertEqual(Backend.phoneAnalysisSource(portrait).extent.size, CGSize(width: 1080, height: 1920))
        let still = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 4032, height: 3024))
        XCTAssertEqual(Backend.phoneAnalysisSource(still).extent.size, CGSize(width: 1440, height: 1080))
        for shortSide in [31.0, 32.0] {
            let box = CGRect(x: 0.2, y: 0.2, width: 80.0 / 3840, height: (2 * shortSide) / 2160)
            XCTAssertEqual(Backend.meetsTownTrialMinimumSize(box, sourceSize: scaled.extent.size), shortSide == 32)
            XCTAssertEqual(Backend.meetsTownTrialMinimumSize(box, sourceSize: hd.extent.size), shortSide == 32)
        }
    }

    func testPanoramaxTownFaces() throws {
        struct Sample: Decodable { let file: String; let code: Int }
        let bundle = Bundle(for: Self.self)
        let directory = "tsr-town-face"
        let manifest = try XCTUnwrap(bundle.url(forResource: "panoramax-crops", withExtension: "json", subdirectory: directory))
        let box = CGRect(x: 0, y: 0, width: 1, height: 1)
        for sample in try JSONDecoder().decode([Sample].self, from: Data(contentsOf: manifest)) {
            let url = try XCTUnwrap(bundle.url(forResource: sample.file, withExtension: nil, subdirectory: directory))
            let image = try XCTUnwrap(CIImage(contentsOf: url))
            for code in [310, 311] {
                XCTAssertEqual(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
                    source: image, context: context, box: box, townExit: code == 311),
                    sample.code == code, "\(sample.file), DE:\(code)")
            }
        }
    }

    @MainActor
    func testGermanTownFacesRejectPhotographedDirectionSigns() throws {
        struct Case: Decodable { let file: String; let x: Double; let y: Double; let width: Double; let height: Double }
        let directory = try DriveSessionViewModel.trafficSignModelPackDirectoryURL(bundle: .main)
        let baseline = try TrafficSignModelPackDirectoryLoader.load(from: directory,
            runtimeVersion: UIDevice.current.systemVersion, appVersion: "1.5", countryCode: "DE")
        let backend = try TrafficSignVisionTwoStageCoreMLBackend(verifiedPack: baseline)
        let bundle = Bundle(for: Self.self)
        let manifest = try XCTUnwrap(bundle.url(forResource: "cases", withExtension: "json", subdirectory: "tsr-town-face"))
        for sample in try JSONDecoder().decode([Case].self, from: Data(contentsOf: manifest)) {
            let url = try XCTUnwrap(bundle.url(forResource: sample.file, withExtension: nil, subdirectory: "tsr-town-face"))
            let image = try XCTUnwrap(CIImage(contentsOf: url))
            let box = CGRect(x: sample.x, y: 1 - sample.y - sample.height, width: sample.width, height: sample.height)
            for exit in [false, true] {
                XCTAssertFalse(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
                    source: image, context: context, box: box, townExit: exit), sample.file)
            }
            let result = try backend.shadowInference(source: image, orientation: .up, context: context)
            XCTAssertFalse(result.legacyDetections.contains { ["city:start", "city:end"].contains($0.rawClassId) }, sample.file)
            print("Town direction test \(sample.file): \(result.legacyDetections.map(\.rawClassId))")
        }
        for code in [310, 311] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: "de-\(code)", withExtension: "png",
                                                    subdirectory: "sign-pictograms/png"))
            let image = try XCTUnwrap(CIImage(contentsOf: url))
            let box = CGRect(x: 0, y: 0, width: 1, height: 1)
            XCTAssertTrue(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
                source: image, context: context, box: box, townExit: code == 311))
            XCTAssertFalse(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
                source: image, context: context, box: box, townExit: code != 311))
        }
    }

    func testTownExitCropPreservesStrikeDirectionAndIgnoresWhiteOutsideBox() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "de-311", withExtension: "png",
                                                subdirectory: "sign-pictograms/png"))
        let image = try XCTUnwrap(CIImage(contentsOf: url))
        let w = image.extent.width, h = image.extent.height
        let frame = CGRect(x: 0, y: 0, width: w * 2, height: h * 3)
        let sign = image.transformed(by: CGAffineTransform(translationX: w / 2, y: h * 2))
        let source = sign.composited(over: CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: frame))
        let box = CGRect(x: 0.25, y: 2.0 / 3, width: 0.5, height: 1.0 / 3)
        XCTAssertTrue(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
            source: source, context: context, box: box, townExit: true))
        XCTAssertFalse(TrafficSignVisionTwoStageCoreMLBackend.matchesTownFace(
            source: source, context: context, box: box, townExit: false))
    }

    func testTwoEdgeWindowsMapAndMergeOverlappingSourceProposals() throws {
        let windows = TrafficSignDetectorGeometry.twoEdgeWindows(width: 1920, height: 1080)
        XCTAssertEqual(windows.map(\.minX), [0, 840])
        let left = TrafficSignDetectorGeometry(sourceWidth: 1920, sourceHeight: 1080, sourceWindow: windows[0])
        let right = TrafficSignDetectorGeometry(sourceWidth: 1920, sourceHeight: 1080, sourceWindow: windows[1])
        let a = try XCTUnwrap(left.sourceRegion(for: CGRect(x: 900.0 / 1080, y: 0.2, width: 0.05, height: 0.1)))
        let b = try XCTUnwrap(right.sourceRegion(for: CGRect(x: 60.0 / 1080, y: 0.2, width: 0.05, height: 0.1)))
        XCTAssertEqual(a.minX, b.minX, accuracy: 1e-9)
        let merged = TrafficSignVisionTwoStageCoreMLBackend.mergedProposals([(0.9, a), (0.85, b)])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.confidence, 0.9)
        XCTAssertEqual(TrafficSignDetectorGeometry.twoEdgeWindows(width: 1080, height: 1920).count, 1)
        XCTAssertEqual(TrafficSignDetectorGeometry.twoEdgeWindows(width: 3000, height: 1000).count, 3)
    }

    @MainActor
    func testPhysicalIPhoneTownTwoWindowLatency() throws {
#if targetEnvironment(simulator)
        throw XCTSkip("Town detector latency requires the attached iPhone")
#else
        let directory = try DriveSessionViewModel.trafficSignModelPackDirectoryURL(bundle: .main)
        let baseline = try TrafficSignModelPackDirectoryLoader.load(from: directory,
            runtimeVersion: UIDevice.current.systemVersion, appVersion: "1.5", countryCode: "DE")
        let referenceURL = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "tsr-panoramax-0906fc23", withExtension: "jpg"))
        let reference = try XCTUnwrap(UIImage(data: Data(contentsOf: referenceURL))?.cgImage)
        let scale = min(1920.0 / Double(reference.width), 1080.0 / Double(reference.height))
        let width = Double(reference.width) * scale, height = Double(reference.height) * scale
        let square = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let gray = CGFloat(114.0 / 255)
        let background = CIImage(color: CIColor(red: gray, green: gray, blue: gray)).cropped(to: square)
        let pixels = CIImage(cgImage: reference).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: (1920 - width) / 2, y: (1080 - height) / 2))
        let image = try XCTUnwrap(CIContext().createCGImage(pixels.composited(over: background), from: square))
        var measurements: [String: Any] = [:]
        for dual in [false, true] {
            let backend = try TrafficSignVisionTwoStageCoreMLBackend(verifiedPack: baseline,
                useTwoDetectorWindows: dual)
            var samples: [[String: Any]] = []
            for iteration in 0..<8 {
                let start = ProcessInfo.processInfo.systemUptime
                let result = try backend.shadowInference(in: image, orientation: .up)
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                XCTAssertTrue(elapsed.isFinite && elapsed > 0)
                if iteration >= 3 {
                    samples.append(["total_ms": elapsed, "detector_ms": result.detectorLatencyMs,
                                    "classifier_ms": result.classifierLatencyMs,
                                    "detections": result.legacyDetections.count])
                }
            }
            measurements[dual ? "dual" : "single"] = samples
        }
        let report: [String: Any] = ["device": UIDevice.current.model, "source_width": image.width,
            "source_height": image.height, "classifier_compute_units": "all",
            "detector_compute_units": "cpuAndNeuralEngine", "measurements": measurements]
        let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            .write(to: documents.appendingPathComponent("d4-s1-dual-window-latency.json"), options: .atomic)
#endif
    }

    @MainActor
    func testBundledCoreMLRunsAt1024AndClassifiesFullFrameReferences() throws {
        let directory = try DriveSessionViewModel.trafficSignModelPackDirectoryURL(bundle: .main)
        let pack = try TrafficSignModelPackDirectoryLoader.load(from: directory,
            runtimeVersion: UIDevice.current.systemVersion, appVersion: "1.4", countryCode: "DE")
        let configuration = MLModelConfiguration(); configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: pack.detectorArtifactURL, configuration: configuration)
        let input = try XCTUnwrap(model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint)
        XCTAssertEqual(input.pixelsWide, 1024); XCTAssertEqual(input.pixelsHigh, 1024)
        let backend = try TrafficSignVisionTwoStageCoreMLBackend(verifiedPack: pack, computeUnits: .cpuOnly)
        for name in ["tsr-panoramax-0906fc23", "tsr-panoramax-49e25e66"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "jpg"))
            let image = try XCTUnwrap(UIImage(data: Data(contentsOf: url))?.cgImage)
            let frame = try TrafficSignDetectorInput(source: CIImage(cgImage: image), orientation: .up, context: context)
            let detections = try backend.shadowInference(in: frame).legacyDetections
            print("1024 reference \(name): source=\(image.width)x\(image.height), detections=\(detections.map { "\($0.rawClassId):\($0.rawScore)" })")
            if name == "tsr-panoramax-0906fc23" {
                XCTAssertTrue(detections.contains {
                    $0.semantic.value == 70 && $0.rawScore >= pack.manifest.thresholds.confirmed
                }, name)
            } else {
                // At 1024 the distant fixture is below confirmation, and its
                // top class varies between simulator and physical iPhone.
                // Require the clear reference above; never accept a confident
                // wrong speed on this diagnostic reference.
                XCTAssertFalse(detections.contains {
                    $0.semantic.value != 70 && $0.rawScore >= pack.manifest.thresholds.confirmed
                }, "Distant reference must not confirm an incorrect class: \(name)")
            }
        }
    }

    func testFullFrameFitsForEveryEXIFOrientation() throws {
        let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0))
            .cropped(to: CGRect(x: 1680, y: 0, width: 1080, height: 2160))
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1))
            .cropped(to: CGRect(x: 2760, y: 0, width: 1080, height: 2160))
        let yellow = CIImage(color: CIColor(red: 1, green: 1, blue: 0))
            .cropped(to: CGRect(x: 0, y: 1944, width: 3840, height: 216))
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let upright = yellow.composited(over: blue.composited(over: green.composited(over: red)))
        for value: UInt32 in 1...8 {
            let orientation = try XCTUnwrap(CGImagePropertyOrientation(rawValue: value))
            let inverse = value == 6 ? 8 : value == 8 ? 6 : value
            let source = upright.oriented(forExifOrientation: Int32(inverse))
            let input = try TrafficSignDetectorInput(source: source, orientation: orientation, context: context)
            XCTAssertEqual(input.image.width, 1024)
            XCTAssertEqual(input.image.height, 1024)
            XCTAssertEqual(input.geometry.scaledWidth, 1024, accuracy: 1e-9)
            assertPixel(input.image, x: 100, y: 500, rgb: [255, 0, 0])
            assertPixel(input.image, x: 550, y: 500, rgb: [0, 255, 0])
            assertPixel(input.image, x: 900, y: 500, rgb: [0, 0, 255])
            assertPixel(input.image, x: 100, y: 780, rgb: [255, 255, 0])
            assertPixel(input.image, x: 100, y: 240, rgb: [255, 0, 0])
            assertPixel(input.image, x: 100, y: 1000, rgb: [114, 114, 114])
            assertPixel(input.image, x: 100, y: 0, rgb: [114, 114, 114])
        }
    }

    func testPortraitIsCenteredAndPaddedWithoutStretching() throws {
        let source = CIImage(color: CIColor(red: 0, green: 1, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 640, height: 1280))
        let input = try TrafficSignDetectorInput(source: source, orientation: .up, context: context)
        assertPixel(input.image, x: 100, y: 500, rgb: [114, 114, 114])
        assertPixel(input.image, x: 600, y: 500, rgb: [0, 255, 0])
        assertPixel(input.image, x: 900, y: 500, rgb: [114, 114, 114])
        XCTAssertEqual(input.geometry.left, 256)
    }

    func testResolutionIndependentGeometryAndUpscaling() {
        for (width, height) in [(3840, 2160), (1920, 1080), (1280, 720), (640, 360)] {
            let geometry = TrafficSignDetectorGeometry(sourceWidth: width, sourceHeight: height)
            XCTAssertEqual(geometry.scaledWidth, 1024, accuracy: 1e-9)
            XCTAssertEqual(geometry.scaledHeight, 576, accuracy: 1e-9)
            XCTAssertEqual(geometry.bottom, 224, accuracy: 1e-9)
        }
        XCTAssertEqual(TrafficSignDetectorGeometry(sourceWidth: 1024, sourceHeight: 1024).left, 0)
    }

    func testNativeSourceKeepsFullResolution() throws {
        let background = CIImage(color: CIColor(red: 0, green: 1, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let edge = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 3839, y: 0, width: 1, height: 2160))
        let source = TrafficSignDetectorInput.upright(source: edge.composited(over: background), orientation: .up)
        let image = try XCTUnwrap(context.createCGImage(source, from: source.extent))
        XCTAssertEqual(image.width, 3840)
        XCTAssertEqual(image.height, 2160)
        assertPixel(image, x: 0, y: 500, rgb: [0, 255, 0])
        assertPixel(image, x: 3839, y: 500, rgb: [255, 0, 0])
    }

    func testLetterboxRemapsLeftEdgeAndDiscardsPadding() throws {
        let geometry = TrafficSignDetectorGeometry(sourceWidth: 1920, sourceHeight: 1080)
        let region = try XCTUnwrap(geometry.sourceRegion(for: CGRect(x: 0.05, y: 0.125, width: 0.125, height: 0.25)))
        XCTAssertEqual(region.minX, 0.05, accuracy: 1e-9)
        XCTAssertEqual(region.minY, 0, accuracy: 1e-9)
        XCTAssertEqual(region.width, 0.125, accuracy: 1e-9)
        XCTAssertEqual(region.height, 5.0 / 18, accuracy: 1e-9)
        XCTAssertNil(geometry.sourceRegion(for: CGRect(x: 0.05, y: 0, width: 0.125, height: 0.125)))
    }

    private func assertPixel(_ image: CGImage, x: Int, y: Int, rgb: [UInt8], file: StaticString = #filePath, line: UInt = #line) {
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(CIImage(cgImage: image), toBitmap: &pixel, rowBytes: 4,
            bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        for index in 0..<3 {
            XCTAssertLessThanOrEqual(abs(Int(pixel[index]) - Int(rgb[index])), 2, file: file, line: line)
        }
    }
}
