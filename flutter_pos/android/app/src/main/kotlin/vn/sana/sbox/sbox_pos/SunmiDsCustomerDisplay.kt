package vn.sana.sbox.sbox_pos

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.text.TextPaint
import android.util.Log
import org.json.JSONObject
import sunmi.ds.DSKernel
import sunmi.ds.callback.ICheckFileCallback
import sunmi.ds.callback.IConnectionCallback
import sunmi.ds.callback.IReceiveCallback
import sunmi.ds.callback.ISendCallback
import sunmi.ds.data.DSData
import sunmi.ds.data.DSData.DataType
import sunmi.ds.data.DSFile
import sunmi.ds.data.DSFiles
import sunmi.ds.data.DataPacket
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.text.NumberFormat
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * T1 7" theo docs.sunmi.com (built-in vice screen app):
 * - Chào: TEXT / trình chiếu ảnh
 * - Các giai đoạn khác: ảnh 1024×600 vẽ bằng [CustomerDisplayCanvas] + SHOW_IMG_WELCOME
 */
object SunmiDsCustomerDisplay {
    private const val TAG = "SunmiDsCustomerDisplay"
    private const val W = 1024
    private const val H = 600
    @Volatile
    private var kernel: DSKernel? = null

    @Volatile
    private var appContext: Context? = null

    private val connected = AtomicBoolean(false)
    private val money = NumberFormat.getInstance(Locale("vi", "VN"))
    private val mainHandler = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val gen = AtomicInteger(0)

    @Volatile
    private var pendingJson: String? = null

    @Volatile
    private var lastJson: String? = null

    /** Bỏ qua publish trùng (updatedAtMs đổi liên tục từ Dart). */
    @Volatile
    private var lastContentKey: String? = null


    private val connCb = object : IConnectionCallback {
        override fun onDisConnect() {
            connected.set(false)
            Log.w(TAG, "DSKernel disconnected")
        }

        override fun onConnected(state: IConnectionCallback.ConnState?) {
            Log.i(TAG, "DSKernel connected: $state")
            when (state) {
                IConnectionCallback.ConnState.AIDL_CONN,
                IConnectionCallback.ConnState.VICE_SERVICE_CONN,
                IConnectionCallback.ConnState.VICE_APP_CONN -> {
                    connected.set(true)
                    mainHandler.post { flushPendingOrLast() }
                }
                else -> {}
            }
        }
    }

    private val receiveCb = object : IReceiveCallback {
        override fun onReceiveData(data: DSData?) {}
        override fun onReceiveFile(file: DSFile?) {}
        override fun onReceiveFiles(files: DSFiles?) {}
        override fun onReceiveCMD(cmd: DSData?) {}
    }

    private val sendCb = object : ISendCallback {
        override fun onSendSuccess(taskId: Long) {
            Log.i(TAG, "send ok taskId=$taskId")
        }

        override fun onSendFail(errorId: Int, errorInfo: String?) {
            Log.e(TAG, "send fail id=$errorId info=$errorInfo")
        }

        override fun onSendProcess(totle: Long, sended: Long) {}
    }

    fun isLikelyAvailable(context: Context): Boolean = shouldInit(context)

    fun shouldInit(context: Context): Boolean {
        val model = (Build.MODEL ?: "").uppercase()
        val device = (Build.DEVICE ?: "").uppercase()
        if (model.contains("T1") || device.contains("T1")) return true
        return try {
            context.packageManager.getPackageInfo("sunmi.dsd", 0)
            true
        } catch (_: Exception) {
            false
        }
    }

    @Synchronized
    fun ensureInit(context: Context) {
        if (!shouldInit(context)) {
            Log.i(TAG, "skip DSKernel on ${Build.MODEL}")
            return
        }
        appContext = context.applicationContext
        if (kernel != null) return
        try {
            val k = DSKernel.newInstance()
            k.init(context.applicationContext, connCb)
            k.addReceiveCallback(receiveCb)
            kernel = k
            Log.i(TAG, "DSKernel init")
        } catch (t: Throwable) {
            Log.e(TAG, "DSKernel init failed", t)
            kernel = null
        }
    }

    private fun flushPendingOrLast() {
        val pending = pendingJson
        if (pending != null) {
            pendingJson = null
            showFromJson(pending, force = true)
            return
        }
        val last = lastJson
        if (!last.isNullOrBlank()) {
            showFromJson(last, force = true)
            return
        }
        showIdleWelcome("SBOX POS")
    }

