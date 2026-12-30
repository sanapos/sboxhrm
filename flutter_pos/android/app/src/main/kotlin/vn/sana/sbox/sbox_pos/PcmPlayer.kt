package vn.sana.sbox.sbox_pos

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.PlaybackParams
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel

/// Phát câu đã ghép từ gói giọng (PCM 16 bit mono) ra loa ngoài.
object PcmPlayer {
    private const val TAG = "PcmPlayer"
    @Volatile private var gen = 0

    /// Trả lời khi phát xong: true = đã phát hết, false = bị dừng hoặc lỗi.
    fun play(pcm: ByteArray, rate: Int, speed: Float, result: MethodChannel.Result) {
        val mine = ++gen
        Thread {
            val ok = try { run(pcm, rate, speed, mine) } catch (e: Exception) {
                Log.w(TAG, "play: ${e.message}")
                false
            }
            Handler(Looper.getMainLooper()).post { result.success(ok) }
        }.start()
    }

    fun stop() { gen++ }

    private fun run(pcm: ByteArray, rate: Int, speed: Float, mine: Int): Boolean {
        if (pcm.size < 2) return true
        val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) return false
        val track = AudioTrack(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build(),
            AudioFormat.Builder()
                .setSampleRate(rate)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build(),
            maxOf(min * 2, rate / 2),
            AudioTrack.MODE_STREAM,
            0,
        )
        try {
            try {
                // Đổi nhanh chậm mà không đổi cao độ giọng.
                track.playbackParams = PlaybackParams().setSpeed(speed.coerceIn(0.5f, 2f)).setPitch(1f)
            } catch (e: Exception) {
                Log.w(TAG, "speed: ${e.message}")
            }
            track.play()
            // Câu ngắn hơn bộ đệm thì máy không chịu phát: chèn im lặng ở đuôi cho đủ, cũng để không cụt chữ cuối.
            val tail = ByteArray(maxOf(min * 2, rate / 2) + rate * 2 / 5)
            for (chunk in arrayOf(pcm, tail)) {
                var at = 0
                while (at < chunk.size) {
                    if (gen != mine) return false
                    val n = track.write(chunk, at, minOf(4096, chunk.size - at))
                    if (n <= 0) return false
                    at += n
                }
            }
            val frames = pcm.size / 2
            val deadline = System.currentTimeMillis() + 3000
            while (track.playbackHeadPosition < frames && System.currentTimeMillis() < deadline) {
                if (gen != mine) return false
                Thread.sleep(20)
            }
            return true
        } finally {
            try {
                track.pause()
                track.flush()
            } catch (_: Exception) {
            }
            track.release()
        }
    }
}
