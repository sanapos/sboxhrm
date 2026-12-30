package vn.sana.sbox

import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import io.flutter.plugin.common.MethodChannel

/// Đọc bằng một bộ đọc KHÁC bộ mặc định của máy (máy để Pico mặc định nhưng có Google).
/// Không dùng `setEngine` của flutter_tts: bộ đọc nối lại là plugin trả lời hai lần, app văng trên Android 7.
object KdsTts {
    private const val TAG = "KdsTts"
    private val main = Handler(Looper.getMainLooper())
    private var tts: TextToSpeech? = null
    private var engine: String? = null
    private var ready = false
    private val waiting = HashMap<String, MethodChannel.Result>()
    private var seq = 0

    /// Trả lời khi đọc xong: true = đã đọc, false = không đọc được.
    fun speak(context: Context, pkg: String, text: String, rate: Float, result: MethodChannel.Result) {
        if (pkg.isBlank() || text.isBlank()) {
            result.success(false)
            return
        }
        val cur = tts
        if (cur != null && ready && engine == pkg) {
            say(cur, text, rate, result)
            return
        }
        close()
        engine = pkg
        var created: TextToSpeech? = null
        created = TextToSpeech(context.applicationContext, { status ->
            main.post {
                val e = created
                if (e == null || tts !== e) {
                    result.success(false)
                } else if (status != TextToSpeech.SUCCESS || !TtsProbe.hasVi(e)) {
                    Log.w(TAG, "$pkg không mở được (status=$status)")
                    close()
                    result.success(false)
                } else {
                    ready = true
                    e.setOnUtteranceProgressListener(progress)
                    say(e, text, rate, result)
                }
            }
        }, pkg)
        tts = created
    }

    fun stop() {
        try { tts?.stop() } catch (_: Exception) {}
        finishAll(false)
    }

    fun close() {
        ready = false
        engine = null
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Exception) {
        }
        tts = null
        finishAll(false)
    }

    private fun say(e: TextToSpeech, text: String, rate: Float, result: MethodChannel.Result) {
        val id = "kds-${++seq}"
        waiting[id] = result
        e.language = TtsProbe.VI
        e.setSpeechRate(rate)
        val r = try {
            e.speak(text, TextToSpeech.QUEUE_FLUSH, Bundle(), id)
        } catch (_: Exception) {
            TextToSpeech.ERROR
        }
        if (r != TextToSpeech.SUCCESS) finish(id, false)
    }

    private val progress = object : UtteranceProgressListener() {
        override fun onStart(id: String) {}
        override fun onDone(id: String) = finish(id, true)
        @Deprecated("")
        override fun onError(id: String) = finish(id, false)
        override fun onError(id: String, code: Int) = finish(id, false)
        override fun onStop(id: String, interrupted: Boolean) = finish(id, false)
    }

    private fun finish(id: String, ok: Boolean) {
        main.post { waiting.remove(id)?.success(ok) }
    }

    private fun finishAll(ok: Boolean) {
        val all = waiting.values.toList()
        waiting.clear()
        all.forEach { it.success(ok) }
    }
}
