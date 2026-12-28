// Optional comparison uses the same diary as the standalone free host.
package lab.speedfixture

internal class Weeks(private val diary: Diary = Diary(),
                     private val client: () -> SpeedClient = { SpeedClient() }) {
    private var store = client()

    private fun sample(selected: List<Trip>, path: String): List<Long>? {
        val all = selected.filter { it.path == path }
        val spans = all.filter { it.seconds == it.observed }.map { it.seconds }.sorted()
        val n = spans.size
        if (n < 3) return null
        val medianMs = (spans[(n-1)/2] + spans[n/2]) * 500
        return listOf(n.toLong(), (all.size - n).toLong(), medianMs)
    }

    fun process(args: List<String>): String {
        when (args[0]) {
            "save", "remove", "log" -> return diary.process(args)
            "clear-access" -> {
                if (args.size != 1) return "reject"
                store = client()
                return "ok"
            }
            "compare" -> {
                if (args.size != 6) return "reject"
                val today = diary.anchor(args[1]) ?: return "reject"
                if (args[2] !in listOf("A", "B")) return "reject"
                val hour = args[5].integer(0, Long.MAX_VALUE) ?: return "reject"
                if (args[3] != "user-1" || !store.permitsReport(args[3], args[4], hour)) return "locked"
                val prior = sample(diary.week(today.minusDays(8)), args[2]) ?: return "insufficient"
                val recent = sample(diary.week(today.minusDays(1)), args[2]) ?: return "insufficient"
                return "comparison\t" + (prior + recent + (recent[2] - prior[2])).joinToString("\t")
            }
            else -> return store.process(args)
        }
    }
}

fun main() {
    val fixture = Weeks()
    for (command in generateSequence(::readLine)) println(fixture.process(command.split('\t')))
}
