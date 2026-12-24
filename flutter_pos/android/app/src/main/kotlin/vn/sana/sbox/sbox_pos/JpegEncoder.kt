package vn.sana.sbox.sbox_pos

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import kotlin.concurrent.thread

/** Nén điểm ảnh RGBA (đã nhân alpha) ra JPEG nền trắng — nén bằng Dart trên máy POS yếu mất hơn chục giây. */
object JpegEncoder {
    const val CHANNEL = "sbox/jpeg_encoder"

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val rgba = call.argument<ByteArray>("rgba")
        val w = call.argument<Int>("width") ?: 0
        val h = call.argument<Int>("height") ?: 0
        val q = call.argument<Int>("quality") ?: 85
        if (call.method != "encode") return result.notImplemented()
        if (rgba == null || w <= 0 || h <= 0 || rgba.size != w * h * 4) return result.error("args", "Ảnh không hợp lệ", null)
        val main = Handler(Looper.getMainLooper())
        thread(name = "jpeg-encoder") {
            try {
                val src = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                src.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
                val flat = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                Canvas(flat).apply {
                    drawColor(Color.WHITE)
                    drawBitmap(src, 0f, 0f, null)
                }
                src.recycle()
                val out = ByteArrayOutputStream(w * h / 4)
                val ok = flat.compress(Bitmap.CompressFormat.JPEG, q.coerceIn(40, 95), out)
                flat.recycle()
                val bytes = out.toByteArray()
                main.post { if (ok) result.success(bytes) else result.error("encode", "Không nén được ảnh", null) }
            } catch (e: Throwable) {
                main.post { result.error("encode", e.message, null) }
            }
        }
    }
}
