package de.youspeed.android.alpha

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TrafficSignDetectorGeometryTests {
    @Test fun rightWindowMapsBothAxesBackToFullSource() {
        val window=TrafficSignDetectorWindow(896,1024,1024,56)
        val full=window.sourceBox(NormalizedTrafficSignBoundingBox(0.0,0.0,1.0,1.0),1920,1080)
        assertEquals(896.0/1920,full.x,1e-12);assertEquals(56.0/1080,full.y,1e-12)
        assertEquals(1024.0/1920,full.width,1e-12);assertEquals(1024.0/1080,full.height,1e-12)
        val mapped=window.sourceBox(NormalizedTrafficSignBoundingBox(.25,.25,.1,.2),1920,1080)
        assertEquals((896.0+256)/1920,mapped.x,1e-12);assertEquals((56.0+256)/1080,mapped.y,1e-12)
        assertEquals(102.4/1920,mapped.width,1e-12);assertEquals(204.8/1080,mapped.height,1e-12)
    }

    @Test fun oneRightWindowDefaultsToNativeSquareAndNeverFallsBackToWholeFrame() {
        val expected=TrafficSignDetectorWindow(896,1024,1024,56)
        assertEquals(expected,TrafficSignDetectorWindow.rightRoadside(1920,1080,null))
        val frame=RoadsideSignFrame("scope","camera",0.0,1920,1080,0,null,false,false)
        val default=requireNotNull(RoadsideSignGuidance.resolve(frame,null,null))
        assertEquals(expected,TrafficSignDetectorWindow.rightRoadside(1920,1080,default))
        assertEquals(expected,TrafficSignDetectorWindow.rightRoadside(1920,1080,
            default.copy(detectorLeft=0.0,detectorRight=1.0,detectorTop=0.0,detectorBottom=1.0)))
        assertEquals(expected,TrafficSignDetectorWindow.rightRoadside(1920,1080,default.copy(detectorLeft=Double.NaN)))
        assertEquals(TrafficSignDetectorWindow(1792,2048,2048,112),TrafficSignDetectorWindow.rightRoadside(3840,2160,null))
        assertEquals(TrafficSignDetectorWindow(56,1024,1024,896),TrafficSignDetectorWindow.rightRoadside(1080,1920,null))
    }

    @Test fun guidedRightWindowRoundsOutwardAndKeepsActualRightSourceEdge() {
        val guidance=RoadsideSignGuidance(.40,.72,.50,.92,"lane",.20,.92,.60,1.0)
        val window=TrafficSignDetectorWindow.rightRoadside(1920,1080,guidance)
        assertEquals(TrafficSignDetectorWindow(1152,768,778,216),window)
        val roi=window.sourceBox(NormalizedTrafficSignBoundingBox(0.0,0.0,1.0,1.0),1920,1080)
        assertEquals(1.0,roi.x+roi.width,1e-12)
        org.junit.Assert.assertTrue(roi.y<=.20);org.junit.Assert.assertTrue(roi.y+roi.height>=.92)
    }

    @Test fun liveDetectorBoundaryAlwaysChoosesOneCropWhileOfflineComparisonsRemainAvailable() {
        val expected=TrafficSignDetectorWindow(896,1024,1024,56)
        val guided=TrafficSignDetectorWindow(1152,768,778,216)
        for(legacyTwoWindows in listOf(false,true)) {
            assertEquals(listOf(expected),TrafficSignDetectorWindow.inferenceWindows(1920,1080,null,legacyTwoWindows,true))
            assertEquals(listOf(guided),TrafficSignDetectorWindow.inferenceWindows(1920,1080,guided,legacyTwoWindows,true))
        }
        assertEquals(listOf<TrafficSignDetectorWindow?>(null),TrafficSignDetectorWindow.inferenceWindows(1920,1080,null,false,false))
        assertEquals(2,TrafficSignDetectorWindow.inferenceWindows(1920,1080,null,true,false).size)
    }

    @Test fun roadOutlineUsesBottomConnectedEdgesAndTheirMidpoint() {
        val outline = requireNotNull(RoadMaskOutline.trace(20, 12) { x, y ->
            when {
                x < 2 -> true
                y == 5 -> false
                y == 8 -> x in 4..<8 || x in 10..<16
                else -> x in 4..<16
            }
        })
        assertEquals(6, outline.rows.size)
        for (row in outline.rows) {
            assertEquals(0.2, row.left.x, 1e-9)
            assertEquals(0.8, row.right.x, 1e-9)
            assertEquals(0.5, row.center.x, 1e-9)
            assertEquals(row.left.y, row.center.y, 1e-9)
        }
        assertNull(RoadMaskOutline.trace(20, 12) { x, _ -> x < 2 })
    }

    @Test fun roadsideWindowMirrorsUKAndFollowsTheSavedShoulder() {
        with(TrafficSignDetectorWindow) {
            for (code in listOf("GB", "GBR", " uk ")) {
                assertEquals(TrafficSignDetectorWindow(0, 1080, 1080), roadside(1920, 1080, code, null))
            }
            assertEquals(TrafficSignDetectorWindow(840, 1080, 1080), roadside(1920, 1080, "DE", null))
            assertEquals(TrafficSignDetectorWindow(0, 1080, 1920), roadside(1080, 1920, "DE", null))
            val calibration = VisualRoadCalibration.defaults(1920, 1080, "rear:rotation:0")
                .copy(rightTopX = 0.5, rightBottom = LanePoint(0.75, 1.0))
            val selected = roadside(1920, 1080, "DE", calibration)
            assertEquals(TrafficSignDetectorWindow(660, 1080, 1080), selected)
            assertEquals(NormalizedTrafficSignBoundingBox(660.0 / 1920, 0.0, 1080.0 / 1920, 1.0),
                selected.sourceBox(NormalizedTrafficSignBoundingBox(0.0, 0.0, 1.0, 1.0), 1920))
        }
    }

    @Test fun classifierCropChecksAspectInSourcePixelsAndCentersContent() {
        val boundary = NormalizedTrafficSignBoundingBox(0.25, 0.25, 0.2, 0.5)
        assertNull(TrafficSignClassifierGeometry.from(boundary.copy(width = 79.0 / 400), 400, 200))
        val accepted = requireNotNull(TrafficSignClassifierGeometry.from(boundary, 400, 200))
        assertEquals(100.0, accepted.sourceLeft, 1e-9)
        assertEquals(50.0, accepted.sourceTop, 1e-9)
        assertEquals(2.24, accepted.scale, 1e-9)
        assertEquals(179.2, accepted.scaledWidth, 1e-9)
        assertEquals(224.0, accepted.scaledHeight, 1e-9)
        assertEquals(22.4, accepted.left, 1e-9)
        assertEquals(0.0, accepted.top, 1e-9)

        val wide = requireNotNull(TrafficSignClassifierGeometry.from(boundary.copy(width = 0.5), 400, 200))
        assertEquals(1.12, wide.scale, 1e-9)
        assertEquals(224.0, wide.scaledWidth, 1e-9)
        assertEquals(112.0, wide.scaledHeight, 1e-9)
        assertEquals(0.0, wide.left, 1e-9)
        assertEquals(56.0, wide.top, 1e-9)

        assertNull(TrafficSignClassifierGeometry.from(boundary.copy(width = 79.0 / 400), 400, 200, usesS1 = true))
        val s1 = requireNotNull(TrafficSignClassifierGeometry.from(boundary.copy(width = 0.5), 400, 200, usesS1 = true))
        assertEquals(0.48, s1.scaleX, 1e-9)
        assertEquals(0.96, s1.scaleY, 1e-9)
        assertEquals(96.0, s1.scaledWidth, 1e-9)
        assertEquals(96.0, s1.scaledHeight, 1e-9)
        assertEquals(0.0, s1.left, 1e-9)
        assertEquals(0.0, s1.top, 1e-9)
    }

    @Test fun townTrialSkipsUndersizedCropsBeforeClassification() {
        val atLeast32 = NormalizedTrafficSignBoundingBox(0.2, 0.3, 64.0 / 1920, 32.0 / 1080)
        assertEquals(true, GermanTownTrialOperatingPoint.readable(atLeast32, 1920, 1080))
        assertEquals(false, GermanTownTrialOperatingPoint.readable(atLeast32.copy(height = 31.0 / 1080), 1920, 1080))
        assertEquals(false, GermanTownTrialOperatingPoint.readable(atLeast32.copy(width = 31.0 / 1920), 1920, 1080))
    }

    @Test fun earlyExitFaceCheckIsLimitedToTheNewDetectorBand() {
        with(GermanTownTrialOperatingPoint) {
            assertEquals(false, requiresExitFaceFirst(0.699999))
            assertEquals(true, requiresExitFaceFirst(0.70))
            assertEquals(true, requiresExitFaceFirst(0.840782))
            assertEquals(false, requiresExitFaceFirst(0.840783))
            assertEquals(false, requiresExitFaceFirst(1.0))
        }
    }

    @Test fun onlyTownExitCanUseTheLowerDetectorFloor() {
        with(GermanTownTrialOperatingPoint) {
            assertEquals(true, admit(0.70, "city:end", 0.45))
            assertEquals(false, admit(0.699, "city:end", 0.99))
            assertEquals(false, admit(0.75, "city:end", 0.449))
            assertEquals(false, admit(0.839, "city:start", 0.99))
            assertEquals(false, admit(0.839, "maxspeed:50", 0.99))
            assertEquals(true, admit(0.840783, "city:start", 0.99))
        }
    }

    @Test fun twoEdgeWindowsMapOverlapToOneSourceBox() {
        val windows = TrafficSignDetectorWindow.twoEdges(1920, 1080)
        assertEquals(listOf(0, 840), windows.map { it.left })
        val leftBox = windows[0].sourceBox(NormalizedTrafficSignBoundingBox(900.0 / 1080, .2, .05, .1), 1920)
        val rightBox = windows[1].sourceBox(NormalizedTrafficSignBoundingBox(60.0 / 1080, .2, .05, .1), 1920)
        assertEquals(leftBox.x, rightBox.x, 1e-9)
        val merged = AndroidYoloSignDecoder.merge(listOf(AndroidYoloProposal(.9f, leftBox), AndroidYoloProposal(.85f, rightBox)))
        assertEquals(1, merged.size)
        assertEquals(.9f, merged.single().score)
    }

    @Test fun portraitUsesOnePassAndUltraWideRetainsCenterCoverage() {
        assertEquals(1, TrafficSignDetectorWindow.twoEdges(1080, 1920).size)
        assertEquals(1, TrafficSignDetectorWindow.twoEdges(1080, 1080).size)
        val wide = TrafficSignDetectorWindow.twoEdges(3000, 1000)
        assertEquals(listOf(0, 2000, 0), wide.map { it.left })
        assertEquals(3000, wide.last().width)
    }

    @Test fun landscapeResolutionsFitTheFullFrame() {
        for ((width, height) in listOf(3840 to 2160, 1920 to 1080, 1280 to 720, 640 to 360)) {
            val geometry = TrafficSignDetectorGeometry(width, height)
            assertEquals(1024.0, geometry.scaledWidth, 1e-9)
            assertEquals(576.0, geometry.scaledHeight, 1e-9)
            assertEquals(0.0, geometry.left, 1e-9)
            assertEquals(224.0, geometry.top, 1e-9)
        }
    }

    @Test fun liveAnalysisFitsFullHDInEitherOrientationWithoutUpscaling() {
        assertEquals(1920 to 1080, TrafficSignDetectorGeometry.fullHDSize(3840, 2160))
        assertEquals(1080 to 1920, TrafficSignDetectorGeometry.fullHDSize(2160, 3840))
        assertEquals(1440 to 1080, TrafficSignDetectorGeometry.fullHDSize(4032, 3024))
        assertEquals(1920 to 1080, TrafficSignDetectorGeometry.fullHDSize(1920, 1080))
        assertEquals(1280 to 720, TrafficSignDetectorGeometry.fullHDSize(1280, 720))
    }

    @Test fun squareAndPortraitRemainUndistortedAndCentered() {
        assertEquals(0.0, TrafficSignDetectorGeometry(1024, 1024).left, 0.0)
        val portrait = TrafficSignDetectorGeometry(640, 1280)
        assertEquals(0.8, portrait.scale, 0.0)
        assertEquals(512.0, portrait.scaledWidth, 0.0)
        assertEquals(256.0, portrait.left, 0.0)
        assertEquals(0.0, portrait.top, 0.0)
    }

    @Test(expected = IllegalArgumentException::class)
    fun invalidDimensionsAreRejected() { TrafficSignDetectorGeometry(0, 1080) }
}
