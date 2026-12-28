package de.youspeed.android.alpha

// Disposable six-label fixture. Each pixel is white (0), dark (1) or missing (?).
// Compare the observation to every compatible label, including contradictory ones.
private class Window(lines: List<String>, drift: Boolean, private val guard: Boolean) {
    private val words = listOf("ZONE 30", "30 ZONA", "ZONE 20", "ZONE 30 40", "ZONE", "30")
    private val cells = lines.first().length
    private val grids: List<List<ByteArray>>
    private val grants = words.map { Zone.verifiesZoneText(it, 30) }

    init {
        require(lines.size == words.size + (if (guard) 15 else 0))
        require(lines.distinct().size == lines.size)
        val h = listOf(30, 42, 60, 84).single { 10 * it * it == 3 * cells }
        require(lines.all { it.length == cells && it.all { c -> c == '0' || c == '1' } })
        // Column-major. Move the entire image, never individual strokes.
        val w = cells / h
        grids = lines.map { line ->
            val grid = line.toByteArray(Charsets.US_ASCII)
            if (!drift) listOf(grid) else (-1..1).flatMap { dx ->
                (-1..1).map { dy ->
                    ByteArray(cells) { p ->
                        val x = p / h - dx
                        val y = p % h - dy
                        if (x in 0 until w && y in 0 until h) grid[x * h + y] else '0'.code.toByte()
                    }
                }
            }
        }
    }

    private fun fits(pixels: ByteArray, grid: ByteArray): Boolean {
        var differences = 0
        for (p in pixels.indices) {
            if (pixels[p] != '?'.code.toByte() && pixels[p] != grid[p] && ++differences > 1) return false
        }
        return true
    }

    fun read(input: String): String {
        if (input.length != cells || input.any { it !in "01?" }) return "invalid"
        val pixels = input.toByteArray(Charsets.US_ASCII)
        var yes = 0
        var no = 0
        var notes = 0
        for ((i, poses) in grids.withIndex()) {
            if (poses.any { fits(pixels, it) }) {
                if (i >= words.size) notes++ else if (grants[i]) yes++ else no++
            }
        }
        val verdict = when {
            notes > 0 -> "withheld"
            yes + no == 0 -> "outside"
            no == 0 -> "supports"
            yes == 0 -> "opposes"
            else -> "ambiguous"
        }
        return "$verdict $yes $no" + if (guard) " $notes" else ""
    }
}

fun main() {
    var frame: Window? = null
    for (line in generateSequence(::readLine)) {
        val guard = line.startsWith("guard\t")
        if (guard || line.startsWith("bank\t") || line.startsWith("drift\t")) {
            frame = Window(line.split('\t').drop(1), guard || line.startsWith("drift\t"), guard)
        } else {
            println(requireNotNull(frame).read(line))
        }
    }
}
