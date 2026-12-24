package vn.sana.sbox

import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private val FILE_CHANNEL = "com.sboxhrm/file_saver"

    // Thư mục tệp xuất: app POS / BOSS / Nhân Viên / KDS dùng tên app (khớp SboxAppVariant.exportFolderName).
    private val exportFolderName: String
        get() = if (packageName.endsWith(".sboxpos.com") || packageName == "sbox.sana.vn.pos") getString(R.string.export_folder_name) else "SBOX HRM"

    private val SCANNER_CHANNEL = "com.sboxhrm/sunmi_scanner"

    private val SCANNER_CONFIG_CHANNEL = "com.sboxhrm/scanner_config"

    /// Broadcast của máy quét / máy kiểm kho cầm tay phổ biến (máy để chế độ «Broadcast / Intent»).
    /// Zebra DataWedge, Honeywell, app đọc RFID…: cài Intent action = vn.sana.sbox.SCAN, extra = data
    /// (hoặc nhập action / extra riêng trong app — [customAction]).
    private val KNOWN_ACTIONS = listOf(
        "com.sunmi.scanner.ACTION_DATA_CODE_RECEIVED", // Sunmi
        "android.intent.ACTION_DECODE_DATA",            // Urovo
        "nlscan.action.SCANNER_RESULT",                 // Newland
        "android.intent.action.SCANRESULT",             // iData
        "com.scanner.broadcast",                        // Chainway
        "com.android.server.scannerservice.broadcast",  // Seuic / Autoid
        "com.android.serial.BARCODEPORT_RECEIVEDDATA_ACTION",
        "vn.sana.sbox.SCAN",                            // chuẩn SBOX cho máy tự cài
    )
    private val KNOWN_EXTRAS = listOf(
        "data", "barcode_string", "SCAN_BARCODE1", "value", "scannerdata",
        "com.symbol.datawedge.data_string", "barcodeData", "barcode", "decode_rslt",
        "EXTRA_BARCODE_DECODING_DATA", "epc", "rfid", "code",
    )
    private var customAction: String? = null
    private var customExtra: String? = null

    private val DATA = "data"

    private var scannerEvents: EventChannel.EventSink? = null
    private var scannerReceiver: BroadcastReceiver? = null

    private val CUSTOMER_DISPLAY_CHANNEL = "com.sboxhrm/customer_display"
    private val CUSTOMER_DISPLAY_EVENTS = "com.sboxhrm/customer_display_events"
    /** Dart gọi lại sau SystemChrome (thoát «Toàn màn hình») để ẩn lại thanh điều hướng. */
    private val SYSTEM_BARS_CHANNEL = "com.sboxhrm/system_bars"

    override fun onCreate(savedInstanceState: Bundle?) {
        applyPlayEdgeToEdge()
        super.onCreate(savedInstanceState)
        // FlutterFragmentActivity.configureStatusBarForFullscreenFlutterExperience()
        // runs after super.onCreate and undoes edge-to-edge — re-apply.
        applyPlayEdgeToEdge()
    }

    override fun onPostResume() {
        super.onPostResume()
        applyPlayEdgeToEdge()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Hộp thoại hệ thống / app khác đóng lại: thanh điều hướng có thể đã hiện lại.
        if (hasFocus) hideNavigationBarIfHrm()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        SunmiReplyGuard.install(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SYSTEM_BARS_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "hideNavigationBar") {
                    runOnUiThread { hideNavigationBarIfHrm() }
                    result.success(hidesNavigationBar)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, OfflineVaultMirror.CHANNEL)
            .setMethodCallHandler { call, result ->
                val ctx = applicationContext
                when (call.method) {
                    "deviceKey" -> result.success(OfflineVaultMirror.deviceKey(ctx))
                    "firstInstallTime" -> result.success(OfflineVaultMirror.firstInstallTime(ctx))
                    "write" -> {
                        val name = call.argument<String>("name") ?: ""
                        val content = call.argument<String>("content") ?: ""
                        Thread { val ok = OfflineVaultMirror.write(ctx, name, content)
                            runOnUiThread { result.success(ok) } }.start()
                    }
                    "read" -> {
                        val name = call.argument<String>("name") ?: ""
                        Thread { val txt = OfflineVaultMirror.read(ctx, name)
                            runOnUiThread { result.success(txt) } }.start()
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, KdsDevice.CHANNEL)
            .setMethodCallHandler { call, result -> KdsDevice.handle(this, call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SboxDeviceKeyShare.CHANNEL)
            .setMethodCallHandler { call, result -> SboxDeviceKeyShare.handle(applicationContext, call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, JpegEncoder.CHANNEL)
            .setMethodCallHandler { call, result -> JpegEncoder.handle(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NetworkProbe.CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "info") result.success(NetworkProbe.info(applicationContext))
                else result.notImplemented()
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LanPrinterNet.CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "multicastLock" -> {
                        LanPrinterNet.multicastLock(applicationContext, call.argument<Boolean>("on") == true)
                        result.success(true)
                    }
                    "links" -> result.success(LanPrinterNet.links(applicationContext))
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "saveFile") {
                    val bytes = call.argument<ByteArray>("bytes")
                    val filename = call.argument<String>("filename")
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"

                    if (bytes == null || filename == null) {
                        result.error("INVALID_ARGS", "bytes and filename required", null)
                        return@setMethodCallHandler
                    }

                    try {
                        val savedUri = saveFileToMediaStore(bytes, filename, mimeType)
                        result.success(savedUri)
                    } catch (e: Exception) {
                        result.error("SAVE_ERROR", e.message, null)
                    }
                } else if (call.method == "deleteFile") {
                    val uri = call.argument<String>("uri")
                    if (uri == null) {
                        result.error("INVALID_ARGS", "uri required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        // Chỉ xóa được tệp do chính app tạo (MediaStore); tệp của app khác sẽ ném SecurityException → false.
                        val deleted = if (uri.startsWith("content:")) {
                            contentResolver.delete(android.net.Uri.parse(uri), null, null) > 0
                        } else {
                            java.io.File(uri).delete()
                        }
                        result.success(deleted)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                } else {
                    result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, SCANNER_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    scannerEvents = events
                    registerScannerReceiver()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterScannerReceiver()
                    scannerEvents = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCANNER_CONFIG_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setCustom" -> {
                        customAction = call.argument<String>("action")?.trim()?.ifEmpty { null }
                        customExtra = call.argument<String>("extra")?.trim()?.ifEmpty { null }
                        if (scannerReceiver != null) {
                            unregisterScannerReceiver()
                            registerScannerReceiver()
                        }
                        result.success(true)
                    }
                    "knownActions" -> result.success(KNOWN_ACTIONS)
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CUSTOMER_DISPLAY_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listDisplays" -> result.success(CustomerDisplayController.listDisplays(this))
                    "hasSecondaryDisplay" ->
                        result.success(CustomerDisplayController.hasSecondaryDisplay(this))
                    "show" -> {
                        val displayId = call.argument<Int>("displayId")
                        result.success(CustomerDisplayController.show(this, displayId))
                    }
                    "hide" -> {
                        CustomerDisplayController.hide()
                        result.success(true)
                    }
                    "publish" -> {
                        val json = call.argument<String>("json") ?: ""
                        CustomerDisplayController.publish(this, json)
                        result.success(true)
                    }
                    "read" -> result.success(CustomerDisplayController.read(this))
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CUSTOMER_DISPLAY_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                private var sink: EventChannel.EventSink? = null

                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sink = events
                    CustomerDisplayController.attachEventSink(events)
                    val current = CustomerDisplayController.read(this@MainActivity)
                    if (!current.isNullOrBlank()) events?.success(current)
                }

                override fun onCancel(arguments: Any?) {
                    CustomerDisplayController.detachEventSink(sink)
                    sink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UsbEscPosPrinter.CHANNEL)
            .setMethodCallHandler { call, result ->
                UsbEscPosPrinter.handle(this, call, result)
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, UsbEscPosPrinter.EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    UsbEscPosPrinter.attachEventSink(this@MainActivity, events)
                }

                override fun onCancel(arguments: Any?) {
                    UsbEscPosPrinter.attachEventSink(this@MainActivity, null)
                }
            })

        // Cân điện tử qua cáp USB-Serial.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UsbSerialScale.CHANNEL)
            .setMethodCallHandler { call, result ->
                UsbSerialScale.handle(this, call, result)
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, UsbSerialScale.EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    UsbSerialScale.attachSink(events)
                }

                override fun onCancel(arguments: Any?) {
                    UsbSerialScale.attachSink(null)
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PosPrinterHardware.CHANNEL)
            .setMethodCallHandler { call, result ->
                PosPrinterHardware.handle(this, call, result)
            }

        // Máy in tích hợp iMin (SDK chỉ khởi tạo khi máy là iMin và có lệnh in).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, IminPrinterBridge.CHANNEL)
            .setMethodCallHandler { call, result ->
                IminPrinterBridge.handle(this, call, result)
            }
    }

    /// Lấy chuỗi mã trong intent: extra tự cài → các extra quen thuộc → mảng byte → chuỗi duy nhất.
    private fun extractScanText(intent: Intent): String? {
        val extras = intent.extras ?: return null
        val keys = listOfNotNull(customExtra) + KNOWN_EXTRAS
        for (k in keys) {
            val v = extras.get(k) ?: continue
            when (v) {
                is String -> if (v.isNotBlank()) return v
                is ByteArray -> {
                    val len = extras.getInt("length", v.size).coerceIn(0, v.size)
                    val txt = String(v, 0, len, Charsets.UTF_8)
                    if (txt.isNotBlank()) return txt
                }
                is Array<*> -> {
                    val txt = v.filterIsInstance<String>().joinToString("\n")
                    if (txt.isNotBlank()) return txt
                }
                is ArrayList<*> -> {
                    val txt = v.filterIsInstance<String>().joinToString("\n")
                    if (txt.isNotBlank()) return txt
                }
            }
        }
        val strings = extras.keySet().mapNotNull { extras.get(it) as? String }.filter { it.isNotBlank() }
        return strings.singleOrNull()
    }

    private fun registerScannerReceiver() {
        if (scannerReceiver != null) return
        scannerReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent == null) return
                val text = extractScanText(intent) ?: return
                // Đầu đọc RFID có thể gửi cả lô EPC trong một broadcast.
                val codes = text.split('\n', '\r', ',', ';', '\t')
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }
                if (codes.isEmpty()) return
                runOnUiThread {
                    for (c in codes) scannerEvents?.success(c)
                }
            }
        }
        val filter = IntentFilter()
        for (a in KNOWN_ACTIONS) filter.addAction(a)
        customAction?.let { if (!KNOWN_ACTIONS.contains(it)) filter.addAction(it) }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(scannerReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(scannerReceiver, filter)
        }
    }

    private fun unregisterScannerReceiver() {
        val receiver = scannerReceiver ?: return
        try {
            unregisterReceiver(receiver)
        } catch (_: Exception) {
        }
        scannerReceiver = null
    }

    override fun onDestroy() {
        unregisterScannerReceiver()
        scannerEvents = null
        UsbSerialScale.close()
        super.onDestroy()
    }

    private fun saveFileToMediaStore(bytes: ByteArray, filename: String, mimeType: String): String {
        val isImage = mimeType.startsWith("image/")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val contentValues = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                if (isImage) {
                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/" + exportFolderName)
                } else {
                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/" + exportFolderName)
                }
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }

            val collection = if (isImage) {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            } else {
                MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            }

            val uri = contentResolver.insert(collection, contentValues)
                ?: throw Exception("Failed to create MediaStore entry")

            contentResolver.openOutputStream(uri)?.use { os ->
                os.write(bytes)
            } ?: throw Exception("Failed to open output stream")

            contentValues.clear()
            contentValues.put(MediaStore.MediaColumns.IS_PENDING, 0)
            contentResolver.update(uri, contentValues, null, null)

            return uri.toString()
        } else {
            val dir = if (isImage) {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
            } else {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            }
            val subDir = java.io.File(dir, exportFolderName)
            if (!subDir.exists()) subDir.mkdirs()

            val file = java.io.File(subDir, filename)
            file.writeBytes(bytes)
            return file.absolutePath
        }
    }
}
