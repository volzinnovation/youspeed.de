package lab.speedfixture

import de.youspeed.android.alpha.TripJournalPeriod
import de.youspeed.android.alpha.TripJournalPresentation
import de.youspeed.android.alpha.TripMediaClock
import java.io.InputStream
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale

object Replay {
    private fun response(diary: Diary, args: List<String>): String {
        return when (args.first()) {
            "distance" -> TripJournalPresentation.distanceKilometres(args[1].toDouble(), Locale.GERMANY)
            "odometer" -> TripJournalPresentation.odometerKilometres(args[1].toDouble(), Locale.US)
            "end" -> TripJournalPresentation.endingKilometres(args[1], 120.5)?.toString() ?: "reject"
            "offset" -> TripMediaClock.offset(args[1].toDouble(), 100.0, 60.0, 2.0)?.toString() ?: "reject"
            "hours" -> {
                if (!TripJournalPeriod.validCustom(args[1], args[2])) return "reject"
                val (a, b) = TripJournalPeriod.bounds(LocalDate.of(2026, 12, 27),
                    ZoneId.of("Europe/Berlin"), 0, args[1], args[2])
                ((b - a) / 3600).toString()
            }
            else -> diary.process(args)
        }
    }

    fun checkAll(open: (String) -> InputStream): Int {
        var count = 0
        for (file in listOf("spring", "autumn", "leap", "journal")) {
            val diary = Diary()
            open(file).bufferedReader(Charsets.UTF_8).useLines { lines ->
                lines.forEachIndexed { index, row ->
                    val pair = row.split('|')
                    check(pair.size == 2 && response(diary, pair[0].split('\t')) == pair[1]) {
                        "$file response $index"
                    }
                    count++
                }
            }
        }
        return count
    }
}
