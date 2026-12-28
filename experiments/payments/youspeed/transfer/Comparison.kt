package lab.speedfixture

internal class Edition(diary: Diary, exchange: (String) -> String?) {
    private val display = WeekDisplay(diary, exchange)
    val session get() = display.session
    fun step(command: List<String>) = display.process(command)
}
