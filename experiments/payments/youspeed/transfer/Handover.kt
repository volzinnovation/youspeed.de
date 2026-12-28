package lab.speedfixture

import java.io.InputStream
import java.util.zip.ZipFile

// Process one independent, scripted opening per run. A failed transfer
// publishes no rows. Reopening an existing diary is not an import operation.
internal class Handover(private val lines: Iterator<String>) {
    private var book: Diary? = null
    private var edition: Edition? = null
    private var count = 0

    private fun take(kind: Char): String {
        val text = lines.next()
        check(text.first() == kind) { "Expected $kind at response $count" }
        val session = edition?.session ?: return text.drop(1)
        return text.drop(1).replace("{session}", session)
    }

    private fun compare(actual: String) {
        check(take('>') == actual) { "Mismatch at response $count" }
        count++
    }

    private fun exchange(request: String): String {
        compare(request)
        return take('<')
    }

    private fun step(cmd: List<String>): String {
        if (cmd.first() == "begin") {
            if (book != null) return "reject"
            val new = when {
                cmd.size == 1 -> Diary()
                cmd.size == 4 -> Archive.restore(cmd[1], cmd[2], cmd[3]) ?: return "reject"
                else -> return "reject"
            }
            book = new
            edition = Edition(new, ::exchange)
            return "ok"
        }
        if (cmd == listOf("copy")) return book?.let(Archive::copy) ?: "empty"
        return edition?.step(cmd) ?: "reject"
    }

    fun run(): Triple<Int,String,String> {
        while (lines.hasNext()) compare(step(take('<').split('\t')))
        check(count > 0)
        return Triple(count,Archive.copy(checkNotNull(book)),checkNotNull(edition).session)
    }
}

internal fun replay(stream: InputStream) = stream.bufferedReader(Charsets.UTF_8).useLines {
    Handover(it.iterator()).run()
}

// Desktop exercise uses exactly the scenario packaged for the disposable host.
fun main(args: Array<String>) {
    ZipFile(args.single()).use { archive ->
        val (count,copy,session) = replay(archive.getInputStream(archive.getEntry("assets/transfer")))
        println(count)
        println(copy)
        // Separate test control for deliberately replaying a retired ticket.
        println(session)
    }
}
