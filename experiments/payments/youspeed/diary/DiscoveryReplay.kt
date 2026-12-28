package de.youspeed.android.alpha

import java.io.InputStream
import org.json.JSONArray
import org.json.JSONObject

object DiscoveryReplay {
    // Limit this experiment to chronological rows with distinct sequence numbers.
    // Keep source, explicit evidence and the sequence fallback in separate groups.
    private fun separate(events: List<JSONObject>): List<JSONObject> {
        val bySource = linkedMapOf<Pair<String?, Boolean>, MutableList<JSONObject>>()
        val seen = mutableSetOf<Long>()
        var time = Double.NEGATIVE_INFINITY
        for (event in events) {
            if (event.getString("kind") != "sign") continue
            val next = event.getDouble("time")
            require(next.isFinite() && next >= time && seen.add(event.getLong("seq")))
            time = next
            val payload = JSONObject(event.getString("payload"))
            val source = if (payload.has("source")) payload.get("source") as String else null
            val explicit = payload.has("evidence_id")
            if (explicit) require(payload.get("evidence_id") is String)
            bySource.getOrPut(source to explicit) { mutableListOf() }.add(event)
        }
        // Projection order is stable within a partition. Interleave first
        // appearances in input order, including simultaneous observations.
        val starts = bySource.values.flatMap { TripJournalProjection.discoveries(it) }
            .associateBy { it.getLong("event_id") }
        return seen.mapNotNull { starts[it] }
    }

    private fun groups(projected: List<JSONObject>): String = projected.joinToString("|") { sign ->
        val ids = sign.getJSONArray("original_event_ids")
        (0 until ids.length()).joinToString(",") { ids.getLong(it).toString() }
    }

    fun checkAll(open: (String) -> InputStream): Int {
        var count = FreeStartup.checkAll(open)
        open("discoveries").bufferedReader(Charsets.UTF_8).useLines { lines ->
            for (row in lines) {
                val (input, original, isolated) = row.split('\t')
                val records = JSONArray(input)
                val events = List(records.length()) { records.getJSONObject(it) }
                val before = records.toString()
                check(groups(TripJournalProjection.discoveries(events)) == original) { "Original grouping" }
                check(groups(separate(events)) == isolated) { "Isolated grouping" }
                check(records.toString() == before) { "Changed journal" }
                count++
            }
        }
        return count
    }
}
