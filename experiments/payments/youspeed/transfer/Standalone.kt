package lab.speedfixture

internal class Edition(private val diary: Diary, @Suppress("UNUSED_PARAMETER") exchange: (String) -> String?) {
    // The test runner supplies a channel to all editions. This one never uses it.
    val session = "local"
    fun step(command: List<String>) = diary.process(command)
}