    fun showFromJson(raw: String?, force: Boolean = false) {
        if (!raw.isNullOrBlank()) lastJson = raw
        if (kernel == null) {
            pendingJson = raw
            return
        }
        if (!force && !connected.get()) {
            pendingJson = raw
            return
        }
        if (raw.isNullOrBlank()) {
            lastContentKey = null
            showIdleWelcome("SBOX POS")
            return
        }
        try {
            val j = JSONObject(raw)
            val key = contentKey(j)
            if (!force && key == lastContentKey) {
                Log.i(TAG, "skip duplicate content")
                return
            }
            lastContentKey = key

            val store = j.optString("storeName", "").ifBlank { "SBOX POS" }
            val phase = CustomerDisplayCanvas.phaseOf(j)
            if (phase == "idle") {
                showIdleWithPromos(j, store)
                return
            }
            Log.i(TAG, "render phase=$phase")
            renderAndSendPhase(j, phase)
        } catch (e: Exception) {
            Log.e(TAG, "showFromJson", e)
            lastContentKey = null
            showIdleWelcome("SBOX POS")
        }
    }

    /** Nội dung để bỏ lần đẩy trùng: toàn bộ JSON trừ dấu thời gian / mã máy. */
    private fun contentKey(j: JSONObject): String {
        val copy = JSONObject(j.toString())
        copy.remove("updatedAtMs")
        copy.remove("deviceId")
        return copy.toString()
    }

    fun showText(title: String, content: String) {
        lastContentKey = null
        gen.incrementAndGet()
        showTextTemplate(title, content)
    }

    private fun showIdleWelcome(store: String) {
        gen.incrementAndGet()
        showTextTemplate(store.take(40), "Xin chào quý khách")
    }

    private data class PromoSlide(val url: String, val title: String, val price: Double)

    /** Ảnh slide đã vẽ sẵn 1024×600 theo (url|tên|giá) — vòng sau không tải / vẽ lại. */
    private val slideFiles = java.util.concurrent.ConcurrentHashMap<String, String>()

    /**
     * fileId màn phụ đã nhận cho từng file slide (đường dẫn). Vòng chiếu sau hỏi màn phụ còn file
     * (DSKernel.checkFileExist) rồi chỉ gửi lệnh hiện — không chuyển lại ảnh qua cổng nối mỗi lượt.
     */
    private val slideFileIds = java.util.concurrent.ConcurrentHashMap<String, Long>()

    /**
     * Idle: TRÌNH CHIẾU mọi ảnh promo (ảnh upload + ảnh hàng hóa), đổi sau mỗi idleSeconds.
     * Trước đây chỉ lấy ảnh đầu tiên, gửi nguyên cỡ gốc (vd 1536×1024) → màn T1 cắt / méo, không bao giờ đổi ảnh.
     * Mỗi ảnh được vẽ lên khung 1024×600: nền tối, ảnh hiện trọn (không cắt), dải tên + giá ở đáy.
     * Không có ảnh / tải lỗi hết → màn chào chữ.
     */
    private fun showIdleWithPromos(j: JSONObject, store: String) {
        val ctx = appContext ?: run {
            showIdleWelcome(store)
            return
        }
        if (kernel == null) {
            showIdleWelcome(store)
            return
        }
        val slides = mutableListOf<PromoSlide>()
        val promos = j.optJSONArray("promoItems")
        if (promos != null) {
            for (i in 0 until promos.length()) {
                val o = promos.optJSONObject(i) ?: continue
                val u = o.optString("imageUrl", "").trim()
                if (u.isEmpty() || slides.any { it.url == u }) continue
                val title = o.optString("title", "").trim()
                slides.add(PromoSlide(u, title, o.optDouble("price", 0.0)))
                if (slides.size >= 30) break
            }
        }
        if (slides.isEmpty()) {
            showIdleWelcome(store)
            return
        }
        // DSKernel cần vài giây để chuyển file sang màn phụ — không đổi nhanh hơn 6 giây.
        val seconds = j.optInt("idleSeconds", 8).coerceIn(6, 60)
        val token = gen.incrementAndGet()
        showSlide(ctx, slides, 0, 0, seconds, store, token)
    }

