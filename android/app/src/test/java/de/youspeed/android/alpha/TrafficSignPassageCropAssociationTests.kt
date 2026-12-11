package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class TrafficSignPassageCropAssociationTests {
    @Test fun queuedVisibleSignCannotReplaceTheActivePanelsCropEvidence() {
        val mapping=TrafficSignPassageCropAssociation()
        assertFalse(mapping.record("fusion-A","physical-A",null))
        assertFalse(mapping.record("fusion-B","physical-B","fusion-A"))
        assertEquals("physical-A",mapping.physicalTrackID("fusion-A","physical-B"))
        assertEquals("physical-B",mapping.physicalTrackID("fusion-B","physical-B"))
        assertNull(mapping.physicalTrackID("unknown-active","physical-B"))
        assertEquals("physical-B",mapping.physicalTrackID(null,"physical-B"))
    }
    @Test fun activeFusionIdentityReboundOrLostAssociationIsReported() {
        val mapping=TrafficSignPassageCropAssociation()
        mapping.record("fusion-A","physical-A",null)
        assertFalse(mapping.record("fusion-A","physical-A","fusion-A"))
        assertTrue(mapping.record("fusion-A","physical-B","fusion-A"))
        assertTrue(mapping.record("fusion-A",null,"fusion-A"))
        assertNull(mapping.physicalTrackID("fusion-A","physical-B"))
    }
    @Test fun staleBindingsAreEvictedAndResetClearsAllEvidence() {
        val mapping=TrafficSignPassageCropAssociation()
        mapping.record("fusion-A","physical-A",null)
        mapping.record("fusion-B","physical-B","fusion-A")
        mapping.record("fusion-C","physical-C","fusion-B")
        assertNull(mapping.physicalTrackID("fusion-A","physical-C"))
        assertEquals("physical-B",mapping.physicalTrackID("fusion-B",null))
        mapping.reset()
        assertNull(mapping.physicalTrackID("fusion-B","physical-C"))
    }
}
