package vn.sana.sbox.sbox_pos

import android.app.ActivityOptions
import android.app.Presentation
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Typeface
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Display
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.text.NumberFormat
import java.util.Locale
import java.util.concurrent.Executors
import java.lang.ref.WeakReference

class CustomerDisplayActivity : FlutterActivity() {
    override fun getCachedEngineId(): String = ENGINE_ID

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        CustomerDisplayController.registerHost(this)
    }

    override fun onDestroy() {
        CustomerDisplayController.unregisterHost(this)
        super.onDestroy()
    }

    companion object {
        const val ENGINE_ID = "sbox_customer_display_engine"
        const val ROUTE = "/customer-display"
        private const val METHOD = "com.sboxhrm/customer_display"
        private const val EVENTS = "com.sboxhrm/customer_display_events"

        fun ensureEngine(context: Context): FlutterEngine {
            FlutterEngineCache.getInstance().get(ENGINE_ID)?.let { return it }
            val engine = FlutterEngine(context.applicationContext)
            try {
                GeneratedPluginRegistrant.registerWith(engine)
            } catch (_: Exception) {
            }
            registerChannels(engine, context.applicationContext)
            engine.navigationChannel.setInitialRoute(ROUTE)
            // Điểm vào riêng `customerDisplayMain` (main.dart): không chạy main() đầy đủ của máy thu ngân.
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(
                    io.flutter.FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                    "customerDisplayMain",
                ),
            )
            FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
            return engine
        }

        fun registerChannels(engine: FlutterEngine, context: Context) {
            MethodChannel(engine.dartExecutor.binaryMessenger, METHOD)
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "listDisplays" ->
                            result.success(CustomerDisplayController.listDisplays(context))
                        "hasSecondaryDisplay" ->
                            result.success(CustomerDisplayController.hasSecondaryDisplay(context))
                        "show" -> result.success(false)
                        "hide" -> {
                            CustomerDisplayController.hide()
                            result.success(true)
                        }
                        "setAuth" -> {
                            LeTrust.setAuth(call.argument<String>("token"), call.argument<String>("baseUrl"))
                            result.success(true)
                        }
                        "setLocal" -> {
                            CustomerDisplayController.setLocal(
                                context,
                                call.argument<Boolean>("on") != false,
                                call.argument<String>("mode"),
                                call.argument<String>("storeName"),
                            )
                            result.success(true)
                        }
                        "publish" -> {
                            val json = call.argument<String>("json") ?: ""
                            CustomerDisplayController.publish(context, json)
                            result.success(true)
                        }
                        "read" -> result.success(CustomerDisplayController.read(context))
                        else -> result.notImplemented()
                    }
                }
            EventChannel(engine.dartExecutor.binaryMessenger, EVENTS)
                .setStreamHandler(object : EventChannel.StreamHandler {
                    private var sink: EventChannel.EventSink? = null

                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        sink = events
                        CustomerDisplayController.attachEventSink(events)
                        val current = CustomerDisplayController.read(context)
                        if (!current.isNullOrBlank()) events?.success(current)
                    }

                    override fun onCancel(arguments: Any?) {
                        CustomerDisplayController.detachEventSink(sink)
                        sink = null
                    }
                })
        }
    }
}

/** Flutter UI đầy đủ trên màn phụ (nặng — chỉ khi chọn androidFlutter). */
class CustomerDisplayFlutterPresentation(
    context: Context,
    display: Display,
) : Presentation(context, display) {
    private var flutterView: FlutterView? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val engine = CustomerDisplayActivity.ensureEngine(context)
        val view = FlutterView(context)
        view.attachToFlutterEngine(engine)
        flutterView = view
        setContentView(
            view,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        engine.lifecycleChannel.appIsResumed()
    }

    override fun onStop() {
        flutterView?.detachFromFlutterEngine()
        flutterView = null
        super.onStop()
    }
}

/**
 * T1 nhẹ: chỉ TextView + ImageView (bill + VietQR).
 * Không FlutterEngine thứ 2.
 */
