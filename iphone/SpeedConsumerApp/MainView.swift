import StoreKit
import SafariServices
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private let speedLimitNumberScale: CGFloat = 0.5
private let secondaryTextRatio: CGFloat = 9.0 / 16.0
private let drivingBanPulseCycleSeconds: Double = 2.2
private let gpsBadgeSlotMinHeight: CGFloat = 58
private let cityBadgeSlotMinHeight: CGFloat = 84

private struct RoadworksAdvisoryHeightPreference: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

enum SpeedLimitSignPalette {
    static let borderRed = 0.76
    static let borderGreen = 0.07
    static let borderBlue = 0.11

    static let borderColor = Color(red: borderRed, green: borderGreen, blue: borderBlue)
    static let staleBorderColor = Color(red: 0.48, green: 0.50, blue: 0.53)
}

enum CameraSpeedLimitUsePresentation {
    static func isVisible(
        isInSpeedCaptureMode: Bool,
        effectiveState: EffectiveSpeedLimitState
    ) -> Bool {
        guard !isInSpeedCaptureMode,
              effectiveState.source == .camera,
              effectiveState.value != .unknown else {
            return false
        }
        return true
    }
}

enum DriveRecorderWorkspaceSelection: Equatable {
    case preview
    case telemetry

    func showsPreview(whenAvailable previewAvailable: Bool) -> Bool {
        self == .preview && previewAvailable
    }
}

struct DriveRecorderPreviewPresentation: Equatable {
    let isAttached: Bool
    let isVisible: Bool

    static func resolve(
        sessionAvailable: Bool,
        selection: DriveRecorderWorkspaceSelection,
        previewAvailable: Bool
    ) -> Self {
        Self(
            // The preview layer is a permanent fourth camera consumer. It must
            // be attached before movie recording begins because attaching it
            // afterward reconfigures the active AVFoundation capture graph.
            isAttached: sessionAvailable,
            isVisible: sessionAvailable && selection.showsPreview(whenAvailable: previewAvailable)
        )
    }
}

enum DriveRecorderPreviewInteractionPolicy {
    static let activationTapGuardInterval: TimeInterval = 0.6

    static func canDismissPreview(at date: Date, notBefore: Date) -> Bool {
        date >= notBefore
    }
}

struct DriveRecorderMainControlPresentation: Equatable {
    enum Action: Equatable {
        case start
        case stop
    }

    let action: Action
    let isEnabled: Bool

    static func resolve(for state: DriveRecorderState) -> Self {
        switch state {
        case .disabled, .denied, .unavailable, .failed:
            return Self(action: .start, isEnabled: true)
        case .preparing, .recording:
            return Self(action: .stop, isEnabled: true)
        case .stopping:
            return Self(action: .stop, isEnabled: false)
        }
    }

    var systemImageName: String {
        action == .start ? "circle.fill" : "stop.fill"
    }

    var usesRedIcon: Bool {
        true
    }

    var accessibilityLocalizationKey: String {
        action == .start ? "drive_recorder.start" : "drive_recorder.stop"
    }
}

struct DriveRecorderGalleryControlPresentation: Equatable {
    let isEnabled: Bool

    static func resolve(for state: DriveRecorderState) -> Self {
        switch state {
        case .preparing, .recording, .stopping:
            return Self(isEnabled: false)
        case .disabled, .denied, .unavailable, .failed:
            return Self(isEnabled: true)
        }
    }

    var opacity: Double {
        isEnabled ? 1 : 0.38
    }
}

enum LegalDisclaimerText {
    static var short: String {
        NSLocalizedString("legal.disclaimer.short", comment: "")
    }

    static var long: String {
        NSLocalizedString("legal.disclaimer.long", comment: "")
    }
}

