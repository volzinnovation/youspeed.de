package de.youspeed.android.alpha

import java.util.Base64

// A missing batch models the existing failed-read branch. No service is invoked.
private var mode = ""
private val probes = mutableListOf<String>()

internal fun supplied(blocks: List<String>): List<Map<String, Double>>? {
    check(probes.isEmpty())
    probes.addAll(blocks)
    if (mode == "miss") return null
    return blocks.map { part ->
        when {
            mode == "empty" -> emptyMap()
            part == "Bravo Example" -> mapOf("fr" to 0.9)
            else -> mapOf("de" to 0.9)
        }
    }
}

fun main() {
    val context = TrafficSignOCRLanguageContext
    for (row in generateSequence(::readLine)) {
        val fields = row.split('\t')
        check(fields.size == 3)
        val text = Base64.getDecoder().decode(fields[2]).decodeToString(throwOnInvalidSequence = true)
        context.configure(fields[0])
        probes.clear()
        mode = fields[1]
        if (mode != "read") context.prepare(text)
        val locale = context.speechLocale(text)?.toLanguageTag() ?: "-"
        println("$locale\t" + probes.size)
    }
}
