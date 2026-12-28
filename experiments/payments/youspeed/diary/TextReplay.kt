package de.youspeed.android.alpha

import java.io.InputStream

object TextReplay {
    fun checkAll(open: (String) -> InputStream): Int {
        var count = DiscoveryReplay.checkAll(open)
        open("text").bufferedReader(Charsets.UTF_8).useLines { lines ->
            for (row in lines) {
                val fields = row.split('\t')
                require(fields.size == 14)
                val response = presentReadout(fields.take(7).joinToString("\t"))
                check(response == fields.drop(7).joinToString("\t")) { "Text response $count" }
                count++
            }
        }
        return count
    }
}
