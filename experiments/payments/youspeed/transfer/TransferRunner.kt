package lab.speedfixture

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle

class TransferRunner : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val result = Bundle()
        val code = try {
            val (count,_) = replay(targetContext.assets.open("transfer"))
            result.putInt("responses",count)
            Activity.RESULT_OK
        } catch (_: Exception) {
            result.putString("failure","Lokale Übergabe prüfen")
            Activity.RESULT_CANCELED
        }
        finish(code,result)
    }
}
