package vn.sana.sbox.sbox_pos

import android.content.Context
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.RandomAccessFile
import java.nio.Buffer
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.TreeMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/// Giọng thêm nằm trong app ở dạng nén (Opus, `.sva`) cho nhẹ. Lần chọn đầu tiên thì bung ra tệp `.svp` trong bộ nhớ
/// riêng của app, những lần sau đọc thẳng tệp đó. Cách ghi tệp: flutter_client/tool/voice/build_pack.py (`small`).
object VoiceUnpack {
    private const val TAG = "VoiceUnpack"
    private const val RATE = 16000
    private const val FRAME = RATE / 50 // một khung Opus 20 ms
    private const val LEAD = 1600
    private const val MARK_AT = 800
    private const val PAD = 160
    private const val WARM_UP = RATE / 5 // giải nén sớm hơn chỗ cần 200 ms cho tiếng ổn định

    /// Đã bung được bao nhiêu phần trăm giọng đang mở.
    @Volatile
    var percent = 0
        private set

    /// Trả đường dẫn tệp `.svp`, hoặc null nếu máy không bung được.
    fun open(context: Context, asset: String, id: String, result: MethodChannel.Result) {
        val app = context.applicationContext
        thread {
            val path = try {
                synchronized(this) { unpack(app, asset, id) }
            } catch (e: Throwable) {
                Log.w(TAG, "$id: $e")
                null
            }
            Handler(Looper.getMainLooper()).post { result.success(path) }
        }
    }

