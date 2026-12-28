// Command-line fixture compiled with the existing Kotlin reports fake. No Play library.
package lab.speedfixture

import lab.youspeed.Driving
import lab.youspeed.FakeBillingClient

private const val app = "de.youspeed.android"
private const val sku = "test.youspeed.speed-play.year"
private const val release = "speed-play|youspeed|youspeed.de|android|play|$app|app release|$sku"

private fun tick(text: String): Long? =
    text.toLongOrNull()?.takeIf { it >= 0 && it.toString() == text }

internal class SpeedClient(private val verify: (List<String>) -> List<String>? = { request ->
    println(request.joinToString("\t"))
    readLine()?.split('\t')
}) {
    private val reports = FakeBillingClient()
    private val latest = mutableMapOf<String, Int>()

    // Each verified order belongs to one owner throughout this session.
    private val expiredAt = mutableMapOf<String, Long>()

    private fun access(owner: String, order: String, hour: Long): lab.youspeed.Access {
        val value = reports.query(order, owner, hour)
        if (value.state == "expired") expiredAt[order] = maxOf(hour, expiredAt[order] ?: 0L)
        val end = value.until
        if (end != null && end <= (expiredAt[order] ?: 0L)) return lab.youspeed.Access("expired")
        return value
    }

    fun permitsReport(owner: String, order: String, hour: Long): Boolean {
        val value = access(owner, order, hour)
        return value.tier != "-" && (value.until ?: 0L) > hour
    }

    fun process(args: List<String>): String {
        if (args.size < 3 || !args[1].matches(Regex("user-[0-9]+")) ||
            !args[2].matches(Regex("order-[0-9]+"))) return "reject"
        val owner = args[1]
        val order = args[2]
        if (args[0] == "read") {
            if (args.size != 4) return "reject"
            val hour = tick(args[3]) ?: return "reject"
            val value = access(owner, order, hour)
            return listOf(value.state, value.tier, value.until ?: "-",
                          Driving().available.joinToString(",")).joinToString("\t")
        }

        // A Play purchase reference identifies the order across revisions.
        if (args.size != 7 || args[0] != "notice" || args[3] != app || args[4] != sku ||
            args[5] != order || args[6] != release) return "reject"
        val key = listOf("play", owner, order, app, sku)
        val reply = verify(listOf("verify") + key + args[5]) ?: return "reject"
        if (reply.take(6) != listOf("history") + key) return "reject"
        val batch = reply.drop(6)
        if (batch.size < (latest[order] ?: 1)) return "reject"
        batch.asReversed().forEachIndexed { index, row ->
            val v = row.split('|')
            if (v.size != 14 || v[8] != order || v[9] != owner || v[10] != (index + 1).toString() ||
                tick(v[11]) == null || (v[13] != "-" && tick(v[13]) == null)) return "reject"
        }
        // The P3 fake checks every release field and transition and commits atomically.
        if (!reports.onPurchasesUpdated(batch)) return "reject"
        latest[order] = batch.size
        return "ok"
    }
}

fun main() {
    var client = SpeedClient()
    while (true) {
        val line = readLine() ?: break
        if (line == "reinstall") {
            client = SpeedClient()
            println("ok")
        } else println(client.process(line.split('\t')))
    }
}
