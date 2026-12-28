package lab.speedfixture

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle

class DiaryRunner : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val result = Bundle()
        val code = try {
            result.putInt("responses", Replay.checkAll { targetContext.assets.open(it) })
            Activity.RESULT_OK
        } catch (_: Exception) {
            result.putString("failure", "Lokalen Test prüfen")
            Activity.RESULT_CANCELED
        }
        finish(code, result)
    }
}