class CustomerDisplayNativePresentation(
    context: Context,
    display: Display,
) : Presentation(context, display) {
    private val mainHandler = Handler(Looper.getMainLooper())
    // var: luồng tải ảnh đóng ở onStop (trước đây mỗi lần dựng lại màn khách rò 1 luồng), mở lại ở onStart.
    private var io = Executors.newSingleThreadExecutor()
    private val money = NumberFormat.getInstance(Locale("vi", "VN"))

    private lateinit var titleView: TextView
    private lateinit var subtitleView: TextView
    private lateinit var linesView: TextView
    private lateinit var totalView: TextView
    private lateinit var hintView: TextView
    private lateinit var qrView: ImageView
    private lateinit var promoView: ImageView

    private var qrLoadToken = 0
    private var promoLoadToken = 0

    /** Ảnh giai đoạn (hóa đơn / thanh toán / QR / thành công) vẽ bằng [CustomerDisplayCanvas], phủ toàn màn. */
    private lateinit var billView: ImageView
    private var billToken = 0

    /** Ảnh trình chiếu đã tải (theo URL) — vòng chiếu sau không tải lại qua mạng. */
    private val promoCache = object : android.util.LruCache<String, Bitmap>(
        (Runtime.getRuntime().maxMemory() / 8 / 1024).toInt().coerceAtLeast(4 * 1024),
    ) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount / 1024
    }
    private lateinit var scrollView: ScrollView
    private var promoUrls: List<String> = emptyList()
    private var promoIndex = 0
    private var promoSeconds = 8
    private val promoTick = object : Runnable {
        override fun run() {
            if (promoUrls.size < 2) return
            promoIndex = (promoIndex + 1) % promoUrls.size
            loadPromo(promoUrls[promoIndex])
            mainHandler.postDelayed(this, promoSeconds * 1000L)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pad = dp(16)
        val root = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.WHITE)
            setPadding(pad, pad, pad, pad)
        }

        titleView = TextView(context).apply {
            setTextColor(Color.parseColor("#0F172A"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            typeface = Typeface.DEFAULT_BOLD
            text = "SBOX POS"
        }
        subtitleView = TextView(context).apply {
            setTextColor(Color.parseColor("#147A7C"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            text = "Xin chào quý khách"
        }
        linesView = TextView(context).apply {
            setTextColor(Color.parseColor("#E2E8F0"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            setLineSpacing(0f, 1.25f)
        }
        totalView = TextView(context).apply {
            setTextColor(Color.parseColor("#38BDF8"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 28f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.END
            text = "0đ"
        }
        hintView = TextView(context).apply {
            setTextColor(Color.parseColor("#64748B"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            text = ""
        }
        qrView = ImageView(context).apply {
            adjustViewBounds = true
            scaleType = ImageView.ScaleType.FIT_CENTER
            visibility = android.view.View.GONE
            setBackgroundColor(Color.WHITE)
            setPadding(dp(8), dp(8), dp(8), dp(8))
        }
        promoView = ImageView(context).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            visibility = android.view.View.GONE
        }

        val scroll = ScrollView(context).apply {
            scrollView = this
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            addView(
                linesView,
                ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ),
            )
        }

        root.addView(titleView)
        root.addView(subtitleView)
        root.addView(promoView, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            0,
            1f,
        ).apply { topMargin = dp(10) })
        root.addView(scroll)
        root.addView(totalView, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = dp(8) })
        root.addView(hintView, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = dp(6) })
        root.addView(qrView, LinearLayout.LayoutParams(
            dp(220),
            dp(220),
        ).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            topMargin = dp(8)
        })

        billView = ImageView(context).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            setBackgroundColor(Color.WHITE)
            visibility = android.view.View.GONE
        }
        val frame = FrameLayout(context)
        frame.addView(root, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        frame.addView(billView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        setContentView(frame)
        applyJson(CustomerDisplayController.read(context))
    }

    fun applyJson(raw: String?) {
        if (raw.isNullOrBlank()) {
            hideBill()
            showIdle(null, emptyList(), 8)
            return
        }
        try {
            val j = JSONObject(raw)
            val store = j.optString("storeName", "").ifBlank { "SBOX POS" }
            val phase = CustomerDisplayCanvas.phaseOf(j)
            if (phase == "idle") {
                hideBill()
                showIdle(store, promoImages(j.optJSONArray("promoItems")), j.optInt("idleSeconds", 8))
                return
            }
            stopPromos()
            renderPhase(j, phase, thanks = false)
        } catch (_: Exception) {
            hideBill()
            showIdle(null, emptyList(), 8)
        }
    }

    private fun hideBill() {
        billToken++
        billView.visibility = android.view.View.GONE
        billView.setImageDrawable(null)
    }

    /** Vẽ nền (máy yếu) rồi hiện; «Thanh toán thành công» giữ ~60 % `holdSeconds` rồi sang lời cảm ơn. */
    private fun renderPhase(j: JSONObject, phase: String, thanks: Boolean) {
        val token = ++billToken
        val dm = context.resources.displayMetrics
        val scale = minOf(1f, 1920f / maxOf(dm.widthPixels, dm.heightPixels).coerceAtLeast(1))
        val w = (dm.widthPixels * scale).toInt().coerceAtLeast(320)
        val h = (dm.heightPixels * scale).toInt().coerceAtLeast(240)
        runIo {
            var qrFallback: Bitmap? = null
            if (phase == "qr" && j.optString("qrPngB64", "").isBlank()) {
                val url = j.optString("paymentQrUrl", "").trim()
                if (url.isNotEmpty()) qrFallback = downloadBitmap(url, maxSide = 512)
            }
            val bmp = try {
                CustomerDisplayCanvas.render(j, w, h, thanks = thanks, qrFallback = qrFallback)
            } catch (_: Throwable) {
                null
            }
            mainHandler.post {
                if (token != billToken || bmp == null) return@post
                billView.setImageBitmap(bmp)
                billView.visibility = android.view.View.VISIBLE
                if (phase == "paid" && !thanks) {
                    val hold = j.optInt("holdSeconds", 8).coerceAtLeast(3)
                    mainHandler.postDelayed({
                        if (token == billToken) renderPhase(j, phase, thanks = true)
                    }, (hold * 600L).coerceIn(3_000L, 20_000L))
                }
            }
        }
    }

    private fun stopPromos() {
        mainHandler.removeCallbacks(promoTick)
        promoLoadToken++
    }

    /** Chờ khách: trình chiếu mọi ảnh (đổi sau idleSeconds) chiếm phần còn lại của màn, ảnh hiện trọn. */
    private fun showIdle(store: String?, urls: List<String>, seconds: Int) {
        stopPromos()
        promoUrls = urls
        promoSeconds = seconds.coerceIn(3, 60)
        promoIndex = 0
        scrollView.visibility = if (urls.isEmpty()) android.view.View.VISIBLE else android.view.View.GONE
        showIdleText(store, urls.firstOrNull())
        if (urls.size > 1) mainHandler.postDelayed(promoTick, promoSeconds * 1000L)
    }

    private fun showIdleText(store: String?, promoUrl: String?) {
        titleView.text = store?.ifBlank { "SBOX POS" } ?: "SBOX POS"
        subtitleView.text = "Xin chào quý khách"
        linesView.text = ""
        totalView.text = ""
        hintView.text = "Chờ phục vụ"
        qrView.visibility = android.view.View.GONE
        qrView.setImageDrawable(null)
        if (!promoUrl.isNullOrBlank()) {
            promoView.visibility = android.view.View.VISIBLE
            loadPromo(promoUrl)
        } else {
            promoView.visibility = android.view.View.GONE
            promoView.setImageDrawable(null)
        }
    }

    private fun promoImages(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        val out = mutableListOf<String>()
        for (i in 0 until arr.length()) {
            val img = arr.optJSONObject(i)?.optString("imageUrl", "")?.trim().orEmpty()
            if (img.isNotEmpty() && img !in out) out.add(img)
            if (out.size >= 30) break
        }
        return out
    }

    private fun loadQr(url: String) {
        val token = ++qrLoadToken
        runIo {
            val bmp = downloadBitmap(url, maxSide = 512)
            mainHandler.post {
                if (token != qrLoadToken) return@post
                if (bmp != null) qrView.setImageBitmap(bmp)
            }
        }
    }

    private fun loadPromo(url: String) {
        val token = ++promoLoadToken
        promoCache.get(url)?.let {
            promoView.setImageBitmap(it)
            return
        }
        runIo {
            val bmp = downloadBitmap(url, maxSide = 1280)
            if (bmp != null) promoCache.put(url, bmp)
            mainHandler.post {
                if (token != promoLoadToken) return@post
                if (bmp != null) promoView.setImageBitmap(bmp)
            }
        }
    }

    private fun downloadBitmap(url: String, maxSide: Int): Bitmap? {
        return try {
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 10000
                instanceFollowRedirects = true
            }
            LeTrust.apply(conn)
            if (conn.responseCode !in 200..299) return null
            val bytes = conn.inputStream.use { it.readBytes() }
            // Giải mã thu nhỏ ngay (inSampleSize): ảnh 4000px không làm tràn RAM máy yếu.
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
            run {
                val raw = BitmapFactory.decodeByteArray(
                    bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample },
                ) ?: return null
                val w = raw.width
                val h = raw.height
                val longest = maxOf(w, h)
                if (longest <= maxSide) return raw
                val scale = maxSide.toFloat() / longest
                Bitmap.createScaledBitmap(
                    raw,
                    (w * scale).toInt().coerceAtLeast(1),
                    (h * scale).toInt().coerceAtLeast(1),
                    true,
                )
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun fmtQty(q: Double): String {
        return if (q == q.toLong().toDouble()) q.toLong().toString()
        else String.format(Locale.US, "%.2f", q)
    }

    private fun dp(v: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            v.toFloat(),
            context.resources.displayMetrics,
        ).toInt()

    /** Gửi việc nền — bỏ qua khi màn đã dừng (executor đóng), không văng RejectedExecutionException. */
    private fun runIo(block: () -> Unit) {
        if (io.isShutdown) return
        try {
            io.execute(block)
        } catch (_: java.util.concurrent.RejectedExecutionException) {
        }
    }

    override fun onStart() {
        super.onStart()
        if (io.isShutdown) io = Executors.newSingleThreadExecutor()
    }

    override fun onStop() {
        stopPromos()
        io.shutdownNow()
        super.onStop()
    }
}

object CustomerDisplayController {
    private const val PREFS = "sbox_customer_display"
    private const val KEY_STATE = "state_json"

    private var flutterPresentation: CustomerDisplayFlutterPresentation? = null
    private var nativePresentation: CustomerDisplayNativePresentation? = null
    private var hostedActivity: WeakReference<CustomerDisplayActivity>? = null
    /** true khi đang đẩy bill qua Sunmi DSKernel (T1 7″), không phải Presentation. */
    private var usingDsKernel: Boolean = false
    private var activeMode: String = "t1Native"
    private const val KEY_LOCAL_ON = "local_on"

    /**
     * Màn khách tại máy (T1 7″ DSKernel / Presentation native) có nhận bill không.
     * Tắt khi thiết lập chọn «Window / trình duyệt» hoặc tắt «Bật màn hình phụ» — trước đây
     * màn 7″ vẫn hiện bill trong cả hai trường hợp. Lưu prefs: đúng ngay từ lần publish đầu sau khi mở app.
     */
    fun isLocalOn(context: Context): Boolean = prefs(context).getBoolean(KEY_LOCAL_ON, true)

    fun setLocal(context: Context, on: Boolean, mode: String?, storeName: String?) {
        val was = isLocalOn(context)
        prefs(context).edit().putBoolean(KEY_LOCAL_ON, on).apply()
        if (!mode.isNullOrBlank()) activeMode = normalizeMode(mode)
        if (on == was) return
        if (!on) {
            hidePresentations()
            // Màn 7″ không tắt được bằng lệnh: về màn chào (dừng trình chiếu + xóa bill đang hiện).
            if (SunmiDsCustomerDisplay.isLikelyAvailable(context)) {
                try {
                    SunmiDsCustomerDisplay.ensureInit(context)
                    SunmiDsCustomerDisplay.showText(
                        storeName?.takeIf { it.isNotBlank() }?.take(40) ?: "SBOX POS",
                        "Xin chào quý khách",
                    )
                } catch (_: Exception) {
                }
            }
            usingDsKernel = false
        } else {
            val json = read(context)
            if (nativePresentation == null && flutterPresentation == null &&
                SunmiDsCustomerDisplay.isLikelyAvailable(context)
            ) {
                try {
                    SunmiDsCustomerDisplay.ensureInit(context)
                    SunmiDsCustomerDisplay.showFromJson(json, force = true)
                    usingDsKernel = true
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun normalizeMode(mode: String?): String {
        val resolved = (mode ?: "t1Native").trim().lowercase(Locale.US)
        return when {
            resolved.contains("flutter") || resolved == "android" -> "androidFlutter"
            resolved.contains("window") || resolved == "web" || resolved == "browser" -> "window"
            else -> "t1Native"
        }
    }
    private val eventSinks = java.util.concurrent.CopyOnWriteArrayList<EventChannel.EventSink>()

    fun registerHost(activity: CustomerDisplayActivity) {
        hostedActivity = WeakReference(activity)
    }

    fun unregisterHost(activity: CustomerDisplayActivity) {
        if (hostedActivity?.get() === activity) hostedActivity = null
    }

    fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun publish(context: Context, json: String) {
        prefs(context).edit().putString(KEY_STATE, json).apply()
        for (sink in eventSinks) {
            try {
                sink.success(json)
            } catch (_: Exception) {
            }
        }
        if (!isLocalOn(context)) return
        try {
            nativePresentation?.applyJson(json)
        } catch (_: Exception) {
        }
        // T1: đẩy DSKernel trên máy Sunmi — trừ khi màn phụ đang do Presentation (native / Flutter) vẽ:
        // cả hai cùng hiện lên một màn phụ thì che nhau (ảnh DSKernel bị Presentation phủ mất).
        if (nativePresentation == null && flutterPresentation == null &&
            SunmiDsCustomerDisplay.isLikelyAvailable(context)
        ) {
            usingDsKernel = true
            try {
                SunmiDsCustomerDisplay.ensureInit(context)
                SunmiDsCustomerDisplay.showFromJson(json)
            } catch (_: Exception) {
            }
        }
    }

    fun read(context: Context): String? = prefs(context).getString(KEY_STATE, null)

    fun listDisplays(context: Context): List<Map<String, Any?>> {
        val dm = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        return dm.displays.map { d ->
            mapOf(
                "id" to d.displayId,
                "name" to (d.name ?: "Display ${d.displayId}"),
                "isPrimary" to (d.displayId == Display.DEFAULT_DISPLAY),
                "isSecondary" to isSecondaryDisplay(d),
            )
        }
    }

    fun secondaryDisplays(context: Context): List<Display> {
        val info = context.applicationInfo
        allowOverlayDisplays = (info.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0 ||
            context.packageName.endsWith(".qa")
        val dm = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        return dm.displays.filter { isSecondaryDisplay(it) }
    }

    fun hasSecondaryDisplay(context: Context): Boolean =
        secondaryDisplays(context).isNotEmpty() ||
            SunmiDsCustomerDisplay.isLikelyAvailable(context)

    @Volatile
    private var allowOverlayDisplays = false

    /** Display.getType() (ẩn) == TYPE_OVERLAY (4); máy không cho gọi thì đoán theo tên. */
    private fun isOverlayDisplay(d: Display, lowerName: String): Boolean {
        try {
            val t = Display::class.java.getMethod("getType").invoke(d) as? Int
            if (t != null) return t == 4
        } catch (_: Throwable) {
        }
        return lowerName.contains("overlay")
    }

    private fun isSecondaryDisplay(d: Display): Boolean {
        if (d.displayId == Display.DEFAULT_DISPLAY) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.KITKAT_WATCH) {
            if (d.state == Display.STATE_OFF) return false
        }
        val n = (d.name ?: "").lowercase()
        // «Mô phỏng màn hình phụ» (Tùy chọn nhà phát triển): tên bị dịch theo ngôn ngữ máy («Lớp phủ #1») nên nhận
        // theo loại màn. Bản debug / QA cho phép để thử màn khách không cần máy thật; bản phát hành bỏ qua.
        if (isOverlayDisplay(d, n)) return allowOverlayDisplays
        if (n.contains("virtual") ||
            n.contains("scrcpy") || n.contains("vysor")
        ) {
            return false
        }
        return true
    }

    private fun pickBestSecondary(list: List<Display>): Display {
        return list.firstOrNull { (it.flags and Display.FLAG_PRESENTATION) != 0 }
            ?: list.first()
    }

    fun show(
        activity: FlutterActivity,
        preferredDisplayId: Int? = null,
        mode: String? = null,
    ): Boolean {
        activeMode = normalizeMode(mode)

        // Window: không mở màn local — chỉ sync qua JSON/API.
        if (activeMode == "window") {
            hidePresentations()
            usingDsKernel = false
            return true
        }

        val secondary = secondaryDisplays(activity)
        val target = when {
            preferredDisplayId != null ->
                secondary.firstOrNull { it.displayId == preferredDisplayId }
            secondary.isNotEmpty() -> pickBestSecondary(secondary)
            else -> null
        }

        hidePresentations()
        if (!isLocalOn(activity)) return false

        // T1: không có DisplayManager secondary → DSKernel / VICE.
        if (target == null) {
            if (activeMode == "t1Native" && SunmiDsCustomerDisplay.isLikelyAvailable(activity)) {
                usingDsKernel = true
                SunmiDsCustomerDisplay.ensureInit(activity)
                SunmiDsCustomerDisplay.showFromJson(read(activity))
                return true
            }
            usingDsKernel = false
            return false
        }

        usingDsKernel = false

        if (activeMode == "androidFlutter") {
            // Presentation trước: không tạo tab/task trên màn thu ngân (A7 C20Lite).
            try {
                val p = CustomerDisplayFlutterPresentation(activity, target)
                p.show()
                flutterPresentation = p
                return true
            } catch (_: Exception) {
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                try {
                    CustomerDisplayActivity.ensureEngine(activity)
                    val intent = Intent(activity, CustomerDisplayActivity::class.java)
                        .addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                                Intent.FLAG_ACTIVITY_MULTIPLE_TASK or
                                Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS,
                        )
                    val opts = ActivityOptions.makeBasic()
                    opts.launchDisplayId = target.displayId
                    activity.startActivity(intent, opts.toBundle())
                    return true
                } catch (_: Exception) {
                }
            }
            return false
        }

        // t1Native trên máy có DisplayManager secondary (hiếm trên T1).
        return try {
            val p = CustomerDisplayNativePresentation(activity, target)
            p.show()
            nativePresentation = p
            p.applyJson(read(activity))
            true
        } catch (_: Exception) {
            // Fallback DSKernel nếu Presentation thất bại trên Sunmi.
            if (SunmiDsCustomerDisplay.isLikelyAvailable(activity)) {
                usingDsKernel = true
                SunmiDsCustomerDisplay.ensureInit(activity)
                SunmiDsCustomerDisplay.showFromJson(read(activity))
                true
            } else {
                false
            }
        }
    }

    private fun hidePresentations() {
        try {
            flutterPresentation?.dismiss()
        } catch (_: Exception) {
        }
        flutterPresentation = null
        try {
            nativePresentation?.dismiss()
        } catch (_: Exception) {
        }
        nativePresentation = null
        hostedActivity?.get()?.let { act ->
            try {
                act.finish()
            } catch (_: Exception) {
            }
        }
        hostedActivity = null
    }

    fun hide() {
        hidePresentations()
        if (usingDsKernel) {
            try {
                SunmiDsCustomerDisplay.showText("SBOX POS", "Xin chào quý khách")
            } catch (_: Exception) {
            }
        }
        usingDsKernel = false
    }

    fun attachEventSink(sink: EventChannel.EventSink?) {
        if (sink == null) return
        if (!eventSinks.contains(sink)) eventSinks.add(sink)
    }

    fun detachEventSink(sink: EventChannel.EventSink?) {
        if (sink == null) {
            eventSinks.clear()
            return
        }
        eventSinks.remove(sink)
    }
}
