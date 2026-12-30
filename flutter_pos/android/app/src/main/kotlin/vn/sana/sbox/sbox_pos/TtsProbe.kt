package vn.sana.sbox.sbox_pos

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.util.Log
import java.util.Locale

/// Dò các bộ đọc (TTS) đang bật trên máy, bộ nào có tiếng Việt.
/// Mở lần lượt từng bộ rồi đóng ngay, máy ít RAM không phải giữ nhiều bộ cùng lúc.
object TtsProbe {
    private const val TAG = "TtsProbe"
    private const val GOOGLE = "com.google.android.tts"
    private const val INIT_TIMEOUT_MS = 6000L
    val VI = Locale("vi", "VN")

    fun probe(context: Context, done: (Map<String, Any>) -> Unit) {
        val app = context.applicationContext
        val pm = app.packageManager
        val services = try {
            pm.queryIntentServices(Intent(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE), 0)
        } catch (e: Exception) {
            Log.w(TAG, "queryIntentServices: ${e.message}")
            emptyList()
        }
        val packages = services.mapNotNull { it.serviceInfo?.packageName }.distinct()
        val labels = services.associate {
            (it.serviceInfo?.packageName ?: "") to (it.loadLabel(pm)?.toString() ?: "")
        }
        val def = Settings.Secure.getString(app.contentResolver, "tts_default_synth") ?: ""
        val out = ArrayList<Map<String, Any>>()

        fun next(i: Int) {
            if (i >= packages.size) {
                done(
                    mapOf(
                        "engines" to out,
                        "googleInstalled" to installed(pm, GOOGLE),
                        "googleEnabled" to enabled(pm, GOOGLE),
                        "playStore" to enabled(pm, "com.android.vending"),
                    )
                )
                return
            }
            val pkg = packages[i]
            check(app, pkg) { vi, offline ->
                Log.i(TAG, "$pkg vi=$vi offline=$offline")
                out.add(
                    mapOf(
                        "package" to pkg,
                        "label" to (labels[pkg] ?: ""),
                        "isDefault" to (pkg == def),
                        "vi" to vi,
                        "offline" to offline,
                    )
                )
                next(i + 1)
            }
        }
        next(0)
    }

    private fun installed(pm: PackageManager, pkg: String): Boolean = try {
        pm.getApplicationInfo(pkg, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    private fun enabled(pm: PackageManager, pkg: String): Boolean = try {
        pm.getApplicationInfo(pkg, 0).enabled
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    private fun check(app: Context, pkg: String, done: (Boolean, Boolean) -> Unit) {
        val main = Handler(Looper.getMainLooper())
        var tts: TextToSpeech? = null
        var finished = false
        fun finish(vi: Boolean, offline: Boolean) {
            if (finished) return
            finished = true
            main.removeCallbacksAndMessages(null)
            try { tts?.shutdown() } catch (_: Exception) {}
            done(vi, offline)
        }
        main.postDelayed({ finish(false, false) }, INIT_TIMEOUT_MS)
        tts = TextToSpeech(app, { status ->
            // Đợi biến tts được gán xong rồi mới hỏi (listener có thể chạy ngay trong constructor).
            main.post {
                val engine = tts
                if (status != TextToSpeech.SUCCESS || engine == null) finish(false, false)
                else finish(hasVi(engine), hasOfflineVi(engine))
            }
        }, pkg)
    }

    fun hasVi(engine: TextToSpeech): Boolean = try {
        engine.isLanguageAvailable(VI) >= TextToSpeech.LANG_AVAILABLE
    } catch (_: Exception) {
        false
    }

    fun hasOfflineVi(engine: TextToSpeech): Boolean = try {
        engine.voices?.any {
            it.locale.language.equals("vi", ignoreCase = true) &&
                !it.isNetworkConnectionRequired &&
                it.features?.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) != true
        } == true
    } catch (_: Exception) {
        false
    }
}
