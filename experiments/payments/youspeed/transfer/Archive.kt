package lab.speedfixture

// A private synthetic copy of trips only. A matching, independently retained
// original and explicit confirmation are required at a fresh start.
internal object Archive {
    fun copy(diary: Diary): String {
        val records = diary.snapshot()
        return buildString {
            append("trips-v1,").append(records.size)
            for ((id,t) in records.entries.sortedBy { it.key.toInt() }) {
                append(';').append(id).append(',').append(t.path).append(',').append(t.startMs)
                append(',').append(t.metres).append(',').append(t.seconds).append(',').append(t.observed)
            }
        }
    }

    fun restore(original: String, offered: String, decision: String): Diary? {
        if (decision != "accept" || offered.length !in 10..500020 || original != offered) return null
        val rows = offered.split(';', limit = 10002)
        if (rows.size > 10001 || rows.first() != "trips-v1," + (rows.size-1)) return null
        val staged = Diary()
        for (row in rows.drop(1)) {
            val fields = row.split(',', limit = 7)
            if (fields.size != 6 || staged.process(listOf("save")+fields) != "ok") return null
        }
        // Reject even identical duplicate records and noncanonical ordering.
        return staged.takeIf { copy(it) == offered }
    }
}
