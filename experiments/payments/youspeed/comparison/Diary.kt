// Shared offline diary. The free build can compile this on its own.
package lab.speedfixture

import de.youspeed.android.alpha.TripJournalPeriod
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

internal fun String.integer(low: Long, high: Long): Long? =
    toLongOrNull()?.takeIf { it.toString() == this && it in low..high }

internal data class Trip(val path: String, val startMs: Long, val metres: Long,
                        val seconds: Long, val observed: Long)

internal class Diary {
    private val zone = ZoneId.of("Europe/Berlin")
    private val trips = mutableMapOf<String, Trip>()

    // Trip values are immutable. Never transfer the live, mutable index.
    fun snapshot(): Map<String, Trip> = trips.toMap()

    private fun save(args: List<String>): String {
        if (args.size != 7 || args[1].integer(1, 10000) == null || args[2] !in listOf("A", "B")) return "reject"
        val seconds = args[5].integer(1, 172800) ?: return "reject"
        val trip = Trip(args[2], args[3].integer(946684800000, 4102444799999) ?: return "reject",
                        args[4].integer(1, 5000000) ?: return "reject", seconds,
                        args[6].integer(0, seconds) ?: return "reject")
        val previous = trips.putIfAbsent(args[1], trip)
        return if (previous == null || previous == trip) "ok" else "reject"
    }

    fun week(ending: LocalDate): List<Trip> {
        val (from, to) = TripJournalPeriod.bounds(ending, zone, 7)
        return trips.values.filter { it.startMs / 1000.0 >= from && it.startMs / 1000.0 < to }
    }

    private fun summary(selected: List<Trip>): String =
        selected.groupBy { Instant.ofEpochMilli(it.startMs).atZone(zone).toLocalDate() }
            .toSortedMap().entries.joinToString(";") { (day, rows) ->
                listOf(day.atStartOfDay(zone).toEpochSecond(), rows.size, rows.sumOf { it.metres },
                       rows.sumOf { it.seconds }, rows.sumOf { it.observed }).joinToString(",")
            }

    fun anchor(text: String): LocalDate? =
        text.integer(946684800, 4102444799)?.let { Instant.ofEpochSecond(it).atZone(zone).toLocalDate() }

    fun process(args: List<String>): String {
        return when (args.firstOrNull()) {
            "save" -> save(args)
            "remove" -> if (args.size == 2 && trips.remove(args[1]) != null) "ok" else "reject"
            "log" -> {
                if (args.size != 2) return "reject"
                val today = anchor(args[1]) ?: return "reject"
                "days\t" + summary(week(today.minusDays(1)))
            }
            else -> "reject"
        }
    }
}
