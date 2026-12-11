package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class IntelRoadGeometryTests {
    @Test fun landscapeExclusionKeepsAspectAndSourceCoordinates() {
        for(width in listOf(1920,3840)) {
            val crop=IntelRoadCrop(width,width*9/16,0.42,0.84)
            assertEquals(504.0,crop.scaledHeight,1e-8)
            val bottom=crop.sourcePoint(LanePoint(0.5,crop.roadRows.last.toDouble()/511))
            assertTrue(bottom.y<0.84 && bottom.y>0.83)
            assertEquals(0.25,crop.sourcePoint(LanePoint(0.25,0.5)).x,0.0)
        }
    }
    @Test fun excludedDashboardIsNeverQueriedAndOnlyLowerJumpsTrim() {
        var maximumY=-1
        val outline=requireNotNull(RoadMaskOutline.trace(100,100,42 until 84,0.70){x,y->
            maximumY=maxOf(maximumY,y);if(y>=78)x in 45 until 55 else x in 20 until 80
        })
        assertEquals(83,maximumY);assertTrue(outline.rows.first().left.y<0.78)
        assertEquals(0.2,outline.rows.first().left.x,0.0)
        val distant=requireNotNull(RoadMaskOutline.trace(100,100,42 until 84,0.70){x,y->if(y>=60)x in 40 until 60 else x in 20 until 80})
        assertTrue(distant.rows.first().left.y>0.80)
        assertTrue(distant.rows.any{it.left.x==0.2})
    }
    @Test fun lowHorizonPerspectiveKeepsSteepButNarrowingSides() {
        val outline=requireNotNull(RoadMaskOutline.trace(100,100,42 until 84,0.70){x,y->kotlin.math.abs(x-50)<maxOf(2,(y-70)*4)})
        assertTrue(outline.rows.first().left.y>0.82);assertTrue(outline.rows.size>30)
    }
    @Test fun paintNeedsSemanticEvidenceAndLocalContrastAtBothBrightnessLevels() {
        assertTrue(IntelPaintContrast.qualifies(.7,65,65,65,listOf(35.0,40.0,42.0)))
        assertTrue(IntelPaintContrast.qualifies(.7,200,200,200,listOf(100.0,105.0,110.0)))
        assertFalse(IntelPaintContrast.qualifies(.4,230,230,230,listOf(30.0,40.0)))
        assertFalse(IntelPaintContrast.qualifies(.7,180,180,180,listOf(178.0,180.0)))
        assertFalse(IntelPaintContrast.qualifies(.7,200,110,40,listOf(30.0,40.0)))
        assertFalse(IntelPaintContrast.qualifies(.7,25,25,25,listOf(3.0,4.0)))
        assertFalse(IntelPaintContrast.qualifies(.7,100,100,100,emptyList()))
    }
    @Test fun centerRejectsWideBlobsAndNeverCreatesMidpoint() {
        val road=requireNotNull(RoadMaskOutline.trace(100,100,42 until 92){x,_->x in 10 until 90})
        assertTrue(IntelRoadOverlay.centerMarkings(road,100,100){_,_->false}.isEmpty())
        assertTrue(IntelRoadOverlay.centerMarkings(road,100,100){x,_->x in 35 until 65}.isEmpty())
        assertFalse(IntelRoadOverlay.centerMarkings(road,100,100){x,_->x in 49 until 52}.isEmpty())
        assertTrue(IntelRoadOverlay.centerMarkings(road,100,100){x,y->kotlin.math.abs(x-(3*y-150))<=1}.isEmpty())
    }
    @Test fun smoothingNeverCarriesMissingPaintAndResetsAcrossScopeTime() {
        fun segments(x:Double)=listOf((0 until 6).map{LanePoint(x,0.8-it*0.01)})
        val tracker=IntelCenterMarkingTracker()
        assertEquals(segments(.5),tracker.update(segments(.5),1.0,"one"))
        val smooth=tracker.update(segments(.52),1.2,"one")
        assertTrue(smooth[0][0].x>.512 && smooth[0][0].x<.52)
        assertEquals(segments(.52)[0].map{it.y},smooth[0].map{it.y})
        assertTrue(tracker.update(emptyList(),1.4,"one").isEmpty())
        assertEquals(segments(.53),tracker.update(segments(.53),1.6,"one"))
        assertEquals(segments(.54),tracker.update(segments(.54),2.1,"one"))
        assertEquals(segments(.55),tracker.update(segments(.55),2.3,"two"))
        assertEquals(segments(.56),tracker.update(segments(.56),2.2,"two"))
        assertTrue(tracker.update(segments(.56),Double.NaN,"two").isEmpty())
    }
    @Test fun legacyCalibrationDecodesBottomDefaultAndSixthStepOnlyMovesBottom() {
        val original=VisualRoadCalibration.defaults(1920,1080,"rear:rotation:0")
        val legacy=original.encode().replace("\"roadBottomY\":0.92,","")
        assertEquals(.92,requireNotNull(VisualRoadCalibration.decode(legacy)).roadBottomY,0.0)
        val edited=original.adjust(VisualRoadCalibrationStep.ROAD_BOTTOM,1,-4)
        assertEquals(.90,edited.roadBottomY,1e-12);assertEquals(0.0,edited.leftBottom.x,0.0)
        assertTrue(edited.isValid);assertEquals(edited,VisualRoadCalibration.decode(edited.encode()))
        assertFalse(edited.copy(roadBottomY=.1).isValid)
    }
}
