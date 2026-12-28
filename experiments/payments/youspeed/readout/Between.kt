package de.youspeed.android.alpha

import java.time.Instant
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

// These two fields are stored but never inspected by the copied presentation methods.
class NormalizedTrafficSignBoundingBox
class TrafficSignConditionalAssemblyEvidence
private enum class TrafficSignFeedbackMode { SPOKEN_SPEED_AND_SIGNS, SPOKEN_SPEED }
private data class State(val trafficSignFeedbackMode: TrafficSignFeedbackMode)
private data class Voice(val localeTag: String)

private const val raw = "Alpha Example 7-9 h\nBravo Example"
private val cache = TrafficSignOCRLanguageContext
private val worker = Executors.newSingleThreadExecutor()
private var scores = ""
internal fun supplied(blocks: List<String>): List<Map<String, Double>>? {
    check(blocks == listOf(raw) + raw.lines())
    if (scores == "miss") return null
    return blocks.map { part ->
        val language = when (scores) {
            "conflict" -> if (part == "Bravo Example") "fr" else "de"
            "de", "fr" -> scores
            else -> error("Unknown reply")
        }
        mapOf(language to 0.96)
    }
}

private fun prepare(mode: String) {
    worker.submit {
        scores = mode
        val passes = (1..2).map { TrafficSignOCRPass(raw, 0.95, it) }
        check(TrafficSignOCRQuality.decision(passes, 240) == "accepted")
        cache.prepare(checkNotNull(TrafficSignOCRQuality.selected(passes)).text)
    }.get(5, TimeUnit.SECONDS)
}

private class Trial(private val voice: String, private val gate: String, private val change: String) {
    private val speed = 50
    private val speechLanguage = Voice("$voice-CH")
    private val uiState = State(if (gate == "off") TrafficSignFeedbackMode.SPOKEN_SPEED
                                else TrafficSignFeedbackMode.SPOKEN_SPEED_AND_SIGNS)
    private val note = TrafficSignSupplementaryTextAnnotation(
        "numeric", if (gate == "other") 30 else speed, "sign", "frame", Instant.EPOCH,
        Instant.EPOCH, raw, null, TrafficSignSupplementaryOCRStatus.READ, NormalizedTrafficSignBoundingBox())
    private fun currentSupplementaryText() = note.takeUnless { gate == "absent" }
    private var marked = false
    private var rendered: String? = null
    private var prepared = false

    // Place a completed update inside the interval between the two decisions.
    private val ConsumerUiStrings = object {
        fun text(vararg translations: String): String {
            check(!prepared)
            if (change != "unchanged") prepare(change)
            prepared = true
            return translations[if (voice == "de") 1 else 2]
        }
    }

    private fun speakText(line: String) {
        check(rendered == null)
        rendered = line
    }

    private fun markSupplementaryTextSpoken(value: TrafficSignSupplementaryTextAnnotation) {
        check(value === note && !marked)
        marked = true
    }

    private fun original() {
        // INSERT_PINNED_CALLER
    }

    // Private alternative. If the language changed, leave the supplementary note unconsumed.
    private fun confirmed() {
        val candidate = currentSupplementaryText()?.takeIf {
            uiState.trafficSignFeedbackMode == TrafficSignFeedbackMode.SPOKEN_SPEED_AND_SIGNS &&
                it.matchesNumeric(speed, cameraEvidence = true)
        }
        val text = candidate?.let { it.rawText ?: it.text }
        val first = text?.let(cache::speechLocale)
        val base = ConsumerUiStrings.text("$speed kilometres per hour", "$speed Kilometer pro Stunde",
            "$speed kilomètres par heure", "$speed kilometer per uur")
        if (candidate == null || text == null || first == null ||
            first.language != Locale.forLanguageTag(speechLanguage.localeTag).language ||
            first != cache.speechLocale(text)) {
            speakText(base)
            return
        }
        speakText("$base, ${candidate.spokenText(first)}")
        markSupplementaryTextSpoken(candidate)
    }

    fun run(guard: Boolean): String {
        try {
            if (guard) confirmed() else original()
        } catch (problem: IllegalArgumentException) {
            if (guard || problem.message != "Required value was null." ||
                !prepared || rendered != null || marked || cache.speechLocale(raw) != null) throw problem
            return "null"
        }
        check(prepared)
        val base = if (voice == "de") "50 Kilometer pro Stunde" else "50 kilomètres par heure"
        val result = when (checkNotNull(rendered)) {
            base -> "base"
            "$base, Alpha Example von 7 Uhr bis 9 Uhr Bravo Example" -> "de"
            "$base, Alpha Example de 7 heures à 9 heures Bravo Example" -> "fr"
            else -> error("Unexpected output: $rendered")
        }
        check(marked == (result != "base"))
        return result
    }
}

fun main() {
    cache.configure("CH")
    try {
        for (row in generateSequence(::readLine)) {
            val (initial, change, voice, gate) = row.split('\t')
            val results = listOf(false, true).map { guard ->
                prepare(initial)
                Trial(voice, gate, change).run(guard)
            }
            println(results.joinToString("\t"))
        }
    } finally {
        worker.shutdownNow()
    }
}
