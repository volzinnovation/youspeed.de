// Isolated JVM proposal. No Android context, filesystem, network or store.
import java.security.MessageDigest
import java.util.Base64

private val names = mapOf(
    "shared" to ("Gemeinsame Hinweise" to "Shared notices"),
    "model_de" to ("Verkehrszeichen · Deutschland" to "Traffic signs · Germany"),
    "model_ch" to ("Verkehrszeichen · Schweiz" to "Traffic signs · Switzerland"),
    "model_be" to ("Verkehrszeichen · Belgien" to "Traffic signs · Belgium"),
    "model_fr" to ("Verkehrszeichen · Frankreich" to "Traffic signs · France"),
    "model_nl" to ("Verkehrszeichen · Niederlande" to "Traffic signs · Netherlands"),
    "speech_de" to ("Spracherkennung · Deutsch" to "Speech recognition · German"),
    "speech_fr" to ("Spracherkennung · Französisch" to "Speech recognition · French"),
    "speech_nl" to ("Spracherkennung · Niederländisch" to "Speech recognition · Dutch"),
    "speech_en" to ("Spracherkennung · Englisch" to "Speech recognition · English"),
)

private data class Entry(val id: String, val expected: ByteArray)
private data class Reading(val reason: String, val text: String? = null)

private fun inspect(entry: Entry, data: ByteArray?): Reading {
    if (data == null) return Reading("missing")
    val text = try {
        data.decodeToString(throwOnInvalidSequence = true)
    } catch (_: java.nio.charset.CharacterCodingException) {
        return Reading("encoding")
    }
    if (text.any { it.code in 0..31 && it !in "\t\n\r" ||
            it.code in 127..159 || it.code in 0x202a..0x202e ||
            it.code in 0x2066..0x2069 || it.code == 0xfeff || it.code == 0xfffd }) {
        return Reading("review")
    }
    if (text.all { it.isWhitespace() || it.code == 0x200b || it.code == 0x2060 }) {
        return Reading("blank")
    }
    val observed = MessageDigest.getInstance("SHA-256").digest(data)
    if (!observed.contentEquals(entry.expected)) return Reading("mismatch")
    return Reading("ok", text)
}

private fun read(entry: Entry, lang: String, primary: ByteArray?, backup: ByteArray?): String {
    val labels = names.getValue(entry.id)
    require(lang == "de" || lang == "en")
    val title = if (lang == "de") labels.first else labels.second
    val current = inspect(entry, primary)
    val fallback = if (current.text == null) inspect(entry, backup) else Reading("unused")
    val selected = current.text ?: fallback.text
    val encoded = selected?.let { Base64.getEncoder().encodeToString(it.encodeToByteArray()) } ?: "-"
    return listOf(entry.id, title, current.reason, fallback.reason, encoded).joinToString("\t")
}

private fun bytes(s: String): ByteArray? = if (s == "-") null else Base64.getDecoder().decode(s)

fun main() {
    for (line in generateSequence(::readLine)) {
        val fields = line.split("\t")
        require(fields.size == 5)
        val (id, lang, hash, first, second) = fields
        val digest = requireNotNull(bytes(hash))
        require(digest.size == 32)
        println(read(Entry(id, digest), lang, bytes(first), bytes(second)))
    }
}