    private fun showSlide(
        ctx: Context,
        slides: List<PromoSlide>,
        index: Int,
        failures: Int,
        seconds: Int,
        store: String,
        token: Int,
    ) {
        if (token != gen.get()) return
        if (failures >= slides.size) {
            // Không ảnh nào tải được (mạng / link hỏng) → màn chào, thử lại sau 60 giây.
            Log.w(TAG, "idle slideshow: all ${slides.size} images failed")
            showTextTemplate(store.take(40), "Xin chào quý khách")
            mainHandler.postDelayed({ showSlide(ctx, slides, 0, 0, seconds, store, token) }, 60_000L)
            return
        }
        val slide = slides[index % slides.size]
        io.execute {
            if (token != gen.get()) return@execute
            val path = try {
                renderSlideFile(ctx, slide, store)
            } catch (t: Throwable) {
                Log.e(TAG, "render slide ${slide.url}", t)
                null
            }
            if (token != gen.get()) return@execute
            if (path == null) {
                mainHandler.post { showSlide(ctx, slides, index + 1, failures + 1, seconds, store, token) }
                return@execute
            }
            sendFullScreenPicture(
                path = path,
                token = token,
                fallbackTitle = store.take(40),
                fallbackBody = listOf("Xin chào quý khách"),
                fallbackFooter = null,
                reuse = true,
            )
            if (slides.size > 1) {
                mainHandler.postDelayed(
                    { showSlide(ctx, slides, index + 1, 0, seconds, store, token) },
                    seconds * 1000L,
                )
            }
        }
    }

