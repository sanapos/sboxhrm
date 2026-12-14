package vn.sana.sbox

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Binder
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Một máy cài nhiều app SBOX (POS / KDS / BOSS / Nhân Viên / HRM) chỉ tính MỘT suất «thiết bị truy cập».
 *
 * Mỗi app giữ khóa máy trong SharedPreferences (`sbox_access_device_key`). Các app có thể ký bằng khóa khác nhau
 * (Play App Signing) nên ANDROID_ID khác nhau giữa app — không dùng được làm khóa chung. Thay vào đó mỗi app khai
 * [SboxDeviceKeyProvider] chỉ-đọc trả khóa hiện tại của nó, và chỉ trả cho người gọi là app SBOX khác
 * (kiểm theo tên gói của UID gọi). App đang đăng nhập hỏi các app anh em rồi chọn khóa nhỏ nhất theo thứ tự chuỗi
 * — mọi app hội tụ về cùng một giá trị (xem ApiService._sharedAccessDeviceKey).
 */
object SboxDeviceKeyShare {
    const val CHANNEL = "com.sboxhrm/device_key_share"
    private const val TAG = "SboxDeviceKeyShare"
    const val PATH = "key"
    const val COLUMN = "key"

    /** Gói SBOX chính thức (bản QA thêm hậu tố «.qa» — xem [suffixOf]). */
    val PACKAGES = listOf(
        "sbox.sana.vn",        // SBOX HRM
        "sbox.sana.vn.pos",    // SBOX POS
        "kds.sboxpos.com",     // SBOX KDS (Android 7+)
        "boss.sboxpos.com",    // SBOX BOSS
        "staff.sboxpos.com",   // SBOX Nhân Viên
        "sbox.sana.vn.kds",    // SBOX KDS Android 6 (flutter_pos) — chưa có provider thì bỏ qua
    )

    fun authority(pkg: String) = "$pkg.sboxdevicekey"

    /** Hậu tố của gói (vd «.qa») so với gói SBOX gốc dài nhất khớp; null = không phải gói SBOX. */
    fun suffixOf(pkg: String): String? =
        PACKAGES.sortedByDescending { it.length }
            .firstOrNull { pkg == it || pkg.startsWith("$it.") }
            ?.let { pkg.removePrefix(it) }
            ?.takeIf { it.isEmpty() || it == ".qa" }

    fun isSboxPackage(pkg: String?): Boolean = pkg != null && suffixOf(pkg) != null

    /** Khóa máy app này đang lưu (shared_preferences Flutter: tệp FlutterSharedPreferences, tiền tố «flutter.»). */
    fun ownKey(ctx: Context): String? = try {
        ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getString("flutter.sbox_access_device_key", null)
            ?.trim()?.takeIf { it.isNotEmpty() && it.length <= 80 }
    } catch (_: Throwable) {
        null
    }

    /** Khóa của các app SBOX anh em đang cài (cùng hậu tố QA / chính thức). Chạy ngoài luồng chính. */
    fun siblingKeys(ctx: Context): List<String> {
        val own = ctx.packageName
        val suffix = suffixOf(own) ?: ""
        val out = LinkedHashSet<String>()
        for (base in PACKAGES) {
            val pkg = base + suffix
            if (pkg == own) continue
            try {
                val uri = Uri.parse("content://${authority(pkg)}/$PATH")
                ctx.contentResolver.query(uri, arrayOf(COLUMN), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val v = c.getString(0)?.trim()
                        if (!v.isNullOrEmpty() && v.length <= 80) out.add(v)
                    }
                }
            } catch (e: Throwable) {
                // App chưa cài / bản cũ chưa có provider / bị chặn → bỏ qua.
                Log.d(TAG, "query $pkg: ${e.javaClass.simpleName}")
            }
        }
        return out.toList()
    }

    fun handle(ctx: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "siblingKeys" -> Thread {
                val keys = try { siblingKeys(ctx) } catch (_: Throwable) { emptyList() }
                Handler(Looper.getMainLooper()).post { result.success(keys) }
            }.start()
            else -> result.notImplemented()
        }
    }
}

/**
 * Provider chỉ-đọc: trả khóa máy của app này cho app SBOX khác trên cùng máy. Người gọi không thuộc danh sách gói
 * SBOX → không trả gì. Không ghi / xóa được.
 */
class SboxDeviceKeyProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    private fun callerAllowed(): Boolean {
        val ctx = context ?: return false
        val uid = Binder.getCallingUid()
        if (uid == android.os.Process.myUid()) return true
        val pkgs = try { ctx.packageManager.getPackagesForUid(uid) } catch (_: Throwable) { null } ?: return false
        return pkgs.any { SboxDeviceKeyShare.isSboxPackage(it) }
    }

    override fun query(
        uri: Uri, projection: Array<out String>?, selection: String?,
        selectionArgs: Array<out String>?, sortOrder: String?,
    ): Cursor? {
        if (uri.lastPathSegment != SboxDeviceKeyShare.PATH || !callerAllowed()) return null
        val ctx = context ?: return null
        val cursor = MatrixCursor(arrayOf(SboxDeviceKeyShare.COLUMN))
        SboxDeviceKeyShare.ownKey(ctx)?.let { cursor.addRow(arrayOf(it)) }
        return cursor
    }

    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
}
