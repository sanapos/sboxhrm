import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';

/// Bridge native: Bluetooth đã ghép + chẩn đoán USB host.
class PosPrinterHardware {
  PosPrinterHardware._();
  static const _ch = MethodChannel('com.sboxhrm/printer_hardware');

  static bool get isSupported => !kIsWeb && Platform.isAndroid;

  static Future<Map<String, dynamic>> bluetoothDiagnostics() async {
    if (!isSupported) return const {};
    try {
      final raw = await _ch.invokeMethod<Map>('bluetoothDiagnostics');
      return Map<String, dynamic>.from(raw ?? const {});
    } catch (e) {
      debugPrint('bluetoothDiagnostics: $e');
      return const {};
    }
  }

  static Future<Map<String, dynamic>> usbDiagnostics() async {
    if (!isSupported) return const {};
    try {
      final raw = await _ch.invokeMethod<Map>('usbDiagnostics');
      return Map<String, dynamic>.from(raw ?? const {});
    } catch (e) {
      debugPrint('usbDiagnostics: $e');
      return const {};
    }
  }

  static Future<List<Map<String, String>>> listBondedBluetoothNative() async {
    if (!isSupported) return const [];
    try {
      final raw = await _ch.invokeMethod<List>('listBondedBluetooth');
      if (raw == null) return const [];
      return raw.whereType<Map>().map((e) {
        return {
          'name': e['name']?.toString() ?? 'Bluetooth',
          'address': e['address']?.toString() ?? '',
        };
      }).where((e) => e['address']!.isNotEmpty).toList();
    } catch (e) {
      debugPrint('listBondedBluetoothNative: $e');
      return const [];
    }
  }

  static Future<bool> requestEnableBluetooth() async {
    if (!isSupported) return false;
    try {
      return await _ch.invokeMethod<bool>('requestEnableBluetooth') == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openBluetoothSettings() async {
    if (!isSupported) return false;
    try {
      return await _ch.invokeMethod<bool>('openBluetoothSettings') == true;
    } catch (_) {
      return false;
    }
  }

  /// Xin quyền cần thiết rồi lấy danh sách máy BT đã ghép (native + plugin).
  static Future<({List<Map<String, String>> devices, String? hint})>
      listBluetoothForPicker({bool askPermission = true}) async {
    if (kIsWeb) {
      return (devices: <Map<String, String>>[], hint: 'Web không hỗ trợ Bluetooth');
    }

    // Android 12+: Nearby devices. iOS: bluetooth. Android cũ: Location.
    // [askPermission] false: nạp nền khi mở màn — không bật hộp xin quyền (trước đây mỗi
    // lần mở / đổi tab màn Máy in lại hỏi quyền vị trí dù đã từ chối).
    if (askPermission) {
      try {
        if (Platform.isIOS) {
          await Permission.bluetooth.request();
        } else {
          await [
            Permission.bluetooth,
            Permission.bluetoothConnect,
            Permission.bluetoothScan,
            Permission.locationWhenInUse,
          ].request();
        }
      } catch (e) {
        debugPrint('BT permission request: $e');
      }
    }

    final diag = await bluetoothDiagnostics();
    final enabled = diag['enabled'] == true ||
        await PrintBluetoothThermal.bluetoothEnabled;

    if (!enabled) {
      // Chỉ xin bật Bluetooth khi người dùng chủ động quét / chọn máy in Bluetooth ([askPermission]). Nạp nền lúc
      // mở màn «Máy in» trước đây lần nào cũng bật hộp hệ thống «Một ứng dụng muốn bật Bluetooth».
      if (askPermission) await requestEnableBluetooth();
      return (
        devices: <Map<String, String>>[],
        hint: Platform.isIOS
            ? 'Bluetooth đang tắt. Bật Bluetooth, ghép máy in trong Cài đặt iOS, rồi bấm làm mới.'
            : 'Bluetooth đang tắt. Bật Bluetooth, ghép máy in trong Cài đặt, rồi bấm làm mới.',
      );
    }

    final byAddr = <String, Map<String, String>>{};
    void addAll(List<Map<String, String>> list) {
      for (final d in list) {
        final a = (d['address'] ?? '').trim().toUpperCase();
        if (a.isEmpty) continue;
        byAddr.putIfAbsent(a, () => {
              'name': d['name'] ?? 'Bluetooth',
              'address': d['address'] ?? a,
            });
      }
    }

    // Native bonded list chỉ Android; iOS dùng plugin pairedBluetooths.
    if (isSupported) {
      addAll(await listBondedBluetoothNative());
    }
    try {
      final paired = await PrintBluetoothThermal.pairedBluetooths
          // Windows: plugin quét BLE đúng 5 giây rồi mới trả danh sách — chờ 5 giây là luôn ra rỗng.
          .timeout(Duration(seconds: Platform.isWindows ? 15 : 5), onTimeout: () => []);
      addAll(
        paired
            .map((d) => {'name': d.name, 'address': d.macAdress})
            .toList(),
      );
    } catch (e) {
      debugPrint('pairedBluetooths: $e');
    }

    final devices = byAddr.values.toList()
      ..sort((a, b) => (a['name'] ?? '').compareTo(b['name'] ?? ''));

    if (devices.isEmpty) {
      return (
        devices: devices,
        hint: Platform.isIOS
            ? 'Chưa thấy máy in Bluetooth. iPhone/iPad chỉ nối được máy in Bluetooth BLE (4.0+); máy in Bluetooth thường (Classic/SPP) không dùng được trên iOS — hãy dùng LAN/WiFi.'
            : Platform.isWindows
                ? 'Chưa thấy máy in Bluetooth BLE. Máy in Bluetooth thường: ghép trong Windows, cài driver của hãng (cổng COM), '
                    'rồi chọn kết nối «Máy in trên Windows».'
            : 'Chưa có máy in Bluetooth đã ghép. Vào Cài đặt Bluetooth → Ghép máy in (PIN thường 0000/1234) → quay lại bấm làm mới. Hoặc nhập MAC thủ công.',
      );
    }
    return (devices: devices, hint: null);
  }
}
