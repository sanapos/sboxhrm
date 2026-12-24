package vn.sana.sbox

import br.com.brasizza.sunmi_printer_plus.SunmiPrinterPlusPlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Dịch vụ in của Sunmi khởi động lại (cập nhật, hết bộ nhớ, đổi cấu hình màn…) thì SDK gọi lại
 * onDefPrinter; sunmi_printer_plus 4.1.1 dùng lần gọi đó trả lời tiếp lệnh «rebindPrinter» đã xong
 * → «Reply already submitted», văng cả app. Chỉ cho mỗi lệnh trả lời một lần; plugin vẫn nhận
 * máy in mới ở lần gọi lại.
 */
object SunmiReplyGuard {
    fun install(engine: FlutterEngine) {
        val plugin = engine.plugins.get(SunmiPrinterPlusPlugin::class.java) as? SunmiPrinterPlusPlugin ?: return
        MethodChannel(engine.dartExecutor.binaryMessenger, "sunmi_printer_plus")
            .setMethodCallHandler { call, result -> plugin.onMethodCall(call, OnceResult(result)) }
    }

    class OnceResult(private val inner: MethodChannel.Result) : MethodChannel.Result {
        private var done = false

        private fun once(reply: () -> Unit) {
            if (done) return
            done = true
            reply()
        }

        override fun success(value: Any?) = once { inner.success(value) }
        override fun error(code: String, message: String?, details: Any?) = once { inner.error(code, message, details) }
        override fun notImplemented() = once { inner.notImplemented() }
    }
}
