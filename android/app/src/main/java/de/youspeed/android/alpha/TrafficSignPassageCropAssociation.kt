package de.youspeed.android.alpha

/** Resolves the finalizer's fusion identity to the physical panel whose crop loss matters. */
internal class TrafficSignPassageCropAssociation {
    private val physicalByPassage = mutableMapOf<String, String>()

    fun reset() = physicalByPassage.clear()

    fun physicalTrackID(activePassageTrackID: String?, liveAdmissionTrackID: String?): String? =
        if (activePassageTrackID != null) physicalByPassage[activePassageTrackID] else liveAdmissionTrackID

    /** Keeps at most the active and current event identities. True means an active fusion ID was rebound. */
    fun record(passageTrackID: String?, physicalTrackID: String?, activePassageTrackID: String?): Boolean {
        val prior = passageTrackID?.let { physicalByPassage[it] }
        val rebound = passageTrackID != null && passageTrackID == activePassageTrackID &&
            prior != null && prior != physicalTrackID
        physicalByPassage.keys.retainAll(listOfNotNull(activePassageTrackID, passageTrackID).toSet())
        if (passageTrackID != null) {
            if (physicalTrackID != null) physicalByPassage[passageTrackID] = physicalTrackID
            else physicalByPassage.remove(passageTrackID)
        }
        return rebound
    }
}
