package vn.sana.sbox

import android.os.Build
import android.view.View
import android.view.ViewTreeObserver
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat

/**
 * Android 15 edge-to-edge without deprecated Window color / SHORT_EDGES APIs.
 *
 * Do not call androidx [androidx.activity.enableEdgeToEdge] — that helper still
 * contains setStatusBarColor, setNavigationBarColor, and
 * LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES, which Play flags in the DEX.
 */
fun ComponentActivity.applyPlayEdgeToEdge() {
    val window = window
    WindowCompat.setDecorFitsSystemWindows(window, false)

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        val attrs = window.attributes
        attrs.layoutInDisplayCutoutMode =
            WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        window.attributes = attrs
    }

    // SBOX POS, SBOX HRM (sbox.sana.vn*), Nhân Viên, BOSS: các thanh cùng màu nền sáng của app nên
    // icon hệ thống tối. KDS: thanh trắng như thanh đầu màn bếp (màn bếp tối thì Flutter đổi icon sáng).
    val lightBars = packageName.startsWith("sbox.sana.vn") || packageName.startsWith("staff.sboxpos.com") ||
        packageName.startsWith("boss.sboxpos.com") || packageName.startsWith("kds.sboxpos.com")
    fun darkSystemBarIcons() {
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = lightBars && !darkIconsBlockEdgeSwipe
            isAppearanceLightNavigationBars = lightBars
            // DEFAULT: thanh hệ thống giữ hiện. TRANSIENT_SWIPE khiến
            // status/nav ẩn sau immersive — phải vuốt mới hiện lại.
            systemBarsBehavior = if (hidesNavigationBar) {
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            } else {
                WindowInsetsControllerCompat.BEHAVIOR_DEFAULT
            }
        }
    }
    darkSystemBarIcons()
    window.decorView.post { darkSystemBarIcons() }
    window.decorView.postDelayed({ darkSystemBarIcons() }, 400)

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        window.isNavigationBarContrastEnforced = false
        window.isStatusBarContrastEnforced = false
    }
    keepEdgeSwipeOnSunmiAndroid7()
    hideNavigationBarIfHrm()
    window.decorView.post { hideNavigationBarIfHrm() }
}

/**
 * ROM Sunmi Android 7.1.1 (T1 / T2): `PhoneWindowManager.isGestureIsolated()` bỏ qua mọi cú vuốt từ mép
 * trên / dưới / phải khi cửa sổ đang mở có cờ 0x2000 = SYSTEM_UI_FLAG_LIGHT_STATUS_BAR (icon thanh trạng
 * thái màu tối). App nền trắng bật cờ này lại ẩn thanh điều hướng → vuốt lên không bao giờ gọi thanh về.
 */
private val ComponentActivity.darkIconsBlockEdgeSwipe: Boolean
    get() = hidesNavigationBar && Build.VERSION.SDK_INT <= Build.VERSION_CODES.N_MR1 &&
        (Build.BRAND.equals("SUNMI", true) || Build.MANUFACTURER.equals("SUNMI", true))

/**
 * Giữ cho cờ icon tối luôn tắt trên máy ở trên. Flutter đặt lại cờ mỗi lần đổi SystemUiOverlayStyle
 * (từng màn một) nên gỡ ngay ở lượt vẽ kế tiếp thay vì sửa từng nơi gọi.
 */
@Suppress("DEPRECATION")
private fun ComponentActivity.keepEdgeSwipeOnSunmiAndroid7() {
    if (!darkIconsBlockEdgeSwipe) return
    val decor = window.decorView
    if (decor.getTag(R.id.sbox_edge_swipe_guard) != null) return
    val guard = ViewTreeObserver.OnPreDrawListener {
        val flags = decor.systemUiVisibility
        if (flags and View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR != 0) {
            decor.systemUiVisibility = flags and View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR.inv()
        }
        true
    }
    decor.setTag(R.id.sbox_edge_swipe_guard, guard)
    decor.viewTreeObserver.addOnPreDrawListener(guard)
}

/**
 * SBOX HRM (`sbox.sana.vn`) và SBOX POS (`sbox.sana.vn.pos`), kể cả gói .qa: luôn ẩn thanh điều
 * hướng cho rộng màn. BOSS / KDS / Nhân Viên giữ thanh.
 */
val ComponentActivity.hidesNavigationBar: Boolean
    get() = packageName in setOf("sbox.sana.vn", "sbox.sana.vn.qa", "sbox.sana.vn.pos", "sbox.sana.vn.pos.qa")

/**
 * Ẩn thanh điều hướng (giữ thanh trạng thái). Vuốt từ CẠNH ĐANG CHỨA THANH vào trong: thanh hiện
 * tạm, đè lên app (không đẩy nội dung) rồi tự ẩn lại sau vài giây.
 *
 * Cạnh đó KHÔNG phải luôn là mép dưới. Máy POS nằm ngang (Sunmi V2s, ROTATION_270) có thanh nằm
 * DỌC ở mép TRÁI — đo được frame=[0,0][96,720] — nên vuốt từ dưới lên không bao giờ gọi thanh về;
 * vuốt từ mép trái thì hiện. Đã thử thêm 3 cờ đời cũ (HIDE_NAVIGATION | LAYOUT_HIDE_NAVIGATION |
 * IMMERSIVE_STICKY) ngày 25/11/2026: vsysui đổi đúng nhưng hành vi không đổi, đừng thêm lại.
 *
 * Flutter đặt lại cờ hệ thống khi gọi SystemChrome và khi quay lại app (onPostResume) → gọi lại
 * ở onPostResume / onWindowFocusChanged và từ Dart sau khi thoát «Toàn màn hình».
 */
fun ComponentActivity.hideNavigationBarIfHrm() {
    if (!hidesNavigationBar) return
    WindowCompat.getInsetsController(window, window.decorView).apply {
        systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        hide(WindowInsetsCompat.Type.navigationBars())
    }
}
