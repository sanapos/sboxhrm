// Web stub for FcmService — Firebase Messaging not used on web in this app.
class FcmService {
  FcmService._();
  static final FcmService instance = FcmService._();

  Future<void> initialize() async {}
  Future<void> registerForCurrentUser() async {}
  Future<void> unregisterForLogout() async {}

  static const String devicePushPrefKey = 'pos_device_push_enabled_v1';
  static bool get hasDevicePushSwitch => false;
  static Future<bool> devicePushEnabled() async => false;
  Future<void> setDevicePushEnabled(bool enabled) async {}
}