    /** Tải ảnh (thu nhỏ khi giải mã), vẽ lên khung 1024×600, lưu JPEG. Trả đường dẫn file hoặc null. */
    private fun renderSlideFile(ctx: Context, slide: PromoSlide, store: String): String? {
        val key = "${slide.url}|${slide.title}|${slide.price}"
        slideFiles[key]?.let { if (File(it).length() > 100) return it }
        val cachedFile = resolveMediaFile(ctx, "sbox_cd_slide_${Integer.toHexString(key.hashCode())}.jpg")
        if (cachedFile.length() > 100) {
            slideFiles[key] = cachedFile.absolutePath
            return cachedFile.absolutePath
        }
        val src = downloadBitmap(slide.url) ?: run {
            Log.w(TAG, "idle promo download fail url=${slide.url}")
            return null
        }
        val bmp = Bitmap.createBitmap(W, H, Bitmap.Config.RGB_565)
        val c = Canvas(bmp)
        c.drawColor(Color.parseColor("#0B1220"))
        val caption = slide.title.ifBlank { store }
        val hasCaption = caption.isNotBlank()
        val captionH = if (hasCaption) 84f else 0f
        // Ảnh hiện trọn trong vùng phía trên dải chữ.
        val boxH = H - captionH
        val scale = minOf(W / src.width.toFloat(), boxH / src.height.toFloat())
        val dw = src.width * scale
        val dh = src.height * scale
        val left = (W - dw) / 2f
        val top = (boxH - dh) / 2f
        c.drawBitmap(
            src,
            null,
            android.graphics.RectF(left, top, left + dw, top + dh),
            Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG),
        )
        src.recycle()
        if (hasCaption) {
            val band = Paint().apply { color = Color.parseColor("#0F172A") }
            c.drawRect(0f, H - captionH, W.toFloat(), H.toFloat(), band)
            val pricePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.WHITE
                textSize = 34f
                typeface = Typeface.DEFAULT_BOLD
            }
            val priceText = if (slide.price > 0.5) formatMoney(slide.price) else ""
            val priceW = if (priceText.isEmpty()) 0f else pricePaint.measureText(priceText) + 36f
            if (priceText.isNotEmpty()) {
                val pill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#DC2626") }
                val pl = W - 28f - priceW
                c.drawRoundRect(android.graphics.RectF(pl, H - captionH + 16f, W - 28f, H - 16f), 12f, 12f, pill)
                c.drawText(priceText, pl + 18f, H - captionH / 2f + 12f, pricePaint)
            }
            val titlePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.WHITE
                textSize = 32f
                typeface = Typeface.DEFAULT_BOLD
            }
            val maxW = W - 56f - priceW - 16f
            val title = android.text.TextUtils.ellipsize(caption, titlePaint, maxW, android.text.TextUtils.TruncateAt.END)
            c.drawText(title.toString(), 28f, H - captionH / 2f + 11f, titlePaint)
        }
        val file = resolveMediaFile(ctx, "sbox_cd_slide_${Integer.toHexString(key.hashCode())}.jpg")
        FileOutputStream(file).use { out -> bmp.compress(Bitmap.CompressFormat.JPEG, 86, out) }
        bmp.recycle()
        try {
            file.setReadable(true, false)
        } catch (_: Exception) {
        }
        if (!file.exists() || file.length() < 100) return null
        slideFiles[key] = file.absolutePath
        return file.absolutePath
    }

    /** Docs 2.1 — two lines of text (7"). */
    private fun showTextTemplate(title: String, content: String) {
        val k = kernel ?: return
        try {
            val inner = JSONObject()
                .put("title", title.take(60))
                .put("content", content.take(400))
                .toString()
            val payload = JSONObject()
                .put("dataModel", "TEXT")
                .put("data", inner)
                .toString()
            val pkg = DSKernel.getDSDPackageName() ?: "sunmi.dsd"
            val packet = DataPacket.Builder(DataType.DATA)
                .recPackName(pkg)
                .data(payload)
                .addCallback(sendCb)
                .isReport(true)
                .build()
            k.sendData(packet)
            Log.i(TAG, "TEXT title=${title.take(30)}")
        } catch (e: Exception) {
            Log.e(TAG, "showTextTemplate", e)
        }
    }

    /**
     * Vẽ giai đoạn (hóa đơn / thanh toán / QR / thành công…) thành ảnh 1024×600 rồi gửi màn phụ.
     * Thành công: giữ ~60 % thời gian `holdSeconds` rồi đổi sang lời cảm ơn (máy thu ngân về màn chờ khi hết giờ).
     */
    private fun renderAndSendPhase(j: JSONObject, phase: String, thanks: Boolean = false) {
        val ctx = appContext ?: return
        if (kernel == null) return
        val token = gen.incrementAndGet()
        io.execute {
            if (token != gen.get()) return@execute
            try {
                // POS bản cũ chỉ gửi URL ảnh QR (img.vietqr.io trả PNG cho HttpURLConnection).
                var qrFallback: Bitmap? = null
                if (phase == "qr" && j.optString("qrPngB64", "").isBlank()) {
                    val url = j.optString("paymentQrUrl", "").trim()
                    if (url.isNotEmpty()) qrFallback = downloadBitmap(url)
                }
                if (token != gen.get()) return@execute
                val bmp = CustomerDisplayCanvas.render(j, W, H, thanks = thanks, qrFallback = qrFallback)
                qrFallback?.recycle()
                val file = resolveBillFile(ctx, token)
                FileOutputStream(file).use { out ->
                    bmp.compress(Bitmap.CompressFormat.JPEG, 90, out)
                }
                bmp.recycle()
                try {
                    file.setReadable(true, false)
                    file.setWritable(true, false)
                } catch (_: Exception) {
                }
                val total = j.optDouble("total", 0.0)
                val title = when (phase) {
                    "paid" -> if (thanks) "Cảm ơn quý khách!" else "Thanh toán thành công"
                    "table" -> j.optString("tableLabel", "").ifBlank { "Chào mừng quý khách" }
                    else -> j.optString("tableLabel", "").ifBlank { "Đơn hàng" }
                }
                if (!file.exists() || file.length() < 100) {
                    showTextTemplate(title.take(40), "TỔNG  ${formatMoney(total)}")
                    return@execute
                }
                pruneOldBillFiles(file.parentFile ?: return@execute, keepToken = token)
                if (token != gen.get()) return@execute
                sendFullScreenPicture(
                    file.absolutePath,
                    token,
                    fallbackTitle = title,
                    fallbackBody = listOf(if (phase == "qr") "Quét mã để chuyển khoản" else ""),
                    fallbackFooter = "TỔNG  ${formatMoney(total)}",
                )
                if (phase == "paid" && !thanks) {
                    val hold = j.optInt("holdSeconds", 8).coerceAtLeast(3)
                    val delay = (hold * 600L).coerceIn(3_000L, 20_000L)
                    mainHandler.postDelayed({
                        if (token == gen.get()) renderAndSendPhase(j, phase, thanks = true)
                    }, delay)
                }
            } catch (e: Throwable) {
                Log.e(TAG, "renderAndSendPhase", e)
                showTextTemplate("SBOX POS", "TỔNG  ${formatMoney(j.optDouble("total", 0.0))}")
            }
        }
    }

    private fun downloadBitmap(urlStr: String): Bitmap? {
        return try {
            val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8_000
                readTimeout = 12_000
                instanceFollowRedirects = true
                requestMethod = "GET"
            }
            LeTrust.apply(conn)
            conn.connect()
            if (conn.responseCode !in 200..299) {
                conn.disconnect()
                return null
            }
            val bytes = conn.inputStream.use { it.readBytes() }
            conn.disconnect()
            if (bytes.size < 200) return null
            // Giải mã thu nhỏ về ~2048px cạnh dài: đủ nét cho khung 1024×600, không tràn RAM.
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 2048) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
        } catch (t: Throwable) {
            Log.w(TAG, "downloadBitmap: ${t.message}")
            null
        }
    }

    private fun resolveBillFile(ctx: Context, token: Int): File {
        val name = "sbox_cd_bill_$token.jpg"
        return resolveMediaFile(ctx, name)
    }

    private fun resolveMediaFile(ctx: Context, name: String): File {
        @Suppress("DEPRECATION")
        val sd = Environment.getExternalStorageDirectory()
        if (sd != null) {
            val dir = File(sd, "sbox_cd")
            try {
                if (!dir.exists()) dir.mkdirs()
                val f = File(dir, name)
                FileOutputStream(f).use { it.write(byteArrayOf()) }
                f.delete()
                return File(dir, name)
            } catch (e: Exception) {
                Log.w(TAG, "sdcard media dir fail, fallback app files: ${e.message}")
            }
        }
        val alt = ctx.getExternalFilesDir(null) ?: ctx.cacheDir
        if (!alt.exists()) alt.mkdirs()
        return File(alt, name)
    }

    private fun pruneOldBillFiles(dir: File, keepToken: Int) {
        try {
            dir.listFiles { f ->
                f.isFile && f.name.startsWith("sbox_cd_bill_") && f.name.endsWith(".jpg")
            }?.forEach { f ->
                if (!f.name.contains("_${keepToken}.jpg") &&
                    !f.name.contains("_${keepToken - 1}.jpg")
                ) {
                    f.delete()
                }
            }
        } catch (_: Exception) {
        }
    }

    /** Docs 2.3 — single picture: sendFile rồi SHOW_IMG_WELCOME + fileId. */
    private fun sendFullScreenPicture(
        path: String,
        token: Int,
        fallbackTitle: String?,
        fallbackBody: List<String>?,
        fallbackFooter: String?,
        reuse: Boolean = false,
    ) {
        val k = kernel ?: return
        if (token != gen.get()) return
        val pkg = DSKernel.getDSDPackageName() ?: "sunmi.dsd"
        val knownId = if (reuse) slideFileIds[path] else null
        if (knownId != null) {
            try {
                k.checkFileExist(knownId, object : ICheckFileCallback {
                    override fun onResult(exist: Boolean) {
                        if (token != gen.get()) return
                        if (exist) {
                            showPictureById(k, pkg, knownId, path)
                        } else {
                            slideFileIds.remove(path)
                            sendFullScreenPicture(path, token, fallbackTitle, fallbackBody, fallbackFooter, reuse)
                        }
                    }

                    override fun onCheckFail() {
                        slideFileIds.remove(path)
                        if (token == gen.get()) {
                            sendFullScreenPicture(path, token, fallbackTitle, fallbackBody, fallbackFooter, reuse)
                        }
                    }
                })
                return
            } catch (e: Exception) {
                Log.w(TAG, "checkFileExist: ${e.message}")
                slideFileIds.remove(path)
            }
        }
        try {
            k.sendFile(pkg, path, object : ISendCallback {
                override fun onSendSuccess(fileId: Long) {
                    if (reuse) slideFileIds[path] = fileId
                    if (token != gen.get()) return
                    try {
                        val json = JSONObject()
                            .put("dataModel", "SHOW_IMG_WELCOME")
                            .put("data", "default")
                            .toString()
                        k.sendCMD(pkg, json, fileId, sendCb)
                        Log.i(TAG, "SHOW_IMG_WELCOME fileId=$fileId path=$path")
                    } catch (e: Exception) {
                        Log.e(TAG, "sendCMD picture", e)
                    }
                }

                override fun onSendFail(errorId: Int, errorInfo: String?) {
                    Log.e(TAG, "sendFile fail id=$errorId info=$errorInfo — fallback TEXT")
                    if (fallbackTitle != null && fallbackBody != null) {
                        val content = buildString {
                            fallbackBody.take(5).forEach { append(it).append('\n') }
                            if (!fallbackFooter.isNullOrBlank()) append(fallbackFooter)
                        }
                        showTextTemplate(fallbackTitle.take(40), content.take(400))
                    }
                }

                override fun onSendProcess(totle: Long, sended: Long) {}
            })
        } catch (e: Exception) {
            Log.e(TAG, "sendFile", e)
            if (fallbackTitle != null) {
                showTextTemplate(fallbackTitle, fallbackFooter ?: "")
            }
        }
    }

    private fun showPictureById(k: DSKernel, pkg: String, fileId: Long, path: String) {
        try {
            val json = JSONObject()
                .put("dataModel", "SHOW_IMG_WELCOME")
                .put("data", "default")
                .toString()
            k.sendCMD(pkg, json, fileId, sendCb)
            Log.i(TAG, "SHOW_IMG_WELCOME (dùng lại) fileId=$fileId path=$path")
        } catch (e: Exception) {
            Log.e(TAG, "sendCMD picture reuse", e)
        }
    }

    private fun formatMoney(v: Double): String = "${money.format(v.toLong())}đ"

}
