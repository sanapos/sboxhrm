package com.sboxpos.sbox_cloud

import android.app.Activity
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.BinaryCodec
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.nio.ByteBuffer
import java.util.ArrayDeque

/**
 * Hình máy khách khi hỗ trợ từ xa: giải mã H.264 bằng chip, vẽ thẳng vào texture của Flutter.
 * Gói vào (kênh sbox/video/data): [cờ: 1 = khung chính][thời điểm 8 byte][dữ liệu Annex B].
 * Báo ra (kênh sbox/video): size{w,h}, key (thiếu khung chính), fail (máy này không giải được).
 */
class RemoteVideo(private val activity: Activity, private val engine: FlutterEngine) {
    private companion object {
        const val TAG = "RemoteVideo"
        /** Hàng chờ dài hơn chừng này là máy giải không kịp: bỏ, đợi khung chính mới để hình không trễ dần */
        const val MAX_QUEUE = 12
    }

    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "sbox/video")
    private val data = BasicMessageChannel(engine.dartExecutor.binaryMessenger, "sbox/video/data", BinaryCodec.INSTANCE)
    private var producer: TextureRegistry.SurfaceProducer? = null

    // Từ đây trở xuống chỉ dùng trên luồng giải mã
    private val thread = HandlerThread("sbox-video").apply { start() }
    private val work = Handler(thread.looper)
    private var codec: MediaCodec? = null
    private var params: ByteArray? = null
    private var waitKey = true
    private var fails = 0
    /** Cỡ hình chờ báo cho giao diện khi khung đầu tiên đã vẽ xong (không chớp đen lúc máy khách xoay) */
    private var size: Map<String, Int>? = null
    private val queue = ArrayDeque<Packet>()
    private val inputs = ArrayDeque<Int>()

    private class Packet(val pts: Long, val bytes: ByteArray)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> {
                    producer?.release()
                    val p = engine.renderer.createSurfaceProducer()
                    producer = p
                    work.post { fails = 0; drop() }
                    result.success(p.id())
                }
                // Tạm dừng (app xuống nền): nhả bộ giải mã, giữ texture. Khung chính tới thì tự dựng lại.
                "pause" -> { work.post { drop() }; result.success(null) }
                "close" -> {
                    val p = producer
                    producer = null
                    work.post { drop(); main.post { p?.release() } }
                    result.success(null)
                }
                "awake" -> {
                    if (call.arguments == true) activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        data.setMessageHandler { buf, reply ->
            if (buf != null && buf.remaining() > 9) {
                val key = buf.get().toInt() and 1 == 1
                val pts = buf.long
                val bytes = ByteArray(buf.remaining())
                buf.get(bytes)
                work.post { packet(key, Packet(pts, bytes)) }
            }
            reply.reply(null)
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        data.setMessageHandler(null)
        val p = producer
        producer = null
        work.post { drop(); main.post { p?.release() }; thread.quitSafely() }
    }

    private fun tell(method: String, args: Any? = null) = main.post { channel.invokeMethod(method, args) }

    private fun drop() {
        queue.clear()
        inputs.clear()
        params = null
        waitKey = true
        val c = codec ?: return
        codec = null
        try { c.stop() } catch (_: Exception) {}
        try { c.release() } catch (_: Exception) {}
    }

    private fun packet(key: Boolean, p: Packet) {
        if (producer == null) return
        if (key) {
            val sps = H264.nal(p.bytes, 7)
            val pps = H264.nal(p.bytes, 8)
            if (sps != null && pps != null) {
                val now = sps + pps
                // Máy khách xoay hoặc đổi độ nét: cỡ hình mới thì dựng lại bộ giải mã
                if (codec == null || !now.contentEquals(params)) start(sps, pps, now)
            }
            if (codec == null) return
            waitKey = false
        } else if (waitKey || codec == null) {
            tell("key")
            return
        }
        if (queue.size >= MAX_QUEUE) {
            queue.clear()
            if (!key) {
                waitKey = true
                tell("key")
                return
            }
        }
        queue.add(p)
        pump()
    }

    private fun start(sps: ByteArray, pps: ByteArray, all: ByteArray) {
        drop()
        val out = producer ?: return
        var c: MediaCodec? = null
        try {
            val (w, h) = H264.size(sps)
            out.setSize(w, h)
            c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            // Chip không có chế độ này (MediaTek trên Sunmi V2s) thì từ chối cả cấu hình nếu cứ đặt vào.
            val fast = Build.VERSION.SDK_INT >= 30 && c.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
                .isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)
            val f = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
                setByteBuffer("csd-0", ByteBuffer.wrap(sps))
                setByteBuffer("csd-1", ByteBuffer.wrap(pps))
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                if (fast) setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            }
            c.setCallback(callback, work)
            c.configure(f, out.surface, null, 0)
            c.start()
            codec = c
            params = all
            size = mapOf("w" to w, "h" to h)
        } catch (e: Exception) {
            Log.w(TAG, "không dựng được bộ giải mã", e)
            try { c?.release() } catch (_: Exception) {}
            failed()
        }
    }

    private fun failed() {
        drop()
        fails++
        tell(if (fails >= 3) "fail" else "key")
    }

    private val callback = object : MediaCodec.Callback() {
        override fun onInputBufferAvailable(c: MediaCodec, index: Int) {
            if (c !== codec) return
            inputs.add(index)
            pump()
        }

        override fun onOutputBufferAvailable(c: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
            if (c !== codec) return
            try {
                c.releaseOutputBuffer(index, true)
                fails = 0
                size?.let { tell("size", it) }
                size = null
            } catch (e: Exception) {
                Log.w(TAG, "vẽ khung lỗi", e)
            }
        }

        override fun onError(c: MediaCodec, e: MediaCodec.CodecException) {
            if (c !== codec) return
            Log.w(TAG, "giải mã lỗi", e)
            failed()
        }

        override fun onOutputFormatChanged(c: MediaCodec, format: MediaFormat) {}
    }

    private fun pump() {
        val c = codec ?: return
        while (queue.isNotEmpty() && inputs.isNotEmpty()) {
            val p = queue.poll()!!
            val i = inputs.poll()!!
            try {
                val buf = c.getInputBuffer(i)!!
                buf.clear()
                buf.put(p.bytes)
                c.queueInputBuffer(i, 0, p.bytes.size, p.pts, 0)
            } catch (e: Exception) {
                Log.w(TAG, "nạp gói lỗi", e)
                failed()
                return
            }
        }
    }
}

