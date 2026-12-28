// Serial console for a single fictional Play account. No location or purchase API.
package lab.speedfixture

import java.util.UUID

private const val sku = "test.youspeed.speed-play.year"
private const val app = "de.youspeed.android"
private const val scope = "speed-play|youspeed|youspeed.de|android|play|$app|app release|$sku"

internal class WeekDisplay(book: Diary = Diary(),
                           private val exchange: (String) -> String? = { println(it); readLine() }) {
    val session = UUID.randomUUID().toString()
    private var order = "order-1"
    private var checks = 0L
    private val diary = Weeks(book) { SpeedClient(::verify) }
    private var day: String? = null
    private var path = "A"
    private var user = "user-1"
    private var consent = false
    private var serial = 0L
    // Local ticket and the deadline accepted by the reports model for this order.
    private var pending: Pair<String, Long>? = null

    // A reply from selection must not answer a later display read. The
    // counter belongs to this console session, even across clear-access.
    private fun verify(request: List<String>): List<String>? {
        if (checks == Long.MAX_VALUE) return null
        val key = "read-$session-" + (++checks)
        val response = exchange((listOf(key) + request).joinToString("\t"))?.split('\t') ?: return null
        return if (response.first() == key) response.drop(1) else null
    }

    private fun status(hour: String) = diary.process(listOf("read", user, order, hour))

    private fun verifiedEnd(hour: String): Long? {
        if (!consent || user != "user-1" || day == null) return null
        val now = hour.toLongOrNull()?.takeIf { it >= 0 && it.toString() == hour } ?: return null
        val notice = listOf("notice", user, order, app, sku, order, scope)
        if (diary.process(notice) != "ok") return null
        val fields = status(hour).split('\t')
        if (fields.size != 4 || fields[0] !in setOf("active", "cancelled", "grace")) return null
        return fields[2].toLongOrNull()?.takeIf { it > now }
    }

    fun process(args: List<String>): String {
        if (args.firstOrNull() == "log" && args.size == 1) {
            return diary.process(listOf("log", day ?: return "reject"))
        }
        if (args.firstOrNull() == "status" && args.size == 2) return status(args[1])
        if (args.firstOrNull() == "show") {
            val ticket = pending ?: return "hidden"
            if (args.size != 3 || ticket.first != args[1]) return "hidden"
            pending = null
            if (ticket.second != verifiedEnd(args[2])) return "hidden"
            val result = diary.process(listOf("compare", day ?: return "hidden", path, user, order, args[2]))
            return if (result.startsWith("comparison\t") || result == "insufficient") result else "hidden"
        }
        // Every edit or new selection invalidates the previous ticket even on A -> B -> A.
        pending = null
        if (args.firstOrNull() in listOf("save", "remove", "clear-access")) return diary.process(args)
        if (args.size != 2) return "reject"
        val value = args[1]
        when {
            args[0] == "select" -> {
                if (serial == Long.MAX_VALUE) return "hidden"
                val end = verifiedEnd(value) ?: return "hidden"
                serial++
                val key = "$session-$serial"
                pending = key to end
                return "selected\t$key"
            }
            args[0] == "order" && value in setOf("order-1", "order-2") -> {
                order = value
                consent = false
            }
            args[0] == "user" && value in setOf("user-1", "user-2") -> {
                user = value
                consent = false
            }
            args[0] == "consent" && value in setOf("yes", "no") -> consent = value == "yes"
            args[0] == "path" && value in setOf("A", "B") -> path = value
            args[0] == "day" && value.toLongOrNull()?.let {
                it.toString() == value && it in 946684800L..4102444799L
            } == true -> day = value
            else -> return "reject"
        }
        return "ok"
    }
}

fun main() {
    val display = WeekDisplay()
    println("session\t" + display.session)
    for (command in generateSequence(::readLine)) println(display.process(command.split('\t')))
}