struct MainView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    var tripJournal: TripJournal = .shared
    var roadworksService: RoadworksService? = nil
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.layoutDirection) private var textLayoutDirection
    var openSettingsOnAppear: Bool = false
    var onOpenSettingsConsumed: (() -> Void)?
    @State private var hasAutoTriggeredSyncForTests = false
    @State private var showingSettings = false
    @State private var showingLegalInfo = false
    @State private var showingDebug = false
    @State private var showingTripJournal = false
    @State private var stoppedTrip: TripStopPromptSnapshot?
    @State private var tripStopCandidate: TripStopPromptSnapshot?
    @State private var stoppedTripError: String?
    @State private var journalSettingsAfterDismiss = false
    @State private var showingPanoramaxGallery = false
    @State private var showingTrafficSignDetails = false
    @State private var showingVisualCalibration = false
    @State private var dashboardMounted = false
    @State private var consentObscuresDashboard = false
    @State private var photoCaptureFeedbackToken: UUID?
    @State private var photoCaptureFeedbackVisible = false
    @AppStorage("youspeed.debug.show_tsr_badge") private var showsTrafficSignRecognitionDebugBadge = false
    @AppStorage("youspeed.journal.enabled") private var journalRecordingEnabled = false
    // Keep the user's selection independent from transient recorder
    // availability. Published recorder fields arrive one after another; if a
    // short unavailable state overwrites this preference, the preview flashes
    // once and then incorrectly stays hidden.
    @State private var driveRecorderWorkspaceSelection: DriveRecorderWorkspaceSelection = .preview
    @State private var driveRecorderPreviewDismissalAllowedAt = Date.distantPast
    @State private var roadworksAdvisoryHeight: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let landscape = viewModel.screenOrientation.isLandscape
            let minDimension = min(proxy.size.width, proxy.size.height)
            let screenInset = max(8, minDimension * 0.02)
            let sectionGap = landscape ? CGFloat(12) : max(14, minDimension * 0.04)
            let paneWidth = landscape ? (proxy.size.width - sectionGap) / 2 : proxy.size.width
            let horizontalPadding = max(12, paneWidth * 0.04)
            let controlDiameter: CGFloat = landscape ? 40 : 44
            let bottomButtonGapWidth = max(0, paneWidth - screenInset * 2 - controlDiameter * 2)
            let topPadding = max(screenInset, proxy.safeAreaInsets.top * 0.28)
            let bottomPadding = max(screenInset, proxy.safeAreaInsets.bottom * 0.45)
            let contentTopInset = topPadding + (landscape ? 76 : 72)
            let recorderStatusReserve: CGFloat = showsDriveRecorderStatusStrip ? 68 : 0
            // The recorder strip sits above landscape content and below portrait
            // content. Both modes reserve the bottom action row outside it.
            let contentBottomInset = bottomPadding + controlDiameter + 10
                + (landscape ? 0 : recorderStatusReserve)
            let workspaceTopInset = landscape ? screenInset + recorderStatusReserve
                : 52
            let locationReserve = viewModel.isInSpeedCaptureMode ? CGFloat(0)
                : (landscape ? 68 : max(cityBadgeSlotMinHeight, minDimension * 0.225))
            let advisoryReserve = roadworksAdvisoryHeight > 0 ? roadworksAdvisoryHeight + sectionGap : 0
            let signWidthBudget = min(paneWidth * 0.82, paneWidth - horizontalPadding * 2)
            // Preserve the pre-OCR circle size; the workspace accommodates visible text.
            let portraitSignHeight = (proxy.size.height - contentTopInset - contentBottomInset
                - locationReserve - sectionGap * 2 - advisoryReserve)
                / (1 + speedLimitNumberScale * (1.05 + secondaryTextRatio * 1.2))
            let signSize = landscape
                ? max(60, min(signWidthBudget, proxy.size.height - contentTopInset - screenInset))
                : min(signWidthBudget, max(60, portraitSignHeight))
            let signPaneHeight = landscape ? proxy.size.height : signSize + contentTopInset
            let workspacePaneHeight = landscape ? proxy.size.height
                : max(0, proxy.size.height - signPaneHeight - sectionGap)
            // GeometryReader is laid out inside the landscape safe area on
            // devices with a home-indicator cutout. Expand the eye canvas by
            // that excluded width so its center stays on the sign while its
            // left tip is measured from the physical display edge.
            let displayWidth = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height)
            let landscapeEdgeInset = landscape
                ? max(proxy.safeAreaInsets.leading,
                      max(proxy.safeAreaInsets.trailing,
                          max(0, (displayWidth - proxy.size.width) / 2)))
                : 0
            let eyeCanvasWidth = paneWidth + landscapeEdgeInset * 2
            // In landscape, place each tip halfway through the available gap
            // between the display edge and the circle. This shortens the eye
            // and makes its diagonals visibly steeper while preserving the
            // physical-pixel inset on devices without a horizontal safe area.
            let eyeTipInset = landscape
                ? max(10 / UIScreen.main.scale, (eyeCanvasWidth - signSize) / 4)
                : controlDiameter / 2
            let eyeLeft = landscape
                ? (paneWidth - eyeCanvasWidth) / 2 + eyeTipInset
                : eyeTipInset
            let signTop = landscape ? (signPaneHeight - signSize) / 2 : contentTopInset
            let workspaceBudget = max(0, workspacePaneHeight - contentBottomInset - workspaceTopInset)
            let primaryMetricFontSize = min(signSize * speedLimitNumberScale,
                max(0, (workspaceBudget - locationReserve - sectionGap - advisoryReserve) / (1.05 + secondaryTextRatio * 1.2)))
            let baseSecondaryFont = primaryMetricFontSize * secondaryTextRatio
            let secondaryFont = baseSecondaryFont * sharedSecondaryScale(
                baseSecondaryFont: baseSecondaryFont, availableWidth: paneWidth - horizontalPadding * 2)
            let debugFont = secondaryFont * 0.6
            let debugSpacing = max(2, minDimension * 0.004)
            let layout = landscape
                ? AnyLayout(HStackLayout(alignment: .center, spacing: sectionGap))
                : AnyLayout(VStackLayout(spacing: sectionGap))
            ZStack {
                Color.clear
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("dashboard.safeAreaGeometry")
                screenBackgroundView.ignoresSafeArea()
                layout {
                    ZStack(alignment: .top) {
                        ZStack {
                            if viewModel.trafficSignEndOverlayVisible, !viewModel.isInSpeedCaptureMode,
                               viewModel.trafficSignPendingSpeedKmh == nil {
                                Group {
                                    if let sign = viewModel.trafficSignEndPictogram {
                                        TrafficSignPictogramView(sign: sign)
                                    } else {
                                        supplementaryRestrictionText(NSLocalizedString("limit.accessibility.end", comment: ""),
                                            fontSize: min(24, signSize * 0.13))
                                    }
                                }
                                .frame(width: signSize, height: signSize)
                                .accessibilityIdentifier("dashboard.speedLimitEndSign")
                            } else {
                              SpeedLimitSignView(
                                limitText: limitText,
                                numberFontSize: signSize * speedLimitNumberScale,
                                showsTunnelIcon: shouldShowTunnelSignIcon,
                                showsUnlimitedIcon: !showsPedestrianZoneSign && showsUnlimitedAutobahnSign,
                                showsPedestrianZoneIcon: showsPedestrianZoneSign,
                                showsActiveCameraLimitIndicator: showsActiveCameraLimitIndicator,
                                showsStaleBundleLimitIndicator: viewModel.effectiveSpeedLimitState.source.isStale,
                                showsMobiDataContour: showsMobiDataLimitContour,
                                accessibilityDescription: speedLimitAccessibilityDescription
                            )
                            .frame(width: signSize, height: signSize)
                            .overlay {
                                if showsMobiDataLimitContour {
                                    MobiDataSourceContour(rectangular: showsPedestrianZoneSign)
                                }
                            }
                            }
                            Color.clear
                                .frame(width: signSize, height: signSize)
                                .allowsHitTesting(false)
                                .accessibilityIdentifier("dashboard.speedSignGeometry")

                        }
                        .background {
                            if showsActiveCameraLimitIndicator {
                                ActiveCameraSpeedLimitEye(
                                    signDiameter: signSize,
                                    tipInset: eyeTipInset
                                )
                                .stroke(
                                    .white,
                                    style: StrokeStyle(
                                        lineWidth: max(4, signSize * 0.016),
                                        lineCap: .round,
                                        lineJoin: .miter,
                                        miterLimit: 3
                                    )
                                )
                                .frame(width: eyeCanvasWidth, height: signSize)
                                .accessibilityHidden(true)
                            }
                        }
                        // The sign stays square, but the eye needs the full pane
                        // width so its two tips can sit symmetrically outside
                        // the circle with a small inset from the display edge.
                        .frame(height: signSize)
                        .overlay(alignment: .bottom) {
                            if let text = viewModel.trafficSignNumericSupplementaryText {
                                supplementaryRestrictionText(text, fontSize: min(20, max(16, signSize * 0.09)))
                                    .frame(maxWidth: signSize, minHeight: 28, maxHeight: 48)
                                    .offset(y: 48)
                                    .accessibilityIdentifier("dashboard.speedSignSupplementaryText")
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, landscape ? 0 : contentTopInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .padding(.horizontal, landscape ? 0 : screenInset)
                        .contentShape(Rectangle())
                        .highPriorityGesture(
                            TapGesture(count: 2).onEnded {
                                guard UserCorrectionAvailability.enabled, viewModel.drivingControlsAllowed else { return }
                                viewModel.performDriveInteraction { viewModel.beginSpeedLimitCapture() }
                            }, including: UserCorrectionAvailability.enabled ? .all : .none
                        )
                        if viewModel.trafficSignPictogramEnabled,
                           let sign = viewModel.trafficSignPictogramForDisplay {
                            ZStack(alignment: .topLeading) {
                                TrafficSignPictogramView(sign: sign, showsMobiDataContour:
                                    MobiDataSignSourcePresentation.isMobiData(sourceID: viewModel.inventorySecondarySign?.sourceID))
                                    .frame(width: 76, height: 76)
                                    .padding(5)
                                Color.clear
                                    .frame(width: 86, height: 86)
                                    .allowsHitTesting(false)
                                    .accessibilityLabel(Text(sign.localizedLabel()))
                                    .accessibilityValue(MobiDataSignSourcePresentation.isMobiData(
                                        sourceID: viewModel.inventorySecondarySign?.sourceID) ? "MobiData" : "")
                                    .accessibilityIdentifier("dashboard.trafficSignPictogram")
                            }
                            .frame(width: 86, height: 86)
                            .overlay(alignment: .bottom) {
                                if let text = viewModel.trafficSignPictogramSupplementaryText {
                                    supplementaryRestrictionText(text, fontSize: 14)
                                        .frame(minWidth: 86, maxWidth: 130)
                                        .offset(y: 28)
                                        .accessibilityIdentifier("dashboard.pictogramSupplementaryText")
                                }
                            }
                                .position(x: eyeLeft + 43, y: signTop + 43)
                        } else if viewModel.trafficSignPictogramEnabled,
                                  let sign=viewModel.inventorySecondarySign {
                            VStack(spacing:4) {
                                Text(sign.code).font(.caption.monospaced())
                                if let text=viewModel.inventorySecondaryValueText {
                                    Text(text).font(.caption).multilineTextAlignment(.center)
                                }
                            }
                            .frame(width:110,height:86)
                            .overlay {
                                if MobiDataSignSourcePresentation.isMobiData(sourceID: sign.sourceID) {
                                    MobiDataSourceContour(rectangular: true)
                                }
                            }
                            .accessibilityIdentifier("dashboard.inventorySignText")
                            .position(x:eyeLeft+43,y:signTop+43)
                        }
                    }
                    .frame(width: paneWidth, height: signPaneHeight)
                    .environment(\.layoutDirection, textLayoutDirection)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("dashboard.limitPane")

                    ZStack(alignment: .top) {
                        driveStatusWorkspace(
                            primaryFont: primaryMetricFontSize,
                            secondaryFont: secondaryFont,
                            badgeWidth: bottomButtonGapWidth,
                            debugFont: debugFont,
                            debugSpacing: debugSpacing,
                            reservedHeight: locationReserve,
                            sectionGap: sectionGap,
                            landscape: landscape,
                            availableHeight: workspaceBudget
                        )
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, workspaceTopInset)

                        if showsDriveRecorderStatusStrip {
                            driveRecorderStatusStrip
                                .accessibilityIdentifier("dashboard.recorderStatus")
                                .padding(.horizontal, max(8, horizontalPadding * 0.72))
                                .padding(.top, landscape ? screenInset : 0)
                                .padding(.bottom, landscape ? 0 : bottomPadding + controlDiameter + 8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: landscape ? .top : .bottom)
                        }

                    }
                    .frame(width: paneWidth, height: workspacePaneHeight, alignment: .top)
                    .environment(\.layoutDirection, textLayoutDirection)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("dashboard.workspacePane")
                }
                .environment(\.layoutDirection, .leftToRight)
                .allowsHitTesting(viewModel.drivingControlsAllowed)
                Group {
                    if let inactive = viewModel.inactiveSpeedLimitPreview {
                        UpcomingSpeedLimitPreview(speedKmh: inactive.speedKmh, restrictionText: inactive.localizedRestrictionText)
                            .overlay(alignment: .top) {
                                supplementaryRestrictionText(inactive.localizedRestrictionText, fontSize: 12)
                                    .frame(width: 116)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .offset(x: 20, y: 61)
                                    .accessibilityHidden(true)
                            }
                    } else if let upcoming = viewModel.upcomingSpeedLimitForDisplay, upcoming.previewOpacity > 0 {
                        UpcomingSpeedLimitPreview(speedKmh: upcoming.speedKmh, opacity: upcoming.previewOpacity)
                    }
                }
                .position(x: screenInset + 29,
                    y: landscape ? proxy.size.height - bottomPadding - 58 : signTop + signSize - 44)
                .allowsHitTesting(false)
                if showsGravityAlignment {
                    GravityAlignmentOverlay(orientation: viewModel.screenOrientation, foregroundColor: primaryForegroundColor)
                        .frame(width: proxy.size.width * 0.1, height: proxy.size.height * 0.1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                }
                if viewModel.isVisionDismissalListening {
                    Label(NSLocalizedString("tsr.voice_dismissal.listening", comment: ""), systemImage: "mic.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.75), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("dashboard.visionDismissalListening")
                }
            }
            if viewModel.drivingControlsAllowed || viewModel.showsDrivingPhotoButton {
                bottomCornerButtons(horizontalPadding: screenInset,
                                    buttonDiameter: controlDiameter)
                    .frame(width: landscape ? paneWidth : proxy.size.width)
                    .padding(.bottom, bottomPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: landscape ? .bottomTrailing : .bottom)
                    .environment(\.layoutDirection, .leftToRight)
            }

        }
        .onPreferenceChange(RoadworksAdvisoryHeightPreference.self) { height in
            let measured = max(0, height)
            if abs(roadworksAdvisoryHeight - measured) > 0.25 { roadworksAdvisoryHeight = measured }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { tripStopCandidate = nil; return }
            while !Task.isCancelled {
                tripStopCandidate = await Task.detached { tripJournal.stoppedTripSnapshot() }.value
                try? await Task.sleep(for:.milliseconds(500))
            }
        }
        .sheet(item: $stoppedTrip) { snapshot in
            VStack(spacing:12) {
                TripStoppedOdometerView(snapshot:snapshot,foreground:.black,save:{ reading in
                    Task { @MainActor in
                        do {
                            try await Task.detached { try tripJournal.saveEndedTripOdometer(snapshot.tripID,odometer:reading) }.value
                            stoppedTrip=nil; stoppedTripError=nil
                        } catch { stoppedTripError=error.localizedDescription }
                    }
                },continueTrip:{ stoppedTrip=nil; stoppedTripError=nil })
                if let stoppedTripError { Text(stoppedTripError).font(.caption).foregroundStyle(.red) }
            }
            .padding(20).preferredColorScheme(.light)
            .presentationDetents([.height(280)])
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            viewModel.signCollection.visualTSRChanged(enabled: viewModel.trafficSignRecognitionEnabled)
            var safeSince: Date?
            let prompt = AppReviewPrompt.shared
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            while !Task.isCancelled && !prompt.attemptedThisLaunch {
                let now = Date()
                if prompt.isEligible(version: version, now: now) && reviewRequestIsSafe(at: now) {
                    if safeSince == nil { safeSince = now }
                    if let safeSince, now.timeIntervalSince(safeSince) >= 5,
                       prompt.recordRequest(version: version, now: now) {
                        requestReview()
                        return
                    }
                } else { safeSince = nil }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onChange(of: viewModel.drivingControlsAllowed) { _, allowed in
            guard !allowed else { return }
            settingsPresentation.wrappedValue = false
            showingTripJournal = false
            showingLegalInfo = false
            showingDebug = false
            showingPanoramaxGallery = false
            showingTrafficSignDetails = false
            showingVisualCalibration = false
            viewModel.endVisualRoadCalibration()
        }
        .onChange(of: viewModel.stationarySpeedObservedAt) { _, _ in
            viewModel.prepareVisionDismissalVoicePermissionsIfNeeded(isStationary: hasFreshStationarySpeed(at: Date()))
        }
        .onChange(of: viewModel.panoramaxLastCaptureAt) { _, capturedAt in
            // Only a newly saved photo flashes; opening the dashboard or
            // refreshing the gallery must not replay old captures.
            photoCaptureFeedbackToken = capturedAt == nil ? nil : UUID()
        }
        .task(id: photoCaptureFeedbackToken) {
            photoCaptureFeedbackVisible = photoCaptureFeedbackToken != nil
            guard photoCaptureFeedbackToken != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                photoCaptureFeedbackVisible = false
            } catch { } // A newer capture owns the replacement task.
        }
        .modifier(SignCollectionConsentModifier(collection: viewModel.signCollection))
        .sheet(isPresented: settingsPresentation) {
            DismissibleNavigationSheet {
                SettingsView(viewModel: viewModel, account: viewModel.panoramaxAccount)
            }
        }
        .sheet(isPresented: $showingTripJournal,onDismiss:{
            if journalSettingsAfterDismiss { journalSettingsAfterDismiss = false; settingsPresentation.wrappedValue = true }
        }) {
            DismissibleNavigationSheet {
                TripJournalView(viewModel: viewModel, gallery: { photoIDs, videoIDs in
                    AnyView(PanoramaxGalleryView(viewModel: viewModel, tripPhotoIDs: photoIDs, tripVideoIDs: videoIDs))
                }, deleteMedia: { photoIDs, videoIDs in
                    await viewModel.deleteTripJournalMedia(photoIDs: photoIDs, videoIDs: videoIDs)
                },openSettings:{journalSettingsAfterDismiss = true; showingTripJournal = false})
            }
            .preferredColorScheme(.light)
            .presentationBackground(.white)
        }
        .sheet(isPresented: $showingLegalInfo) {
            DismissibleNavigationSheet {
                LegalInformationView(activePenaltyRules: viewModel.activePenaltyRules)
            }
        }
        .sheet(isPresented: $showingDebug) {
            DismissibleNavigationSheet {
                DebugInformationView(viewModel: viewModel)
            }
        }
        .sheet(isPresented: $showingPanoramaxGallery) {
            DismissibleNavigationSheet {
                PanoramaxGalleryView(viewModel: viewModel)
            }
        }
        .sheet(isPresented: $showingVisualCalibration) {
            NavigationStack { VisualRoadCalibrationView(viewModel: viewModel) }
        }
        .sheet(isPresented: $showingTrafficSignDetails) {
            DismissibleNavigationSheet {
                TrafficSignRecognitionDetailsView(viewModel: viewModel)
            }
        }
        .onAppear {
            dashboardMounted=true
            recordDashboardPresentation(reason:"screen_appeared")
            viewModel.setSettingsPresented(showingSettings)
            if openSettingsOnAppear && !showingSettings && viewModel.drivingControlsAllowed {
                settingsPresentation.wrappedValue = true
                onOpenSettingsConsumed?()
            }
            guard shouldAutoTapSyncForTests, !hasAutoTriggeredSyncForTests else {
                return
            }
            hasAutoTriggeredSyncForTests = true
            print("SPEEDCONSUMER_TEST_AUTOTAP_SYNC triggered")
            viewModel.bootstrapAndSync()
        }
        .onDisappear {
            dashboardMounted=false
            recordDashboardPresentation(reason:"screen_disappeared")
        }
        .onChange(of:viewModel.secondaryUIPresentationDescriptor) { _,_ in
            recordDashboardPresentation(reason:viewModel.secondaryDisplayChangeReason)
        }
        .onChange(of:viewModel.primarySpeedUIPresentationDescriptor) { _,_ in
            recordDashboardPresentation(reason:"effective_limit_changed")
        }
        .onChange(of:dashboardPresentationVisible) { _, visible in
            recordDashboardPresentation(reason:visible ? "screen_visible" : scenePhase == .active ? "screen_obscured" : "background")
        }
        .onReceive(viewModel.signCollection.$consentPresented) { presented in
            consentObscuresDashboard=presented
            recordDashboardPresentation(reason:presented ? "consent_sheet" : "consent_dismissed")
        }
        .onChange(of: viewModel.canStartDrivingFromDashboard && scenePhase == .active, initial: true) { _, ready in
            if ready { viewModel.startDriving() }
        }
        .onChange(of: viewModel.driveRecorderDashcamActive) { previousValue, active in
            if active != previousValue {
                // Each new Dashcam selection defaults to the confidence view.
                // When Dashcam stops, keep the same default ready for the next
                // segment without forcing a visible transition now.
                setDriveRecorderPreviewVisible(true)
            }
        }
        .onChange(of: viewModel.driveRecorderState) { previousState, state in
            if state == .recording, previousState != .recording {
                setDriveRecorderPreviewVisible(true)
            }
        }
    }

    private var dashboardPresentationVisible: Bool {
        dashboardMounted && scenePhase == .active && !consentObscuresDashboard
            && !showingTripJournal && !showingSettings && !showingLegalInfo && !showingDebug && !showingPanoramaxGallery
            && !showingTrafficSignDetails && !showingVisualCalibration
    }
    private func recordDashboardPresentation(reason: String) {
        viewModel.recordDashboardUIPresentation(visible:dashboardPresentationVisible,
            screenMounted:dashboardMounted,applicationActive:scenePhase == .active,reason:reason)
    }

    private var settingsPresentation: Binding<Bool> {
        Binding(
            get: { showingSettings },
            set: {
                let allowed = $0 && viewModel.drivingControlsAllowed
                viewModel.setSettingsPresented(allowed)
                showingSettings = allowed
            }
        )
    }

    private func reviewRequestIsSafe(at now: Date) -> Bool {
        AppReviewPrompt.isSafeToRequest(speedKmh: viewModel.currentSpeedKmh,
            stationaryObservedAt: viewModel.stationarySpeedObservedAt, now: now,
            inTunnel: viewModel.isTunnelModeActive, buttonsVisible: viewModel.drivingControlsAllowed,
            dashboardReady: !viewModel.isScreenshotMode && viewModel.startupLogReviewState == .complete &&
                viewModel.startupDataState == .ready && viewModel.onboardingStateLoaded &&
                !viewModel.shouldPresentOnboarding && viewModel.gpsSignalBars > 0,
            active: scenePhase == .active,
            interrupted: showingTripJournal || showingSettings || showingLegalInfo || showingDebug ||
                showingPanoramaxGallery || showingTrafficSignDetails || showingVisualCalibration ||
                viewModel.isInSpeedCaptureMode || viewModel.driveInteractionPending || viewModel.driveInteractionError != nil)
    }

    private func hasFreshStationarySpeed(at now: Date) -> Bool {
        viewModel.drivingControlsAllowed && GravityAlignmentVisibility.isFreshStationary(
            speedKmh: viewModel.currentSpeedKmh, stationaryObservedAt: viewModel.stationarySpeedObservedAt,
            now: now, inTunnel: viewModel.isTunnelModeActive)
    }

    private var showsGravityAlignment: Bool {
        GravityAlignmentVisibility.isVisible(landscape: viewModel.screenOrientation.isLandscape,
            speedKmh: viewModel.currentSpeedKmh, inTunnel: viewModel.isTunnelModeActive,
            searchingForSignal: isSearchingSignal)
    }

    private var showsPedestrianZoneSign: Bool {
        !viewModel.isInSpeedCaptureMode && viewModel.trafficSignPendingSpeedKmh == nil
            && viewModel.speedLimitDisplayText == "Schritt"
    }

    private var showsActiveCameraLimitIndicator: Bool {
        viewModel.trafficSignPendingSpeedKmh == nil && CameraSpeedLimitUsePresentation.isVisible(
            isInSpeedCaptureMode: viewModel.isInSpeedCaptureMode,
            effectiveState: viewModel.effectiveSpeedLimitState
        )
    }

    private var showsMobiDataLimitContour: Bool {
        MobiDataSignSourcePresentation.showsLimitContour(
            state: viewModel.effectiveSpeedLimitState, provenance: viewModel.currentBundleSpeedProvenance,
            isInSpeedCaptureMode: viewModel.isInSpeedCaptureMode,
            hasPendingCameraLimit: viewModel.trafficSignPendingSpeedKmh != nil,
            showsCameraEndSign: viewModel.trafficSignEndOverlayVisible)
    }

    private func supplementaryRestrictionText(_ text: String, fontSize: CGFloat) -> some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold).monospacedDigit())
            .foregroundStyle(.black)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.white, in: RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.black, lineWidth: 1) }
            .accessibilityLabel(Text(text))
    }

    struct TrafficSignPictogramView: View {
        let sign: TrafficSignPresentationCatalog.Sign
        var showsMobiDataContour = false

        var body: some View {
            GeometryReader { proxy in
                if let url = sign.imageURL(), let image = SignPresentationImageCache.image(at: url) {
                    ZStack {
                        if showsMobiDataContour,
                           sign.imagePath?.hasPrefix("tsr/sign-pictograms/png/") == true,
                           let contourURL = Bundle.main.url(forResource: url.deletingPathExtension().lastPathComponent,
                               withExtension: "png", subdirectory: "sign-pictograms/contours"),
                           let contour = SignPresentationImageCache.image(at: contourURL) {
                            // Shared mask has 16 px padding around a 256 px reference square.
                            Image(uiImage: contour).resizable().interpolation(.high)
                                .frame(width: proxy.size.width * 1.125, height: proxy.size.height * 1.125)
                                .accessibilityHidden(true).allowsHitTesting(false)
                        }
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .accessibilityLabel(Text(sign.localizedLabel()))
        }
    }

    private enum SignPresentationImageCache {
        private static let images: NSCache<NSURL, UIImage> = {
            let cache = NSCache<NSURL, UIImage>()
            cache.countLimit = 48
            return cache
        }()
        static func image(at url: URL) -> UIImage? {
            if let image = images.object(forKey: url as NSURL) { return image }
            guard let image = UIImage(contentsOfFile: url.path) else { return nil }
            images.setObject(image, forKey: url as NSURL)
            return image
        }
    }

    /// A constant-cost source cue, outside the existing sign's measured bounds.
    private struct MobiDataSourceContour: View {
        var rectangular = false
        var body: some View {
            GeometryReader { proxy in
                let radius = max(3, min(proxy.size.width, proxy.size.height) * 0.025) + 4
                ZStack {
                    if rectangular {
                        RoundedRectangle(cornerRadius: radius).stroke(.black, lineWidth: 4)
                        RoundedRectangle(cornerRadius: radius).stroke(.white, lineWidth: 2)
                    } else {
                        Circle().stroke(.black, lineWidth: 4)
                        Circle().stroke(.white, lineWidth: 2)
                    }
                }
                .padding(-4)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var recordingOffSlash: some View {
        GeometryReader { geometry in
            Path { path in
                let inset: CGFloat = (1 - sqrt(0.5)) / 2
                path.move(to: CGPoint(x: geometry.size.width * inset, y: geometry.size.height * (1 - inset)))
                path.addLine(to: CGPoint(x: geometry.size.width * (1 - inset), y: geometry.size.height * inset))
            }
            .stroke(primaryForegroundColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .clipShape(Circle())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func panoramaxCaptureButton(diameter: CGFloat = 44) -> some View {
        RecordingSafeButton {
            viewModel.panoramaxCaptureEnabled.toggle()
        } label: {
            Image(systemName: "camera.fill")
                .font(.title3.weight(.semibold))
                .frame(width: diameter, height: diameter)
        }
        .buttonStyle(.plain)
        .foregroundStyle(primaryForegroundColor)
        .background(actionButtonBackgroundColor, in: Circle())
        .overlay {
            Circle().strokeBorder(actionButtonBorderColor, lineWidth: 1.5)
        }
        .overlay {
            if !viewModel.panoramaxCaptureEnabled {
                recordingOffSlash
            }
        }
        .contentShape(Circle())
        .accessibilityIdentifier("dashboard.panoramaxCaptureButton")
        .accessibilityLabel(NSLocalizedString(viewModel.panoramaxCaptureEnabled
            ? "panoramax.capture.stop" : "panoramax.capture.start", comment: ""))
        .accessibilityValue(NSLocalizedString(viewModel.panoramaxCaptureEnabled
            ? "drive_recorder.status.on" : "drive_recorder.status.off", comment: ""))
        .accessibilityHint(NSLocalizedString(viewModel.photoCameraActive ? "capture.photo_camera.active" : "capture.photo_camera.off", comment: ""))
    }

    private func drivingPhotoButton(diameter: CGFloat) -> some View {
        // Re-evaluate freshness and the tap cooldown even when GPS stops. The
        // action repeats every gate; an old enabled frame cannot admit a shot.
        TimelineView(.periodic(from: .now, by: 0.25)) { timeline in
            let ready = viewModel.canCaptureDrivingPhoto(at: timeline.date)
            Button {
                _ = viewModel.captureDrivingPhoto()
            } label: {
                Image(systemName: "camera.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(photoCaptureFeedbackVisible ? Color.green : (ready ? primaryForegroundColor : Color.gray))
                    .frame(width: diameter, height: diameter)
            }
            .buttonStyle(.plain)
            .background(ready ? actionButtonBackgroundColor : Color.gray.opacity(0.16), in: Circle())
            .overlay { Circle().strokeBorder(ready ? actionButtonBorderColor : Color.gray.opacity(0.6), lineWidth: 1.5) }
            .contentShape(Circle())
            .disabled(!ready)
            .accessibilityIdentifier("dashboard.photoButton")
            .accessibilityLabel(NSLocalizedString(ready
                ? (viewModel.drivingPhotoCaptureFailed ? "drive_photo.retry" : "drive_photo.capture")
                : "drive_photo.unavailable", comment: ""))
            .accessibilityHint(NSLocalizedString("drive_photo.local_hint", comment: ""))
            .accessibilityValue(String(viewModel.panoramaxCaptureCount))
        }
    }

    private func bottomCornerButtons(
        horizontalPadding: CGFloat,
        buttonDiameter: CGFloat = 44
    ) -> some View {
        let recorderControl = DriveRecorderMainControlPresentation.resolve(
            for: viewModel.driveRecorderState
        )
        let galleryControl = DriveRecorderGalleryControlPresentation.resolve(
            for: viewModel.driveRecorderState
        )

        return HStack(alignment: .bottom, spacing: 0) {
            if viewModel.drivingControlsAllowed {
                RecordingSafeButton {
                    viewModel.toggleDriveRecorder()
                } label: {
                    Image(systemName: recorderControl.systemImageName)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(recorderControl.usesRedIcon ? Color.red : Color.white)
                        .frame(width: buttonDiameter, height: buttonDiameter)
                }
                .buttonStyle(.plain)
                .background(Color.black, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.white, lineWidth: 1.5)
                }
                .contentShape(Circle())
                .accessibilityLabel(NSLocalizedString(recorderControl.accessibilityLocalizationKey, comment: ""))
                .accessibilityIdentifier("dashboard.recorderButton")
                .disabled(!recorderControl.isEnabled || (recorderControl.action == .start
                    && viewModel.panoramaxCaptureEnabled && viewModel.panoramaxQueueMaintenanceInProgress))

                Spacer(minLength: 0)
                panoramaxCaptureButton(diameter: buttonDiameter)

                Spacer(minLength: 0)

                RecordingSafeButton {
                    guard galleryControl.isEnabled else { return }
                    showingPanoramaxGallery = true
                } label: {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(photoCaptureFeedbackVisible ? Color.green : (galleryControl.isEnabled ? primaryForegroundColor : Color.gray))
                        .frame(width: buttonDiameter, height: buttonDiameter)
                }
                .buttonStyle(.plain)
                .background(
                    galleryControl.isEnabled ? actionButtonBackgroundColor : Color.gray.opacity(0.16),
                    in: Circle()
                )
                .overlay {
                    Circle().strokeBorder(
                        galleryControl.isEnabled ? actionButtonBorderColor : Color.gray.opacity(0.6),
                        lineWidth: 1.5
                    )
                }
                .contentShape(Circle())
                .opacity(galleryControl.opacity)
                .accessibilityLabel(NSLocalizedString("panoramax.gallery.open", comment: ""))
                .accessibilityIdentifier("dashboard.galleryButton")
                .disabled(!galleryControl.isEnabled)

                Spacer(minLength: 0)

                RecordingSafeButton {
                    guard viewModel.drivingControlsAllowed else { return }
                    showingVisualCalibration = true
                } label: {
                    Image(systemName: "viewfinder").font(.title3.weight(.semibold))
                        .frame(width: buttonDiameter, height: buttonDiameter)
                }
                .accessibilityLabel(Text("calibration.title"))
                .accessibilityIdentifier("dashboard.calibrationButton")
                .buttonStyle(.plain)
                .background(actionButtonBackgroundColor, in: Circle())
                .overlay { Circle().strokeBorder(actionButtonBorderColor, lineWidth: 1.5) }

                Spacer(minLength: 0)

                RecordingSafeButton { showingLegalInfo = true } label: {
                    Image(systemName: "info.circle.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: buttonDiameter, height: buttonDiameter)
                }
                .accessibilityLabel(Text("legal.title"))
                .accessibilityIdentifier("dashboard.infoButton")
                .buttonStyle(.plain)
                .background(actionButtonBackgroundColor, in: Circle())
                .overlay { Circle().strokeBorder(actionButtonBorderColor, lineWidth: 1.5) }

                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }

            if viewModel.drivingControlsAllowed {
                RecordingSafeButton {
                    guard viewModel.drivingControlsAllowed else { return }
                    showingTripJournal = true
                } label: {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.title3.weight(.semibold))
                        .frame(width: buttonDiameter, height: buttonDiameter)
                }
                .accessibilityLabel(journalText("navigation"))
                .accessibilityIdentifier("dashboard.tripsButton")
                .accessibilityValue(NSLocalizedString(journalRecordingEnabled
                    ? "drive_recorder.status.on" : "drive_recorder.status.off", comment: ""))
                .buttonStyle(.plain)
                .background(actionButtonBackgroundColor, in: Circle())
                .overlay { Circle().strokeBorder(actionButtonBorderColor, lineWidth: 1.5) }
                .overlay { if !journalRecordingEnabled { recordingOffSlash } }
                .contentShape(Circle())
                Spacer(minLength: 0)
            }

            if viewModel.replacesSettingsWithDrivingPhotoButton {
                drivingPhotoButton(diameter: max(44, buttonDiameter))
                    .frame(width: max(44, buttonDiameter), height: max(44, buttonDiameter))
            } else {
                RecordingSafeButton { settingsPresentation.wrappedValue = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: buttonDiameter, height: buttonDiameter)
                }
                .accessibilityLabel(NSLocalizedString("settings.title", comment: ""))
                .accessibilityIdentifier("dashboard.settingsButton")
                .buttonStyle(.plain)
                .background(actionButtonBackgroundColor, in: Circle())
                .overlay { Circle().strokeBorder(actionButtonBorderColor, lineWidth: 1.5) }
            }
        }
        .frame(height: max(44, buttonDiameter), alignment: .bottom)
        .environment(\.layoutDirection, .leftToRight)
        .padding(.horizontal, horizontalPadding)
        .foregroundStyle(primaryForegroundColor)
    }

    private var trafficSignRecognitionBadge: some View {
        RecordingSafeButton {
            showingTrafficSignDetails = true
        } label: {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "camera.viewfinder")
                        .font(.caption2.weight(.bold))
                    Text(NSLocalizedString("tsr.badge.title", comment: ""))
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                }

                Text(trafficSignRecognitionValueText)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)

                Text(trafficSignRecognitionStatusText)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(primaryForegroundColor)
            .frame(width: 96, height: 58)
            .background(actionButtonBackgroundColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(trafficSignRecognitionAccentColor, lineWidth: 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(trafficSignRecognitionAccessibilityLabel)
        .accessibilityHint(NSLocalizedString("tsr.details.open", comment: ""))
    }

    private var driveRecorderStatusStrip: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.driveRecorderState == .recording ? Color.red : Color.orange)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(driveRecorderStateText.uppercased())
                            .font(.caption2.weight(.bold))
                        Text(driveRecorderElapsedText(at: context.date))
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                }
                .accessibilityElement(children: .combine)

                Spacer(minLength: 0)

                driveRecorderModuleButton(
                    symbol: "video.fill",
                    label: NSLocalizedString("drive_recorder.status.dashcam", comment: ""),
                    selected: viewModel.driveRecorderDashcamActive || viewModel.driveRecorderDashcamTransitioning,
                    active: viewModel.driveRecorderDashcamActive,
                    available: viewModel.driveRecorderDashcamAvailable,
                    transitioning: viewModel.driveRecorderDashcamTransitioning
                ) {
                    _ = viewModel.toggleDriveRecorderDashcam()
                }

                driveRecorderModuleButton(
                    symbol: trafficSignRecognitionModuleSymbol,
                    label: NSLocalizedString("drive_recorder.status.tsr", comment: ""),
                    selected: viewModel.trafficSignRecognitionEnabled,
                    active: viewModel.driveRecorderTrafficSignRecognitionActive,
                    available: viewModel.driveRecorderTrafficSignRecognitionAvailable,
                    transitioning: false,
                    status: viewModel.trafficSignCaptureActivityText
                ) {
                    if !viewModel.toggleDriveRecorderTrafficSignRecognition() {
                        showingTrafficSignDetails = true
                    }
                }

                driveRecorderModuleIndicator(
                    symbol: "photo.stack.fill",
                    label: NSLocalizedString("drive_recorder.status.panoramax", comment: ""),
                    enabled: viewModel.driveRecorderPanoramaxActive,
                    detail: viewModel.driveRecorderPanoramaxActive ? "\(viewModel.panoramaxCaptureCount)" : nil
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(primaryForegroundColor)
            .background(actionButtonBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(actionButtonBorderColor.opacity(0.85), lineWidth: 1.5)
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var showsDriveRecorderStatusStrip: Bool {
        viewModel.driveRecorderDashcamActive
    }

    private func driveRecorderModuleIndicator(
        symbol: String,
        label: String,
        enabled: Bool,
        detail: String? = nil
    ) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 3) {
                Image(systemName: enabled ? symbol : "circle.slash")
                    .font(.caption.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.caption2.monospacedDigit().weight(.bold))
                }
            }
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(minWidth: 48, minHeight: 44)
        .opacity(enabled ? 1 : 0.55)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(NSLocalizedString(enabled ? "drive_recorder.status.on" : "drive_recorder.status.off", comment: ""))")
    }

    @ViewBuilder
    private func driveRecorderModuleButton(
        symbol: String,
        label: String,
        selected: Bool,
        active: Bool,
        available: Bool,
        transitioning: Bool,
        status: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        if !viewModel.drivingControlsAllowed {
            driveRecorderModuleIndicator(symbol: symbol, label: label, enabled: active)
        } else {
            RecordingSafeButton(action: action) {
                VStack(spacing: 1) {
                    if transitioning {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(primaryForegroundColor)
                    } else {
                        Image(systemName: active ? symbol : (available ? "circle.slash" : "exclamationmark.triangle.fill"))
                            .font(.caption.weight(.semibold))
                    }
                    Text(label)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                .frame(minWidth: 50, minHeight: 44)
                .contentShape(Rectangle())
                .background(
                    active ? Color.red.opacity(0.16) : (selected ? Color.orange.opacity(0.16) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            active ? Color.red.opacity(0.9) : (selected ? Color.orange.opacity(0.9) : Color.clear),
                            lineWidth: 1.5
                        )
                }
                .opacity(active || selected || transitioning ? 1 : 0.62)
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.canToggleDriveRecorderModules || transitioning)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(driveRecorderModuleAccessibilityValue(
                active: active,
                selected: selected,
                available: available,
                transitioning: transitioning
            ))
            .accessibilityHint([status, NSLocalizedString("drive_recorder.status.toggle_hint", comment: "")]
                .compactMap { $0 }.joined(separator: ". "))
        }
    }

    private func driveRecorderModuleAccessibilityValue(
        active: Bool,
        selected: Bool,
        available: Bool,
        transitioning: Bool
    ) -> String {
        if transitioning {
            return NSLocalizedString("drive_recorder.status.changing", comment: "")
        }
        if !available {
            return NSLocalizedString(
                selected ? "drive_recorder.status.selected_unavailable" : "drive_recorder.status.unavailable",
                comment: ""
            )
        }
        return NSLocalizedString(active ? "drive_recorder.status.on" : "drive_recorder.status.off", comment: "")
    }

    private var driveRecorderStateText: String {
        switch viewModel.driveRecorderState {
        case .disabled:
            return NSLocalizedString("drive_recorder.state.ready", comment: "")
        case .preparing:
            return NSLocalizedString("drive_recorder.state.preparing", comment: "")
        case .recording:
            return NSLocalizedString("drive_recorder.state.recording", comment: "")
        case .stopping:
            return NSLocalizedString("drive_recorder.state.stopping", comment: "")
        case .denied:
            return NSLocalizedString("drive_recorder.state.denied", comment: "")
        case .unavailable:
            return NSLocalizedString("drive_recorder.state.unavailable", comment: "")
        case .failed:
            return NSLocalizedString("drive_recorder.state.failed", comment: "")
        }
    }

    private func driveRecorderElapsedText(at date: Date) -> String {
        guard let startedAt = viewModel.driveRecorderStartedAt else {
            return "00:00"
        }
        let elapsed = max(0, Int(date.timeIntervalSince(startedAt)))
        let hours = elapsed / 3_600
        let minutes = (elapsed % 3_600) / 60
        let seconds = elapsed % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private var trafficSignRecognitionValueText: String {
        switch trafficSignRecognitionPresentationState {
        case .disabled, .noRecognition:
            return "—"
        case .unavailable:
            return "×"
        case .provisional(let value), .confirmed(let value):
            return "\(value)"
        case .unknown:
            return "?"
        }
    }

    private var trafficSignRecognitionStatusText: String {
        if viewModel.trafficSignCaptureActivity != .running {
            return viewModel.trafficSignCaptureActivityText
        }
        switch trafficSignRecognitionPresentationState {
        case .disabled:
            return NSLocalizedString("tsr.state.disabled", comment: "")
        case .unavailable:
            return NSLocalizedString("tsr.state.unavailable", comment: "")
        case .noRecognition:
            return NSLocalizedString("tsr.state.no_recognition", comment: "")
        case .provisional:
            return NSLocalizedString("tsr.state.provisional", comment: "")
        case .confirmed:
            return NSLocalizedString("tsr.state.confirmed", comment: "")
        case .unknown:
            return NSLocalizedString("tsr.state.unknown", comment: "")
        }
    }

    private var trafficSignRecognitionAccentColor: Color {
        switch trafficSignRecognitionPresentationState {
        case .confirmed:
            return .green
        case .provisional, .unknown:
            return .orange
        case .unavailable:
            return .red
        case .disabled, .noRecognition:
            return actionButtonBorderColor.opacity(0.75)
        }
    }

    private var trafficSignRecognitionAccessibilityLabel: String {
        String(
            format: NSLocalizedString("tsr.badge.accessibility", comment: ""),
            trafficSignRecognitionValueText,
            trafficSignRecognitionStatusText
        )
    }

    private var trafficSignRecognitionModuleSymbol: String {
        switch trafficSignRecognitionPresentationState {
        case .confirmed:
            return "checkmark.circle.fill"
        case .provisional:
            return "ellipsis.circle.fill"
        case .unknown:
            return "questionmark.circle.fill"
        case .unavailable:
            return "exclamationmark.triangle.fill"
        case .disabled, .noRecognition:
            return "camera.viewfinder"
        }
    }

    private var trafficSignRecognitionPresentationState: TrafficSignRecognitionState {
        if viewModel.appScreenshotState == .cameraLimitActive {
            return .noRecognition
        }
        return viewModel.trafficSignRecognitionState
    }

    private var canShowDriveRecorderPreview: Bool {
        DriveRecorderPolicy.canShowDashcamPreview(
            for: viewModel.driveRecorderState,
            dashcamActive: viewModel.driveRecorderDashcamActive,
            speedCaptureActive: viewModel.isInSpeedCaptureMode
        ) && viewModel.driveRecorderPreviewSession != nil
    }

    private func setDriveRecorderPreviewVisible(_ visible: Bool) {
        if visible {
            // The Dashcam chip can overlap the workspace on compact layouts.
            // SwiftUI may finish dispatching that same tap after inserting the
            // preview, causing its tap-to-hide gesture to fire immediately.
            driveRecorderPreviewDismissalAllowedAt = Date().addingTimeInterval(
                DriveRecorderPreviewInteractionPolicy.activationTapGuardInterval
            )
        }
        let selection: DriveRecorderWorkspaceSelection = visible ? .preview : .telemetry
        guard driveRecorderWorkspaceSelection != selection else { return }
        if accessibilityReduceMotion {
            driveRecorderWorkspaceSelection = selection
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                driveRecorderWorkspaceSelection = selection
            }
        }
    }

    @ViewBuilder
    private func driveStatusWorkspace(
        primaryFont: CGFloat,
        secondaryFont: CGFloat,
        badgeWidth: CGFloat,
        debugFont: CGFloat,
        debugSpacing: CGFloat,
        reservedHeight: CGFloat,
        sectionGap: CGFloat,
        landscape: Bool,
        availableHeight: CGFloat
    ) -> some View {
        let metricSlotMinHeight = (primaryFont * 1.05) + (secondaryFont * 1.2)
        let advisoryReserve = roadworksAdvisoryHeight > 0 ? roadworksAdvisoryHeight + sectionGap : 0
        let workspaceHeight = metricSlotMinHeight + reservedHeight + sectionGap + advisoryReserve
        let previewSession = viewModel.driveRecorderPreviewSession
        let previewPresentation = DriveRecorderPreviewPresentation.resolve(
            sessionAvailable: previewSession != nil,
            selection: driveRecorderWorkspaceSelection,
            previewAvailable: canShowDriveRecorderPreview
        )
        let showingPreview = previewPresentation.isVisible

        ZStack {
            VStack(spacing: sectionGap) {
                metricStatusBlock(
                    primaryFont: primaryFont,
                    secondaryFont: secondaryFont
                )
                locationStatusBlock(
                    badgeWidth: badgeWidth,
                    debugFont: debugFont,
                    debugSpacing: debugSpacing,
                    reservedHeight: reservedHeight,
                    compact: landscape
                )
                RoadworksDrivingAdvisoryView(service: roadworksService)
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: RoadworksAdvisoryHeightPreference.self, value: geometry.size.height)
                        }
                    }
                    .foregroundStyle(primaryForegroundColor)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: workspaceHeight, alignment: .center)
            .contentShape(Rectangle())
            .opacity(showingPreview ? 0 : 1)
            .allowsHitTesting(!showingPreview)
            .accessibilityHidden(showingPreview)
            .onTapGesture {
                guard viewModel.drivingControlsAllowed, canShowDriveRecorderPreview else { return }
                viewModel.performDriveInteraction { setDriveRecorderPreviewVisible(true) }
            }

            // Keep this representable mounted even while telemetry is visible.
            // Removing/reinserting it assigns AVCaptureVideoPreviewLayer.session
            // during movie recording, which rebuilds the graph and terminates
            // the Dashcam file on physical devices.
            if previewPresentation.isAttached, let session = previewSession {
                DriveCameraPreview(
                    session: session,
                    orientation: viewModel.screenOrientation,
                    laneRuntime: viewModel.laneDetectionRuntime,
                    roadPathSession: viewModel.lanePreviewSession,
                    calibrationStore: viewModel.visualCalibrationStore,
                    sourceGeometryProvider: { viewModel.lanePreviewSourceGeometry },
                    activityAllowedProvider: { viewModel.lanePreviewActivityAllowed },
                    contextAvailableProvider: { true },
                    onLanePresentation: { viewModel.logLanePreviewPresentation($0) },
                    showDetectedLanes: viewModel.showDetectedLanes,
                    legacyLanesAllowed: false,
                    previewVisible: showingPreview && !showingSettings && !showingLegalInfo
                        && !showingDebug && !showingPanoramaxGallery
                        && !showingTrafficSignDetails && !showingVisualCalibration
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: availableHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.32), lineWidth: 1)
                    }
                    .overlay {
                        VStack {
                            HStack {
                                Label(
                                    "\(NSLocalizedString("drive_recorder.preview.live", comment: "")) · \(NSLocalizedString("drive_recorder.status.dashcam", comment: ""))",
                                    systemImage: "video.fill"
                                )
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.62), in: Capsule())
                                Spacer()
                            }
                            Spacer()
                            if viewModel.drivingControlsAllowed {
                            Text(NSLocalizedString("drive_recorder.preview.hide", comment: ""))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.62), in: Capsule())
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(12)
                    }
                    .contentShape(Rectangle())
                    .opacity(showingPreview ? 1 : 0)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("dashboard.dashcamPreview")
                    .accessibilityLabel(NSLocalizedString("drive_recorder.preview.live", comment: ""))
                    .accessibilityHint(viewModel.drivingControlsAllowed ? NSLocalizedString("drive_recorder.preview.hide", comment: "") : "")
                    .onTapGesture {
                        guard viewModel.drivingControlsAllowed, DriveRecorderPreviewInteractionPolicy.canDismissPreview(
                            at: Date(),
                            notBefore: driveRecorderPreviewDismissalAllowedAt
                        ) else { return }
                        viewModel.performDriveInteraction { setDriveRecorderPreviewVisible(false) }
                    }
                    // Apply visibility outside the gesture's accessibility wrapper so
                    // a retained, transparent preview cannot cover telemetry labels.
                    .allowsHitTesting(showingPreview)
                    .accessibilityHidden(!showingPreview)
                    .accessibilityRepresentation {
                        if showingPreview {
                            Button(NSLocalizedString("drive_recorder.preview.live", comment: "")) {
                                guard viewModel.drivingControlsAllowed, DriveRecorderPreviewInteractionPolicy.canDismissPreview(
                                    at: Date(), notBefore: driveRecorderPreviewDismissalAllowedAt
                                ) else { return }
                                viewModel.performDriveInteraction { setDriveRecorderPreviewVisible(false) }
                            }
                            .accessibilityIdentifier("dashboard.dashcamPreview")
                            .accessibilityHint(viewModel.drivingControlsAllowed ? NSLocalizedString("drive_recorder.preview.hide", comment: "") : "")
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: availableHeight)
        .accessibilityActions {
            if viewModel.drivingControlsAllowed, canShowDriveRecorderPreview, !showingPreview {
                Button(NSLocalizedString("drive_recorder.preview.show", comment: "")) {
                    viewModel.performDriveInteraction { setDriveRecorderPreviewVisible(true) }
                }
            }
        }
    }

    @ViewBuilder
    private func metricStatusBlock(
        primaryFont: CGFloat,
        secondaryFont: CGFloat
    ) -> some View {
        let valueUnitSpacing: CGFloat = 0
        let metricSlotMinHeight = (primaryFont * 1.05) + (secondaryFont * 1.2)

        VStack(spacing: 0) {
            VStack(spacing: valueUnitSpacing) {
                if let candidate = tripStopCandidate, dashboardPresentationVisible, tripJournal.enabled,
                   viewModel.currentSpeedKmh == 0, !viewModel.isInSpeedCaptureMode,
                   let observed = viewModel.stationarySpeedObservedAt, (0...3).contains(Date().timeIntervalSince(observed)) {
                    Button {
                        Task { @MainActor in
                            do {
                                let saved = try await Task.detached { try tripJournal.endStoppedTrip(candidate.tripID) }.value
                                stoppedTripError=nil; stoppedTrip=saved ? candidate : nil; tripStopCandidate=nil
                            } catch { stoppedTripError=error.localizedDescription }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "stop.fill")
                                .resizable()
                                .frame(width: 18, height: 18)
                            Text(tripStopText("Stop trip", "Fahrt beenden", "Terminer le trajet", "Rit stoppen"))
                                .font(.system(size: 17, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                        .background(primaryForegroundColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(primaryForegroundColor.opacity(0.24), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("trip.stop.end")
                    if let stoppedTripError { Text(stoppedTripError).font(.caption).foregroundStyle(.red) }
                } else if shouldShowTunnelCurrentSpeedIcon {
                    Image(systemName: "tunnel.fill")
                        .font(.system(size: primaryFont * 0.72, weight: .bold, design: .rounded))
                    Text("Tunnel")
                        .font(.system(size: secondaryFont, weight: .bold, design: .default))
                } else {
                    Text(primaryMetricText)
                        .accessibilityIdentifier("primary-metric")
                        .font(primaryMetricFont(size: primaryFont))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.45)
                        .lineLimit(viewModel.isInSpeedCaptureMode ? 2 : 1)
                    Text(secondaryMetricText.isEmpty ? " " : secondaryMetricText)
                        .accessibilityIdentifier("secondary-metric")
                        .lineLimit(1)
                        .font(.system(size: secondaryFont, weight: .bold, design: .default))
                        .minimumScaleFactor(0.45)
                        .padding(.top, -primaryFont * 0.06)
                        .opacity(secondaryMetricText.isEmpty ? 0 : 1)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: metricSlotMinHeight, alignment: .center)
        .multilineTextAlignment(.center)
        .foregroundStyle(primaryForegroundColor)
    }

    @ViewBuilder
    private func locationStatusBlock(
        badgeWidth: CGFloat,
        debugFont: CGFloat,
        debugSpacing: CGFloat,
        reservedHeight: CGFloat,
        compact: Bool = false
    ) -> some View {
        Group {
            if viewModel.isInSpeedCaptureMode {
                Color.clear
            } else if let option = viewModel.missingCoverageDownloadOption {
                VStack(spacing: debugSpacing) {
                    if let latitude = viewModel.currentLatitude, let longitude = viewModel.currentLongitude {
                        Text(iso6709Coordinate(latitude: latitude, longitude: longitude, fractionalDigits: 3))
                            .font(.system(size: debugFont, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
                    }
                    let active = viewModel.isActiveBundleDownload(option)
                    let queued = viewModel.queuedBundleDownloadIDs.contains(option.id)
                    if viewModel.drivingControlsAllowed {
                    RecordingSafeButton { viewModel.downloadSelectedBundle(option) } label: {
                        Label(active ? NSLocalizedString("metric.downloading_data", comment: "")
                              : queued ? NSLocalizedString("settings.maps.queued", comment: "")
                              : viewModel.bundleDownloadErrors[option.id] != nil ? NSLocalizedString("onboarding.map.retry", comment: "")
                              : NSLocalizedString("metric.download_data", comment: ""), systemImage: "arrow.down.circle")
                            .font(.title3.weight(.bold))
                            .underline()
                            .frame(minHeight: 44)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .buttonStyle(.plain)
                    .disabled(active || queued)
                    .accessibilityHint(viewModel.bundleDownloadErrors[option.id] ?? option.displayName)
                    .accessibilityIdentifier("dashboard.downloadData")
                    }
                }
                .foregroundStyle(primaryForegroundColor)
            } else if showsLocationBadge {
                CityLimitBadgeView(
                    streetName: cityBadgeStreetText ?? "",
                    placeName: cityBadgePlaceText ?? "",
                    districtName: cityBadgeDistrictText ?? "",
                    highlighted: highlightsCityBadge,
                    foregroundColor: highlightsCityBadge ? .black : primaryForegroundColor,
                    badgeWidth: badgeWidth,
                    compact: compact
                )
                .contentShape(Rectangle())
                .onLongPressGesture {
                    guard viewModel.drivingControlsAllowed else { return }
                    viewModel.performDriveInteraction { showingDebug = true }
                }
            } else {
                VStack(spacing: debugSpacing) {
                    Text(debugCoordinateText)
                        .font(.system(size: debugFont, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .monospacedDigit()
                    Text(debugWayIDText)
                        .font(.system(size: debugFont, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(primaryForegroundColor)
                .multilineTextAlignment(.center)
                .contentShape(Rectangle())
                .onLongPressGesture {
                    guard viewModel.drivingControlsAllowed else { return }
                    viewModel.performDriveInteraction { showingDebug = true }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: reservedHeight, alignment: .center)
    }

    private var primaryMetricText: String {
        if viewModel.isInSpeedCaptureMode {
            return viewModel.speedCapturePrimaryMetricText ?? NSLocalizedString("speed_capture.prompt.primary", comment: "")
        }
        if let drivingBanMonths = finePresentation?.drivingBanMonths, drivingBanMonths > 0 {
            let minimum = finePresentation?.advisoryCaption != nil && finePresentation?.enforcementClass != "raser"
            return "\(minimum ? "≥" : "")\(drivingBanMonths)"
        }
        switch finePresentation?.severity {
        case .moneyOnly:
            guard let fineEUR = finePresentation?.moneyFineEUR else {
                return viewModel.activePenaltyRules.speedingTariffs != nil && finePresentation?.enforcementClass == "criminal" ? "⚖" : "!"
            }
            return "\(fineEUR)"
        case .pointsAndFine:
            guard let points = finePresentation?.penaltyPoints else {
                return "?"
            }
            return "\(points)"
        case .none:
            guard !isSearchingSignal else {
                return " "
            }
            return "\(Int(round(viewModel.currentSpeedKmh)))"
        }
    }

    private var secondaryMetricText: String {
        if viewModel.isInSpeedCaptureMode {
            return viewModel.speedCaptureSecondaryMetricText ?? NSLocalizedString("speed_capture.prompt.secondary", comment: "")
        }
        if let drivingBanMonths = finePresentation?.drivingBanMonths, drivingBanMonths > 0 {
            return NSLocalizedString(drivingBanMonths == 1 ? "penalty.driving_ban.month.one" : "penalty.driving_ban.month.many", comment: "")
        }
        switch finePresentation?.severity {
        case .moneyOnly:
            if finePresentation?.moneyFineEUR == nil {
                return (viewModel.activePenaltyRules.speedingTariffs != nil ? finePresentation?.advisoryCaption : nil) ?? NSLocalizedString("penalty.review", comment: "")
            }
            return viewModel.activePenaltyRules.currencyCode
        case .pointsAndFine:
            if let points = finePresentation?.penaltyPoints {
                return NSLocalizedString(points == 1 ? "penalty.points.one" : "penalty.points.many", comment: "")
            }
            return NSLocalizedString("penalty.points.many", comment: "")
        case .none:
            guard !isSearchingSignal else {
                return NSLocalizedString("metric.searching_signal", comment: "")
            }
            return "km/h"
        }
    }

    private var debugCoordinateText: String {
        if viewModel.isInSpeedCaptureMode {
            return ""
        }
        if let street = normalizedPlaceText(viewModel.limitStreetName), viewModel.limitWayID != nil {
            return street
        }
        guard let latitude = viewModel.currentLatitude, let longitude = viewModel.currentLongitude else {
            return NSLocalizedString("metric.searching", comment: "")
        }
        return "\(iso6709Coordinate(latitude: latitude, longitude: longitude, fractionalDigits: 3))"
    }

    private var debugWayIDText: String {
        if viewModel.isInSpeedCaptureMode {
            return ""
        }
        if let city = normalizedPlaceText(viewModel.limitCityName ?? viewModel.limitCityPlaceName) {
            return city
        }
        return hasUsableGPSFix ? NSLocalizedString("metric.city_unknown", comment: "") : NSLocalizedString("metric.searching", comment: "")
    }

    private var limitText: String {
        if let capture = viewModel.speedCaptureSignText {
            return capture
        }
        if let pending = viewModel.trafficSignPendingSpeedKmh { return String(pending) }
        if let displayText = viewModel.speedLimitDisplayText {
            return displayText
        }
        guard let speedLimit = viewModel.speedLimitKmh else {
            return hasUsableGPSFix ? "–" : "?"
        }
        return "\(speedLimit)"
    }

    private var speedLimitAccessibilityDescription: String {
        if let pending = viewModel.trafficSignPendingSpeedKmh, !viewModel.isInSpeedCaptureMode {
            return String(format: NSLocalizedString("limit.accessibility.value", comment: ""), String(pending))
        }
        if viewModel.isInSpeedCaptureMode {
            return String(format: NSLocalizedString("limit.accessibility.value", comment: ""), limitText)
        }
        let state = viewModel.effectiveSpeedLimitState
        switch state.value {
        case .numeric(let value):
            if state.source.isStale {
                return String(format: NSLocalizedString("limit.accessibility.numeric_stale", comment: ""), value)
            }
            return String(format: NSLocalizedString("limit.accessibility.numeric", comment: ""), value)
        case .walk:
            return NSLocalizedString("limit.accessibility.walk", comment: "")
        case .unlimited:
            return NSLocalizedString("limit.accessibility.unlimited", comment: "")
        case .unknown:
            let reason = state.presentationReason.lowercased()
            if state.hasCameraEvidenceMarker
                && (reason.contains("end") || reason.contains("exit")) {
                return NSLocalizedString("limit.accessibility.end_unknown", comment: "")
            }
            return NSLocalizedString(hasUsableGPSFix ? "limit.accessibility.unknown" : "metric.searching_signal", comment: "")
        }
    }

    private var shouldShowTunnelSignIcon: Bool {
        false
    }

    private var showsUnlimitedAutobahnSign: Bool {
        viewModel.trafficSignPendingSpeedKmh == nil && viewModel.isUnlimitedSpeedLimitActive && !viewModel.isInSpeedCaptureMode
    }

    private var shouldShowTunnelCurrentSpeedIcon: Bool {
        viewModel.isTunnelModeActive && !viewModel.isInSpeedCaptureMode
    }

    private var cityBadgeStreetText: String? {
        normalizedPlaceText(viewModel.limitStreetName)
    }

    private var cityBadgePlaceText: String? {
        normalizedPlaceText(viewModel.limitCityPlaceName)
            ?? normalizedPlaceText(viewModel.limitCityName)
    }

    private var cityBadgeDistrictText: String? {
        normalizedPlaceText(viewModel.limitCityDistrictName)
    }

    private var showsLocationBadge: Bool {
        guard !viewModel.isInSpeedCaptureMode else {
            return false
        }
        return cityBadgeStreetText != nil || cityBadgePlaceText != nil || cityBadgeDistrictText != nil
    }

    private var highlightsCityBadge: Bool {
        viewModel.lastLookupInsideCity == true
    }

    private var finePresentation: SpeedPenaltyNotice? {
        viewModel.currentPenaltyNotice
    }

    private var screenBackgroundColor: Color {
        guard let progress = overspeedBackgroundProgress else {
            return .black
        }
        return backgroundColor(for: progress)
    }

    @ViewBuilder
    private var screenBackgroundView: some View {
        if viewModel.isInSpeedCaptureMode {
            Color.white
        } else if isDrivingBanWarningActive {
            if viewModel.isScreenshotMode {
                drivingBanPulseBackgroundColor(at: Date(timeIntervalSinceReferenceDate: 0))
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                    drivingBanPulseBackgroundColor(at: timeline.date)
                }
            }
        } else {
            screenBackgroundColor
        }
    }

    private var primaryForegroundColor: Color {
        if viewModel.isInSpeedCaptureMode {
            return .black
        }
        if usesDarkForeground {
            return .black
        }
        return .white
    }

    private var actionButtonBackgroundColor: Color {
        if viewModel.isInSpeedCaptureMode {
            return Color.black.opacity(0.08)
        }
        if usesDarkForeground {
            return Color.black.opacity(0.08)
        }
        return Color.white.opacity(0.14)
    }

    private var actionButtonBorderColor: Color {
        primaryForegroundColor.opacity(0.95)
    }

    private var isSearchingSignal: Bool {
        !hasUsableGPSFix
    }

    private var isDrivingBanWarningActive: Bool {
        (finePresentation?.drivingBanMonths ?? 0) > 0
    }

    private var hasUsableGPSFix: Bool {
        viewModel.gpsFixCount > 0 && viewModel.currentLatitude != nil && viewModel.currentLongitude != nil
    }

    private var overspeedBackgroundProgress: Double? {
        guard hasUsableGPSFix, viewModel.penaltyRulesAreApplicable else {
            return nil
        }
        let overspeed = viewModel.currentOverspeedKmh
        guard overspeed > 0 else {
            return nil
        }
        if isDrivingBanWarningActive {
            return 1
        }
        if finePresentation?.enforcementClass == "criminal" { return 0.96 }
        if finePresentation?.enforcementClass == "context_dependent" { return 0.78 }
        let pointsThreshold = Double(max(minOverspeedForPoints, 1))
        let drivingBanThreshold = Double(max(minOverspeedForDrivingBan, minOverspeedForPoints + 1))
        if finePresentation?.severity == .pointsAndFine {
            let normalized = min(
                1,
                max(0, (Double(overspeed) - pointsThreshold) / max(1, drivingBanThreshold - pointsThreshold))
            )
            return 0.68 + (normalized * 0.27)
        }
        let normalized = min(1, max(0, Double(overspeed) / pointsThreshold))
        return normalized * 0.62
    }

    private var minOverspeedForPoints: Int {
        viewModel.activePenaltyRules.bands
            .filter { $0.severity == .pointsAndFine }
            .map(\.minDeltaKmh)
            .min() ?? 21
    }

    private var minOverspeedForDrivingBan: Int {
        let thresholds = viewModel.activePenaltyRules.bands
            .filter { ($0.drivingBanMonths ?? 0) > 0 || ($0.conditionalDrivingBanMonths ?? 0) > 0 }
            .map(\.minDeltaKmh)
        return thresholds.min() ?? (minOverspeedForPoints + 10)
    }

    private var usesDarkForeground: Bool {
        guard let progress = overspeedBackgroundProgress else {
            return false
        }
        let rgb = backgroundComponents(for: progress)
        func linear(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
        return luminance > 0.179
    }

    private func backgroundColor(for progress: Double) -> Color {
        let mixed = backgroundComponents(for: progress)
        return Color(red: mixed.r, green: mixed.g, blue: mixed.b)
    }

    private func backgroundComponents(for progress: Double) -> (r: Double, g: Double, b: Double) {
        let t = min(1, max(0, progress))
        let yellow = (r: 0.98, g: 0.87, b: 0.20)
        let orange = (r: 0.95, g: 0.48, b: 0.12)
        let red = (r: 0.78, g: 0.10, b: 0.13)
        let mixed: (r: Double, g: Double, b: Double)
        if t < 0.6 {
            let a = t / 0.6
            mixed = (
                r: yellow.r + (orange.r - yellow.r) * a,
                g: yellow.g + (orange.g - yellow.g) * a,
                b: yellow.b + (orange.b - yellow.b) * a
            )
        } else {
            let a = (t - 0.6) / 0.4
            mixed = (
                r: orange.r + (red.r - orange.r) * a,
                g: orange.g + (red.g - orange.g) * a,
                b: orange.b + (red.b - orange.b) * a
            )
        }
        return mixed
    }

    private func drivingBanPulseBackgroundColor(at date: Date) -> Color {
        let phase = (date.timeIntervalSinceReferenceDate / drivingBanPulseCycleSeconds) * (2 * Double.pi)
        let wave = (sin(phase) + 1) / 2
        let darkRed = (r: 0.42, g: 0.04, b: 0.06)
        let darkerRed = (r: 0.29, g: 0.01, b: 0.03)
        let blend = 0.25 + (wave * 0.75)
        return Color(
            red: darkRed.r + (darkerRed.r - darkRed.r) * blend,
            green: darkRed.g + (darkerRed.g - darkRed.g) * blend,
            blue: darkRed.b + (darkerRed.b - darkRed.b) * blend
        )
    }

    private func normalizedPlaceText(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func iso6709Coordinate(latitude: Double, longitude: Double, fractionalDigits: Int) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        let latSign = latitude >= 0 ? "N" : "S"
        let lonSign = longitude >= 0 ? "O" : "W"
        let latBody = String(
            format: "%0*.*f",
            locale: posix,
            3 + 1 + fractionalDigits,
            fractionalDigits,
            abs(latitude)
        )
        let lonBody = String(
            format: "%0*.*f",
            locale: posix,
            3 + 1 + fractionalDigits,
            fractionalDigits,
            abs(longitude)
        )
        return "\(latSign)\(latBody) \(lonSign)\(lonBody)"
    }

    private func primaryMetricFont(size: CGFloat) -> Font {
        if viewModel.isInSpeedCaptureMode {
            return .system(size: size * 0.42, weight: .bold, design: .rounded)
        }
        return trafficSignNumberFont(size: size)
    }

    private func sharedSecondaryScale(baseSecondaryFont: CGFloat, availableWidth: CGFloat) -> CGFloat {
        // Keep the status area visually stable between "no fix" and "fix" states.
        let stableReference = "N00.0000 O000.0000"
        let estimatedWidth = estimateTextWidth(stableReference, fontSize: baseSecondaryFont)
        guard estimatedWidth > 0 else {
            return 0.45
        }
        let adaptive = availableWidth / estimatedWidth
        return min(0.5, max(0.35, adaptive))
    }

    private func estimateTextWidth(_ text: String, fontSize: CGFloat) -> CGFloat {
        CGFloat(text.count) * fontSize * 0.58
    }

    private var shouldAutoTapSyncForTests: Bool {
        let env = ProcessInfo.processInfo.environment
        let envEnabled = env["SPEEDCONSUMER_TEST_AUTOTAP_SYNC"] == "1"
        let infoEnabled = (Bundle.main.infoDictionary?["YouSpeedTestAutoTapSync"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
        guard envEnabled || infoEnabled else {
            return false
        }
        return env["XCTestConfigurationFilePath"] != nil
    }
}

private struct TrafficSignRecognitionDetailsView: View {
    @ObservedObject var viewModel: DriveSessionViewModel

    var body: some View {
        List {
            Section {
                LabeledContent(NSLocalizedString("tsr.details.source", comment: "")) {
                    Label(NSLocalizedString("tsr.details.source_camera", comment: ""), systemImage: "camera.viewfinder")
                }

                LabeledContent(NSLocalizedString("tsr.details.result", comment: "")) {
                    HStack(spacing: 8) {
                        Text(valueText)
                            .font(.headline.monospacedDigit())
                        Text(statusText)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(stateDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Label(NSLocalizedString("tsr.details.notice", comment: ""), systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                Text(NSLocalizedString("tsr.details.privacy", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let event = viewModel.trafficSignRecognitionLastEvent,
               let context = event.roadContext {
                Section(NSLocalizedString("tsr.details.context", comment: "")) {
                    LabeledContent(NSLocalizedString("tsr.details.model_pack", comment: ""), value: event.packId)
                    LabeledContent(NSLocalizedString("tsr.details.way_id", comment: ""), value: context.wayId)
                    LabeledContent(
                        NSLocalizedString("tsr.details.coordinate", comment: ""),
                        value: String(format: "%.5f, %.5f", context.latitude, context.longitude)
                    )
                    LabeledContent(
                        NSLocalizedString("tsr.details.direction", comment: ""),
                        value: String(
                            format: "%@ · %.0f°",
                            localizedDirection(context.travelDirection),
                            context.headingDegrees
                        )
                    )
                    if let candidate = event.candidate {
                        LabeledContent(
                            NSLocalizedString("tsr.details.confidence", comment: ""),
                            value: confidenceText(candidate)
                        )
                        if !candidate.restrictions.isEmpty {
                            LabeledContent(
                                NSLocalizedString("tsr.details.restrictions", comment: ""),
                                value: candidate.restrictions
                                    .map { "\($0.kind.rawValue)=\($0.normalizedValue)" }
                                    .joined(separator: ", ")
                            )
                        }
                    }
                    LabeledContent(
                        NSLocalizedString("tsr.details.precedence", comment: ""),
                        value: viewModel.trafficSignRecognitionActiveOverride == nil
                            ? NSLocalizedString("tsr.details.precedence_base", comment: "")
                            : NSLocalizedString("tsr.details.precedence_camera", comment: "")
                    )
                }
            } else if let packID = viewModel.trafficSignRecognitionModelPackID {
                Section(NSLocalizedString("tsr.details.context", comment: "")) {
                    LabeledContent(NSLocalizedString("tsr.details.model_pack", comment: ""), value: packID)
                }
            } else if !viewModel.trafficSignRecognitionUnavailableDetail.isEmpty {
                Section(NSLocalizedString("tsr.details.context", comment: "")) {
                    Text(viewModel.trafficSignRecognitionUnavailableDetail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(NSLocalizedString("tsr.details.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
    }

    private var valueText: String {
        switch viewModel.trafficSignRecognitionState {
        case .disabled, .noRecognition:
            return "—"
        case .unavailable:
            return "×"
        case .provisional(let value), .confirmed(let value):
            return "\(value) km/h"
        case .unknown:
            return "?"
        }
    }

    private var statusText: String {
        if viewModel.trafficSignCaptureActivity != .running {
            return viewModel.trafficSignCaptureActivityText
        }
        switch viewModel.trafficSignRecognitionState {
        case .disabled:
            return NSLocalizedString("tsr.state.disabled", comment: "")
        case .unavailable:
            return NSLocalizedString("tsr.state.unavailable", comment: "")
        case .noRecognition:
            return NSLocalizedString("tsr.state.no_recognition", comment: "")
        case .provisional:
            return NSLocalizedString("tsr.state.provisional", comment: "")
        case .confirmed:
            return NSLocalizedString("tsr.state.confirmed", comment: "")
        case .unknown:
            return NSLocalizedString("tsr.state.unknown", comment: "")
        }
    }

    private var stateDescription: String {
        if viewModel.trafficSignCaptureActivity == .pausedNight {
            return NSLocalizedString("capture.tsr.night_description", comment: "")
        }
        switch viewModel.trafficSignRecognitionState {
        case .disabled:
            return NSLocalizedString("tsr.details.disabled", comment: "")
        case .unavailable:
            return NSLocalizedString("tsr.details.unavailable", comment: "")
        case .noRecognition:
            return NSLocalizedString("tsr.details.no_recognition", comment: "")
        case .provisional:
            return NSLocalizedString("tsr.details.provisional", comment: "")
        case .confirmed:
            return NSLocalizedString("tsr.details.confirmed", comment: "")
        case .unknown:
            return NSLocalizedString("tsr.details.unknown", comment: "")
        }
    }

    private func confidenceText(_ candidate: TrafficSignRecognitionCandidate) -> String {
        if let confidence = candidate.calibratedConfidence {
            return String(format: "%.1f%%", confidence * 100)
        }
        return String(format: "raw %.3f", candidate.rawScore)
    }

    private func localizedDirection(_ direction: TrafficSignTravelDirection) -> String {
        switch direction {
        case .forward:
            return NSLocalizedString("tsr.direction.forward", comment: "")
        case .reverse:
            return NSLocalizedString("tsr.direction.reverse", comment: "")
        case .unknown:
            return NSLocalizedString("tsr.direction.unknown", comment: "")
        }
    }
}

private struct SpeedLimitSignView: View {
    let limitText: String
    let numberFontSize: CGFloat
    let showsTunnelIcon: Bool
    let showsUnlimitedIcon: Bool
    let showsPedestrianZoneIcon: Bool
    let showsActiveCameraLimitIndicator: Bool
    let showsStaleBundleLimitIndicator: Bool
    let showsMobiDataContour: Bool
    let accessibilityDescription: String

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let unlimitedBorderWidth = max(2, size * 0.028)
            let unlimitedFaceDiameter = max(1, size - (2 * unlimitedBorderWidth))
            let standardBlackBorderWidth = max(1, size * 0.0175)
            let standardRedBandWidth = max(2, size * 0.134)
            let standardInnerDiameter = max(1, size - (2 * (standardBlackBorderWidth + standardRedBandWidth)))
            ZStack {
                if showsUnlimitedIcon {
                    Circle()
                        .fill(Color.white)

                    Circle()
                        .strokeBorder(
                            showsActiveCameraLimitIndicator ? Color.white : Color.black.opacity(0.82),
                            lineWidth: unlimitedBorderWidth
                        )

                    ZStack {
                        ForEach(0..<5, id: \.self) { index in
                            Rectangle()
                                .fill(Color.black.opacity(0.34))
                                .frame(width: max(3, size * 0.028), height: unlimitedFaceDiameter * 1.65)
                                .rotationEffect(.degrees(51))
                                .offset(x: (CGFloat(index) - 2) * unlimitedFaceDiameter * 0.07)
                        }
                    }
                    .frame(width: unlimitedFaceDiameter, height: unlimitedFaceDiameter)
                    .clipShape(
                        Circle().inset(by: unlimitedBorderWidth * 0.22)
                    )
                } else if showsPedestrianZoneIcon {
                    Image("PedestrianZoneSign")
                        .resizable()
                        .interpolation(.high)
                        .antialiased(true)
                        .accessibilityLabel(NSLocalizedString("metric.pedestrian_zone", comment: ""))
                } else {
                    // Based on Zeichen 274 geometry: black border 7.875 / 450, red band 60.301 / 450.
                    Circle()
                        .fill(Color.white)

                    Circle()
                        .strokeBorder(
                            showsActiveCameraLimitIndicator ? Color.white : Color.black.opacity(0.75),
                            lineWidth: standardBlackBorderWidth
                        )

                        Circle()
                            .inset(by: standardBlackBorderWidth)
                        .strokeBorder(
                            showsStaleBundleLimitIndicator
                                ? SpeedLimitSignPalette.staleBorderColor
                                : SpeedLimitSignPalette.borderColor,
                            lineWidth: standardRedBandWidth
                        )

                    if showsTunnelIcon {
                        Image(systemName: "tunnel.fill")
                            .font(.system(size: standardInnerDiameter * 0.42, weight: .bold))
                            .foregroundStyle(.black)
                    } else {
                        Text(limitText)
                            .font(trafficSignNumberFont(size: numberFontSize))
                            .frame(width: standardInnerDiameter * 0.86, height: standardInnerDiameter * 0.66, alignment: .center)
                            .minimumScaleFactor(0.28)
                            .allowsTightening(true)
                            .foregroundStyle(.black)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            showsActiveCameraLimitIndicator
                ? "\(accessibilityDescription), von der Kamera übernommen"
                : accessibilityDescription
        )
        .accessibilityValue(showsMobiDataContour ? "MobiData" : "")
        .accessibilityIdentifier("dashboard.speedLimitSign")
    }
}

private struct UpcomingSpeedLimitPreview: View {
    let speedKmh: Int
    var opacity: Double = 1
    var restrictionText: String? = nil

    var body: some View {
        ZStack {
            Circle().fill(.white)
            Circle().stroke(restrictionText == nil ? SpeedLimitSignPalette.borderColor : SpeedLimitSignPalette.staleBorderColor,
                lineWidth: 5)
                .padding(2.5)
            Text(String(speedKmh))
                .font(trafficSignNumberFont(size: 31))
                .foregroundStyle(.black)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(8)
        }
        .frame(width: 58, height: 58)
        .opacity(opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(restrictionText.map { "\(speedKmh) km/h, \($0)" }
            ?? String(format: NSLocalizedString("speed.upcoming.accessibility", comment: ""), speedKmh))
        .accessibilityIdentifier(restrictionText == nil ? "dashboard.upcomingSpeedLimit" : "dashboard.inactiveSpeedLimit")
    }
}

private struct ActiveCameraSpeedLimitEye: Shape {
    let signDiameter: CGFloat
    let tipInset: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = signDiameter / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // Let the eye stroke run underneath the circle by half its width. The
        // sign is painted over the eye, so this removes a one-pixel seam at
        // the antialiased circle edge while preserving the same angle.
        let eyeStrokeWidth = max(4, signDiameter * 0.016)
        let attachmentRadius = max(0, radius - eyeStrokeWidth / 2)
        let attachmentYOffset = attachmentRadius * 0.58
        let attachmentXOffset = max(
            0,
            ((attachmentRadius * attachmentRadius) - (attachmentYOffset * attachmentYOffset)).squareRoot()
        )
        let leftSignX = center.x - attachmentXOffset
        let rightSignX = center.x + attachmentXOffset
        let leftTipX = min(tipInset, center.x - radius)
        let rightTipX = max(rect.width - tipInset, center.x + radius)

        var path = Path()
        path.move(to: CGPoint(x: leftSignX, y: center.y - attachmentYOffset))
        path.addLine(to: CGPoint(x: leftTipX, y: center.y))
        path.addLine(to: CGPoint(x: leftSignX, y: center.y + attachmentYOffset))

        path.move(to: CGPoint(x: rightSignX, y: center.y - attachmentYOffset))
        path.addLine(to: CGPoint(x: rightTipX, y: center.y))
        path.addLine(to: CGPoint(x: rightSignX, y: center.y + attachmentYOffset))
        return path
    }
}

private struct GPSSignalBadge: View {
    let bars: Int
    let accuracyText: String?
    let foregroundColor: Color

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Image(systemName: signalSymbolName)
                .font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
            Text(accuracyText ?? " ")
                .font(.caption2.monospacedDigit())
                .opacity(accuracyText == nil ? 0 : 1)
        }
        .frame(minHeight: gpsBadgeSlotMinHeight, alignment: .topTrailing)
        .foregroundStyle(foregroundColor)
    }

    private var signalSymbolName: String {
        switch bars {
        case 4:
            return "wifi"
        case 3:
            return "wifi"
        case 2:
            return "wifi.exclamationmark"
        case 1:
            return "wifi.slash"
        default:
            return "wifi.slash"
        }
    }
}

private func trafficSignNumberFont(size: CGFloat) -> Font {
    #if canImport(UIKit)
    if UIFont(name: "DINAlternate-Bold", size: size) != nil {
        return .custom("DINAlternate-Bold", size: size)
    }
    if UIFont(name: "DINCondensed-Bold", size: size) != nil {
        return .custom("DINCondensed-Bold", size: size)
    }
    #endif
    return .system(size: size, weight: .black, design: .default)
}

private struct LegalInformationView: View {
    let activePenaltyRules: SpeedPenaltyRuleSet
    @State private var legalText: String = LegalTextLoader.load()
    @State private var trafficSignNoticesText: String = TrafficSignThirdPartyNoticesLoader.load()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("YouSpeed")
                        .font(.title.bold())
                    Text(AppVersionDisplay.text)
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .textSelection(.enabled)
                        .accessibilityIdentifier("info.appVersion")
                }
                .padding(.bottom, 6)

                NavigationLink {
                    PenaltyDocumentationView(activeRules: activePenaltyRules)
                } label: {
                    Label(NSLocalizedString("penalty.documentation.title", comment: ""), systemImage: "tablecells")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityIdentifier("penalty-documentation-button")

                NavigationLink {
                    TrafficSignDocumentationView(activeCountry: activePenaltyRules.countryCode)
                } label: {
                    Label(NSLocalizedString("traffic.sign.documentation.title", comment: ""), systemImage: "signpost.right")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityIdentifier("traffic-sign-documentation-button")


                NavigationLink {
                    SourceAttributionsView()
                } label: {
                    Label(NSLocalizedString("about.sources.title", comment: ""), systemImage: "books.vertical")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }

                MapillaryAttributionLink()

                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString("welcome.legal_heading", comment: ""))
                        .font(.system(size: 16, weight: .bold, design: .default))
                    Text(LegalDisclaimerText.long)
                        .font(.system(size: 14, weight: .regular, design: .default))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString("about.tsr_attribution.title", comment: ""))
                        .font(.system(size: 16, weight: .bold, design: .default))
                    Text(NSLocalizedString("about.tsr_attribution.intro", comment: ""))
                        .font(.system(size: 14, weight: .regular, design: .default))
                    Link(
                        NSLocalizedString("about.tsr_attribution.detector", comment: ""),
                        destination: TrafficSignModelAttributionLinks.detector
                    )
                    Link(
                        NSLocalizedString("about.tsr_attribution.classifier", comment: ""),
                        destination: TrafficSignModelAttributionLinks.classifier
                    )
                    Link(
                        NSLocalizedString("about.tsr_attribution.training_data", comment: ""),
                        destination: TrafficSignModelAttributionLinks.trainingData
                    )
                    Link(
                        NSLocalizedString("about.tsr_attribution.exporter", comment: ""),
                        destination: TrafficSignModelAttributionLinks.exporter
                    )
                    Link(
                        NSLocalizedString("about.tsr_attribution.coremltools", comment: ""),
                        destination: TrafficSignModelAttributionLinks.coreMLTools
                    )
                    Link(
                        NSLocalizedString("about.tsr_attribution.pytorch", comment: ""),
                        destination: TrafficSignModelAttributionLinks.pyTorch
                    )
                    Divider()
                    NavigationLink {
                        TrafficSignThirdPartyNoticesView(text: trafficSignNoticesText)
                    } label: {
                        Label(
                            NSLocalizedString("about.tsr_attribution.licenses", comment: ""),
                            systemImage: "doc.text"
                        )
                    }
                }
                .font(.system(size: 14, weight: .regular, design: .default))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text(legalText)
                    .font(.system(size: 15, weight: .regular, design: .default))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(16)
        }
        .navigationTitle(NSLocalizedString("legal.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
        .background(Color(.systemBackground))
    }
}

struct TrafficSignThirdPartyNoticesView: View {
    let text: String

    var body: some View {
        LicenseNoticesTextView(text: text)
        .navigationTitle(NSLocalizedString("about.tsr_attribution.licenses", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
    }
}

private struct LicenseNoticesTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        // UITextView lays out long license documents while scrolling; one very
        // tall SwiftUI Text can exceed the drawable surface and appear blank.
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.adjustsFontForContentSizeCategory = true
        view.font = UIFontMetrics.default.scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.textColor = .label
        view.backgroundColor = .systemBackground
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        view.dataDetectorTypes = .link
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
    }
}

private enum TrafficSignModelAttributionLinks {
    static let detector = URL(
        string: "https://huggingface.co/loffenauer/streetshots/tree/46738930baa38f0754515758047a09e6e28688ee/detector/d4"
    )!
    static let classifier = URL(
        string: "https://huggingface.co/loffenauer/streetshots/blob/46738930baa38f0754515758047a09e6e28688ee/classificator/s1/DE/README.md"
    )!
    static let trainingData = URL(
        string: "https://huggingface.co/datasets/Panoramax/classified_de_road_signs/tree/b4856947ed7cb6312587258acc90e8cf88a4aa13"
    )!
    static let exporter = URL(
        string: "https://github.com/ultralytics/ultralytics/tree/v8.4.56"
    )!
    static let coreMLTools = URL(
        string: "https://github.com/apple/coremltools/tree/9.0"
    )!
    static let pyTorch = URL(
        string: "https://github.com/pytorch/pytorch/tree/v2.13.0"
    )!
}

private enum LegalTextLoader {
    static func load(bundle: Bundle = .main) -> String {
        let bundles = [bundle, Bundle(for: SpeedConsumerAppDelegate.self)]
        for candidateBundle in bundles {
            guard let url = candidateBundle.url(forResource: "legal", withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else {
                continue
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "Rechtliche Hinweise konnten nicht geladen werden."
    }
}

enum TrafficSignThirdPartyNoticesLoader {
    private static let packSubdirectories = [
        "TSRModelPacks/DE.panoramax-bootstrap.tsrmodelpack",
        "TSRModelPacks/CH.panoramax-bootstrap.tsrmodelpack",
    ]

    static func load(bundle: Bundle = .main) -> String {
        let bundles = [bundle, Bundle(for: SpeedConsumerAppDelegate.self)]
        let notices = (["attributions"] + packSubdirectories).compactMap { subdirectory in
            for candidateBundle in bundles {
                guard let url = candidateBundle.url(
                    forResource: "THIRD_PARTY_NOTICES",
                    withExtension: "txt",
                    subdirectory: subdirectory
                ), let text = try? String(contentsOf: url, encoding: .utf8) else {
                    continue
                }
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return nil as String?
        }
        if !notices.isEmpty {
            return notices.joined(separator: "\n\n────────────────────────\n\n")
        }
        return NSLocalizedString("about.tsr_attribution.licenses_unavailable", comment: "")
    }
}

private struct CityLimitBadgeView: View {
    let streetName: String
    let placeName: String
    let districtName: String
    let highlighted: Bool
    let foregroundColor: Color
    let badgeWidth: CGFloat
    let compact: Bool

    var body: some View {
        VStack(spacing: 2) {
            badgeLine(streetName, size: compact ? 15 : 18, weight: .bold)
            badgeLine(placeName, size: compact ? 14 : 17, weight: .bold)
            badgeLine(districtName, size: compact ? 13 : 16, weight: .semibold)
        }
        .foregroundStyle(foregroundColor)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, compact ? 8 : 12)
        .padding(.vertical, compact ? 5 : 8)
        .frame(width: badgeWidth)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(highlighted ? Color(red: 0.97, green: 0.86, blue: 0.30) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(highlighted ? Color.black.opacity(0.9) : .clear, lineWidth: 2)
        )
    }

    private func badgeLine(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: size, weight: weight, design: .default))
            .lineLimit(1)
            .truncationMode(.tail)
            .opacity(text.isEmpty ? 0 : 1)
    }
}

private struct LocalRecordingsView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    @State private var shareItem: ShareItem?

    private struct ShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(NSLocalizedString("recordings.instructions", comment: ""))
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)

            NavigationLink {
                DashcamRecordingsView(viewModel: viewModel)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "video.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSLocalizedString("drive_recorder.library.title", comment: ""))
                            .font(.subheadline.weight(.semibold))
                        Text(String(
                            format: NSLocalizedString("drive_recorder.library.count", comment: ""),
                            viewModel.dashcamRecordings.count
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.top, 4)

            VStack(alignment: .leading, spacing: 10) {
                Label(NSLocalizedString("panoramax.post_drive.title", comment: ""), systemImage: "clock.arrow.circlepath")
                    .font(.headline)

                Text(NSLocalizedString("panoramax.post_drive.description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Text(String(
                    format: NSLocalizedString("panoramax.review.local_count", comment: ""),
                    viewModel.panoramaxBatches.reduce(0) { $0 + $1.items.count }
                ))
                .font(.caption.weight(.semibold))

                if !viewModel.canProcessPanoramaxUploads {
                    Label(NSLocalizedString("panoramax.post_drive.capture_active", comment: ""), systemImage: "record.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                HStack(spacing: 8) {
                    NavigationLink {
                        PanoramaxReviewView(viewModel: viewModel)
                    } label: {
                        Label(NSLocalizedString("panoramax.review.open", comment: ""), systemImage: "checkmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!viewModel.canProcessPanoramaxUploads)

                    NavigationLink {
                        PanoramaxGalleryView(viewModel: viewModel)
                    } label: {
                        Label(NSLocalizedString("panoramax.gallery.open_post_drive", comment: ""), systemImage: "square.grid.2x2")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!viewModel.canProcessPanoramaxUploads)
                }
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 4)

            List {
                if viewModel.localObservations.isEmpty {
                    Text(NSLocalizedString("recordings.empty", comment: ""))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.localObservations) { observation in
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(formattedTimestamp(observation.capturedAtUTC))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(streetName(for: observation))
                                    .font(.subheadline.weight(.semibold))
                                Text(String(
                                    format: NSLocalizedString("recordings.way_id", comment: ""),
                                    observation.roadCandidateIDs.first ?? "n/a"
                                ))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Text(String(
                                        format: NSLocalizedString("recordings.old_value", comment: ""),
                                        observation.oldSpeedKmh.map(String.init) ?? "n/a"
                                    ))
                                    Text(String(
                                        format: NSLocalizedString("recordings.new_value", comment: ""),
                                        observation.newSpeedKmh.map(String.init) ?? observation.value ?? "n/a"
                                    ))
                                }
                                .font(.subheadline.monospacedDigit())
                            }
                            Spacer(minLength: 0)
                            RecordingSafeButton(role: .destructive) {
                                viewModel.deleteLocalObservation(observation.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.body.weight(.semibold))
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(NSLocalizedString("recordings.delete_entry", comment: ""))
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            VStack(spacing: 8) {
                if !viewModel.localObservationStatus.isEmpty {
                    Text(viewModel.localObservationStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                RecordingSafeButton {
                    viewModel.exportAllLocalObservations()
                } label: {
                    Text(NSLocalizedString("recordings.export_osc", comment: ""))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                RecordingSafeButton(role: .destructive) {
                    viewModel.deleteAllLocalObservations()
                } label: {
                    Label(NSLocalizedString("recordings.delete_all", comment: ""), systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .navigationTitle(NSLocalizedString("recordings.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
        .task {
            await viewModel.refreshLocalObservations()
        }
        .onChange(of: viewModel.localObservationShareURL) { _, newValue in
            guard let newValue else {
                return
            }
            shareItem = ShareItem(url: newValue)
            viewModel.clearLocalObservationShareURL()
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(activityItems: [item.url])
        }
    }

    private func formattedTimestamp(_ value: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackFormatter = ISO8601DateFormatter()
        fallbackFormatter.formatOptions = [.withInternetDateTime]
        let parsed = formatter.date(from: value) ?? fallbackFormatter.date(from: value)
        guard let parsed else {
            return value
        }
        return parsed.formatted(date: .abbreviated, time: .standard)
    }

    private func streetName(for observation: LocalObservation) -> String {
        if let wayID = observation.roadCandidateIDs.first?.trimmingCharacters(in: .whitespacesAndNewlines),
           !wayID.isEmpty,
           let lookedUp = viewModel.localObservationStreetNames[wayID],
           !lookedUp.isEmpty {
            return lookedUp
        }
        if let fallback = observation.streetContext?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallback.isEmpty {
            return fallback
        }
        return "Straßenname n/a"
    }
}

private struct DashcamRecordingsView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    var tripVideoIDs: Set<String>? = nil
    private var recordings: [DashcamRecording] { viewModel.dashcamRecordings.filter { tripVideoIDs == nil || tripVideoIDs!.contains($0.url.lastPathComponent) } }
    @State private var sharedRecording: DashcamRecording?
    @State private var selectedRecordingIDs: Set<String> = []
    @State private var showingDeleteConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if recordings.isEmpty {
                    ContentUnavailableView(
                        NSLocalizedString("drive_recorder.library.empty", comment: ""),
                        systemImage: "video.slash"
                    )
                } else {
                    List {
                        Section {
                            ForEach(recordings) { recording in
                                HStack(spacing: 12) {
                                    RecordingSafeButton {
                                        if selectedRecordingIDs.contains(recording.id) {
                                            selectedRecordingIDs.remove(recording.id)
                                        } else {
                                            selectedRecordingIDs.insert(recording.id)
                                        }
                                    } label: {
                                        Image(systemName: selectedRecordingIDs.contains(recording.id) ? "checkmark.square.fill" : "square")
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(selectedRecordingIDs.contains(recording.id) ? Color.accentColor : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(selectedRecordingIDs.contains(recording.id)
                                        ? NSLocalizedString("drive_recorder.library.deselect", comment: "")
                                        : NSLocalizedString("drive_recorder.library.select", comment: ""))
                            Image(systemName: "video.fill")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(recording.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline.weight(.semibold))
                                Text(ByteCountFormatter.string(fromByteCount: recording.byteSize, countStyle: .file))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            RecordingSafeButton {
                                sharedRecording = recording
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isDriveRecorderActive)
                                }
                            }
                        } footer: {
                            Text(NSLocalizedString("drive_recorder.library.retention", comment: ""))
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if !recordings.isEmpty {
                HStack(spacing: 8) {
                    RecordingSafeButton {
                        selectedRecordingIDs = Set(viewModel.dashcamRecordings.map(\.id))
                    } label: {
                        Image(systemName: "checkmark.square.fill").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(NSLocalizedString("drive_recorder.library.select_all", comment: ""))
                    RecordingSafeButton {
                        selectedRecordingIDs.removeAll()
                    } label: {
                        Image(systemName: "square.dashed").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(NSLocalizedString("drive_recorder.library.select_none", comment: ""))
                    .disabled(selectedRecordingIDs.isEmpty)
                    RecordingSafeButton(role: .destructive) {
                        showingDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(NSLocalizedString("drive_recorder.library.delete_selected", comment: ""))
                    .disabled(selectedRecordingIDs.isEmpty || viewModel.isDriveRecorderActive)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .navigationTitle(NSLocalizedString("drive_recorder.library.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
        .task { viewModel.refreshDashcamRecordings() }
        .onChange(of: Set(viewModel.dashcamRecordings.map(\.id))) { _, availableIDs in
            selectedRecordingIDs.formIntersection(availableIDs)
        }
        .sheet(item: $sharedRecording) { recording in
            ShareSheet(activityItems: [recording.url])
        }
        .alert(NSLocalizedString("drive_recorder.library.delete_title", comment: ""), isPresented: $showingDeleteConfirmation) {
            RecordingSafeButton(NSLocalizedString("common.cancel", comment: ""), role: .cancel) {}
            RecordingSafeButton(NSLocalizedString("panoramax.gallery.delete_confirm", comment: ""), role: .destructive) {
                viewModel.deleteDashcamRecordings(ids: selectedRecordingIDs)
                selectedRecordingIDs.removeAll()
            }
        } message: {
            Text(String(format: NSLocalizedString("drive_recorder.library.delete_message", comment: ""), selectedRecordingIDs.count))
        }
    }
}

private struct PanoramaxReviewView: View {
    @ObservedObject var viewModel: DriveSessionViewModel

    var body: some View {
        List {
            if viewModel.panoramaxBatches.isEmpty {
                ContentUnavailableView(
                    NSLocalizedString("panoramax.review.empty_title", comment: ""),
                    systemImage: "camera.aperture",
                    description: Text(NSLocalizedString("panoramax.review.empty_description", comment: ""))
                )
            } else {
                ForEach(viewModel.panoramaxBatches, id: \.batchID) { batch in
                    Section {
                        ForEach(batch.items, id: \.itemID) { item in
                            PanoramaxReviewItemRow(batch: batch, item: item, viewModel: viewModel)
                        }
                    } header: {
                        HStack {
                            Text(batch.createdAt.formatted(date: .abbreviated, time: .shortened))
                            Spacer()
                            Text(batch.state.rawValue.replacingOccurrences(of: "_", with: " "))
                        }
                    } footer: {
                        let included = batch.items.filter {
                            $0.state == .captured || $0.state == .included || $0.state == .retryableError
                        }.count
                        if batch.state == .awaitingReview, included > 0 {
                            RecordingSafeButton(NSLocalizedString("panoramax.review.approve", comment: "")) {
                                viewModel.approvePanoramaxBatch(batchID: batch.batchID)
                            }
                            .disabled(!viewModel.canProcessPanoramaxUploads)
                        } else if DriveRecorderPolicy.canStartPanoramaxUpload(for: batch.state) {
                            RecordingSafeButton(NSLocalizedString("panoramax.gallery.upload", comment: "")) {
                                Task { @MainActor in
                                    guard await viewModel.validatePanoramaxConnection() else { return }
                                    viewModel.uploadPanoramaxBatch(batchID: batch.batchID)
                                }
                            }
                            .disabled(
                                !viewModel.canProcessPanoramaxUploads
                                || viewModel.isPanoramaxUploadActive(batchID: batch.batchID)
                            )
                            if let status = viewModel.panoramaxUploadStatus(for: batch.batchID) { Text(status) }
                        } else {
                            Text(String(format: NSLocalizedString("panoramax.review.selected_count", comment: ""), included))
                        }
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("panoramax.review.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
        .task { viewModel.refreshPanoramaxBatches() }
    }
}

private struct PanoramaxReviewItemRow: View {
    let batch: PanoramaxBatchRecord
    let item: PanoramaxItemRecord
    @ObservedObject var viewModel: DriveSessionViewModel
    @State private var showingOriginal = false

    private var included: Bool {
        item.state == .captured || item.state == .included || item.state == .retryableError
    }

    private var canEdit: Bool {
        viewModel.canProcessPanoramaxUploads
            && !viewModel.isPanoramaxUploadActive(batchID: batch.batchID)
            && DriveRecorderPolicy.canEditPanoramaxSelection(in: batch.state)
            && DriveRecorderPolicy.canSelectPanoramaxItem(in: item.state)
    }

    private var canDeleteLocally: Bool {
        viewModel.canProcessPanoramaxUploads
            && DriveRecorderPolicy.canDeletePanoramaxItem(
                batchState: batch.state,
                itemState: item.state
            )
    }

    var body: some View {
        HStack(spacing: 12) {
            RecordingSafeButton { showingOriginal = true } label: {
                thumbnail.frame(width: 112, height: 64)
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
                RecordingSafeButton {
                    viewModel.togglePanoramaxFavorite(batchID: batch.batchID, itemID: item.itemID)
                } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(item.isFavorite ? .yellow : .white)
                        .padding(6)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canEdit)
                .accessibilityLabel(item.isFavorite
                    ? NSLocalizedString("panoramax.gallery.favorite_remove", comment: "")
                    : NSLocalizedString("panoramax.gallery.favorite_add", comment: ""))
                .padding(4)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.metadata.capturedAt.formatted(date: .omitted, time: .standard))
                    .font(.caption.weight(.semibold))
                Text(String(format: "%.5f, %.5f", item.metadata.location.latitude, item.metadata.location.longitude))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let heading = item.metadata.location.headingDegrees {
                    Text(String(format: "Blickrichtung %.0f°", heading))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(included ? "Eingeschlossen" : "Ausgeschlossen")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(included ? .green : .secondary)
            }
            Spacer(minLength: 0)
            RecordingSafeButton {
                viewModel.setPanoramaxItemIncluded(batchID: batch.batchID, itemID: item.itemID, included: !included)
            } label: {
                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(included ? .green : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canEdit)
            RecordingSafeButton(role: .destructive) {
                viewModel.deletePanoramaxItem(batchID: batch.batchID, itemID: item.itemID)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .disabled(!canDeleteLocally)
        }
        .sheet(isPresented: $showingOriginal) {
            DismissibleNavigationSheet {
                if let url = viewModel.panoramaxOriginalURL(for: item),
                   let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding()
                        .navigationTitle(NSLocalizedString("panoramax.gallery.image_title", comment: ""))
                        .navigationBarTitleDisplayMode(.inline)
                        .subscreenCloseButton()
                } else {
                    ContentUnavailableView(NSLocalizedString("panoramax.gallery.image_missing", comment: ""), systemImage: "photo")
                        .subscreenCloseButton()
                }
            }
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let url = viewModel.panoramaxThumbnailURL(for: item),
           let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else if let url = viewModel.panoramaxOriginalURL(for: item),
                  let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Color.secondary.opacity(0.2)
                .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
    }
}

private struct PanoramaxGalleryView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    var tripPhotoIDs: Set<String>? = nil
    var tripVideoIDs: Set<String>? = nil

    var body: some View {
        TabView {
            PictureGalleryView(viewModel: viewModel, tripPhotoIDs: tripPhotoIDs)
                .tabItem {
                    Label(NSLocalizedString("gallery.tab.pictures", comment: ""), systemImage: "photo.on.rectangle")
                }
            DashcamRecordingsView(viewModel: viewModel, tripVideoIDs: tripVideoIDs)
                .tabItem {
                    Label(NSLocalizedString("gallery.tab.videos", comment: ""), systemImage: "video.fill")
                }
        }
        .navigationTitle(NSLocalizedString("panoramax.gallery.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
    }
}

private struct PictureGalleryView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    @ObservedObject private var mapillary: MapillaryUploadModel
    var tripPhotoIDs: Set<String>? = nil
    @State private var showingMapillary = false
    @State private var selectedItem: GalleryItem?
    @State private var selectedItemIDs: Set<String> = []
    @State private var showingDeleteConfirmation = false
    @State private var showingAccountRequired = false
    @State private var signsOnly = false

    init(viewModel: DriveSessionViewModel, tripPhotoIDs: Set<String>? = nil) {
        self.viewModel = viewModel
        self.tripPhotoIDs = tripPhotoIDs
        self.mapillary = viewModel.mapillaryUpload
    }

    private var mapillaryPhotos: [MapillaryPhoto] {
        selectedEntries.compactMap { entry in
            viewModel.panoramaxOriginalURL(for: entry.item).map {
                MapillaryPhoto(itemID: entry.item.itemID, url: $0, metadata: entry.item.metadata)
            }
        }
    }

    private struct GalleryItem: Identifiable {
        let id: String
        let batchID: String
        let item: PanoramaxItemRecord
    }

    private var allEntries: [(batch: PanoramaxBatchRecord, item: PanoramaxItemRecord)] {
        viewModel.panoramaxGalleryItems.filter { tripPhotoIDs == nil || tripPhotoIDs!.contains($0.item.metadata.captureID) }
    }
    private var entries: [(batch: PanoramaxBatchRecord, item: PanoramaxItemRecord)] {
        allEntries.filter { !signsOnly || $0.item.metadata.captureReason == "recognized_sign" || !($0.item.metadata.trafficSignAnnotations ?? []).isEmpty }
    }
    private var locallySelectableEntries: [(batch: PanoramaxBatchRecord, item: PanoramaxItemRecord)] {
        entries.filter { canSelectLocally(batch: $0.batch) }
    }
    private var selectedEntries: [(batch: PanoramaxBatchRecord, item: PanoramaxItemRecord)] {
        allEntries.filter { selectedItemIDs.contains($0.item.itemID) }
    }
    private var uploadableSelectedEntries: [(batch: PanoramaxBatchRecord, item: PanoramaxItemRecord)] {
        selectedEntries.filter { isUploadEligible(batch: $0.batch, item: $0.item) }
    }
    private var resumableBatchIDs: Set<String> {
        Set(viewModel.panoramaxBatches.compactMap { batch in
            DriveRecorderPolicy.canResumePanoramaxRemoteSet(
                batchState: batch.state,
                remoteUploadSetID: batch.remoteUploadSetID,
                itemStates: batch.items.map(\.state)
            ) ? batch.batchID : nil
        })
    }
    private var uploadStatuses: [PanoramaxGalleryUploadStatus] {
        PanoramaxGalleryUploadStatus.visibleStatuses(
            batches: viewModel.panoramaxBatches,
            statusByBatch: viewModel.panoramaxUploadStatusByBatch,
            activeBatchIDs: viewModel.activePanoramaxUploadBatchIDs
        )
    }
    var body: some View {
        VStack(spacing: 0) {
            Toggle(SignCollectionText.text("Show traffic-sign captures only", "Nur Verkehrszeichen-Aufnahmen anzeigen"), isOn: $signsOnly).padding(.horizontal)
            if signsOnly { Text(SignCollectionText.text("Filter active · selected hidden photos stay selected", "Filter aktiv · ausgeblendete Bilder bleiben ausgewählt")).font(.caption).foregroundStyle(.secondary) }

            Group {
                if entries.isEmpty {
                    ContentUnavailableView(NSLocalizedString("panoramax.gallery.empty", comment: ""), systemImage: "photo.on.rectangle")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                            ForEach(entries, id: \.item.itemID) { entry in
                            let galleryItem = GalleryItem(id: entry.item.itemID, batchID: entry.batch.batchID, item: entry.item)
                            RecordingSafeButton { selectedItem = galleryItem } label: {
                                thumbnail(for: entry.item)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 110)
                                    .clipped()
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(alignment: .topLeading) {
                                RecordingSafeButton {
                                    if selectedItemIDs.contains(entry.item.itemID) {
                                        selectedItemIDs.remove(entry.item.itemID)
                                    } else if canSelectLocally(batch: entry.batch) {
                                        selectedItemIDs.insert(entry.item.itemID)
                                    }
                                } label: {
                                    Image(systemName: selectedItemIDs.contains(entry.item.itemID) ? "checkmark.square.fill" : "square")
                                        .font(.title2.weight(.semibold))
                                        .foregroundStyle(selectedItemIDs.contains(entry.item.itemID) ? Color.accentColor : .white)
                                        .padding(6)
                                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(!canSelectLocally(batch: entry.batch))
                                .accessibilityLabel(selectedItemIDs.contains(entry.item.itemID)
                                    ? NSLocalizedString("panoramax.gallery.deselect", comment: "")
                                    : NSLocalizedString("panoramax.gallery.select", comment: ""))
                                .padding(6)
                            }
                            .overlay(alignment: .topTrailing) {
                                RecordingSafeButton {
                                    viewModel.togglePanoramaxFavorite(batchID: galleryItem.batchID, itemID: galleryItem.item.itemID)
                                } label: {
                                    Image(systemName: entry.item.isFavorite ? "star.fill" : "star")
                                        .foregroundStyle(entry.item.isFavorite ? .yellow : .white)
                                        .padding(7)
                                        .background(.black.opacity(0.55), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .disabled(
                                    !viewModel.canProcessPanoramaxUploads
                                    || viewModel.isPanoramaxUploadActive(batchID: entry.batch.batchID)
                                )
                                .accessibilityLabel(entry.item.isFavorite
                                    ? NSLocalizedString("panoramax.gallery.favorite_remove", comment: "")
                                    : NSLocalizedString("panoramax.gallery.favorite_add", comment: ""))
                                .padding(6)
                            }
                            .overlay(alignment: .bottomLeading) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text((entry.item.metadata.captureReason == "recognized_sign" ? SignCollectionText.text("Sign · ", "Zeichen · ") : "") + entry.item.metadata.capturedAt.formatted(date: .omitted, time: .shortened))
                                    if mapillary.uploadedItemIDs.contains(entry.item.itemID) {
                                        Label("Mapillary", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                    }
                                }
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(5)
                                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                                    .padding(6)
                                    .allowsHitTesting(false)
                            }
                            .overlay(alignment: .bottomTrailing) {
                                if let status = statusPresentation(for: entry.item) {
                                    Image(systemName: status.systemImage)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(status.color)
                                        .padding(6)
                                        .background(.black.opacity(0.65), in: Circle())
                                        .padding(6)
                                        .allowsHitTesting(false)
                                        .accessibilityLabel(status.accessibilityLabel)
                                }
                            }
                            .overlay {
                                if let annotation = primaryTrafficSignAnnotation(for: entry.item) {
                                    GallerySpeedLimitOverlay(speedLimitKmh: annotation.speedLimitKmh)
                                        .allowsHitTesting(false)
                                }
                            }
                            .accessibilityElement(children: .contain)
                        }
                        }
                        .padding(12)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if !entries.isEmpty
                || !viewModel.activePanoramaxUploadBatchIDs.isEmpty
                || !uploadStatuses.isEmpty
                || !mapillary.pending.isEmpty || mapillary.isUploading
                || viewModel.panoramaxMaintenanceIssue != nil {
                VStack(spacing: 6) {
                    if !viewModel.canProcessPanoramaxUploads {
                        Label(NSLocalizedString("panoramax.gallery.upload_capture_active", comment: ""), systemImage: "record.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }
                    if let issue = viewModel.panoramaxMaintenanceIssue {
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }
                    if let progress = viewModel.panoramaxAggregateUploadProgress {
                        VStack(spacing: 3) {
                            if progress.totalItems > 0 {
                                ProgressView(value: progress.fractionCompleted)
                            } else {
                                ProgressView()
                            }
                            Text(progressText(progress))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                    }
                    if !uploadStatuses.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(uploadStatuses) { status in
                                    Text("\(status.createdAt.formatted(date: .abbreviated, time: .shortened)): \(status.message)")
                                        .font(.caption)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .accessibilityIdentifier("panoramax.gallery.upload_status.\(status.id)")
                                }
                            }
                        }
                        .frame(maxHeight: 88)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                    }
                    HStack(spacing: 8) {
                        if !entries.isEmpty {
                            RecordingSafeButton {
                                selectedItemIDs = Set(locallySelectableEntries.map { $0.item.itemID })
                            } label: {
                                Image(systemName: "checkmark.square.fill")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel(NSLocalizedString("panoramax.gallery.select_all", comment: ""))
                            .disabled(locallySelectableEntries.isEmpty)
                            RecordingSafeButton {
                                selectedItemIDs.removeAll()
                            } label: {
                                Image(systemName: "square.dashed")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel(NSLocalizedString("panoramax.gallery.select_none", comment: ""))
                            .disabled(selectedItemIDs.isEmpty)
                            RecordingSafeButton(role: .destructive) { showingDeleteConfirmation = true } label: {
                                Image(systemName: "trash")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel(NSLocalizedString("panoramax.gallery.delete", comment: ""))
                            .disabled(
                                selectedItemIDs.isEmpty
                                || !viewModel.canProcessPanoramaxUploads
                            )
                        }
                        Spacer(minLength: 0)
                        RecordingSafeButton { showingMapillary = true } label: {
                            Text("Mapillary").font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(mly("upload"))
                        .accessibilityIdentifier("mapillary.gallery.open")
                        .disabled(selectedItemIDs.isEmpty && mapillary.pending.isEmpty && !mapillary.isUploading)
                        if viewModel.activePanoramaxUploadBatchIDs.isEmpty, !entries.isEmpty {
                            RecordingSafeButton {
                                Task { @MainActor in
                                    guard viewModel.canProcessPanoramaxUploads else { return }
                                    guard await viewModel.validatePanoramaxConnection() else {
                                        showingAccountRequired = true
                                        return
                                    }
                                    viewModel.uploadPanoramaxSelections(
                                        uploadableSelectedEntries.map {
                                            (batchID: $0.batch.batchID, itemID: $0.item.itemID)
                                        }
                                    )
                                    let newlyStartedBatchIDs = Set(uploadableSelectedEntries.map { $0.batch.batchID })
                                    for batchID in resumableBatchIDs.subtracting(newlyStartedBatchIDs) {
                                        viewModel.uploadPanoramaxBatch(batchID: batchID)
                                    }
                                }
                            } label: {
                                Image(systemName: "arrow.up.circle.fill")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel(NSLocalizedString("panoramax.gallery.upload", comment: ""))
                            .disabled(
                                (uploadableSelectedEntries.isEmpty && resumableBatchIDs.isEmpty)
                                || !viewModel.canProcessPanoramaxUploads
                            )
                        } else {
                            RecordingSafeButton(role: .destructive) {
                                viewModel.stopPanoramaxUploads()
                            } label: {
                                Image(systemName: "stop.circle.fill")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .accessibilityLabel(NSLocalizedString("panoramax.gallery.stop_upload", comment: ""))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
                .background(.bar)
            }
        }
        .navigationTitle(NSLocalizedString("panoramax.gallery.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
        .task { viewModel.refreshPanoramaxBatches() }
        .onChange(of: Set(entries.map { $0.item.itemID })) { _, availableIDs in
            selectedItemIDs.formIntersection(availableIDs)
        }
        .sheet(isPresented: $showingMapillary) {
            DismissibleNavigationSheet {
                MapillaryUploadView(model: mapillary, photos: mapillaryPhotos,
                    allowed: { viewModel.canProcessMapillaryUploads })
            }
        }
        .sheet(item: $selectedItem) { selection in
            DismissibleNavigationSheet {
                if let url = viewModel.panoramaxOriginalURL(for: selection.item), let image = UIImage(contentsOfFile: url.path) {
                    ZStack {
                        Image(uiImage: image).resizable().scaledToFit()
                        if let annotation = primaryTrafficSignAnnotation(for: selection.item) {
                            GallerySpeedLimitOverlay(speedLimitKmh: annotation.speedLimitKmh, diameter: 92)
                        }
                    }
                    .padding()
                    .navigationTitle(NSLocalizedString("panoramax.gallery.image_title", comment: ""))
                    .navigationBarTitleDisplayMode(.inline)
                    .subscreenCloseButton()
                } else {
                    ContentUnavailableView(NSLocalizedString("panoramax.gallery.image_missing", comment: ""), systemImage: "photo")
                        .subscreenCloseButton()
                }
            }
        }
        .alert(NSLocalizedString("panoramax.gallery.delete_title", comment: ""), isPresented: $showingDeleteConfirmation) {
            RecordingSafeButton(NSLocalizedString("common.cancel", comment: ""), role: .cancel) {}
            RecordingSafeButton(NSLocalizedString("panoramax.gallery.delete_confirm", comment: ""), role: .destructive) {
                viewModel.deletePanoramaxSelections(selectedEntries.map { (batchID: $0.batch.batchID, itemID: $0.item.itemID) })
                selectedItemIDs.removeAll()
            }
        } message: {
            Text(String(format: NSLocalizedString("panoramax.gallery.delete_message", comment: ""), selectedItemIDs.count))
        }
        .alert(NSLocalizedString("panoramax.gallery.account_required_title", comment: ""), isPresented: $showingAccountRequired) {
            RecordingSafeButton(NSLocalizedString("common.done", comment: ""), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("panoramax.gallery.upload_requires_account", comment: ""))
        }
    }

    private func canSelectLocally(batch _: PanoramaxBatchRecord) -> Bool {
        viewModel.canProcessPanoramaxUploads
    }

    private func isUploadEligible(batch: PanoramaxBatchRecord, item: PanoramaxItemRecord) -> Bool {
        canSelectLocally(batch: batch)
            && DriveRecorderPolicy.canEditPanoramaxSelection(in: batch.state)
            && DriveRecorderPolicy.canSelectPanoramaxItem(in: item.state)
    }

    private func progressText(_ progress: PanoramaxUploadProgress) -> String {
        let key: String
        switch progress.phase {
        case .preparing: key = "panoramax.gallery.progress_preparing"
        case .uploading: key = "panoramax.gallery.progress_uploading"
        case .processing: key = "panoramax.gallery.progress_processing"
        case .stopping: key = "panoramax.gallery.progress_stopping"
        }
        return String(
            format: NSLocalizedString(key, comment: ""),
            progress.completedItems,
            progress.totalItems
        )
    }

    private func statusPresentation(for item: PanoramaxItemRecord) -> (
        systemImage: String,
        color: Color,
        accessibilityLabel: String
    )? {
        switch item.state {
        case .captured, .queued, .included:
            return ("clock.fill", .orange, NSLocalizedString("panoramax.gallery.status_waiting", comment: ""))
        case .uploading:
            return ("arrow.up.circle.fill", .blue, NSLocalizedString("panoramax.gallery.status_uploading", comment: ""))
        case .uploaded, .accepted, .duplicate:
            return ("pano.fill", .green, NSLocalizedString("panoramax.gallery.status_uploaded", comment: ""))
        case .retryableError:
            return ("clock.fill", .orange, NSLocalizedString("panoramax.gallery.status_retry", comment: ""))
        case .abandoned:
            return ("exclamationmark.triangle.fill", .orange, NSLocalizedString("panoramax.gallery.status_abandoned", comment: ""))
        case .rejected, .permanentError:
            return ("exclamationmark.triangle.fill", .red, NSLocalizedString("panoramax.gallery.status_failed", comment: ""))
        case .excluded:
            return nil
        }
    }

    private func primaryTrafficSignAnnotation(
        for item: PanoramaxItemRecord
    ) -> PanoramaxTrafficSignAnnotation? {
        item.metadata.trafficSignAnnotations?.max {
            $0.classificationConfidence < $1.classificationConfidence
        }
    }

    @ViewBuilder
    private func thumbnail(for item: PanoramaxItemRecord) -> some View {
        if let url = viewModel.panoramaxThumbnailURL(for: item), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else if let url = viewModel.panoramaxOriginalURL(for: item), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Color.secondary.opacity(0.2).overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
    }
}

private struct GallerySpeedLimitOverlay: View {
    let speedLimitKmh: Int
    var diameter: CGFloat = 62

    var body: some View {
        Text("\(speedLimitKmh)")
            .font(.system(size: diameter * 0.39, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.black)
            .frame(width: diameter, height: diameter)
            .background(.white, in: Circle())
            .overlay {
                Circle().stroke(.red, lineWidth: max(5, diameter * 0.09))
            }
            .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
            .accessibilityLabel(String(
                format: NSLocalizedString("gallery.recognized_speed", comment: ""),
                speedLimitKmh
            ))
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct SettingsView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    @ObservedObject var account: PanoramaxAccountModel

    var body: some View {
        Form {
            Section(journalText("title")) {
                TripJournalRecordingSettings()
                NavigationLink {
                    TripJournalView(viewModel: viewModel, gallery: { photoIDs, videoIDs in
                        AnyView(PanoramaxGalleryView(viewModel: viewModel, tripPhotoIDs: photoIDs, tripVideoIDs: videoIDs))
                    }, deleteMedia: { photoIDs, videoIDs in
                        await viewModel.deleteTripJournalMedia(photoIDs: photoIDs, videoIDs: videoIDs)
                    })
                } label: { Label(journalText("navigation"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                .accessibilityIdentifier("settings.trips")
                TripJournalDataSettings()
            }
            RoadworksSettingsSection()
            Section(NSLocalizedString("settings.maps.section", comment: "")) {
                NavigationLink {
                    DataManagerView(viewModel: viewModel)
                } label: {
                    Label(dataManagerText("title"), systemImage: "map")
                }
                .accessibilityIdentifier("settings.dataManager")
            }

            Section(NSLocalizedString("settings.orientation.section", comment: "")) {
                Picker(NSLocalizedString("settings.orientation.title", comment: ""), selection: Binding(
                    get: { viewModel.screenOrientation },
                    set: { viewModel.selectScreenOrientation($0) }
                )) {
                    ForEach(ScreenOrientation.allCases) { orientation in
                        Text(NSLocalizedString(orientation.localizationKey, comment: "")).tag(orientation)
                    }
                }
                .pickerStyle(.inline)
                if let error = viewModel.screenOrientationError {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
                Text(NSLocalizedString("settings.orientation.description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(NSLocalizedString("settings.audio.section", comment: "")) {
                Toggle(NSLocalizedString("settings.audio.voice_output", comment: ""), isOn: $viewModel.audioAlertsEnabled)

                HStack {
                    Text(NSLocalizedString("settings.audio.warning_from", comment: ""))
                    Spacer()
                    TextField("km/h", value: $viewModel.audioAlertThresholdKmh, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                    Text("km/h")
                        .foregroundStyle(.secondary)
                }
                .disabled(!viewModel.audioAlertsEnabled)

                HStack {
                    Text(NSLocalizedString("settings.audio.adjust_threshold", comment: ""))
                    Spacer()
                    Stepper("", value: $viewModel.audioAlertThresholdKmh, in: 0...80, step: 1)
                        .labelsHidden()
                }
                .disabled(!viewModel.audioAlertsEnabled)

                Text(audioHintText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            SignCollectionSettingsSection(collection: viewModel.signCollection)

            Section(NSLocalizedString("drive_recorder.settings.section", comment: "")) {
                Text(NSLocalizedString("drive_recorder.settings.description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                LabeledContent(NSLocalizedString("drive_recorder.settings.status", comment: ""), value: driveRecorderStatusText)

                Toggle(NSLocalizedString("drive_recorder.settings.tsr", comment: ""), isOn: $viewModel.trafficSignRecognitionEnabled)
                    .disabled(viewModel.isDriveRecorderActive)
                LabeledContent(NSLocalizedString("capture.tsr.status", comment: ""), value:viewModel.trafficSignCaptureActivityText)
                if viewModel.trafficSignCaptureActivity == .pausedNight {
                    Text(NSLocalizedString("capture.tsr.night_description",comment: ""))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text(NSLocalizedString("drive_recorder.settings.tsr_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Toggle(NSLocalizedString("drive_recorder.settings.tsr_pictogram", comment: ""), isOn: $viewModel.trafficSignPictogramEnabled)
                Text(NSLocalizedString("drive_recorder.settings.tsr_pictogram_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !viewModel.trafficSignCityEntryRecognitionAvailable {
                    Text(NSLocalizedString("drive_recorder.settings.tsr_city_unavailable", comment: ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Toggle(
                    NSLocalizedString("drive_recorder.settings.tsr_independent", comment: ""),
                    isOn: $viewModel.trafficSignRecognitionIndependentEnabled
                )
                .disabled(!viewModel.trafficSignRecognitionEnabled)
                Text(NSLocalizedString("drive_recorder.settings.tsr_independent_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Picker(
                    NSLocalizedString("drive_recorder.settings.tsr_feedback", comment: ""),
                    selection: $viewModel.trafficSignFeedbackMode
                ) {
                    ForEach(TrafficSignFeedbackMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!viewModel.trafficSignRecognitionEnabled)
                Text(NSLocalizedString("drive_recorder.settings.tsr_feedback_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Toggle(NSLocalizedString("drive_recorder.settings.panoramax", comment: ""), isOn: $viewModel.panoramaxCaptureEnabled)
                    .disabled(viewModel.isDriveRecorderActive)
                Text(NSLocalizedString("drive_recorder.settings.panoramax_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Label(NSLocalizedString("drive_recorder.settings.shared_camera", comment: ""), systemImage: "camera.viewfinder")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Label(NSLocalizedString("drive_recorder.settings.upload_later", comment: ""), systemImage: "clock.arrow.circlepath")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if viewModel.panoramaxCaptureEnabled {
                    Toggle(SignCollectionText.text("Capture recognized traffic signs only", "Nur erkannte Verkehrszeichen aufnehmen"), isOn: $viewModel.panoramaxRecognizedSignsOnly)
                    Toggle(SignCollectionText.text("Capture inventory traffic signs only", "Nur Verkehrszeichen aus dem Offline-Bestand aufnehmen"), isOn: $viewModel.panoramaxInventorySignsOnly)
                    if viewModel.panoramaxInventorySignsOnly {
                        Text(NSLocalizedString("inventory.display.persistence",comment: "")).font(.footnote).foregroundStyle(.secondary)
                    }
                    if viewModel.panoramaxRecognizedSignsOnly {
                        Text(SignCollectionText.text("Waiting for camera recognition of a stable sign. Distance/time capture is paused; photos still require Panoramax review and approval.", "Wartet auf die Kameraerkennung eines stabilen Zeichens. Abstand-/Zeitaufnahmen pausieren; Bilder benötigen weiterhin die Panoramax-Prüfung und Freigabe.")).font(.footnote).foregroundStyle(.secondary)
                    }
                    LabeledContent(NSLocalizedString("panoramax.settings.saved_images", comment: ""), value: "\(viewModel.panoramaxCaptureCount)")

                    if !viewModel.panoramaxRecognizedSignsOnly && !viewModel.panoramaxInventorySignsOnly {
                        Picker(NSLocalizedString("panoramax.settings.trigger", comment: ""), selection: $viewModel.panoramaxTriggerMode) {
                            ForEach(PanoramaxCaptureTriggerMode.allCases, id: \.self) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(NSLocalizedString("panoramax.settings.minimum_distance", comment: ""))
                                Spacer()
                                Text("\(Int(viewModel.panoramaxMinimumDistanceMeters.rounded())) m")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $viewModel.panoramaxMinimumDistanceMeters, in: 10...90, step: 1)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(NSLocalizedString("panoramax.settings.minimum_time", comment: ""))
                                Spacer()
                                Text("\(Int(viewModel.panoramaxMinimumIntervalSeconds.rounded())) s")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $viewModel.panoramaxMinimumIntervalSeconds, in: 5...240, step: 1)
                        }

                        if let accuracy = viewModel.panoramaxLastAccuracyMeters {
                            Text(String(format: NSLocalizedString("panoramax.settings.gps_distance_explanation", comment: ""), Int(accuracy.rounded())))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(NSLocalizedString("panoramax.settings.gps_accuracy_explanation", comment: ""))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                    }
                    Toggle(NSLocalizedString("panoramax.settings.unlimited_storage", comment: ""), isOn: $viewModel.panoramaxUnlimitedStorage)
                    if !viewModel.panoramaxUnlimitedStorage {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(NSLocalizedString("panoramax.settings.storage_limit", comment: ""))
                                Spacer()
                                Text("\(Int(viewModel.panoramaxStorageLimitMB.rounded())) MB")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $viewModel.panoramaxStorageLimitMB, in: 100...10_000, step: 100)
                        }
                        Text(NSLocalizedString("panoramax.settings.retention_description", comment: ""))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                }

                Toggle(
                    NSLocalizedString("panoramax.settings.delete_uploaded", comment: ""),
                    isOn: $viewModel.panoramaxDeleteUploadedImages
                )
                Text(NSLocalizedString("panoramax.settings.delete_uploaded_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(NSLocalizedString("panoramax.account.section", comment: "")) {
                Picker(NSLocalizedString("panoramax.account.instance", comment: ""), selection: $account.instanceOrigin) {
                    ForEach(PanoramaxServerCatalog.presets) { preset in
                        Text(preset.name).tag(preset.origin)
                    }
                }
                .pickerStyle(.menu)
                .disabled(account.isBusy || !viewModel.activePanoramaxUploadBatchIDs.isEmpty)

                Text(NSLocalizedString("panoramax.account.security_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                LabeledContent(NSLocalizedString("panoramax.account.status", comment: ""), value: account.status)

                if account.isConnected {
                    RecordingSafeButton(NSLocalizedString("panoramax.account.disconnect", comment: ""), role: .destructive) {
                        account.disconnect()
                    }
                    .disabled(account.isBusy)
                } else {
                    RecordingSafeButton(NSLocalizedString("panoramax.account.connect", comment: "")) {
                        account.connect()
                    }
                    .disabled(account.isBusy)
                    RecordingSafeButton(NSLocalizedString("panoramax.account.validate", comment: "")) {
                        account.validateConnection()
                    }
                    .disabled(account.isBusy)
                }
            }

            MapillaryAccountSection(model: viewModel.mapillaryUpload)

            Section {
                NavigationLink("inspector.files.title") {
                    InspectorFilesView(account: account, viewModel: viewModel)
                }
                .disabled(viewModel.isDriveRecorderActive)
            }

            Section(NSLocalizedString("settings.penalty.section", comment: "")) {
                LabeledContent(NSLocalizedString("settings.penalty.file", comment: ""), value: viewModel.activePenaltyRulesFile)
                LabeledContent(NSLocalizedString("settings.penalty.country", comment: ""), value: viewModel.penaltyCountryDisplayName)
                LabeledContent(NSLocalizedString("settings.penalty.bands", comment: ""), value: "\(viewModel.activePenaltyRules.bands.count)")
            }

            Section(NSLocalizedString("onboarding.settings.section", comment: "")) {
                RecordingSafeButton(NSLocalizedString("onboarding.settings.replay", comment: "")) {
                    viewModel.replayOnboarding()
                }
                .disabled(viewModel.isDriveRecorderActive)
                Text(NSLocalizedString("onboarding.settings.description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Debug") {
                Toggle("settings.debug.logging", isOn: Binding(
                    get: { viewModel.debugLoggingEnabled },
                    set: { viewModel.setDebugLoggingEnabled($0) }
                ))
                .accessibilityIdentifier("settings.debug.logging")
                NavigationLink(NSLocalizedString("settings.debug.open", comment: "")) {
                    DebugInformationView(viewModel: viewModel)
                }
                NavigationLink(NSLocalizedString("recordings.title", comment: "")) {
                    LocalRecordingsView(viewModel: viewModel)
                }
                .accessibilityIdentifier("settings.localRecordings")
            }
        }
        .navigationTitle(NSLocalizedString("settings.title", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
    }

    private var audioHintText: String {
        if !viewModel.audioAlertsEnabled {
            return NSLocalizedString("settings.audio.voice_disabled", comment: "")
        }
        if viewModel.audioAlertThresholdKmh == 0 {
            return NSLocalizedString("settings.audio.alerts_disabled", comment: "")
        }
        return String(
            format: NSLocalizedString("settings.audio.threshold_description", comment: ""),
            viewModel.audioAlertThresholdKmh
        )
    }

    private var driveRecorderStatusText: String {
        switch viewModel.driveRecorderState {
        case .disabled:
            return NSLocalizedString("drive_recorder.state.ready", comment: "")
        case .preparing:
            return NSLocalizedString("drive_recorder.state.preparing", comment: "")
        case .recording:
            return NSLocalizedString("drive_recorder.state.recording", comment: "")
        case .stopping:
            return NSLocalizedString("drive_recorder.state.stopping", comment: "")
        case .denied:
            return NSLocalizedString("drive_recorder.state.denied", comment: "")
        case .unavailable:
            return NSLocalizedString("drive_recorder.state.unavailable", comment: "")
        case .failed:
            return NSLocalizedString("drive_recorder.state.failed", comment: "")
        }
    }

}

private func dataManagerText(_ key: String) -> String {
    NSLocalizedString("data_manager.\(key)", comment: "")
}

private struct DataManagerView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedTab = DataManagerTab.map
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var pendingDeletion: DeletionSelection?
    @State private var showingDeleteAllConfirmation = false

    private struct DeletionSelection {
        let option: DriveSessionViewModel.BundleDownloadOption
        let region: String
        let name: String
        let count: Int
    }

    private var options: [DriveSessionViewModel.BundleDownloadOption] {
        viewModel.bundleDownloadSections.flatMap(\.options)
    }

    private var selectedOption: DriveSessionViewModel.BundleDownloadOption? {
        options.first { $0.id == viewModel.dataManagerSelectedOptionID }
    }

    private var filteredOptions: [DriveSessionViewModel.BundleDownloadOption] {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return options }
        return options.filter {
            "\($0.countryName) \($0.displayName)".localizedStandardContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Picker(dataManagerText("view"), selection: $selectedTab) {
                Text(dataManagerText("tab_map")).tag(DataManagerTab.map)
                    .accessibilityIdentifier("dataManager.mapTab")
                Text(dataManagerText("tab_list")).tag(DataManagerTab.list)
                    .accessibilityIdentifier("dataManager.listTab")
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
            .padding(.horizontal, 12)
            statusLegend.padding(.horizontal, 12)
            activeDownloadBanner.padding(.horizontal, 12)
            if !viewModel.queuedBundleDownloadIDs.isEmpty {
                Text(String(format: dataManagerText("queue_count"), viewModel.queuedBundleDownloadIDs.count))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if viewModel.bundleInventoryError {
                Label(dataManagerText("inventory_error"), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, 12)
            }
            if selectedTab == .map { mapContent } else { listContent }
        }
        .navigationTitle(dataManagerText("title"))
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
        .task { viewModel.prepareDataManager() }
        .confirmationDialog(NSLocalizedString("settings.maps.delete_title", comment: ""),
                            isPresented: $showingDeleteAllConfirmation, titleVisibility: .visible) {
            RecordingSafeButton(NSLocalizedString("common.delete", comment: ""), role: .destructive) {
                viewModel.deleteDownloadedBundlesKeepingSeed()
            }
            RecordingSafeButton(NSLocalizedString("common.cancel", comment: ""), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("settings.maps.delete_confirm", comment: ""))
        }
        .alert(dataManagerText("delete_title"), isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { selection in
            RecordingSafeButton(NSLocalizedString("common.cancel", comment: ""), role: .cancel) {
                pendingDeletion = nil
            }
            RecordingSafeButton(NSLocalizedString("common.delete", comment: ""), role: .destructive) {
                viewModel.deleteSelectedBundle(selection.option, expectedManifestRegion: selection.region)
                pendingDeletion = nil
            }
        } message: { selection in
            Text(String(format: dataManagerText("delete_message"), selection.name, selection.count))
        }
    }

    private var mapContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    RecordingSafeButton { selectedTab = .list } label: {
                        Label(dataManagerText("choose_region"), systemImage: "magnifyingglass")
                    }
                    .accessibilityIdentifier("dataManager.chooseRegion")
                    Spacer()
                    RecordingSafeButton(dataManagerText("europe")) {
                        viewModel.dataManagerMapViewport = .europe
                    }
                    .accessibilityIdentifier("dataManager.europe")
                }
                if let catalog = viewModel.dataManagerMapCatalog {
                    RegionSelectionCanvas(catalog: catalog, options: options,
                        selectedID: viewModel.dataManagerSelectedOptionID,
                        displayStates: Dictionary(uniqueKeysWithValues: options.map { ($0.id, viewModel.dataManagerDisplayState(for: $0)) }),
                        viewport: $viewModel.dataManagerMapViewport) { id in
                            if let option = options.first(where: { $0.id == id }) {
                                viewModel.selectDataManagerRegion(option)
                            }
                        }
                        .frame(height: viewModel.screenOrientation.isLandscape ? 210 : 260)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            VStack(spacing: 0) {
                                mapControl("plus.magnifyingglass", label: "zoom_in") {
                                    viewModel.dataManagerMapViewport = viewModel.dataManagerMapViewport.zoomed(by: 1.6)
                                }
                                mapControl("minus.magnifyingglass", label: "zoom_out") {
                                    viewModel.dataManagerMapViewport = viewModel.dataManagerMapViewport.zoomed(by: 1 / 1.6)
                                }
                                mapControl("arrow.counterclockwise", label: "reset") {
                                    viewModel.dataManagerMapViewport = .overview
                                }
                            }
                            .padding(4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .padding(6)
                        }
                    Text(catalog.attribution).font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text(dataManagerText("map_unavailable")).foregroundStyle(.secondary)
                }
                if let option = selectedOption {
                    regionDetail(option)
                } else {
                    Text(dataManagerText("select_hint"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
                recoveryControls
                if !viewModel.maintenanceMessage.isEmpty {
                    Text(viewModel.maintenanceMessage).font(.footnote).foregroundStyle(.secondary)
                }
                if !viewModel.lastError.isEmpty {
                    Text(viewModel.lastError).font(.footnote).foregroundStyle(.red)
                }
            }.padding(.horizontal, 12).padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private var activeDownloadBanner: some View {
        if viewModel.hasActiveBundleDownload,
           let active = options.first(where: { $0.id == viewModel.activeDownloadOptionID }),
           active.id != selectedOption?.id {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(dataManagerText("active_download")): \(active.displayName)").font(.caption.bold())
                    downloadProgress(active)
                }
                Spacer(minLength: 4)
                RecordingSafeButton(dataManagerText("show_region")) {
                    searchText = ""
                    viewModel.selectDataManagerRegion(active, focus: selectedTab == .map)
                }.frame(minHeight: 44)
            }
        }
    }

    private var recoveryControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.isSyncingNow && !viewModel.hasActiveBundleDownload {
                Text(viewModel.syncProgressDetail).font(.caption)
                if viewModel.syncProgressTotalBytes > 0 {
                    ProgressView(value: Double(max(0, min(viewModel.syncProgressCompletedBytes, viewModel.syncProgressTotalBytes)))
                        / Double(viewModel.syncProgressTotalBytes))
                    Text("\(bytesText(viewModel.syncProgressCompletedBytes)) / \(bytesText(viewModel.syncProgressTotalBytes))").font(.caption)
                } else { ProgressView() }
                ForEach(viewModel.syncPartDownloads) { part in
                    VStack(alignment: .leading) {
                        Text(part.detail).font(.caption)
                        if part.totalBytes > 0 {
                            ProgressView(value: Double(max(0, min(part.completedBytes, part.totalBytes))) / Double(part.totalBytes))
                        } else { ProgressView() }
                        Text("\(bytesText(part.completedBytes)) / \(bytesText(part.totalBytes))").font(.caption2)
                    }
                }
            }
            DisclosureGroup(dataManagerText("setup")) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(viewModel.firstLocationPackStatus).font(.footnote)
                    Text(viewModel.countryModelPackStatus).font(.footnote).foregroundStyle(.secondary)
                    RecordingSafeButton(NSLocalizedString("first_location.retry", comment: "")) {
                        viewModel.retryFirstLocationSetup()
                    }
                    .disabled(viewModel.isManagingBundles)
                    LabeledContent(NSLocalizedString("settings.maps.status", comment: ""), value: viewModel.syncStatus)
                    LabeledContent(NSLocalizedString("settings.maps.bundle", comment: ""), value: viewModel.activeBundleVersion)
                    RecordingSafeButton(dataManagerText("all_downloads"), role: .destructive) {
                        showingDeleteAllConfirmation = true
                    }
                    .disabled(viewModel.isManagingBundles || viewModel.bundleInventoryError || !viewModel.queuedBundleDownloadIDs.isEmpty)
                }.padding(.top, 10)
            }
        }
    }

    private var listContent: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(dataManagerText("search"), text: $searchText)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                    .accessibilityIdentifier("dataManager.search")
                if !searchText.isEmpty {
                    RecordingSafeButton { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel(dataManagerText("clear_search"))
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if filteredOptions.isEmpty {
                            Text(dataManagerText("no_matches")).padding(12)
                        }
                        ForEach(filteredOptions) { option in
                            regionListRow(option).id(option.id)
                            Divider()
                        }
                        recoveryControls.padding(.vertical, 10)
                        if !viewModel.maintenanceMessage.isEmpty {
                            Text(viewModel.maintenanceMessage).font(.caption).foregroundStyle(.secondary)
                        }
                        if !viewModel.lastError.isEmpty {
                            Text(viewModel.lastError).font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    if let selected = viewModel.dataManagerSelectedOptionID {
                        proxy.scrollTo(selected, anchor: .top)
                    }
                }
                .onChange(of: viewModel.dataManagerSelectedOptionID) { _, selected in
                    if let selected { proxy.scrollTo(selected, anchor: .top) }
                }
            }
        }
    }

    private func regionListRow(_ option: DriveSessionViewModel.BundleDownloadOption) -> some View {
        let selected = option.id == viewModel.dataManagerSelectedOptionID
        let state = viewModel.dataManagerDisplayState(for: option)
        let metadata = viewModel.installedBundleMetadata(for: option) ?? viewModel.dataManagerMetadata(for: option)
        let details = [bytesText(metadata?.bytes).map { "\(dataManagerText("size")): \($0)" },
                       dateText(metadata?.packageDate).map { "\(dataManagerText("date")): \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 4) {
            RecordingSafeButton {
                searchFocused = false
                viewModel.selectDataManagerRegion(option)
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: state.symbol).foregroundStyle(dataManagerColor(state))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text("\(option.countryName) · \(dataManagerText(state.localizationKey))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(downloadStatusText(option) ?? " ")
                            .font(.caption2).foregroundStyle(viewModel.bundleDownloadErrors[option.id] == nil ? Color.secondary : Color.red)
                            .lineLimit(2, reservesSpace: true)
                        ProgressView(value: viewModel.activeBundleDownloadProgress(option) ?? 0)
                            .opacity(viewModel.isActiveBundleDownload(option) ? 1 : 0)
                            .accessibilityHidden(!viewModel.isActiveBundleDownload(option))
                        if !details.isEmpty {
                            Text(details).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 6)
            }
            .accessibilityIdentifier("dataManager.region.\(option.id)")
            .accessibilityValue(selected ? dataManagerText("selected") : "")
            if selected {
                regionDetail(option, showHeader: false)
                    .padding(.bottom, 6)
            }
        }
    }

    private var statusLegend: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
            ForEach([BundleMapDisplayState.installed, .available, .unavailable, .unknown], id: \.localizationKey) { state in
                Label {
                    Text(dataManagerText(state.localizationKey)).foregroundStyle(.primary)
                } icon: {
                    Image(systemName: state.symbol).foregroundStyle(dataManagerColor(state))
                }.font(.caption2)
            }
        }
    }

    private func regionDetail(_ option: DriveSessionViewModel.BundleDownloadOption, showHeader: Bool = true) -> some View {
        let metadata = viewModel.dataManagerMetadata(for: option)
        let state = viewModel.dataManagerMetadataState(for: option)
        let installed = viewModel.installedBundleMetadata(for: option)
        let downloaded = viewModel.isBundleDownloaded(option)
        return GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                if showHeader {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(option.displayName).font(.title3.bold())
                        Text(option.countryName).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    RecordingSafeButton {
                        viewModel.selectDataManagerRegion(option, focus: true)
                        selectedTab = .map
                    } label: {
                        Image(systemName: "scope").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(dataManagerText("show_region"))
                }
                }
                if !showHeader {
                    RecordingSafeButton {
                        viewModel.selectDataManagerRegion(option, focus: true)
                        selectedTab = .map
                    } label: { Label(dataManagerText("show_region"), systemImage: "scope") }
                    .frame(minHeight: 44)
                }
                LabeledContent(dataManagerText("status"), value: dataManagerText(downloaded ? "installed" : "not_installed"))
                if let scope = viewModel.installedBundleScopeName(for: option) {
                    LabeledContent(dataManagerText("installed_scope"), value: scope)
                    if let value = bytesText(installed?.bytes) {
                        LabeledContent(dataManagerText("installed_size"), value: value)
                    }
                    if let value = dateText(installed?.packageDate) {
                        LabeledContent(dataManagerText("installed_date"), value: value)
                    }
                    if let installed { LabeledContent(dataManagerText("installed_version"), value: installed.version) }
                }
                Divider()
                if let value = bytesText(metadata?.bytes) {
                    LabeledContent(dataManagerText("download_size"), value: value)
                }
                if let value = dateText(metadata?.packageDate) {
                    LabeledContent(dataManagerText("package_date"), value: value)
                }
                if let metadata { LabeledContent(dataManagerText("package_version"), value: metadata.version) }
                HStack {
                    if state == .loading { ProgressView() }
                    Text(dataManagerText(metadataStateKey(state))).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    RecordingSafeButton {
                        viewModel.refreshDataManagerMetadata(for: option)
                    } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }
                    .disabled(state == .loading)
                    .accessibilityLabel(dataManagerText("refresh"))
                }
                if metadata != nil && state != .available {
                    Text(dataManagerText("cached_metadata")).font(.caption).foregroundStyle(.secondary)
                }
                if let status = downloadStatusText(option) {
                    Text(status).font(.caption)
                        .foregroundStyle(viewModel.bundleDownloadErrors[option.id] == nil ? Color.secondary : Color.red)
                        .accessibilityIdentifier("dataManager.downloadStatus")
                }
                if viewModel.isActiveBundleDownload(option) {
                    downloadProgress(option)
                }
                if viewModel.queuedBundleDownloadIDs.contains(option.id) {
                    Text(NSLocalizedString("settings.maps.queued", comment: "")).font(.caption)
                }
                if let failure = viewModel.bundleDownloadErrors[option.id] {
                    Text(String(format: NSLocalizedString("settings.maps.download_failed", comment: ""), failure))
                        .font(.caption).foregroundStyle(.red)
                }
                ViewThatFits(in: .horizontal) {
                    regionActions(option, downloaded: downloaded, state: state, vertical: false)
                    regionActions(option, downloaded: downloaded, state: state, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.caption)
        }
        .accessibilityIdentifier("dataManager.detail")
    }

    private func regionActions(_ option: DriveSessionViewModel.BundleDownloadOption, downloaded: Bool,
                               state: BundleMetadataLoadState, vertical: Bool) -> some View {
        let layout = vertical || dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        let operation = viewModel.dataManagerDownloadState(for: option)
        return layout {
            if case .queued = operation {
                RecordingSafeButton {
                    viewModel.cancelQueuedBundleDownload(option)
                } label: {
                    Label(NSLocalizedString("settings.maps.cancel_queued", comment: ""), systemImage: "xmark.circle")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("dataManager.cancelQueued")
            } else {
                RecordingSafeButton {
                    viewModel.downloadSelectedBundle(option)
                } label: {
                    Label(downloadActionTitle(option, downloaded: downloaded),
                          systemImage: viewModel.bundleDownloadErrors[option.id] == nil ? "arrow.down.circle" : "arrow.clockwise.circle")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canRequestDataManagerDownload(option))
                .accessibilityIdentifier("dataManager.download")
            }
            if downloaded {
                RecordingSafeButton(role: .destructive) {
                    if let region = viewModel.installedBundleRegion(for: option),
                       let name = viewModel.installedBundleScopeName(for: option) {
                        pendingDeletion = DeletionSelection(option: option, region: region, name: name,
                            count: viewModel.downloadedBundleCountByRegion[region, default: 0])
                    }
                } label: {
                    Label(NSLocalizedString("common.delete", comment: ""), systemImage: "trash")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(!viewModel.canDeleteDataManagerBundle(option))
                .accessibilityIdentifier("dataManager.delete")
            }
        }
        .fixedSize(horizontal: !vertical && !dynamicTypeSize.isAccessibilitySize, vertical: false)
    }

    private func downloadActionTitle(_ option: DriveSessionViewModel.BundleDownloadOption, downloaded: Bool) -> String {
        switch viewModel.dataManagerDownloadState(for: option) {
        case .downloading: return NSLocalizedString("metric.downloading_data", comment: "")
        case .queued: return NSLocalizedString("settings.maps.cancel_queued", comment: "")
        case .failed: return NSLocalizedString("onboarding.map.retry", comment: "")
        case .idle: return dataManagerText(downloaded ? "check_update" : "download")
        }
    }

    private func downloadStatusText(_ option: DriveSessionViewModel.BundleDownloadOption) -> String? {
        switch viewModel.dataManagerDownloadState(for: option) {
        case .downloading:
            let bytes = viewModel.activeBundleDownloadBytesText(option)
            return bytes.isEmpty ? NSLocalizedString("settings.maps.preparing", comment: "") : bytes
        case .queued(let position):
            return String(format: dataManagerText("queued_position"), position)
        case .failed(let message):
            return String(format: NSLocalizedString("settings.maps.download_failed", comment: ""), message)
        case .idle: return nil
        }
    }

    private func downloadProgress(_ option: DriveSessionViewModel.BundleDownloadOption) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress = viewModel.activeBundleDownloadProgress(option) {
                ProgressView(value: progress)
            } else { ProgressView() }
            Text(viewModel.activeBundleDownloadBytesText(option)).font(.caption)
            Text(viewModel.syncProgressDetail).font(.caption).foregroundStyle(.secondary)
            Text(dataManagerText("continues_in_background")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func mapControl(_ image: String, label: String, action: @escaping () -> Void) -> some View {
        RecordingSafeButton(action: action) {
            Image(systemName: image).frame(width: 44, height: 44)
        }.accessibilityLabel(dataManagerText(label))
    }

    private func bytesText(_ value: Int64?) -> String? {
        guard let value, value > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private func dateText(_ value: Date?) -> String? {
        guard let value else { return nil }
        return value.formatted(date: .abbreviated, time: .omitted)
    }

    private func metadataStateKey(_ state: BundleMetadataLoadState) -> String {
        switch state {
        case .unknown: return "metadata_unknown"
        case .loading: return "metadata_loading"
        case .available: return "metadata_available"
        case .unavailable: return "metadata_unavailable"
        case .failed: return "metadata_failed"
        }
    }
}

private func dataManagerColor(_ state: BundleMapDisplayState) -> Color {
    switch state {
    case .installed: return .green
    case .available: return .blue
    case .unavailable: return .gray
    case .unknown: return .secondary
    }
}

private struct RegionSelectionCanvas: View {
    @Environment(\.colorScheme) private var colorScheme
    let catalog: OfficialRegionMapCatalog
    let options: [DriveSessionViewModel.BundleDownloadOption]
    let selectedID: String?
    let displayStates: [String: BundleMapDisplayState]
    @Binding var viewport: RegionMapViewport
    let onSelect: (String) -> Void
    @GestureState private var translation: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let width = max(Double(geometry.size.width), 1)
            let height = max(Double(geometry.size.height), 1)
            let base = viewport.fitted(aspectRatio: width / height)
            let visible = base.zoomed(by: Double(magnification))
                .panned(xFraction: Double(translation.width) / width, yFraction: Double(translation.height) / height)
            let allowedIDs = Set(options.map(\.id))
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(colorScheme == .dark
                    ? Color(red: 0.10, green: 0.14, blue: 0.19) : Color(red: 0.90, green: 0.94, blue: 0.98)))
                for region in catalog.regions where allowedIDs.contains(region.id) {
                    let path = mapPath(region, viewport: visible, size: size)
                    let selected = region.id == selectedID
                    let state = displayStates[region.id] ?? .unknown
                    let fill = dataManagerColor(state)
                    context.fill(path, with: .color(fill.opacity(state == .unknown ? 0.08 : (selected ? 0.88 : 0.62))), style: FillStyle(eoFill: true))
                    if state == .unknown {
                        context.stroke(path, with: .color(colorScheme == .dark ? .white.opacity(0.6) : .black.opacity(0.5)),
                                       style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    } else {
                        context.stroke(path, with: .color(.white), lineWidth: 1)
                    }
                }
                if let selected = catalog.regions.first(where: { $0.id == selectedID }) {
                    let path = mapPath(selected, viewport: visible, size: size)
                    context.stroke(path, with: .color(.black), lineWidth: 5)
                    context.stroke(path, with: .color(.yellow), lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                let lon = visible.minX + Double(value.location.x) / width * visible.width
                let y = visible.minY + Double(value.location.y) / height * visible.height
                if let region = catalog.region(atLongitude: lon,
                    latitude: RegionMapViewport.latitude(fromProjected: y), allowedIDs: allowedIDs) {
                    onSelect(region.id)
                }
            })
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .updating($translation) { value, state, _ in state = value.translation }
                .onEnded { value in
                    viewport = base.panned(xFraction: Double(value.translation.width) / width,
                                           yFraction: Double(value.translation.height) / height)
                })
            .simultaneousGesture(MagnificationGesture()
                .updating($magnification) { value, state, _ in state = value }
                .onEnded { value in viewport = base.zoomed(by: Double(value)) })
            // The fully named, searchable selector is the accessible alternative
            // to tiny map polygons. Canvas must not be an unnamed VoiceOver trap.
            .accessibilityElement()
            .accessibilityLabel(dataManagerText("map_accessibility"))
            .accessibilityHint(dataManagerText("map_accessibility_hint"))
            .accessibilityIdentifier("dataManager.map")
        }
    }

    private func mapPath(_ region: OfficialRegionMapCatalog.Region, viewport: RegionMapViewport, size: CGSize) -> Path {
        var path = Path()
        for polygon in region.polygons {
            for ring in polygon {
                for (index, coordinate) in ring.enumerated() {
                    let point = CGPoint(
                        x: (coordinate[0] - viewport.minX) / viewport.width * Double(size.width),
                        y: (RegionMapViewport.projectLatitude(coordinate[1]) - viewport.minY) / viewport.height * Double(size.height))
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                path.closeSubpath()
            }
        }
        return path
    }
}


private struct DebugInformationView: View {
    @ObservedObject var viewModel: DriveSessionViewModel
    @State private var showingOSMBrowser = false
    @State private var shareItem: LocalDebugShareItem?
    @State private var showingClearDrivingLogConfirm = false
    @AppStorage("youspeed.debug.show_tsr_badge") private var showsTrafficSignRecognitionDebugBadge = false

    private struct LocalDebugShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        List {
            Section("Anzeige") {
                Toggle("TSR-Kamerabox anzeigen", isOn: $showsTrafficSignRecognitionDebugBadge)
            }

            Section("Letzter Fix") {
                if hasUsableFix {
                    DebugKeyValueTable(rows: fixRows)
                } else {
                    Text("Noch kein verwertbarer GPS-Fix vorhanden.")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Logs") {
                Button(SignCollectionText.text("Clear pending observations", "Ausstehende Beobachtungen löschen"), role: .destructive) { viewModel.signCollection.clearPendingForDeveloper() }
                if let gpsLogURL {
                    RecordingSafeButton("GPS-CSV teilen") {
                        shareItem = LocalDebugShareItem(url: gpsLogURL)
                    }
                }
                if let matchLogURL {
                    RecordingSafeButton("Matcher-Log teilen") {
                        shareItem = LocalDebugShareItem(url: matchLogURL)
                    }
                }
                if let tsrLogURL {
                    RecordingSafeButton("TSR-Log teilen") {
                        shareItem = LocalDebugShareItem(url: tsrLogURL)
                    }
                }
                if let url=viewModel.inventorySignLogURL {
                    RecordingSafeButton(SignCollectionText.text("Share inventory confirmation log", "Offline-Zeichen-Sichtungslog teilen")) {
                        shareItem=LocalDebugShareItem(url:url)
                    }
                }
                if gpsLogURL != nil || matchLogURL != nil || tsrLogURL != nil {
                    RecordingSafeButton("Fahrlog leeren", role: .destructive) {
                        showingClearDrivingLogConfirm = true
                    }
                }
                if gpsLogURL == nil && matchLogURL == nil && tsrLogURL == nil {
                    Text("Noch keine Logdateien vorhanden.")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Matcher") {
                Picker("Profil", selection: $viewModel.matcherDebugProfile) {
                    ForEach(MatcherDebugProfile.allCases) { profile in
                        Text(profile.debugLabel).tag(profile)
                    }
                }
                Text("Aktiv: \(viewModel.matcherDebugProfile.debugLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !viewModel.lastCandidateTraces.isEmpty {
                Section("Matcher-Kandidaten") {
                    ForEach(Array(viewModel.lastCandidateTraces.enumerated()), id: \.offset) { _, trace in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("#\(trace.rank) \(trace.streetName ?? trace.wayID ?? "n/a")")
                                .font(.subheadline.weight(.semibold))
                            Text(
                                trace.geometryScore.map { geometryScore in
                                    "way \(trace.wayID ?? "n/a") score \(String(format: "%.1f", trace.score)) geom \(String(format: "%.1f", geometryScore)) dist \(String(format: "%.1f m", trace.distanceM))"
                                } ?? "way \(trace.wayID ?? "n/a") score \(String(format: "%.1f", trace.score)) dist \(String(format: "%.1f m", trace.distanceM))"
                            )
                                .font(.caption.monospacedDigit())
                            Text(
                                "continuity \(trace.continuityClass) corridor \((trace.corridorSelectable ?? true) ? "ok" : "blocked") tunnel \(trace.tunnelSelectable ? "ok" : "blocked")\(trace.isSelected ? " selected" : "")"
                            )
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(trace.isSelected ? .green : .secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if !viewModel.lastSelectionTrace.isEmpty {
                Section("Inference Chain") {
                    ForEach(Array(viewModel.lastSelectionTrace.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.step)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(item.detail)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if let target = osmTarget {
                Section("OSM") {
                    HStack {
                        Text("Way")
                        Spacer()
                        Text(target.wayID)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 12) {
                        Link("Im Browser öffnen", destination: target.url)
                            .buttonStyle(.bordered)

                        RecordingSafeButton("In App-Browser") {
                            showingOSMBrowser = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            if !viewModel.lastError.isEmpty {
                Section("Fehler") {
                    Text(viewModel.lastError)
                        .foregroundStyle(.red)
                }
            }
            Section(NSLocalizedString("drive_recorder.settings.lanes", comment: "")) {
                Toggle(NSLocalizedString("drive_recorder.settings.lanes", comment: ""), isOn: $viewModel.showDetectedLanes)
                    .accessibilityIdentifier("show-detected-lanes-toggle")
                Text(NSLocalizedString("drive_recorder.settings.lanes_description", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Debug")
        .navigationBarTitleDisplayMode(.inline)
        .subscreenCloseButton()
        .alert("Fahrlog leeren?", isPresented: $showingClearDrivingLogConfirm) {
            RecordingSafeButton(NSLocalizedString("common.cancel", comment: ""), role: .cancel) {}
            RecordingSafeButton("Leeren", role: .destructive) {
                viewModel.clearDrivingLogs()
            }
        } message: {
            Text("GPS-CSV, Matcher-Log und TSR-Log werden geleert. Neue Fahrdaten werden anschliessend wieder normal aufgezeichnet.")
        }
        .sheet(isPresented: $showingOSMBrowser) {
            if let target = osmTarget {
                OSMBrowserView(url: target.url)
                    .ignoresSafeArea()
            } else {
                DismissibleNavigationSheet {
                    Text("No OSM URL available")
                        .subscreenCloseButton()
                        .font(.footnote)
                        .padding()
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(activityItems: [item.url])
        }
    }

    private var hasUsableFix: Bool {
        viewModel.gpsFixCount > 0 &&
        viewModel.currentLatitude != nil &&
        viewModel.currentLongitude != nil
    }

    private var fixRows: [(key: String, value: String)] {
        let speed = String(format: "%.1f km/h", viewModel.currentSpeedKmh)
        let limitText = viewModel.speedLimitDisplayText ?? viewModel.speedLimitKmh.map { "\($0) km/h" } ?? "n/a"
        let delta: String = {
            guard let limit = viewModel.speedLimitKmh else { return "n/a" }
            let value = Int(round(viewModel.currentSpeedKmh)) - limit
            return "\(value >= 0 ? "+" : "")\(value) km/h"
        }()
        let latLon = "\(latText), \(lonText)"
        return [
            ("Koordinate", latLon),
            ("Geschwindigkeit", speed),
            ("Tempolimit", limitText),
            ("Delta", delta),
            ("Aktives Bundle", viewModel.activeBundleVersion),
            ("Aktive DB", viewModel.activeDatabaseFileName),
            ("DB-Quelle", viewModel.activeDatabaseOriginLabel),
            ("DB-Pfad", viewModel.activeDBPath.isEmpty ? "n/a" : viewModel.activeDBPath),
            ("Way-ID", viewModel.limitWayID ?? "n/a"),
            ("Straße", normalizedOrNA(viewModel.limitStreetName)),
            ("Stadt", normalizedOrNA(viewModel.limitCityName)),
            ("GPS-Signal", "\(viewModel.gpsSignalBars)/4"),
            ("Horizontal", viewModel.gpsHorizontalAccuracyM.map { String(format: "%.1f m", $0) } ?? "n/a"),
            ("Matcher", viewModel.matcherDebugProfile.debugLabel),
            ("Tunnel-Modus", viewModel.tunnelModeState.rawValue),
            ("Innerorts", viewModel.lastLookupInsideCity.map { $0 ? "ja" : "nein" } ?? "n/a"),
            ("Lookup", viewModel.lastLookupStatus),
            ("Query", String(format: "%.3f ms", viewModel.lastLookupQueryMs)),
            ("Kandidaten", "\(viewModel.lastLookupCandidateCount)"),
            ("Mit Limit", "\(viewModel.lastLookupSpeedCandidateCount)"),
            ("Trace-Kandidaten", "\(viewModel.lastCandidateTraces.count)"),
            ("Distanz Weg", viewModel.lastLookupNearestCandidateM.map { String(format: "%.1f m", $0) } ?? "n/a"),
            ("Distanz Limit-Weg", viewModel.lastLookupNearestSpeedCandidateM.map { String(format: "%.1f m", $0) } ?? "n/a"),
            ("Stadtquelle", viewModel.lastLookupCitySource),
            ("Stadt-Resolve", String(format: "%.3f ms", viewModel.lastLookupCityResolveMs)),
            ("GPS-Log", viewModel.gpsLogPath.isEmpty ? "n/a" : viewModel.gpsLogPath),
            ("Matcher-Log", viewModel.matchLogPath.isEmpty ? "n/a" : viewModel.matchLogPath),
            ("TSR-Log", viewModel.tsrLogPath.isEmpty ? "n/a" : viewModel.tsrLogPath),
            ("Manifest-Endpunkte", "\(viewModel.configuredManifestEndpointCount)"),
            ("Manifest-Länder", viewModel.configuredManifestCountryCodes),
        ]
    }

    private var gpsLogURL: URL? {
        guard !viewModel.gpsLogPath.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: viewModel.gpsLogPath)
    }

    private var matchLogURL: URL? {
        guard !viewModel.matchLogPath.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: viewModel.matchLogPath)
    }

    private var tsrLogURL: URL? {
        guard !viewModel.tsrLogPath.isEmpty else { return nil }
        return URL(fileURLWithPath: viewModel.tsrLogPath)
    }

    private var latText: String {
        guard let lat = viewModel.currentLatitude else { return "n/a" }
        return String(format: "%.6f", lat)
    }

    private var lonText: String {
        guard let lon = viewModel.currentLongitude else { return "n/a" }
        return String(format: "%.6f", lon)
    }

    private func normalizedOrNA(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "n/a"
        }
        return trimmed
    }

    private var osmTarget: (wayID: String, latText: String, lonText: String, url: URL)? {
        guard let wayID = viewModel.limitWayID,
              let lat = viewModel.currentLatitude,
              let lon = viewModel.currentLongitude else {
            return nil
        }
        let latText = String(format: "%.6f", lat)
        let lonText = String(format: "%.6f", lon)
        guard let url = URL(string: "https://www.openstreetmap.org/way/\(wayID)#map=18/\(latText)/\(lonText)") else {
            return nil
        }
        return (wayID, latText, lonText, url)
    }
}

private struct DebugKeyValueTable: View {
    let rows: [(key: String, value: String)]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.key)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(row.value)
                        .font(.body.monospacedDigit())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct OSMBrowserView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = SFSafariViewController(url: url)
        browser.preferredControlTintColor = .systemBlue
        return browser
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {
        // SFSafariViewController does not support updating URL after creation.
    }
}