    private fun unpack(app: Context, asset: String, id: String): String? {
        val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset)
        val dir = File(app.filesDir, "voice").apply { mkdirs() }
        app.assets.open(key).use { s ->
            val start = ByteArray(8)
            var n = 0
            while (n < 8) n += s.read(start, n, 8 - n).also { if (it < 0) return null }
            val h = little(start)
            if (h.getInt(0) != 0x31415653) return null // «SVA1»
            val out = File(dir, "$id-${Integer.toHexString(h.getInt(4))}.svp")
            if (out.exists()) return out.path
            val t0 = System.currentTimeMillis()
            percent = 0
            val tmp = File(dir, "$id.tmp")
            try {
                Voice(s.readBytes()).write(tmp)
            } catch (e: Throwable) {
                tmp.delete() // hết chỗ trống, bộ giải nén lỗi…: không để lại tệp dở
                throw e
            }
            // Bản cũ của cùng giọng (app vừa cập nhật) không dùng nữa.
            dir.listFiles()?.filter { it.name.startsWith("$id-") }?.forEach { it.delete() }
            if (!tmp.renameTo(out)) return null
            Log.i(TAG, "$id: ${out.length()} byte, ${System.currentTimeMillis() - t0} ms")
            return out.path
        }
    }

    private fun little(b: ByteArray) = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)

    /// Nội dung tệp `.sva` sau 8 byte đầu.
    private class Voice(val b: ByteArray) {
        private val v = little(b)
        private val headSize = v.getInt(0)
        private val opusHead: ByteArray

        // Từng gói Opus: vị trí, độ dài trong [b] và mẫu 16 kHz đầu tiên của gói.
        private val packetAt: IntArray
        private val packetLen: IntArray
        private val packetStart: IntArray

        // Từng mảnh âm: vị trí trong tệp .svp, số mẫu, mẫu đầu tiên trong dòng âm thanh.
        private val clipOut: IntArray
        private val clipLen: IntArray
        private val clipStart: IntArray
        private val done = AtomicInteger()

        init {
            val clips = TreeMap<Int, Int>()
            var p = 4 + 12
            repeat(v.getInt(4 + 8)) {
                p += 1 + (b[p].toInt() and 255)
                clips[v.getInt(p)] = v.getInt(p + 4)
                p += 8
            }
            clipOut = clips.keys.map { headSize + it }.toIntArray()
            clipLen = clips.values.toIntArray()
            clipStart = IntArray(clipLen.size)
            var at = LEAD
            for (i in clipLen.indices) {
                clipStart[i] = at
                at += clipLen[i] + PAD
            }
            val count = v.getInt(p)
            opusHead = b.copyOfRange(p + 6, p + 6 + v.getShort(p + 4))
            p += 6 + opusHead.size
            packetAt = IntArray(count)
            packetLen = IntArray(count)
            packetStart = IntArray(count)
            at = 0
            for (i in 0 until count) {
                packetLen[i] = v.getShort(p).toInt() and 65535
                packetAt[i] = p + 2
                packetStart[i] = at
                // Gói gộp (mã 3) ghi số khung ở byte thứ hai.
                at += FRAME * if (b[p + 2].toInt() and 3 == 3) b[p + 3].toInt() and 63 else 1
                p += 2 + packetLen[i]
            }
        }

        fun write(file: File) {
            // Tiếng «tách» phải ở mẫu 800; bộ giải nén của máy có thể chèn hoặc bỏ vài mẫu ở đầu.
            val lead = ShortArray(LEAD)
            var got = 0
            decode(0) { _, x, n ->
                val k = minOf(n, LEAD - got)
                System.arraycopy(x, 0, lead, got, k)
                got += k
                got < LEAD
            }
            val shift = lead.indices.maxByOrNull { Math.abs(lead[it].toInt()) }!! - MARK_AT

            val size = clipOut.last() + (clipLen.last() + 1) / 2
            RandomAccessFile(file, "rw").use {
                it.setLength(size.toLong())
                it.write(b, 4, headSize)
            }
            // Chia đều cho các nhân của máy, mỗi luồng ghi một đoạn riêng của tệp.
            val jobs = Runtime.getRuntime().availableProcessors().coerceIn(1, 4)
            val cut = (0..jobs).map { k ->
                if (k == jobs) clipLen.size else clipStart.indexOfFirst { it >= clipStart.last().toLong() * k / jobs }.coerceAtLeast(0)
            }
            var error: Throwable? = null
            (0 until jobs).map { k ->
                thread {
                    try {
                        clips(file, cut[k], cut[k + 1], shift)
                    } catch (e: Throwable) {
                        error = e
                    }
                }
            }.forEach { it.join() }
            error?.let { throw it }
        }

        /// Bung các mảnh [from] tới trước [to] rồi ghi vào đúng chỗ trong tệp, dạng ADPCM 4 bit.
        private fun clips(file: File, from: Int, to: Int, shift: Int) {
            if (from >= to) return
            val first = clipStart[from] + shift - WARM_UP
            var packet = packetStart.indexOfLast { it <= first }
            if (packet < 0) packet = 0
            RandomAccessFile(file, "rw").use { f ->
                f.seek(clipOut[from].toLong())
                val buf = ByteArray(1 shl 16)
                var used = 0
                var clip = from
                var begin = clipStart[clip] + shift
                val enc = Adpcm()
                decode(packet) { at, x, n ->
                    var i = 0
                    while (i < n && clip < to) {
                        val k = at + i - begin
                        if (k < 0) {
                            i += minOf(-k, n - i)
                            continue
                        }
                        val code = enc.next(x[i].toInt(), k)
                        val last = k == clipLen[clip] - 1
                        if (k and 1 == 1 || last) {
                            buf[used++] = code.toByte()
                            if (used == buf.size) {
                                f.write(buf, 0, used)
                                used = 0
                            }
                        }
                        i++
                        if (last) {
                            percent = done.incrementAndGet() * 100 / clipLen.size
                            if (++clip < to) begin = clipStart[clip] + shift
                        }
                    }
                    clip < to
                }
                check(clip == to) { "thiếu mảnh $clip/$to" }
                f.write(buf, 0, used)
            }
        }

        /// Giải nén từ gói [from]. [use] nhận (vị trí mẫu đầu, mẫu 16 kHz, số mẫu), trả false khi đã đủ.
        private fun decode(from: Int, use: (Int, ShortArray, Int) -> Boolean) {
            // Gọi qua kiểu Buffer: Android cũ chỉ có flip / clear / position trả về Buffer.
            fun ready(x: ByteBuffer) = x.also { (it as Buffer).flip() }
            fun ns(x: Long) = ready(ByteBuffer.allocateDirect(8).order(ByteOrder.nativeOrder()).putLong(x))
            val fmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, 48000, 1)
            val skip = little(opusHead).getShort(10).toInt() and 65535
            fmt.setByteBuffer("csd-0", ready(ByteBuffer.allocateDirect(opusHead.size).put(opusHead)))
            fmt.setByteBuffer("csd-1", ns(skip * 1_000_000_000L / 48000))
            fmt.setByteBuffer("csd-2", ns(80_000_000L))
            val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
            try {
                c.configure(fmt, null, null, 0)
                c.start()
                val info = MediaCodec.BufferInfo()
                var next = from
                var at = packetStart[from]
                var channels = 1
                var step = 3
                var phase = 0
                var raw = ShortArray(0)
                val x = ShortArray(FRAME * 8)
                var idle = 0
                while (idle < 500) {
                    idle++
                    if (next <= packetAt.size) {
                        val i = c.dequeueInputBuffer(if (idle > 1) 2000 else 0)
                        if (i >= 0) {
                            idle = 0
                            val us = (next - from) * 120_000L
                            if (next < packetAt.size) {
                                val q = c.getInputBuffer(i)!!
                                (q as Buffer).clear()
                                q.put(b, packetAt[next], packetLen[next])
                                c.queueInputBuffer(i, 0, packetLen[next], us, 0)
                            } else {
                                c.queueInputBuffer(i, 0, 0, us, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            }
                            next++
                        }
                    }
                    while (true) {
                        val o = c.dequeueOutputBuffer(info, if (next > packetAt.size) 5000 else 0)
                        if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                            channels = c.outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            step = c.outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE) / RATE * channels
                            continue
                        }
                        if (o < 0) break
                        idle = 0
                        val s = c.getOutputBuffer(o)!!.order(ByteOrder.nativeOrder())
                        (s as Buffer).limit(info.offset + info.size)
                        (s as Buffer).position(info.offset)
                        val n = info.size / 2
                        if (raw.size < n) raw = ShortArray(n)
                        s.asShortBuffer().get(raw, 0, n)
                        c.releaseOutputBuffer(o, false)
                        // 48 kHz → 16 kHz: âm gốc chỉ có 16 kHz nên lấy thẳng một trong ba mẫu.
                        var i = phase
                        while (i < n) {
                            var k = 0
                            while (i < n && k < x.size) {
                                x[k++] = raw[i]
                                i += step
                            }
                            if (!use(at, x, k)) return
                            at += k
                        }
                        phase = i - n
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                }
            } finally {
                try { c.stop() } catch (_: Exception) {}
                c.release()
            }
        }
    }

    /// Nén IMA ADPCM: hai mẫu một byte, mẫu trước ở nửa thấp. Mỗi mảnh âm bắt đầu lại từ đầu.
    private class Adpcm {
        private var pred = 0
        private var index = 0
        private var low = 0

        /// Mẫu thứ [k] của mảnh. Trả byte gồm mẫu này và mẫu trước nó (mẫu lẻ), hoặc riêng mẫu này (mẫu chẵn).
        fun next(v: Int, k: Int): Int {
            if (k == 0) {
                pred = 0
                index = 0
            }
            var s = STEPS[index]
            var d = v - pred
            val neg = d < 0
            if (neg) d = -d
            var code = 0
            var q = s shr 3
            var bit = 4
            while (bit > 0) {
                if (d >= s) {
                    code = code or bit
                    d -= s
                    q += s
                }
                s = s shr 1
                bit = bit shr 1
            }
            pred = (if (neg) pred - q else pred + q).coerceIn(-32768, 32767)
            index = (index + INDEX[code]).coerceIn(0, 88)
            if (neg) code = code or 8
            if (k and 1 == 1) return low or (code shl 4)
            low = code
            return code
        }
    }

    private val INDEX = intArrayOf(-1, -1, -1, -1, 2, 4, 6, 8)
    private val STEPS = intArrayOf(
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88,
        97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660,
        4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
        18500, 20350, 22385, 24623, 27086, 29794, 32767,
    )
}
