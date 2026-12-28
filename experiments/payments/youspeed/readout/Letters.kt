package de.youspeed.android.alpha

// Seven fields. A dash omits the pass. An attempted empty result stays empty.
internal fun presentLetters(line: String): String {
    val fields = line.split('\t')
    require(fields.size == 7)
    if (fields[0] == "zone") {
        return Zone.verifiesZoneText(fields[5], 30).toString()
    }
    val candidates = TrafficSignOCRLanguageContext.languages(fields[0])
    val passes = (0..1).mapNotNull { i ->
        val raw = fields[5+i]
        if (raw == "-") null else TrafficSignOCRPass(raw, fields[2+i].toDouble(), i+1, fields[4] == "1")
    }
    val chosen = TrafficSignOCRQuality.selected(passes)
    val decision = TrafficSignOCRQuality.decision(passes, fields[1].toInt())
    val raw = chosen?.text.orEmpty()
    val accepted = decision == "accepted"
    val language = if (accepted) TrafficSignOCRLanguageContext.resolve(raw, candidates) else null
    val window = if (accepted) TrafficSignSupplementaryTimeWindow.parse(raw)?.displayText else null
    val display = if (accepted) window ?: TrafficSignOCRTextFormatting.display(raw) else "-"
    return listOf(decision, chosen?.scale ?: 0, language ?: "-", window ?: "-", display).joinToString("\t")
}

fun main() {
    for (line in generateSequence(::readLine)) println(presentLetters(line))
}