/** Đọc vài thứ cần thiết trong luồng H.264 Annex B. */
object H264 {
    /** Khối (kèm mã mở đầu 4 byte) đầu tiên có loại [type]; null nếu không có. */
    fun nal(d: ByteArray, type: Int): ByteArray? {
        var i = 0
        while (i + 3 < d.size) {
            if (d[i].toInt() == 0 && d[i + 1].toInt() == 0 && d[i + 2].toInt() == 1) {
                val from = i + 3
                if (d[from].toInt() and 0x1f == type) {
                    var to = from + 1
                    while (to + 2 < d.size && !(d[to].toInt() == 0 && d[to + 1].toInt() == 0 && d[to + 2].toInt() <= 1)) to++
                    if (to + 2 >= d.size) to = d.size
                    return byteArrayOf(0, 0, 0, 1) + d.copyOfRange(from, to)
                }
                i = from
            } else i++
        }
        return null
    }

    /** Rộng x cao ghi trong SPS (có mã mở đầu 4 byte). */
    fun size(sps: ByteArray): Pair<Int, Int> {
        // Bỏ byte chống trùng 00 00 03
        val r = ArrayList<Int>()
        var zeros = 0
        for (k in 5 until sps.size) {
            val b = sps[k].toInt() and 0xff
            if (zeros >= 2 && b == 3) { zeros = 0; continue }
            zeros = if (b == 0) zeros + 1 else 0
            r.add(b)
        }
        var at = 0
        fun bit(): Int { val v = (r[at shr 3] shr (7 - (at and 7))) and 1; at++; return v }
        fun bits(n: Int): Int { var v = 0; repeat(n) { v = (v shl 1) or bit() }; return v }
        fun ue(): Int { var z = 0; while (bit() == 0) z++; return (1 shl z) - 1 + bits(z) }
        fun se(): Int { val v = ue(); return if (v and 1 == 1) (v + 1) / 2 else -(v / 2) }
        val profile = bits(8)
        bits(16)
        ue()
        var chroma = 1
        if (profile in setOf(100, 110, 122, 244, 44, 83, 86, 118, 128)) {
            chroma = ue()
            if (chroma == 3) bit()
            ue(); ue(); bit()
            if (bit() == 1) for (k in 0 until (if (chroma != 3) 8 else 12)) if (bit() == 1) {
                var last = 8
                var next = 8
                for (j in 0 until (if (k < 6) 16 else 64)) {
                    if (next != 0) next = (last + se() + 256) % 256
                    if (next != 0) last = next
                }
            }
        }
        ue()
        when (ue()) {
            0 -> ue()
            1 -> { bit(); se(); se(); repeat(ue()) { se() } }
        }
        ue(); bit()
        val mbW = ue() + 1
        val mapH = ue() + 1
        val frameOnly = bit()
        if (frameOnly == 0) bit()
        bit()
        var w = mbW * 16
        var h = (2 - frameOnly) * mapH * 16
        if (bit() == 1) {
            val ux = if (chroma == 1 || chroma == 2) 2 else 1
            val uy = (if (chroma == 1) 2 else 1) * (2 - frameOnly)
            w -= (ue() + ue()) * ux
            h -= (ue() + ue()) * uy
        }
        check(w in 16..8192 && h in 16..8192) { "cỡ hình lạ $w x $h" }
        return w to h
    }
}
