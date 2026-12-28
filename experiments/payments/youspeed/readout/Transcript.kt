package de.youspeed.android.alpha

import java.util.Locale

// Presentation only. This driver passes invented scores directly to resolve.
internal fun presentReadout(line: String): String {
    val fields = line.split('\t')
    require(fields.size == 7)
    val candidates = TrafficSignOCRLanguageContext.languages(fields[0])
    val hypotheses = fields[1].split(',').filter { it != "-" }.associate {
        it.substringBefore('=') to it.substringAfter('=').toDouble()
    }
    val passes = fields.takeLast(2).mapIndexedNotNull { i, raw ->
        if (raw == "-") null else TrafficSignOCRPass(raw, fields[3].toDouble(), i+1, fields[4] == "1")
    }
    val chosen = TrafficSignOCRQuality.selected(passes)
    val decision = TrafficSignOCRQuality.decision(passes, fields[2].toInt())
    val text = chosen?.text.orEmpty()
    val accepted = decision == "accepted"
    val best = if (accepted) TrafficSignOCRLanguageContext.resolve(text, candidates, hypotheses) else null
    val fallback = if (accepted) TrafficSignOCRLanguageContext.resolve(text, candidates) else null
    val shown = if (accepted) TrafficSignOCRTextFormatting.display(text) else "-"
    val spoken = best?.let { TrafficSignOCRTextFormatting.speech(text, Locale.forLanguageTag(it)) }
    return listOf(candidates.joinToString(","), decision, chosen?.scale ?: 0,
        best ?: "-", fallback ?: "-", shown, spoken ?: "-").joinToString("\t")
}

fun main() {
    for (line in generateSequence(::readLine)) println(presentReadout(line))
}
