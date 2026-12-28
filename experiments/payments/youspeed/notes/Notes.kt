package lab.speedfixture

import de.youspeed.android.alpha.NoteLanguage
import de.youspeed.android.alpha.TrafficSignOCRPass
import de.youspeed.android.alpha.TrafficSignOCRQuality
import de.youspeed.android.alpha.TrafficSignOCRTextFormatting
import java.io.InputStream

// Replay existing single-line observations only. No reader, language provider or speech.
object Notes {
    fun present(fields: List<String>): String {
        if (fields == listOf("unavailable")) return "no_reader\t-\t-"
        require(fields.size == 6 && fields[0].matches(Regex("[A-Za-z]{2,3}")))
        val width = fields[1].toInt()
        val confidence = fields[2].toDouble()
        require(width in 1..8192 && confidence in 0.0..1.0 && fields[3] in listOf("0","1"))
        val reads = fields.takeLast(2).mapIndexedNotNull { i, raw ->
            require(raw.isNotBlank() && raw.length <= 256 && raw.none { it in "\r\n\t|\u2028\u2029" })
            if (raw == "-") null else TrafficSignOCRPass(raw, confidence, i+1, fields[3] == "1")
        }
        val quality = TrafficSignOCRQuality.decision(reads, width)
        if (quality != "accepted") return "$quality\t-\t-"
        val text = requireNotNull(TrafficSignOCRQuality.selected(reads)).text
        val shown = TrafficSignOCRTextFormatting.display(text)
        val choices = NoteLanguage.languages(fields.first())
        val tag = NoteLanguage.resolve(text, choices)
        // The resolver only chooses the top scoring candidate or none
        // after checking country, cues, conflicts and minimum length.
        // Can *any* candidate change the answer with a decisive score?
        val variable = choices.any { candidate ->
            NoteLanguage.resolve(text, choices, mapOf(candidate.take(2) to 1.0)) != tag
        }
        val status = when {
            variable -> "scores_unavailable"
            tag == null -> "unresolved"
            else -> tag
        }
        return "accepted\t$shown\t$status"
    }

    fun checkAll(open: (String) -> InputStream): Int {
        var count = Replay.checkAll(open)
        open("notes").bufferedReader(Charsets.UTF_8).useLines { lines ->
            lines.forEachIndexed { index, row ->
                val pair = row.split('|')
                check(pair.size == 2 && present(pair.first().split('\t')) == pair.last()) {
                    "notes response $index"
                }
                count++
            }
        }
        return count
    }
}
