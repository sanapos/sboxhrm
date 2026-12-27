package com.sboxpos.sbox_cloud

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var video: RemoteVideo? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channels()
        video = RemoteVideo(this, flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sbox/notify").setMethodCallHandler { call, result ->
            if (call.method == "settings") {
                val i = if (Build.VERSION.SDK_INT >= 26) Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                startActivity(i)
                result.success(null)
            } else result.notImplemented()
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        video?.dispose()
        video = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /** Mã kênh phải khớp channel_id trong licsrv/t1push.py của máy chủ. */
    private fun channels() {
        if (Build.VERSION.SDK_INT < 26) return
        fun ch(id: String, name: String, level: Int, vib: LongArray? = null) = NotificationChannel(id, name, level).apply {
            if (vib != null) { enableVibration(true); vibrationPattern = vib }
        }
        getSystemService(NotificationManager::class.java).createNotificationChannels(listOf(
            ch("support", "Khách xin hỗ trợ", NotificationManager.IMPORTANCE_HIGH, longArrayOf(0, 500, 250, 500, 250, 500)),
            ch("alerts", "Nghi sao chép máy", NotificationManager.IMPORTANCE_HIGH),
            ch("logins", "Đăng nhập sai nhiều lần", NotificationManager.IMPORTANCE_HIGH),
            ch("keys", "Khóa kích hoạt", NotificationManager.IMPORTANCE_DEFAULT),
            ch("quiet", "Cập nhật yên lặng", NotificationManager.IMPORTANCE_LOW)))
    }
}
