package de.youspeed.android.alpha

import java.io.InputStream

object LetterReplay {
    fun checkAll(open: (String) -> InputStream): Int {
        var count = TextReplay.checkAll(open)
        open("letters").bufferedReader(Charsets.UTF_8).useLines { lines ->
            for (row in lines) {
                val fields = row.split('\t')
                require(fields.size == if (fields[0] == "zone") 8 else 12)
                val response = presentLetters(fields.take(7).joinToString("\t"))
                check(response == fields.drop(7).joinToString("\t")) { "Letter response $count" }
                count++
            }
        }
        return count
    }
}
