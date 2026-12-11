package de.youspeed.android.alpha

import java.io.File
import java.time.Instant
import java.util.ArrayDeque
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class TrafficSignRecognitionOrchestratorTests {
    @Test fun ordinaryLaneDrivenWindowMovementKeepsSignConfirmation() {
        val harness=Harness()
        repeat(3) { i ->
            harness.clockNanos=i*500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("moving-window-$i",capturedAtNanos=harness.clockNanos)))
            val left=.46+i*.01
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection(),
                detectorRegion=NormalizedTrafficSignBoundingBox(left,.05,1-left,.95),detectorScopeID="camera:calibration"))
        }
        assertEquals(TrafficSignRecognitionState.CONFIRMED,harness.observer.outputs.last().event.state)
        assertEquals(1,harness.observer.outputs.map { it.event.candidate?.trackId }.toSet().size)
    }

    @Test fun queuedVisibleSignCannotHideArmedOlderPanelsCropExit() {
        val cropped=Harness();val full=Harness()
        val a=detection()
        val b=a.copy(candidate=a.candidate.copy(rawClassId="speed_limit_50",rawLabel="Maximum speed 50",
            semantic=TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED,50,"km/h"),
            rawScore=.98,calibratedConfidence=.98,boundingBox=NormalizedTrafficSignBoundingBox(.72,.40,.08,.12)))
        for (harness in listOf(cropped,full)) {
            repeat(6) { i ->
                harness.clockNanos=i*500_000_000L
                assertTrue(harness.orchestrator.submit(harness.frame("overlap-$i",capturedAtNanos=harness.clockNanos)))
                val detections=when { i<3 -> listOf(a); i==3 -> listOf(a,b); else -> listOf(b) }
                harness.backend.completeNext(TrafficSignBackendResult.Recognition(if(i<3) a else b,
                    displayDetections=detections,
                    detectorRegion=if(harness===cropped) NormalizedTrafficSignBoundingBox(0.0,.12,1.0,.80) else null,
                    detectorScopeID=if(harness===cropped) "camera:calibration" else null))
            }
            assertEquals(50,harness.observer.outputs[3].event.candidate?.semantic?.value)
            assertEquals(2,harness.observer.outputs[3].applicabilityDiagnostic?.tracks?.count { it.visibility=="observed" })
            assertTrue(harness.observer.outputs.take(3).any { it.event.state==TrafficSignRecognitionState.CONFIRMED })
        }
        assertTrue(cropped.observer.outputs.none { it.passageEvent?.resolution?.speedKmh==30 })
        assertTrue(full.observer.outputs.any { it.passageEvent?.resolution?.speedKmh==30 })
        assertEquals(50,cropped.observer.outputs.last().event.candidate?.semantic?.value)
    }

    @Test fun croppedOutArmedSignIsCancelledAndLaterMissingFramesCannotFinalizeIt() {
        val cropped=Harness();val full=Harness()
        for (harness in listOf(cropped,full)) {
            repeat(6) { index ->
                harness.clockNanos=index*500_000_000L
                assertTrue(harness.orchestrator.submit(harness.frame("roi-$index",capturedAtNanos=harness.clockNanos)))
                val box=if(index<3) detection() else null
                harness.backend.completeNext(TrafficSignBackendResult.Recognition(box,
                    detectorRegion=if(harness===cropped) NormalizedTrafficSignBoundingBox(0.0,.12,1.0,.80) else null,
                    detectorScopeID=if(harness===cropped) "camera:calibration" else null))
            }
        }
        assertTrue(cropped.observer.outputs.take(3).any { it.event.state==TrafficSignRecognitionState.CONFIRMED })
        assertTrue(cropped.observer.outputs.none { it.passageEvent!=null })
        assertTrue(full.observer.outputs.any { it.passageEvent?.resolution?.speedKmh==30 })
    }

    @Test fun cropChangeCancelsOldLossEvidenceWithoutSuppressingNewRecognition() {
        val harness=Harness()
        repeat(5) { index ->
            harness.clockNanos=index*500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("recrop-$index",capturedAtNanos=harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(if(index<3) detection() else null,
                detectorRegion=if(index<3) NormalizedTrafficSignBoundingBox(0.0,0.0,1.0,1.0)
                    else NormalizedTrafficSignBoundingBox(0.0,.12,1.0,.80),detectorScopeID="camera:calibration"))
        }
        assertTrue(harness.observer.outputs.none { it.passageEvent!=null })
        harness.clockNanos=2_500_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("new-inside",capturedAtNanos=harness.clockNanos)))
        val inside=detection().let { it.copy(candidate=it.candidate.copy(boundingBox=NormalizedTrafficSignBoundingBox(.7,.4,.08,.12))) }
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(inside,
            detectorRegion=NormalizedTrafficSignBoundingBox(0.0,.12,1.0,.80),detectorScopeID="camera:calibration"))
        assertNotNull(harness.observer.outputs.last().event.candidate)
    }

    @Test fun calibratedAcquisitionHoldUsesOnlyExistingLowSpeedBurstAndNeverLeaksAuthority() {
        val filter=RoadsideSignFilter();val statuses=mutableListOf<String>()
        val harness=Harness(pack=twoFramePack(),roadsideEvaluator={ frame,diagnostic ->
            val t=frame.capturedAtMonotonicNanos/1e9
            val input=RoadsideSignFrame("scope","camera",t,frame.widthPixels,frame.heightPixels,0,null,false,false)
            val guidance=requireNotNull(RoadsideSignGuidance.resolve(input,null,null))
            val candidates=diagnostic.batch.candidates.map { c ->
                val track=diagnostic.tracks.firstOrNull { it.samples.lastOrNull()?.candidate?.candidateId==c.candidateId }
                RoadsideSignObservation(c.candidateId,track?.trackId,c.rawClassId.orEmpty(),c.box.x,c.box.y,c.box.width,c.box.height,c.recognitionEligible)
            }
            filter.evaluate(input,null,candidates,guidance).also { statuses+=it.map { d -> d.status } }
        })
        val outside=detection().let { it.copy(candidate=it.candidate.copy(boundingBox=NormalizedTrafficSignBoundingBox(.9,.30,.03,.05))) }
        repeat(16) { i ->
            harness.clockNanos=i*101_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("guided-$i",capturedAtNanos=harness.clockNanos)))
            assertFalse(harness.backend.activeFrameIds().isEmpty())
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(outside))
            val output=harness.observer.outputs.last()
            assertNull(output.event.candidate);assertNull(output.displayObservation);assertNull(output.passageEvent)
            assertTrue(output.collectionDetections.isNotEmpty());assertNull(harness.orchestrator.speedOverride())
        }
        assertEquals(listOf("pending","pending","outside"),statuses.take(3))
        assertTrue(statuses.drop(2).all { it=="outside" })
        harness.clockNanos=1_700_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("guided-expired",capturedAtNanos=harness.clockNanos)))
        assertTrue(harness.backend.activeFrameIds().isEmpty())
    }

    @Test fun lowSpeedRoadsidePendingUsesBoundedBurstAndConfirmedExclusionCannotRenewIt() {
        val filter=RoadsideSignFilter()
        val statuses=mutableListOf<String>()
        val harness=Harness(pack=twoFramePack(),roadsideEvaluator={ frame, diagnostic ->
            val t=frame.capturedAtMonotonicNanos/1e9
            val roadTime=kotlin.math.floor(t/.2)*.2 // Independent road pipeline at 5 Hz.
            val input=RoadsideSignFrame("scope","camera",t,frame.widthPixels,frame.heightPixels,0,"cal",false,true)
            val geometry=RoadsideSignGeometry("camera",roadTime,frame.widthPixels,frame.heightPixels,0,"cal",
                listOf(RoadsideSignRoadRow(.5,.4,.6),RoadsideSignRoadRow(.9,.4,.6)),true)
            val candidates=diagnostic.batch.candidates.map { c ->
                val track=diagnostic.tracks.firstOrNull { it.samples.lastOrNull()?.candidate?.candidateId==c.candidateId }
                RoadsideSignObservation(c.candidateId,track?.trackId,c.rawClassId.orEmpty(),c.box.x,c.box.y,c.box.width,c.box.height,c.recognitionEligible)
            }
            filter.evaluate(input,geometry,candidates).also { statuses+=it.map { d -> d.status } }
        })
        val sign=detection().let { it.copy(candidate=it.candidate.copy(boundingBox=NormalizedTrafficSignBoundingBox(.9,.55,.03,.05))) }
        // Default unknown/low speed is 2 Hz; only the existing candidate burst permits these frames.
        repeat(16) { index ->
            harness.clockNanos=index*101_000_000L
            val id="slow-$index"
            assertTrue(harness.orchestrator.submit(harness.frame(id,capturedAtNanos=harness.clockNanos)))
            assertEquals(listOf(id),harness.backend.activeFrameIds())
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(sign))
            val output=harness.observer.outputs.last()
            assertNull(output.event.candidate);assertNull(output.displayObservation);assertNull(output.passageEvent)
            assertTrue(output.collectionDetections.isNotEmpty());assertNull(harness.orchestrator.speedOverride())
        }
        assertEquals(listOf("pending","pending","outside"),statuses.take(3))
        assertTrue(statuses.drop(2).all { it=="outside" })
        // Last pending frame was101ms; the existing1.5s burst expires at1.601s.
        // Persistent confirmed exclusions must not keep extending it.
        harness.clockNanos=1_700_000_000L
        val throttled=harness.frame("after-burst",capturedAtNanos=harness.clockNanos)
        assertTrue(harness.orchestrator.submit(throttled))
        assertTrue(harness.backend.activeFrameIds().isEmpty())
        assertEquals(1,throttled.releaseCount);assertEquals(16,harness.observer.outputs.size)
    }

    @Test fun roadsidePendingAndOutsideNeverReachAuthorityButRawEvidenceSurvives() {
        var evaluatedFrames = 0
        val harness = Harness(pack = twoFramePack(), roadsideEvaluator = { _, diagnostic ->
            evaluatedFrames++
            diagnostic.batch.candidates.map {
                RoadsideSignDecision(it.candidateId, null, if (evaluatedFrames < 3) "pending" else "outside",
                    if (evaluatedFrames < 3) "pending_outside_evidence" else "persistent_outside_roadside_band")
            }
        })
        // Use explicit moving cadence here; the separate low-speed regression
        // exercises bounded pending evidence and the production candidate burst.
        harness.conditions = TrafficSignAnalysisConditions(speedMetersPerSecond = 10.0)
        repeat(3) { index ->
            harness.clockNanos = index * 251_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("outside-$index", capturedAtNanos=harness.clockNanos)))
            assertEquals(listOf("outside-$index"), harness.backend.activeFrameIds())
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
            val output = harness.observer.outputs.last()
            assertNull(output.event.candidate)
            assertNull(output.displayObservation)
            assertNull(output.passageEvent)
            assertTrue(output.collectionDetections.isNotEmpty())
            assertTrue(output.applicabilityDiagnostic?.batch?.candidates?.isNotEmpty() == true)
            assertNotNull(output.annotationEvent)
        }
        assertEquals(3, evaluatedFrames)
        assertEquals(3, harness.observer.outputs.size)
        assertNull(harness.orchestrator.speedOverride())
    }

    @Test fun roadsideHoldCancelsPreviouslyAdmittedTrackWithoutSyntheticPassage() {
        var hold=false
        val harness=Harness(pack=twoFramePack(),roadsideEvaluator={ _, diagnostic ->
            if (!hold) emptyList() else diagnostic.batch.candidates.map { candidate ->
                val track=diagnostic.tracks.firstOrNull { it.samples.lastOrNull()?.candidate?.candidateId==candidate.candidateId }
                RoadsideSignDecision(candidate.candidateId,track?.trackId,"pending","pending_outside_evidence")
            }
        })
        repeat(2) { index ->
            harness.clockNanos=index*201_000_000L
            harness.orchestrator.submit(harness.frame("inside-$index",capturedAtNanos=harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }
        assertNotNull(harness.observer.outputs.last().event.candidate)
        hold=true;harness.clockNanos=402_000_000L
        harness.orchestrator.submit(harness.frame("held",capturedAtNanos=harness.clockNanos))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertNull(harness.observer.outputs.last().event.candidate)
        assertNull(harness.observer.outputs.last().displayObservation)
        assertNull(harness.observer.outputs.last().passageEvent)
    }

    @Test fun roadsideUnknownPreservesBaselineConfirmationAndCameraOffer() {
        val harness = Harness(pack=twoFramePack(),roadsideEvaluator={ _, diagnostic ->
            diagnostic.batch.candidates.map { RoadsideSignDecision(it.candidateId,null,"unknown","road_geometry_unavailable") }
        })
        repeat(2) { index ->
            harness.clockNanos=index*201_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("unknown-$index",capturedAtNanos=harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }
        assertEquals(30,harness.orchestrator.speedOverride()?.speedKmh)
        assertNotNull(harness.observer.outputs.last().displayObservation)
    }

    @Test fun collectionPhoneMatchIsFrozenAtAdmissionAndNullNeverBlocksRecognition() {
        val harness = Harness()
        val at = Instant.parse("2026-09-01T10:00:00Z")
        val original = SignCollectionPhoneRoadMatch.capture("123", "bundle-a", "a".repeat(64), at.minusMillis(500), "forward", true)
        harness.phoneRoadMatch = original
        harness.orchestrator.submit(harness.frame("a", capturedAtNanos = 0))
        harness.phoneRoadMatch = SignCollectionPhoneRoadMatch.capture("456", "bundle-b", "b".repeat(64), at, "reverse", false)
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection(), collectionCaptureAtUtc = at))
        assertSame(original, harness.observer.outputs.single().collectionPhoneRoadMatch)
        assertEquals("123", harness.observer.outputs.single().collectionPhoneRoadMatch?.osmWayId)
        var forwarded: SignCollectionPhoneRoadMatch? = null
        var forwardedAt: Instant? = null
        var annotatedCalls = 0
        var legacyCalls = 0
        TrafficSignFinalizedPassageForwarder(
            submitCollectionFrame = { _, _, _, _ -> legacyCalls++ },
            submitAnnotatedCollectionFrame = { _, _, _, _, _, captureAt, match ->
                annotatedCalls++; forwardedAt = captureAt; forwarded = match
            },
            submitFinalizedPassage = { true },
        ).onRecognition(harness.observer.outputs.single())
        assertSame(original, forwarded); assertEquals(at, forwardedAt)
        assertEquals(1, annotatedCalls); assertEquals(0, legacyCalls)
        harness.clockNanos = 1_000_000_000
        harness.phoneRoadMatch = null
        harness.orchestrator.submit(harness.frame("unmatched-metadata", capturedAtNanos = harness.clockNanos))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertEquals(2, harness.observer.outputs.size)
        assertNull(harness.observer.outputs.last().collectionPhoneRoadMatch)
        assertTrue(harness.observer.outputs.last().collectionDetections.isNotEmpty())
    }

    @Test fun falseZoneCannotHideAValidSpeedOrReachDisplayAndPassage() {
        for (withValidSpeed in listOf(false, true)) {
            val harness = Harness(pack = twoFramePack())
            val regular = detection()
            val falseZone = regular.copy(candidate = regular.candidate.copy(rawClassId = "zone:20",
                semantic = TrafficSignSemantic(TrafficSignSemanticKind.ZONE_START, 20, "km/h"),
                rawScore = .999, boundingBox = NormalizedTrafficSignBoundingBox(.02, .2, .1, .15)))
            repeat(5) { index ->
                harness.clockNanos = index * 500_000_000L
                assertTrue(harness.orchestrator.submit(harness.frame("zone-$index", capturedAtNanos = harness.clockNanos)))
                val present = index < 3
                harness.backend.completeNext(TrafficSignBackendResult.Recognition(if (present) falseZone else null,
                    displayDetections = if (!present) emptyList() else if (withValidSpeed) listOf(falseZone, regular) else listOf(falseZone)))
            }
            assertTrue(harness.observer.outputs.none { it.event.candidate?.semantic?.kind == TrafficSignSemanticKind.ZONE_START })
            assertTrue(harness.observer.outputs.none { it.displayObservation?.candidate?.semantic?.kind == TrafficSignSemanticKind.ZONE_START })
            assertTrue(harness.observer.outputs.mapNotNull { it.passageEvent }.none { it.action.kind == TrafficSignActionKind.ZONE_START })
            assertTrue(harness.observer.outputs.any { it.collectionDetections.any { d -> d.candidate.rawClassId == "zone:20" } })
            if (withValidSpeed) assertTrue(harness.observer.outputs.any { it.event.candidate?.semantic?.value == 30 })
            else assertNull(harness.orchestrator.speedOverride())
        }
    }
    @Test fun numericPrimaryPublishesBeforeDelayedOcrAndReleasesItsFrame() {
        val harness = Harness(pack = twoFramePack())
        var calls = 0
        var request: TrafficSignSupplementaryOCRRequest? = null
        var finish: ((TrafficSignSupplementaryTextAnnotation) -> Unit)? = null
        val ocr = TrafficSignSupplementaryTextRecognition { value, completion -> calls++; request = value; finish = completion }
        fun frame(at: Long, id: String, value: TrafficSignDetection = detection()): FakeFrame {
            harness.clockNanos = at
            val frame = harness.frame(id, capturedAtNanos = at)
            assertTrue(harness.orchestrator.submit(frame))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(value, supplementaryTextRecognition = ocr))
            return frame
        }
        val first = frame(0, "first")
        assertEquals(0, calls)
        assertEquals(1, first.releaseCount)
        assertEquals(TrafficSignRecognitionState.PROVISIONAL, harness.observer.outputs.single().event.state)
        val currentBox = NormalizedTrafficSignBoundingBox(.68, .16, .09, .13)
        val second = frame(201_000_000, "confirmed-second", detection().let { it.copy(candidate = it.candidate.copy(boundingBox = currentBox), cropQuality = .1) })
        assertEquals(1, calls)
        assertTrue(harness.observer.pendingOcr.isEmpty())
        assertEquals(2, harness.observer.outputs.size)
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)
        assertEquals(TrafficSignSupplementaryOCRPhase.PENDING, harness.observer.outputs.last().ocrPhase)
        assertEquals(1, second.releaseCount)
        assertEquals(currentBox, requireNotNull(request).candidate.boundingBox)
        val annotation = requireNotNull(request).annotation("bei Nässe")
        requireNotNull(finish)(annotation)
        assertEquals(1, second.releaseCount)
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)
        val completed = harness.observer.outputs.last()
        assertTrue(completed.supplementaryOCROnly)
        assertEquals(TrafficSignSupplementaryOCRPhase.COMPLETED, completed.ocrPhase)
        assertEquals("bei Nässe", completed.ocrAnnotation?.rawText)
        assertNull(completed.ocrAnnotation?.window)
        assertTrue(requireNotNull(completed.event.candidate).restrictions.isEmpty())
        frame(402_000_000, "same-confirmed-track")
        assertEquals(1, calls)
        assertEquals("confirmed-second", harness.observer.outputs.last().ocrAnnotation?.frameId)
        assertEquals(annotation.sourceObservedAt, harness.observer.outputs.last().ocrAnnotation?.sourceObservedAt)
        requireNotNull(finish)(annotation) // Duplicate SDK completion cannot publish twice.
        assertEquals(4, harness.observer.outputs.size)
    }

    @Test fun stalledPlateReadCannotBlockNewNumericAndSecondaryFrames() {
        val harness = Harness(pack = twoFramePack())
        var readCount = 0
        val stalled = TrafficSignSupplementaryTextRecognition { _, _ -> readCount++ }
        val speed60 = detection().let { it.copy(candidate = it.candidate.copy(rawClassId = "maxspeed:60",
            semantic = TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, 60, "km/h"))) }
        val secondary = detection().let { it.copy(candidate = it.candidate.copy(rawClassId = "hazard:school",
            semantic = TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN), rawScore = .99,
            calibratedConfidence = .99, classifierRawScore = .99,
            boundingBox = NormalizedTrafficSignBoundingBox(.45, .15, .08, .12))) }
        repeat(6) { index ->
            harness.clockNanos = index * 500_000_000L
            val frame = harness.frame("parallel-$index", capturedAtNanos = harness.clockNanos)
            assertTrue(harness.orchestrator.submit(frame, retainWhileBusy = false))
            val speed = if (index < 2) detection() else speed60
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(secondary,
                displayDetections = listOf(secondary, speed), supplementaryTextRecognition = stalled))
            assertEquals("OCR retained a completed camera frame", 1, frame.releaseCount)
            assertTrue(harness.backend.activeFrameIds().isEmpty())
        }
        assertEquals("Only one bounded OCR operation may remain pending", 1, readCount)
        assertEquals(6, harness.observer.outputs.size)
        assertEquals(60, harness.orchestrator.speedOverride()?.speedKmh)
        assertEquals("maxspeed:60", harness.observer.outputs.last().event.candidate?.rawClassId)
        assertEquals("hazard:school", harness.observer.outputs.last().displayObservation?.candidate?.rawClassId)
    }

    @Test fun strongerNumericPrimaryCannotStarveSecondaryPresentationOrChangeItsSpatialOwner() {
        val harness = Harness(pack = twoFramePack())
        val numeric = detection().let { it.copy(candidate = it.candidate.copy(rawClassId = "maxspeed:60",
            semantic = TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, 60, "km/h"),
            rawScore = .99, calibratedConfidence = .99, classifierRawScore = .99)) }
        val school = detection().let { it.copy(candidate = it.candidate.copy(rawClassId = "hazard:school",
            semantic = TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN), rawScore = .94,
            calibratedConfidence = .94, classifierRawScore = .94,
            boundingBox = NormalizedTrafficSignBoundingBox(.45, .15, .08, .12))) }
        val requests = mutableListOf<TrafficSignSupplementaryOCRRequest>()
        repeat(2) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("strong-numeric-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(numeric, displayDetections = listOf(numeric, school),
                supplementaryTextRecognition = TrafficSignSupplementaryTextRecognition { request, _ -> requests += request }))
        }
        val output = harness.observer.outputs.last()
        assertEquals(60, output.speedOverride?.speedKmh)
        assertEquals("maxspeed:60", output.event.candidate?.rawClassId)
        assertEquals("hazard:school", output.displayObservation?.candidate?.rawClassId)
        val secondaryTrack = output.applicabilityDiagnostic!!.tracks.first { it.samples.last().candidate.candidateId == "strong-numeric-1:1" }
        assertEquals(secondaryTrack.trackId, output.displayObservation?.applicabilityDecision?.trackId)
        assertFalse(output.event.applicabilityDecision?.trackId == output.displayObservation?.applicabilityDecision?.trackId)
        assertEquals("OCR must retain numeric-primary priority", "maxspeed:60", requests.single().candidate.rawClassId)
    }

    @Test fun acceptedPictogramGetsOcrAfterTwoFramesEvenWithoutNumericFusion() {
        val harness = Harness(pack = twoFramePack())
        var calls = 0
        val nonNumeric = detection().let { it.copy(candidate = it.candidate.copy(rawClassId = "hazard:school",
            semantic = TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN))) }
        repeat(2) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("city-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(nonNumeric,
                supplementaryTextRecognition = TrafficSignSupplementaryTextRecognition { request, done -> calls++; done(request.annotation("Schule")) }))
        }
        assertEquals(1, calls)
        assertTrue(harness.observer.pendingOcr.isEmpty())
        assertEquals(2, harness.observer.outputs.count { !it.supplementaryOCROnly })
        val refined = harness.observer.outputs.single { it.supplementaryOCROnly }
        assertEquals("Schule", refined.ocrAnnotation?.rawText)
        assertNull(refined.ocrAnnotation?.primarySpeedKmh)
        assertNull(harness.orchestrator.speedOverride())
    }

    @Test fun staleOcrCompletionAfterGenerationResetCannotEstablishAnOfficialLimit() {
        val harness = Harness(pack = twoFramePack())
        var finish: ((TrafficSignSupplementaryTextAnnotation) -> Unit)? = null
        var request: TrafficSignSupplementaryOCRRequest? = null
        repeat(2) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("old-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection(),
                supplementaryTextRecognition = TrafficSignSupplementaryTextRecognition { value, done -> request = value; finish = done }))
        }
        assertEquals(2, harness.observer.outputs.size)
        harness.orchestrator.reconcileContext(harness.context, 1)
        val before = harness.observer.outputs.toList()
        requireNotNull(finish)(requireNotNull(request).annotation("Mo-Fr"))
        assertNull(harness.orchestrator.speedOverride())
        assertEquals(before, harness.observer.outputs)
    }

    @Test fun failedReadsRemainBoundedAndNeverDelayNumericDelivery() {
        val harness = Harness(pack = twoFramePack())
        var calls = 0
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("failure-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection(),
                supplementaryTextRecognition = TrafficSignSupplementaryTextRecognition { _, _ -> calls++; error("OCR unavailable") }))
        }
        assertEquals(2, calls)
        assertEquals(TrafficSignSupplementaryOCRStatus.FAILED, harness.observer.outputs.last().ocrAnnotation?.status)
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)
    }

    @Test fun laterClearerViewUpdatesOnlyItsOwnSupplementaryEvidence() {
        val harness = Harness(pack = twoFramePack())
        val requests = mutableListOf<TrafficSignSupplementaryOCRRequest>()
        val completions = mutableListOf<(TrafficSignSupplementaryTextAnnotation) -> Unit>()
        val ocr = TrafficSignSupplementaryTextRecognition { request, done -> requests += request; completions += done }
        fun frame(at: Long, value: TrafficSignDetection): FakeFrame {
            harness.clockNanos = at
            val frame = harness.frame("frame-$at", capturedAtNanos = at)
            assertTrue(harness.orchestrator.submit(frame))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(value, supplementaryTextRecognition = ocr))
            return frame
        }
        frame(0, detection()); frame(201_000_000, detection())
        completions[0](requests[0].annotation("bei Nässe"))
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)
        val larger = detection().let { it.copy(candidate = it.candidate.copy(
            boundingBox = NormalizedTrafficSignBoundingBox(.65, .1, .16, .24))) }
        val third = frame(601_000_000, larger)
        assertEquals(2, requests.size)
        assertEquals(1, third.releaseCount)
        assertEquals(3, harness.observer.outputs.count { !it.supplementaryOCROnly })
        assertTrue(harness.observer.pendingOcr.isEmpty())
        assertEquals("bei Nässe", harness.observer.outputs.last().ocrAnnotation?.rawText)
        completions[1](requests[1].annotation(null))
        assertEquals(1, third.releaseCount)
        val refinement = harness.observer.outputs.last()
        assertTrue(refinement.supplementaryOCROnly)
        assertEquals("bei Nässe", refinement.ocrAnnotation?.rawText)
        assertEquals(TrafficSignSupplementaryOCRStatus.NO_TEXT, refinement.ocrAttemptAnnotation?.status)
        assertEquals(3, harness.observer.outputs.count { !it.supplementaryOCROnly })
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)
    }

    @Test fun numericRetryDoesNotHoldFrameAndDuplicateCompletionCannotOverwriteReplacement() {
        val harness = Harness(pack = twoFramePack())
        val requests = mutableListOf<TrafficSignSupplementaryOCRRequest>()
        val completions = mutableListOf<(TrafficSignSupplementaryTextAnnotation) -> Unit>()
        val ocr = TrafficSignSupplementaryTextRecognition { request, done -> requests += request; completions += done }
        fun frame(at: Long, value: TrafficSignDetection) {
            harness.clockNanos = at
            assertTrue(harness.orchestrator.submit(harness.frame("frame-$at", capturedAtNanos = at)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(value, supplementaryTextRecognition = ocr))
        }
        frame(0, detection()); frame(201_000_000, detection())
        completions[0](requests[0].annotation(null))
        frame(601_000_000, detection().let { it.copy(candidate = it.candidate.copy(
            boundingBox = NormalizedTrafficSignBoundingBox(.65, .1, .16, .24))) })
        assertEquals(4,harness.observer.outputs.size)
        val annotation=requests[1].annotation("bei Nässe")
        completions[1](annotation)
        val completed=harness.observer.outputs.last()
        assertTrue(completed.supplementaryOCROnly)
        assertEquals("frame-601000000",completed.ocrAttemptAnnotation?.frameId)
        val replacement = detection().let { it.copy(candidate = it.candidate.copy(rawClassId = "hazard:school",
            semantic = TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN))) }
        frame(1001_000_000, replacement); frame(1401_000_000, replacement)
        val before=harness.observer.outputs.toList()
        completions[1](annotation)
        assertEquals(before,harness.observer.outputs)
    }

    @Test fun numericOcrFollowsFusionThresholdWithoutRequiringPictogramDisplayPointNineScore() {
        val pack = twoFramePack().let { it.copy(thresholds = it.thresholds.copy(confirmed = .7, provisional = .5, unknown = .4)) }
        val harness = Harness(pack = pack)
        var calls = 0
        val value = detection().let { it.copy(candidate = it.candidate.copy(rawScore = .85,
            classifierRawScore = .85, calibratedConfidence = .85)) }
        repeat(2) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("numeric-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(value,
                supplementaryTextRecognition = TrafficSignSupplementaryTextRecognition { request, done -> calls++; done(request.annotation("Mo-Fr")) }))
            assertEquals(index, calls)
        }
        assertEquals(TrafficSignRecognitionState.CONFIRMED, harness.observer.outputs.last().event.state)
        assertEquals("Mo-Fr", harness.observer.outputs.last().ocrAnnotation?.rawText)
    }
    @Test fun cameraBackpressureDropsBusyFramesWithoutRetainingPixelsOrChangingDefaultQueue() {
        val harness=Harness()
        val drops=mutableListOf<String>()
        val first=harness.frame("executing",capturedAtNanos=0)
        assertTrue(harness.orchestrator.submit(first,retainWhileBusy=false,onBackpressureDrop=drops::add))
        for (index in 1..30) {
            harness.clockNanos=index*20_000_000L
            val busy=harness.frame("busy-$index",capturedAtNanos=harness.clockNanos)
            assertFalse(harness.orchestrator.submit(busy,retainWhileBusy=false,onBackpressureDrop=drops::add))
            assertEquals(1,busy.releaseCount)
            assertEquals(listOf("executing"),harness.backend.activeFrameIds())
        }
        assertEquals(List(30) { "inference_busy" },drops)
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        assertEquals(1,first.releaseCount)
        assertTrue(harness.backend.activeFrameIds().isEmpty())
        harness.clockNanos=700_000_000L
        val fresh=harness.frame("fresh-after-inference",capturedAtNanos=harness.clockNanos)
        assertTrue(harness.orchestrator.submit(fresh,retainWhileBusy=false,onBackpressureDrop=drops::add))
        assertEquals(listOf("fresh-after-inference"),harness.backend.activeFrameIds())
        // Non-CameraX sources still retain the latest pending frame.
        harness.clockNanos=1_300_000_000L
        val pending=harness.frame("generic-pending",capturedAtNanos=harness.clockNanos)
        assertTrue(harness.orchestrator.submit(pending))
        assertEquals(0,pending.releaseCount)
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        assertEquals(listOf("generic-pending"),harness.backend.activeFrameIds())
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        assertEquals(1,pending.releaseCount)
        harness.orchestrator.close()
        assertEquals(1,fresh.releaseCount)
    }

    @Test fun cameraBackpressureStillReconcilesContextAndReleasesThrottlePausedAndClosedFramesOnce() {
        val harness=Harness()
        val drops=mutableListOf<String>()
        val first=harness.frame("executing",capturedAtNanos=0)
        harness.orchestrator.submit(first,retainWhileBusy=false,onBackpressureDrop=drops::add)
        harness.contextGeneration=1
        harness.clockNanos=100_000_000L
        val changed=harness.frame("new-context-busy",capturedAtNanos=harness.clockNanos)
        harness.orchestrator.submit(changed,retainWhileBusy=false,onBackpressureDrop=drops::add)
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertFalse(harness.observer.outputs.single().contextIsCurrent)
        assertEquals(1,changed.releaseCount)
        val throttled=harness.frame("throttled",capturedAtNanos=harness.clockNanos)
        harness.orchestrator.submit(throttled,retainWhileBusy=false,onBackpressureDrop=drops::add)
        assertEquals(1,throttled.releaseCount)
        harness.clockNanos=600_000_000L
        harness.conditions=TrafficSignAnalysisConditions(thermalPressure=TrafficSignThermalPressure.CRITICAL)
        val paused=harness.frame("thermal",capturedAtNanos=harness.clockNanos)
        harness.orchestrator.submit(paused,retainWhileBusy=false,onBackpressureDrop=drops::add)
        assertEquals(1,paused.releaseCount)
        assertEquals(listOf("inference_busy","cadence_or_pause","cadence_or_pause"),drops)
        harness.orchestrator.tick()
        assertTrue(harness.backend.activeFrameIds().isEmpty())
        harness.orchestrator.close()
        val closed=harness.frame("closed",capturedAtNanos=harness.clockNanos)
        assertFalse(harness.orchestrator.submit(closed,retainWhileBusy=false,onBackpressureDrop=drops::add))
        assertEquals(1,closed.releaseCount)
        assertEquals(1,first.releaseCount)
    }

    @Test fun unavailableModelInvalidatesOnlyItsCurrentPreparedScope() {
        for (scopeChanges in listOf(false, true)) {
            var visible = false
            var invalidations = 0
            val harness = Harness(pathPreparer = { _, context -> context.publishIfCurrent { visible = true } },
                pathInvalidated = { visible = false; invalidations++ })
            val frame = harness.frame("model-failure", capturedAtNanos = 0)
            harness.orchestrator.submit(frame)
            assertTrue(visible)
            if (scopeChanges) harness.orchestrator.reconcileContext(harness.context, 1)
            harness.backend.completeNext(TrafficSignBackendResult.Unavailable("test failure"))
            assertFalse(visible)
            // A scope reset invalidates once; the old backend failure must not clear again.
            assertEquals(1, invalidations)
            assertEquals(1, frame.releaseCount)
        }
    }

    @Test fun admittedFramePreparationPrecedesModelAndReleaseAndCarriesExactScope() {
        val order = mutableListOf<String>()
        var preparedScope: TSRApplicabilityScope? = null
        val harness = Harness(pathPreparer = { frame, context ->
            assertEquals(0, frame.releaseCount)
            preparedScope = context.scope
            order += "prepare:${frame.frameId}"
            assertTrue(context.publishIfCurrent { order += "publish:${frame.frameId}" })
        }, pathEvaluator = { frame, diagnostic ->
            assertEquals(preparedScope, diagnostic.batch.scope)
            order += "associate:${frame.frameId}"
            "{}"
        })
        harness.backend.onModelStart = { order += "model:${it.frameId}" }
        val first = harness.frame("first", capturedAtNanos = 0)
        assertTrue(harness.orchestrator.submit(first))
        assertEquals(listOf("prepare:first", "publish:first", "model:first"), order)
        assertEquals(0, first.releaseCount)
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertEquals(listOf("prepare:first", "publish:first", "model:first", "associate:first"), order)
        assertEquals(1, first.releaseCount)
    }

    @Test fun stalePreparationGuardCannotPublishAfterContextChangeOrClose() {
        for (close in listOf(false, true)) {
            var guard: (((() -> Unit) -> Boolean))? = null
            var invalidations = 0
            val harness = Harness(pathPreparer = { _, context -> guard = context.publishIfCurrent },
                pathInvalidated = { invalidations++ })
            val frame = harness.frame("stale", capturedAtNanos = 0)
            harness.orchestrator.submit(frame)
            if (close) harness.orchestrator.close() else
                harness.orchestrator.reconcileContext(harness.context, 1)
            var published = false
            assertFalse(requireNotNull(guard) { "preparation must run before model" }.invoke { published = true })
            assertFalse(published)
            assertTrue(invalidations > 0)
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
            assertEquals(1, frame.releaseCount)
        }
    }

    @Test fun optionalPreparationFailureCannotSkipTsrOrLeakTheFrame() {
        var invalidations = 0
        val harness = Harness(pathPreparer = { _, _ -> error("lane preprocessing failed") },
            pathInvalidated = { invalidations++ })
        val frame = harness.frame("failed-preparation", capturedAtNanos = 0)
        assertTrue(harness.orchestrator.submit(frame))
        assertEquals(listOf("failed-preparation"), harness.backend.activeFrameIds())
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertEquals(1, frame.releaseCount)
        assertEquals(1, harness.observer.outputs.size)
        assertEquals(1, invalidations)
        assertNull(harness.observer.outputs.single().backendFailureReason)
    }

    @Test
    fun optionalPathEvaluatorReadsTheOwnedFrameBeforeExactlyOneRelease() {
        val releaseCountsAtEvaluation = mutableListOf<Int>()
        val evaluatedIds = mutableListOf<String>()
        val shadow = "{\"mode\":\"shadow\",\"classification\":\"other_path\"}"
        val harness = Harness(pathEvaluator = { frame, diagnostic ->
            releaseCountsAtEvaluation += frame.releaseCount
            evaluatedIds += diagnostic.batch.frameId
            shadow
        })
        val frame = harness.frame("path-owned", capturedAtNanos = 0)
        assertTrue(harness.orchestrator.submit(frame))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))

        assertEquals(listOf(0), releaseCountsAtEvaluation)
        assertEquals(listOf("path-owned"), evaluatedIds)
        assertEquals(1, frame.releaseCount)
        assertEquals(shadow, harness.observer.outputs.single().roadPathDiagnostic)
        harness.orchestrator.close()
        assertEquals(1, frame.releaseCount)
    }

    @Test
    fun optionalPathFailurePreservesVisualOutputReleasesFrameAndContinuesInference() {
        val baseline = Harness()
        val releaseCountsAtEvaluation = mutableListOf<Int>()
        val failing = Harness(pathEvaluator = { frame, _ ->
            releaseCountsAtEvaluation += frame.releaseCount
            throw IllegalStateException("experimental path failure")
        })
        for (harness in listOf(baseline, failing)) {
            repeat(2) { index ->
                harness.clockNanos = index * 500_000_000L
                val frame = harness.frame("path-failure-$index", capturedAtNanos = harness.clockNanos)
                assertTrue(harness.orchestrator.submit(frame))
                harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
                assertEquals(1, frame.releaseCount)
            }
        }
        assertEquals(listOf(0, 0), releaseCountsAtEvaluation)
        // Independent fusion instances intentionally generate different UUID track identities.
        // Compare every other field, and require stable non-null identity within each run.
        for (harness in listOf(baseline, failing)) {
            val ids = harness.observer.outputs.mapNotNull { it.event.candidate?.trackId }
            assertEquals(2, ids.size); assertEquals(1, ids.distinct().size)
        }
        assertEquals(baseline.observer.outputs.map { it.copy(event = withoutRandomFusionIdentity(it.event)) },
            failing.observer.outputs.map { it.copy(event = withoutRandomFusionIdentity(it.event)) })
        assertTrue(failing.observer.outputs.all { it.roadPathDiagnostic == null })
        assertTrue(failing.backend.activeFrameIds().isEmpty())
    }

    @Test
    fun shadowOtherPathDiagnosticCannotSuppressVisualConfirmationOrPassageAuthority() {
        val baseline = Harness()
        val shadow = Harness(pathEvaluator = { _, _ ->
            "{\"mode\":\"shadow\",\"classification\":\"other_path\",\"displayEligible\":false,\"passageEligible\":false}"
        })
        for (harness in listOf(baseline, shadow)) {
            repeat(5) { index ->
                harness.clockNanos = index * 500_000_000L
                val frame = harness.frame("shadow-control-$index", capturedAtNanos = harness.clockNanos)
                assertTrue(harness.orchestrator.submit(frame))
                harness.backend.completeNext(TrafficSignBackendResult.Recognition(if (index < 3) detection() else null))
                assertEquals(1, frame.releaseCount)
            }
        }
        for (harness in listOf(baseline, shadow)) {
            val ids = harness.observer.outputs.mapNotNull { it.event.candidate?.trackId }
            assertEquals(3, ids.size); assertEquals(1, ids.distinct().size)
        }
        assertEquals(baseline.observer.outputs.map { withoutRandomFusionIdentity(it.event) },
            shadow.observer.outputs.map { withoutRandomFusionIdentity(it.event) })
        assertEquals(baseline.observer.outputs.map { it.displayObservation }, shadow.observer.outputs.map { it.displayObservation })
        assertEquals(30, shadow.observer.outputs.last().passageEvent?.resolution?.speedKmh)
        assertEquals(baseline.orchestrator.speedOverride()?.speedKmh, shadow.orchestrator.speedOverride()?.speedKmh)
        assertTrue(shadow.observer.outputs.all { it.roadPathDiagnostic != null })
    }

    @Test
    fun frameTimeRoadContextSurvivesAsynchronousLiveAndStillInference() {
        val harness = Harness()
        val acceptedContext = context(
            wayId = "way-accepted",
            latitude = 49.0069,
            longitude = 8.4037,
            heading = 87.5,
            direction = TrafficSignTravelDirection.FORWARD,
            signature = signature("bundle-a", "local-a"),
        )
        harness.context = acceptedContext
        val live = harness.frame("live-1", TrafficSignInputSource.LIVE_FRAME, capturedAtNanos = 0L)

        assertTrue(harness.orchestrator.submit(live))
        assertEquals(listOf("live-1"), harness.backend.activeFrameIds())

        // Navigation moves while inference is still outstanding. The event
        // must retain the coherent snapshot taken when live-1 was accepted.
        harness.context = context(
            wayId = "way-later",
            latitude = 50.0,
            longitude = 9.0,
            heading = 240.0,
            direction = TrafficSignTravelDirection.REVERSE,
            signature = signature("bundle-a", "local-a"),
        )
        harness.clockNanos = 40_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))

        val liveEvent = harness.observer.outputs.single().event
        assertEquals(acceptedContext, liveEvent.roadContext)
        assertEquals("way-accepted", liveEvent.roadContext?.wayId)
        assertEquals(49.0069, liveEvent.roadContext?.latitude ?: 0.0, 0.0)
        assertEquals(8.4037, liveEvent.roadContext?.longitude ?: 0.0, 0.0)
        assertEquals(87.5, liveEvent.roadContext?.headingDegrees ?: 0.0, 0.0)
        assertEquals(TrafficSignTravelDirection.FORWARD, liveEvent.roadContext?.travelDirection)
        assertEquals(TrafficSignInputSource.LIVE_FRAME, liveEvent.source)
        assertEquals(1, live.releaseCount)

        harness.clockNanos = 500_000_000L
        val still = harness.frame("still-1", TrafficSignInputSource.CAMERA_STILL, capturedAtNanos = 500_000_000L)
        assertTrue(harness.orchestrator.submit(still))
        harness.clockNanos = 530_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))

        assertEquals(TrafficSignInputSource.CAMERA_STILL, harness.observer.outputs.last().event.source)
        assertEquals(harness.context, harness.observer.outputs.last().event.roadContext)
        assertEquals(1, still.releaseCount)
    }

    @Test
    fun oneInferenceRunsWhileOnlyTheLatestPendingFrameIsRetained() {
        val harness = Harness()
        val first = harness.frame("first", capturedAtNanos = 0L)
        val replaced = harness.frame("replaced", capturedAtNanos = 100_000_000L)
        val latest = harness.frame("latest", capturedAtNanos = 200_000_000L)

        assertTrue(harness.orchestrator.submit(first))
        harness.clockNanos = 100_000_000L
        assertTrue(harness.orchestrator.submit(replaced))
        harness.clockNanos = 200_000_000L
        assertTrue(harness.orchestrator.submit(latest))

        assertEquals(listOf("first"), harness.backend.activeFrameIds())
        assertEquals(1, replaced.releaseCount)
        assertEquals(0, latest.releaseCount)

        harness.clockNanos = 600_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertEquals(listOf("latest"), harness.backend.activeFrameIds())
        assertEquals(1, first.releaseCount)

        harness.clockNanos = 640_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertEquals(1, latest.releaseCount)
        assertEquals(2, harness.observer.outputs.size)
        assertEquals(
            listOf(
                Instant.parse("2026-09-01T10:00:00Z"),
                Instant.parse("2026-09-01T10:00:00.200Z"),
            ),
            harness.observer.outputs.map { it.event.frameTimestampUtc },
        )
    }

    @Test
    fun confirmedDetectionOverridesBothSourcesUntilSourceSignatureChanges() {
        val harness = Harness()
        val source = signature("bundle-current-way", "local-current-way")
        harness.context = context(
            wayId = "4711",
            latitude = 49.0123,
            longitude = 8.4567,
            heading = 92.0,
            direction = TrafficSignTravelDirection.FORWARD,
            signature = source,
        )

        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(
                harness.orchestrator.submit(
                    harness.frame("confirmation-$index", capturedAtNanos = harness.clockNanos),
                ),
            )
            harness.clockNanos += 35_000_000L
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }

        val confirmed = harness.observer.outputs.last()
        assertEquals(TrafficSignRecognitionState.CONFIRMED, confirmed.event.state)
        assertEquals("4711", confirmed.event.roadContext?.wayId)
        // The second confirming frame is now sufficient for live presentation;
        // passage finalization still happens later for durable persistence.
        assertEquals(30, confirmed.speedOverride?.speedKmh)
        assertNull(confirmed.passageEvent)
        harness.clockNanos = 1_500_000_000L
        harness.orchestrator.submit(harness.frame("passed", capturedAtNanos = harness.clockNanos))
        harness.clockNanos += 35_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        harness.clockNanos = 2_000_000_000L
        harness.orchestrator.submit(harness.frame("passed-confirmed", capturedAtNanos = harness.clockNanos))
        harness.clockNanos += 35_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        assertEquals(30, harness.observer.outputs.last().passageEvent?.resolution?.speedKmh)
        assertEquals(30, harness.observer.outputs.last().speedOverride?.speedKmh)
        assertEquals(30, harness.orchestrator.effectiveSpeedKmh(localCorrectionKmh = 50, bundledMapKmh = 70))

        val retained = harness.orchestrator.speedOverride()
        harness.orchestrator.reconcileSource(source.copy(), harness.contextGeneration)
        assertSame(retained, harness.orchestrator.speedOverride())
        assertEquals(30, harness.orchestrator.effectiveSpeedKmh(localCorrectionKmh = 50, bundledMapKmh = 70))

        harness.contextGeneration += 1
        harness.orchestrator.reconcileSource(
            signature("bundle-next-way", "local-next-way"),
            harness.contextGeneration,
        )
        assertNull(harness.orchestrator.speedOverride())
        assertEquals(50, harness.orchestrator.effectiveSpeedKmh(localCorrectionKmh = 50, bundledMapKmh = 70))
    }

    @Test
    fun calibratedPackNeverFallsBackToRawBackendScore() {
        val harness = Harness()
        val rawOnly = detection().copy(
            candidate = detection().candidate.copy(
                rawScore = 0.99,
                calibratedConfidence = null,
            ),
        )

        harness.orchestrator.submit(harness.frame("raw-only", capturedAtNanos = 0L))
        harness.clockNanos = 20_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(rawOnly))

        assertEquals(TrafficSignRecognitionState.NO_RECOGNITION, harness.observer.outputs.single().event.state)
        assertNull(harness.observer.outputs.single().event.candidate)
        assertNull(harness.orchestrator.speedOverride())
    }

    @Test
    fun rawScorePackCanFinalizeWithoutCalibration() {
        val basePack = fixture("de-direct-pack-v1.json").readText().let(TrafficSignModelPackJson::decode)
        val rawPack = basePack.copy(
            calibration = basePack.calibration.copy(
                kind = TrafficSignCalibrationKind.NONE,
                calibrated = false,
                runtimeOutput = TrafficSignCalibrationOutput.RAW_SCORE,
            ),
        ).also(TrafficSignModelPackValidator::requireValid)
        val harness = Harness(rawPack)
        val rawOnly = detection().copy(
            candidate = detection().candidate.copy(rawScore = 0.91, calibratedConfidence = null),
        )

        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("raw-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(rawOnly))
        }
        repeat(2) { index ->
            harness.clockNanos += 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("raw-miss-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        }

        assertEquals(TrafficSignRecognitionState.NO_RECOGNITION, harness.observer.outputs.last().event.state)
        assertEquals(30, harness.observer.outputs.last().passageEvent?.resolution?.speedKmh)
    }

    @Test
    fun stationaryContextCanArmAndFinalizeAuthoritativePassage() {
        val harness = Harness()
        // A recognized sign is authoritative even when GPS reports a
        // stationary vehicle.
        harness.context = harness.context.copy(speedMetersPerSecond = 0.0)
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            harness.orchestrator.submit(harness.frame("stationary-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }
        repeat(3) { index ->
            harness.clockNanos += 500_000_000L
            harness.orchestrator.submit(harness.frame("stationary-miss-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        }

        assertTrue(harness.observer.outputs.any { it.passageEvent?.resolution?.speedKmh == 30 })
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)
    }

    @Test
    fun stationaryLossCanFinalizeAPreviouslyArmedMovingTrack() {
        val harness = Harness()
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            harness.orchestrator.submit(harness.frame("moving-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }
        harness.context = harness.context.copy(speedMetersPerSecond = 0.0)
        repeat(3) { index ->
            harness.clockNanos += 500_000_000L
            harness.orchestrator.submit(harness.frame("stopped-loss-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        }
        assertTrue(harness.observer.outputs.any { it.passageEvent?.resolution?.speedKmh == 30 })
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)
    }

    @Test
    fun recognizedCandidateEnablesTenFpsBurstThenReturnsToSpeedCadence() {
        val harness = Harness()
        harness.orchestrator.submit(harness.frame("candidate", capturedAtNanos = 0L))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        harness.clockNanos = 100_000_000L
        harness.orchestrator.submit(harness.frame("burst", capturedAtNanos = harness.clockNanos))
        assertEquals(listOf("burst"), harness.backend.activeFrameIds())
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        harness.clockNanos = 1_500_000_000L
        harness.orchestrator.submit(harness.frame("baseline", capturedAtNanos = harness.clockNanos))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        harness.clockNanos = 1_600_000_000L
        val throttled = harness.frame("throttled", capturedAtNanos = harness.clockNanos)
        harness.orchestrator.submit(throttled)
        assertTrue(harness.backend.activeFrameIds().isEmpty())
        assertEquals(1, throttled.releaseCount)
        harness.clockNanos = 2_000_000_000L
        harness.orchestrator.submit(harness.frame("next-due", capturedAtNanos = harness.clockNanos))
        assertEquals(listOf("next-due"), harness.backend.activeFrameIds())
    }

    @Test
    fun fastInferenceKeepsCameraFramesFlowingWithoutAnExternalTick() {
        val harness = Harness()
        var previousFrame: FakeFrame? = null
        repeat(61) { index ->
            // KEEP_ONLY_LATEST supplies another analyzer frame only after the
            // previous ImageProxy closes, including a cadence-rejected frame.
            previousFrame?.let { assertEquals("Camera frame $index is blocked", 1, it.releaseCount) }
            harness.clockNanos = index * 50_000_000L
            val frame = harness.frame("camera-$index", capturedAtNanos = harness.clockNanos)
            harness.orchestrator.submit(frame)
            if (harness.backend.activeFrameIds().isNotEmpty()) {
                harness.clockNanos += 10_000_000L
                harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
            }
            previousFrame = frame
        }
        assertEquals(7, harness.observer.outputs.size)
        assertEquals(1, previousFrame?.releaseCount)
    }

    @Test
    fun threeConsecutiveFailuresStopInferenceButSuccessResetsTheBudget() {
        val harness = Harness()
        fun submit(id: String, result: TrafficSignBackendResult) {
            harness.clockNanos += 500_000_000L
            harness.orchestrator.submit(harness.frame(id, capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(result)
        }
        repeat(2) { submit("transient-$it", TrafficSignBackendResult.Unavailable("transient")) }
        submit("recovered", TrafficSignBackendResult.Recognition(null))
        repeat(2) { submit("retry-$it", TrafficSignBackendResult.Unavailable("failed")) }
        assertTrue(harness.observer.outputs.none { it.terminalBackendFailure })
        submit("terminal", TrafficSignBackendResult.Unavailable("failed"))
        assertTrue(harness.observer.outputs.last().terminalBackendFailure)
        val rejected = harness.frame("after-terminal", capturedAtNanos = harness.clockNanos + 500_000_000L)
        assertFalse(harness.orchestrator.submit(rejected))
        assertEquals(1, rejected.releaseCount)
        assertTrue(harness.backend.activeFrameIds().isEmpty())
    }

    @Test
    fun failureFromInvalidatedGenerationCannotStopTheNewRuntimeScope() {
        val harness = Harness()
        repeat(2) { index ->
            harness.clockNanos += 500_000_000L
            harness.orchestrator.submit(harness.frame("error-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Unavailable("transient"))
        }
        harness.clockNanos += 500_000_000L
        harness.orchestrator.submit(harness.frame("old-scope", capturedAtNanos = harness.clockNanos))
        harness.contextGeneration += 1
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)
        harness.backend.completeNext(TrafficSignBackendResult.Unavailable("stale"))
        assertFalse(harness.observer.outputs.last().terminalBackendFailure)
        harness.clockNanos += 500_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("new-scope", capturedAtNanos = harness.clockNanos)))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
    }

    @Test
    fun delayedResultFromAnOlderSourceCannotOverrideTheNewSource() {
        val harness = Harness()
        harness.context = context(signature = signature("bundle-old", null))
        val old = harness.frame("old", capturedAtNanos = 0L)
        harness.orchestrator.submit(old)

        harness.contextGeneration += 1
        harness.orchestrator.reconcileSource(
            signature("bundle-new", null),
            harness.contextGeneration,
        )
        harness.clockNanos = 25_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))

        val output = harness.observer.outputs.single()
        assertEquals(TrafficSignRecognitionState.NO_RECOGNITION, output.event.state)
        assertEquals("bundle-old", output.event.roadContext?.sourceSignature?.osmRevision)
        assertNull(output.speedOverride)
        assertEquals(1, old.releaseCount)
    }

    @Test
    fun inFlightResultCannotAdoptRelationsFromALaterUnrelatedSameGenerationContext() {
        val harness = Harness()
        harness.context = context(wayId = "way-x").copy(
            routeRelationGroupIds = setOf(1L),
            sourceRelationIds = setOf(9_001L),
        )
        val oldFrame = harness.frame("old-way-x", capturedAtNanos = 0L)
        assertTrue(harness.orchestrator.submit(oldFrame))

        // Map matching leaves relation 1 without advancing the TSR setting
        // generation. The accepted X frame must retain its own {1} scope and
        // reset epoch rather than validating against Z's replacement {2}.
        harness.context = context(wayId = "way-z").copy(
            routeRelationGroupIds = setOf(2L),
            sourceRelationIds = setOf(9_002L),
        )
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)
        harness.clockNanos = 25_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))

        val staleOutput = harness.observer.outputs.single()
        assertEquals(TrafficSignRecognitionState.NO_RECOGNITION, staleOutput.event.state)
        assertNull(staleOutput.event.candidate)
        assertNull(staleOutput.passageEvent)
        assertNull(harness.orchestrator.speedOverride())

        harness.clockNanos = 500_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("missing-way-z", capturedAtNanos = harness.clockNanos)))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null, strongPassGeometry = true))
        assertNull(harness.observer.outputs.last().passageEvent)
        assertEquals(1, oldFrame.releaseCount)
    }

    @Test
    fun sameRoadFixRetainsOverrideButWayOrDirectionChangeClearsIt() {
        val harness = Harness()
        val source = signature("bundle-v1|way:4711|direction:forward", "local-v1")
        harness.context = context(
            wayId = "4711",
            direction = TrafficSignTravelDirection.FORWARD,
            signature = source,
        )
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            harness.orchestrator.submit(
                harness.frame("confirm-$index", capturedAtNanos = harness.clockNanos),
            )
            harness.clockNanos += 20_000_000L
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }
        harness.clockNanos = 1_500_000_000L
        harness.orchestrator.submit(harness.frame("confirm-passed", capturedAtNanos = harness.clockNanos))
        harness.clockNanos += 20_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        harness.clockNanos = 2_000_000_000L
        harness.orchestrator.submit(harness.frame("confirm-passed-confirmed", capturedAtNanos = harness.clockNanos))
        harness.clockNanos += 20_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        val confirmed = requireNotNull(harness.orchestrator.speedOverride())

        harness.orchestrator.reconcileContext(
            harness.context.copy(latitude = 49.01, longitude = 8.41, headingDegrees = 91.0),
            harness.contextGeneration,
        )
        assertSame(confirmed, harness.orchestrator.speedOverride())

        harness.contextGeneration += 1
        harness.orchestrator.reconcileContext(
            harness.context.copy(
                headingDegrees = 271.0,
                travelDirection = TrafficSignTravelDirection.REVERSE,
            ),
            harness.contextGeneration,
        )
        assertNull(harness.orchestrator.speedOverride())
        assertEquals(50, harness.orchestrator.effectiveSpeedKmh(50, 70))
    }

    @Test
    fun delayedResultFromPreviousDirectionIsRejectedEvenWithEqualSourceSignature() {
        val harness = Harness()
        val source = signature("bundle-v1", "local-v1")
        harness.context = context(
            wayId = "4711",
            heading = 90.0,
            direction = TrafficSignTravelDirection.FORWARD,
            signature = source,
        )
        harness.orchestrator.submit(harness.frame("forward", capturedAtNanos = 0L))

        harness.context = harness.context.copy(
            headingDegrees = 270.0,
            travelDirection = TrafficSignTravelDirection.REVERSE,
        )
        harness.contextGeneration += 1
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)
        harness.clockNanos = 25_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))

        val output = harness.observer.outputs.single()
        assertEquals(TrafficSignRecognitionState.NO_RECOGNITION, output.event.state)
        assertEquals(TrafficSignTravelDirection.FORWARD, output.event.roadContext?.travelDirection)
        assertNull(output.speedOverride)
    }

    @Test
    fun unknownToKnownDirectionOnSameWayDoesNotDiscardArmedPassage() {
        val harness = Harness()
        harness.context = context(direction = TrafficSignTravelDirection.UNKNOWN)
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            harness.orchestrator.submit(harness.frame("unknown-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }

        harness.context = harness.context.copy(travelDirection = TrafficSignTravelDirection.FORWARD)
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)
        repeat(2) { index ->
            harness.clockNanos += 500_000_000L
            harness.orchestrator.submit(harness.frame("known-miss-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        }

        assertEquals(30, harness.observer.outputs.last().passageEvent?.resolution?.speedKmh)
    }

    @Test
    fun unknownDirectionGapCannotHideSameWayReversalOfArmedTrack() {
        val harness = Harness()
        val highConfidence = detection().let { detection ->
            detection.copy(candidate = detection.candidate.copy(rawScore = 0.98, calibratedConfidence = 0.98))
        }
        harness.context = context(
            wayId = "4711",
            direction = TrafficSignTravelDirection.FORWARD,
        )
        repeat(2) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("forward-seen-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(highConfidence))
        }

        harness.context = harness.context.copy(
            headingDegrees = 100.0,
            travelDirection = TrafficSignTravelDirection.UNKNOWN,
        )
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)
        harness.context = harness.context.copy(
            headingDegrees = 270.0,
            travelDirection = TrafficSignTravelDirection.REVERSE,
        )
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)

        harness.clockNanos = 1_000_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("reverse-missing", capturedAtNanos = harness.clockNanos)))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null, strongPassGeometry = true))

        assertTrue(harness.observer.outputs.none { it.passageEvent != null })
        assertNull(harness.orchestrator.speedOverride())
    }

    @Test
    fun noMatchAcquisitionAdoptsFirstMatchedScopeAndPassesOnRelatedWay() {
        val harness = Harness()
        val highConfidence = detection().let { detection ->
            detection.copy(
                candidate = detection.candidate.copy(
                    rawScore = 0.99,
                    calibratedConfidence = 0.99,
                ),
            )
        }
        harness.context = context(wayId = "unused").copy(
            wayId = null,
            routeRelationGroupIds = emptySet(),
            sourceRelationIds = emptySet(),
            matchedWayStable = false,
        )
        harness.orchestrator.submit(harness.frame("visible-no-match", capturedAtNanos = 0L))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(highConfidence))

        harness.clockNanos = 500_000_000L
        harness.context = context(wayId = "way-b").copy(
            routeRelationGroupIds = setOf(7L),
            sourceRelationIds = setOf(70L),
        )
        harness.orchestrator.submit(harness.frame("visible-way-b", capturedAtNanos = harness.clockNanos))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(highConfidence))

        harness.clockNanos = 1_000_000_000L
        harness.context = context(wayId = "way-c").copy(
            routeRelationGroupIds = setOf(7L),
            sourceRelationIds = setOf(70L),
        )
        harness.orchestrator.submit(harness.frame("missing-way-c", capturedAtNanos = harness.clockNanos))
        harness.backend.completeNext(
            TrafficSignBackendResult.Recognition(
                detection = null,
                strongPassGeometry = true,
            ),
        )

        val passage = requireNotNull(harness.observer.outputs.last().passageEvent)
        assertEquals("way-b", passage.firstSeenContext?.wayId)
        assertEquals(setOf(7L), passage.initialRouteRelationGroupIds)
        assertEquals(setOf(7L), passage.eligibleRouteRelationGroupIds)
        assertEquals("way-c", passage.activationContext?.wayId)
        assertEquals(30, passage.resolution.speedKmh)
    }

    @Test
    fun promotedAdjacentTrackUsesItsOwnRecognitionScopeInsteadOfPriorTracksIntersection() {
        val harness = Harness()
        fun scopedContext(wayId: String, groups: Set<Long>) = context(wayId = wayId).copy(
            routeRelationGroupIds = groups,
            sourceRelationIds = groups.map { it + 9_000L }.toSet(),
        )
        fun highConfidenceDetection(speedKmh: Int): TrafficSignDetection = detection().let { detection ->
            detection.copy(
                candidate = detection.candidate.copy(
                    rawClassId = "speed_limit_$speedKmh",
                    rawLabel = "Maximum speed $speedKmh",
                    semantic = TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, speedKmh, "km/h"),
                    rawScore = 0.98,
                    calibratedConfidence = 0.98,
                ),
            )
        }
        fun submitRecognition(frameId: String, atNanos: Long, speedKmh: Int) {
            harness.clockNanos = atNanos
            assertTrue(harness.orchestrator.submit(harness.frame(frameId, capturedAtNanos = atNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(highConfidenceDetection(speedKmh)))
        }

        harness.context = scopedContext("way-x", setOf(1L))
        submitRecognition("a-x", 0L, 30)
        harness.context = scopedContext("way-y", setOf(1L, 2L))
        submitRecognition("a-y", 500_000_000L, 30)

        // B is a different supported sign. Its first Y frame counts as loss
        // for A while B starts an independent queued track rooted in {1,2}.
        submitRecognition("b-y-1", 1_000_000_000L, 50)
        submitRecognition("b-y-2", 1_500_000_000L, 50)
        val firstPassage = requireNotNull(harness.observer.outputs.last().passageEvent)
        assertEquals(30, firstPassage.action.valueKmh)
        assertEquals(setOf(1L), firstPassage.eligibleRouteRelationGroupIds)

        // Losing B on Z/{2} must use B's {1,2} origin, not A's {1} scope.
        harness.context = scopedContext("way-z", setOf(2L))
        harness.clockNanos = 2_000_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("b-missing-z", capturedAtNanos = harness.clockNanos)))
        harness.backend.completeNext(
            TrafficSignBackendResult.Recognition(
                detection = null,
                strongPassGeometry = true,
            ),
        )

        val promotedPassage = requireNotNull(harness.observer.outputs.last().passageEvent)
        assertEquals(50, promotedPassage.action.valueKmh)
        assertEquals("way-y", promotedPassage.firstSeenContext?.wayId)
        assertEquals(setOf(1L, 2L), promotedPassage.initialRouteRelationGroupIds)
        assertEquals(setOf(2L), promotedPassage.eligibleRouteRelationGroupIds)
        assertEquals("way-z", promotedPassage.activationContext?.wayId)
    }

    @Test
    fun queuedAdjacentTrackSurvivesOwnRelationBeforeOldTrackFinishesDebounce() {
        val harness = Harness()
        fun scopedContext(wayId: String, groups: Set<Long>) = context(wayId = wayId).copy(
            routeRelationGroupIds = groups,
            sourceRelationIds = groups.map { it + 9_000L }.toSet(),
        )
        fun recognized(speedKmh: Int) = detection().let { detection ->
            detection.copy(
                candidate = detection.candidate.copy(
                    rawClassId = "speed_limit_$speedKmh",
                    rawLabel = "Maximum speed $speedKmh",
                    semantic = TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, speedKmh, "km/h"),
                    rawScore = 0.98,
                    calibratedConfidence = 0.98,
                ),
            )
        }
        fun submit(frameId: String, nanos: Long, speedKmh: Int) {
            harness.clockNanos = nanos
            assertTrue(harness.orchestrator.submit(harness.frame(frameId, capturedAtNanos = nanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(recognized(speedKmh)))
        }

        harness.context = scopedContext("way-x", setOf(1L))
        submit("a-x-1", 0L, 30)
        submit("a-x-2", 500_000_000L, 30)
        harness.context = scopedContext("way-y", setOf(1L, 2L))
        submit("b-y-1", 1_000_000_000L, 50)
        assertTrue(harness.observer.outputs.none { it.passageEvent != null })

        // A is still one negative short of committing. Moving onto relation 2
        // drops A but promotes B using B's independent {1,2} origin.
        harness.context = scopedContext("way-z", setOf(2L))
        submit("b-z-2", 1_500_000_000L, 50)
        harness.clockNanos = 2_000_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("b-missing-z", capturedAtNanos = harness.clockNanos)))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null, strongPassGeometry = true))

        val passages = harness.observer.outputs.mapNotNull { it.passageEvent }
        assertEquals(1, passages.size)
        assertEquals(50, passages.single().action.valueKmh)
        assertEquals("way-y", passages.single().firstSeenContext?.wayId)
        assertEquals(setOf(1L, 2L), passages.single().initialRouteRelationGroupIds)
        assertEquals(setOf(2L), passages.single().eligibleRouteRelationGroupIds)
        assertEquals("way-z", passages.single().activationContext?.wayId)
    }

    @Test
    fun firstStableRematchAfterNoMatchMustBelongToKnownTracksFrozenScope() {
        val harness = Harness()
        fun scopedContext(wayId: String, groups: Set<Long>) = context(wayId = wayId).copy(
            routeRelationGroupIds = groups,
            sourceRelationIds = groups.map { it + 9_000L }.toSet(),
        )
        val highConfidence = detection().let { detection ->
            detection.copy(candidate = detection.candidate.copy(rawScore = 0.98, calibratedConfidence = 0.98))
        }
        harness.context = scopedContext("way-x", setOf(1L))
        repeat(2) { index ->
            harness.clockNanos = index * 500_000_000L
            assertTrue(harness.orchestrator.submit(harness.frame("x-seen-$index", capturedAtNanos = harness.clockNanos)))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(highConfidence))
        }

        harness.context = harness.context.copy(
            wayId = null,
            routeRelationGroupIds = emptySet(),
            sourceRelationIds = emptySet(),
            matchedWayStable = false,
        )
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)

        harness.context = scopedContext("way-z", setOf(2L))
        harness.orchestrator.reconcileContext(harness.context, harness.contextGeneration)
        harness.clockNanos = 1_000_000_000L
        assertTrue(harness.orchestrator.submit(harness.frame("z-missing", capturedAtNanos = harness.clockNanos)))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null, strongPassGeometry = true))

        assertTrue(harness.observer.outputs.none { it.passageEvent != null })
        assertNull(harness.orchestrator.speedOverride())
    }

    @Test
    fun staleSnapshotCannotRollBackAnExplicitlyReconciledContextGeneration() {
        val harness = Harness()
        val nextSource = signature("bundle-v2", "local-v2")
        harness.orchestrator.reconcileSource(nextSource, contextGeneration = 1L)
        val staleFrame = harness.frame("stale-context", capturedAtNanos = 0L)

        assertEquals(false, harness.orchestrator.submit(staleFrame))
        assertEquals(1, staleFrame.releaseCount)
        assertTrue(harness.backend.activeFrameIds().isEmpty())
        assertNull(harness.orchestrator.speedOverride())
    }

    @Test
    fun closePublishesRemovalOfTheSessionScopedOverride() {
        val harness = Harness()
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            harness.orchestrator.submit(
                harness.frame("close-$index", capturedAtNanos = harness.clockNanos),
            )
            harness.clockNanos += 20_000_000L
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }
        harness.clockNanos = 1_500_000_000L
        harness.orchestrator.submit(harness.frame("close-passed", capturedAtNanos = harness.clockNanos))
        harness.clockNanos += 20_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        harness.clockNanos = 2_000_000_000L
        harness.orchestrator.submit(harness.frame("close-passed-confirmed", capturedAtNanos = harness.clockNanos))
        harness.clockNanos += 20_000_000L
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(null))
        assertEquals(30, harness.orchestrator.speedOverride()?.speedKmh)

        harness.orchestrator.close()

        assertNull(harness.orchestrator.speedOverride())
        assertNull(harness.observer.overrideChanges.last())
        assertEquals(50, harness.orchestrator.effectiveSpeedKmh(50, 70))
    }

    @Test
    fun displayStreamUsesOtherProposalWithoutChangingSpeedAndRejectsStaleGeneration() {
        val harness = Harness()
        val speed = detection()
        val stop = speed.copy(candidate = speed.candidate.copy(rawClassId = "stop", rawLabel = "Stop",
            semantic = TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN), rawScore = 0.60,
            proposalRawScore = 0.60, classifierRawScore = 0.99))
        harness.orchestrator.submit(harness.frame("both", capturedAtNanos = 0L))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(speed, displayDetections = listOf(speed, stop)))
        val output = harness.observer.outputs.single()
        assertEquals("speed_limit_30", output.event.candidate?.rawClassId)
        assertEquals("stop", output.displayObservation?.candidate?.rawClassId)
        assertEquals("drive-test", output.displayObservation?.driveSessionId)
        assertEquals(Instant.parse("2026-09-01T10:00:00Z"), output.displayObservation?.capturedAtUtc)
        assertEquals(TrafficSignInputSource.LIVE_FRAME, output.displayObservation?.source)
        val displayTrack = output.applicabilityDiagnostic?.tracks?.first { it.samples.lastOrNull()?.candidate?.candidateId == "both:1" }
        assertEquals(displayTrack?.trackId, output.displayObservation?.applicabilityDecision?.trackId)
        assertFalse("Secondary signs cannot borrow primary spatial authority",
            output.event.applicabilityDecision?.trackId == output.displayObservation?.applicabilityDecision?.trackId)
        assertEquals(false, output.displayObservation?.hasPrimaryFeedback)
        assertNull(output.passageEvent)
        assertNull(harness.orchestrator.speedOverride())

        harness.clockNanos = 500_000_000L
        harness.orchestrator.submit(harness.frame("stale", capturedAtNanos = harness.clockNanos))
        harness.orchestrator.reconcileContext(harness.context, contextGeneration = 1L)
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(stop))
        assertNull(harness.observer.outputs.last().displayObservation)
        assertNull(harness.observer.outputs.last().passageEvent)
    }

    @Test
    fun stationaryLiveFramesCanPublishPictogramsButStillFramesCannot() {
        val stationary = Harness().also { it.runtimeActivationEligible = false }
        stationary.orchestrator.submit(stationary.frame("stationary-live", capturedAtNanos = 0L))
        stationary.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertTrue(stationary.observer.outputs.single().displayObservation != null)

        val still = Harness().also { it.runtimeActivationEligible = true }
        still.orchestrator.submit(still.frame("camera-still", source = TrafficSignInputSource.CAMERA_STILL, capturedAtNanos = 0L))
        still.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        assertNull(still.observer.outputs.single().displayObservation)
    }

    @Test fun shadowExitWithholdingReselectsSurvivingMainlineAndPreservesRawLineage() {
        val harness = Harness()
        val blocked = highSideRoadDetection()
        val mainline = mainlineDetection()
        harness.mapFix = guardedMapFix("motorway", "motorway_link", 0)
        harness.orchestrator.submit(harness.frame("two-signs", capturedAtNanos = 0))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(blocked, displayDetections = listOf(blocked, mainline)))
        val output = harness.observer.outputs.single()
        assertEquals(TrafficSignRecognitionState.PROVISIONAL, output.event.state)
        assertEquals(80, output.event.candidate?.semantic?.value)
        assertNull(output.displayObservation)
        assertEquals(listOf(blocked, mainline), output.collectionDetections)
        assertEquals(30, output.annotationEvent?.candidate?.semantic?.value)
        val selectedTrack = requireNotNull(output.applicabilityDiagnostic).tracks.single { it.samples.last().candidate.candidateId == "two-signs:1" }
        assertEquals(selectedTrack.trackId, output.event.applicabilityDecision?.trackId)
        assertNull(output.passageEvent)
    }

    @Test fun allExitCandidatesWithheldNeverBecomeAnalyzedAbsenceOrPassage() {
        val harness = Harness()
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            harness.orchestrator.submit(harness.frame("before-exit-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection()))
        }
        assertEquals(TrafficSignRecognitionState.CONFIRMED, harness.observer.outputs.last().event.state)
        val priorOverride = harness.orchestrator.speedOverride()
        assertEquals(30, priorOverride?.speedKmh)
        repeat(5) { index ->
            harness.clockNanos = (index + 3) * 500_000_000L
            harness.mapFix = guardedMapFix("motorway", "motorway_link", harness.clockNanos)
            harness.orchestrator.submit(harness.frame("withheld-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(detection(), strongPassGeometry = true))
        }
        assertTrue(harness.observer.outputs.drop(3).all { it.event.state == TrafficSignRecognitionState.NO_RECOGNITION && it.event.candidate == null })
        assertTrue(harness.observer.outputs.drop(3).all { it.displayObservation == null && it.collectionDetections.size == 1 })
        assertTrue(harness.observer.outputs.none { it.passageEvent != null })
        // Withholding neither creates passage nor clears an existing valid limit.
        assertEquals(priorOverride, harness.orchestrator.speedOverride())
    }

    @Test fun shadowAccessRoadHistoryReselectsMainlineInsteadOfHigherSideRoadSign() {
        val harness = Harness()
        val mainline = mainlineDetection()
        val blocked = highSideRoadDetection()
        repeat(3) { index ->
            harness.clockNanos = index * 500_000_000L
            harness.mapFix = guardedMapFix("primary", "service", harness.clockNanos)
            harness.orchestrator.submit(harness.frame("mainline-$index", capturedAtNanos = harness.clockNanos))
            harness.backend.completeNext(TrafficSignBackendResult.Recognition(mainline))
        }
        harness.clockNanos = 1_500_000_000L
        harness.mapFix = guardedMapFix("primary", "service", harness.clockNanos)
        harness.orchestrator.submit(harness.frame("access-two-signs", capturedAtNanos = harness.clockNanos))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(blocked, displayDetections = listOf(blocked, mainline)))
        val output = harness.observer.outputs.last()
        assertEquals(80, output.event.candidate?.semantic?.value)
        assertEquals(TrafficSignRecognitionState.CONFIRMED, output.event.state)
        assertEquals(30, output.annotationEvent?.candidate?.semantic?.value)
        assertTrue(harness.observer.outputs.none { it.passageEvent != null })
    }

    @Test fun noWithholdingReselectsQualifiedFrameCandidatesAndPreservesRawLineage() {
        val harness = Harness()
        val selected = detection()
        val other = mainlineDetection().let { it.copy(candidate = it.candidate.copy(rawScore = 0.99, calibratedConfidence = 0.99)) }
        harness.orchestrator.submit(harness.frame("unchanged", capturedAtNanos = 0))
        harness.backend.completeNext(TrafficSignBackendResult.Recognition(selected, displayDetections = listOf(selected, other)))
        assertEquals(80, harness.observer.outputs.single().event.candidate?.semantic?.value)
        assertEquals(listOf(selected, other), harness.observer.outputs.single().collectionDetections)
    }

    private fun highSideRoadDetection() = detection().let { it.copy(candidate = it.candidate.copy(rawScore = 0.99, calibratedConfidence = 0.99)) }
    private fun mainlineDetection() = detection().let { it.copy(candidate = it.candidate.copy(rawClassId = "speed_limit_80",
        semantic = TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, 80, "km/h"), rawScore = 0.85, calibratedConfidence = 0.85,
        boundingBox = NormalizedTrafficSignBoundingBox(0.2, 0.15, 0.08, 0.12))) }
    private fun guardedMapFix(roadClass: String, branchClass: String, nanos: Long) = TSRMapFix(
        TSRMapGeometry("way-1", 82.0, roadClass, emptyList(),
            listOf(TSRApplicabilityCorridor("branch", 90.0, 20.0, branchClass, true, 8.0)), emptyList(), 120),
        Instant.parse("2026-09-01T10:00:00Z").toEpochMilli().toDouble() + nanos / 1_000_000.0,
        5.0, 82.0, 5.0, true)

    private class Harness(
        val pack: TrafficSignModelPack = fixture("de-direct-pack-v1.json").readText().let(TrafficSignModelPackJson::decode),
        pathEvaluator: ((FakeFrame, TSRApplicabilityDiagnostic) -> String?)? = null,
        pathPreparer: ((FakeFrame, TrafficSignPathPreparationContext) -> Unit)? = null,
        pathInvalidated: (() -> Unit)? = null,
        roadsideEvaluator: ((FakeFrame, TSRApplicabilityDiagnostic) -> List<RoadsideSignDecision>)? = null,
    ) {
        val backend = FakeBackend()
        val observer = RecordingObserver()
        var clockNanos = 0L
        var context = context()
        var contextGeneration = 0L
        var runtimeActivationEligible = true
        var conditions=TrafficSignAnalysisConditions()
        var mapFix: TSRMapFix? = null
        var phoneRoadMatch: SignCollectionPhoneRoadMatch? = null
        val orchestrator = TrafficSignRecognitionOrchestrator(
            modelPack = pack,
            runtimeArtifact = requireNotNull(pack.androidArtifact()),
            backend = backend,
            contextSnapshot = TrafficSignDetectionContextSnapshot {
                TrafficSignDetectionContextSnapshotValue(
                    context,
                    contextGeneration,
                    runtimeActivationEligible,
                    driveSessionId = "drive-test",
                    applicabilityMapFix = mapFix,
                    collectionPhoneRoadMatch = phoneRoadMatch,
                )
            },
            conditionsSnapshot = { conditions },
            monotonicClockNanos = { clockNanos },
            observer = observer,
            pathEvaluator = pathEvaluator,
            pathPreparer = pathPreparer,
            pathInvalidated = pathInvalidated,
            roadsideEvaluator = roadsideEvaluator,
        )

        fun frame(
            id: String,
            source: TrafficSignInputSource = TrafficSignInputSource.LIVE_FRAME,
            capturedAtNanos: Long,
        ) = FakeFrame(
            frameId = id,
            source = source,
            capturedAtUtc = Instant.parse("2026-09-01T10:00:00Z").plusNanos(capturedAtNanos),
            capturedAtMonotonicNanos = capturedAtNanos,
        )
    }

    private class FakeBackend : TrafficSignRecognitionBackend<FakeFrame> {
        var onModelStart: (FakeFrame) -> Unit = {}
        private val pending = ArrayDeque<Pair<FakeFrame, (TrafficSignBackendResult) -> Unit>>()

        override fun recognize(frame: FakeFrame, completion: (TrafficSignBackendResult) -> Unit) {
            onModelStart(frame)
            pending.addLast(frame to completion)
        }

        fun activeFrameIds(): List<String> = pending.map { it.first.frameId }

        fun completeNext(result: TrafficSignBackendResult) {
            val (_, completion) = pending.removeFirst()
            completion(result)
        }
    }

    private class FakeFrame(
        override val frameId: String,
        override val source: TrafficSignInputSource,
        override val capturedAtUtc: Instant,
        override val capturedAtMonotonicNanos: Long,
        override val widthPixels: Int = 960,
        override val heightPixels: Int = 540,
    ) : TrafficSignNormalizedFrameHandle {
        var releaseCount = 0
            private set

        override fun release() {
            releaseCount += 1
        }
    }

    private class RecordingObserver : TrafficSignRecognitionObserver {
        val pendingOcr = mutableListOf<TrafficSignRecognitionEvent>()
        override fun onSupplementaryTextPending(event: TrafficSignRecognitionEvent, generation: Long) { pendingOcr += event }
        val outputs = mutableListOf<TrafficSignOrchestrationOutput>()
        val overrideChanges = mutableListOf<TrafficSignSpeedOverride?>()

        override fun onRecognition(output: TrafficSignOrchestrationOutput) {
            outputs += output
        }

        override fun onSpeedOverrideChanged(current: TrafficSignSpeedOverride?) {
            overrideChanges += current
        }
    }

    private companion object {
        fun twoFramePack(): TrafficSignModelPack = fixture("de-direct-pack-v1.json").readText().let(TrafficSignModelPackJson::decode)
            .let { it.copy(thresholds = it.thresholds.copy(confirmationFrames = 2)) }

        fun withoutRandomFusionIdentity(event: TrafficSignRecognitionEvent) =
            event.copy(candidate = event.candidate?.copy(trackId = null))

        fun detection() = TrafficSignDetection(
            candidate = TrafficSignCandidate(
                rawClassId = "speed_limit_30",
                rawLabel = "Maximum speed 30",
                semantic = TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, 30, "km/h"),
                rawScore = 0.91,
                calibratedConfidence = 0.86,
                boundingBox = NormalizedTrafficSignBoundingBox(0.70, 0.15, 0.08, 0.12),
            ),
            cropQuality = 0.8,
        )

        fun context(
            wayId: String = "way-1",
            latitude: Double = 49.0,
            longitude: Double = 8.4,
            heading: Double = 82.0,
            direction: TrafficSignTravelDirection = TrafficSignTravelDirection.FORWARD,
            signature: TrafficSignRuntimeSourceSignature = signature("bundle-v1", "local-v1"),
        ) = TrafficSignDetectionContext(
            wayId = wayId,
            latitude = latitude,
            longitude = longitude,
            headingDegrees = heading,
            travelDirection = direction,
            sourceSignature = signature,
            bundleSha256 = "a".repeat(64),
            routeRelationGroupIds = setOf(1L),
            sourceRelationIds = setOf(9_001L),
            continuityCapable = true,
            traversalEpoch = 1L,
            speedMetersPerSecond = 5.0,
        )

        fun signature(osm: String, local: String?) = TrafficSignRuntimeSourceSignature(
            osmRevision = osm,
            localCorrectionRevision = local,
        )

        fun fixture(name: String): File {
            val candidates = listOf(
                File("shared/tsr/fixtures/$name"),
                File("../shared/tsr/fixtures/$name"),
                File("../../shared/tsr/fixtures/$name"),
            )
            return candidates.firstOrNull(File::exists)
                ?: error("Unable to locate shared TSR fixture $name from ${System.getProperty("user.dir")}")
        }
    }
}
