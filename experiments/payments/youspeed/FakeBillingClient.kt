// Standalone JVM test double. No Play Billing code, account or network.
package lab.youspeed

data class Access(val state: String = "free", val tier: String = "-", val until: Long? = null)

class Driving {
    val available = listOf("warnings", "maps", "trip-log")
}

private data class Receipt(
    val order: String, val owner: String, val revision: Int, val at: Long,
    val action: String, val until: Long?
)

private val release = listOf("speed-play", "youspeed", "youspeed.de", "android", "play",
    "de.youspeed.android", "app release", "test.youspeed.speed-play.year")

private fun decode(line: String): Receipt {
    val v = line.split('|')
    require(v.size == 14 && v.take(8) == release)
    require(v[8].matches(Regex("order-[0-9]+")) && v[9].matches(Regex("user-[0-9]+")))
    val at = v[11].toLong()
    val revision = v[10].toInt()
    require(at >= 0 && revision > 0)
    val end = if (v[12] in setOf("purchased", "grace", "renewed")) {
        v[13].toLong().also { require(it > at) }
    } else {
        require(v[13] == "-")
        null
    }
    return Receipt(v[8], v[9], revision, at, v[12], end)
}

private data class Order(val log: List<Receipt> = emptyList(), val access: Access = Access()) {
    fun append(r: Receipt): Order {
        if (r.revision <= log.size) {
            require(log[r.revision - 1] == r)
            return this
        }
        require(r.revision == log.size + 1)
        log.lastOrNull()?.let { require(it.owner == r.owner && it.at <= r.at) }
        val state = access.state
        val term = access.until
        val live = term != null && r.at < term
        val next = when {
            r.action == "pending" && state == "free" -> Access("pending")
            r.action == "interrupted" && state == "pending" -> Access("interrupted")
            r.action == "cancelled" && state in setOf("pending", "interrupted") -> Access("abandoned")
            r.action == "purchased" && state in setOf("free", "pending", "interrupted") ->
                Access("active", "base", r.until)
            r.action == "expired" && term != null && !live -> Access("expired")
            r.action == "restored" && live -> access
            r.action == "cancelled" && live && state != "cancelled" -> access.copy(state = "cancelled")
            r.action == "upgraded" && live && state == "active" && access.tier == "base" ->
                access.copy(tier = "plus")
            r.action == "renewed" && state != "cancelled" && term != null && r.at <= term
                && r.until != null && r.until > term -> Access("active", access.tier, r.until)
            r.action == "grace" && state == "active" && term == r.at ->
                Access("grace", access.tier, r.until)
            r.action in setOf("refunded", "revoked") && (term != null || state == "expired") ->
                Access(r.action)
            else -> throw IllegalArgumentException("Invalid transition")
        }
        return Order(log + r, next)
    }
}

class FakeBillingClient {
    private var purchases: Map<String, Order> = emptyMap()

    // One callback batch either reconciles entirely or leaves all orders unchanged.
    fun onPurchasesUpdated(batch: List<String>): Boolean {
        val staged = purchases.toMutableMap()
        try {
            for (r in batch.map(::decode).sortedBy { it.revision }) {
                staged[r.order] = (staged[r.order] ?: Order()).append(r)
            }
        } catch (_: IllegalArgumentException) {
            return false
        }
        purchases = staged
        return true
    }

    fun query(order: String, owner: String, hour: Long): Access {
        val purchase = purchases[order] ?: return Access()
        val last = purchase.log.last()
        if (owner != last.owner || hour < last.at) return Access()
        val end = purchase.access.until
        return if (end != null && hour >= end) Access("expired") else purchase.access
    }
}

fun main() {
    val driving = Driving()
    var client = FakeBillingClient()
    for (line in generateSequence(::readLine)) {
        val v = line.split('\t')
        when (v[0]) {
            "reset" -> client = FakeBillingClient()
            "deliver" -> println(if (client.onPurchasesUpdated(v.drop(1))) "ok" else "reject")
            "read" -> {
                val value = client.query(v[1], v[2], v[3].toLong())
                println(listOf(value.state, value.tier, value.until ?: "-",
                    driving.available.joinToString(",")).joinToString("\t"))
            }
            else -> error("Invalid test command")
        }
    }
}
