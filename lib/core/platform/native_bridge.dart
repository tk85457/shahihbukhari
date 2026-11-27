import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What we know about the phone's memory situation.
class DeviceProfile {
  final bool isLowRamDevice;
  final int totalMemMb;
  final bool is64Bit;

  const DeviceProfile({
    required this.isLowRamDevice,
    required this.totalMemMb,
    required this.is64Bit,
  });

  /// Unknown device (iOS/web/desktop or the native call failed): treated as
  /// a normal device, nothing is restricted.
  static const DeviceProfile unknown = DeviceProfile(
    isLowRamDevice: false,
    totalMemMb: 0,
    is64Bit: true,
  );

  static const int _constrainedBelowMb = 1600;

  /// Phones flagged by Android as "low RAM" (Go edition) or with under
  /// ~1.6 GB total RAM. Running the ad SDKs on them (3 mediation stacks,
  /// several WebViews and dozens of threads) is what produces the WebView
  /// native crashes, "pthread_create failed" OutOfMemory errors and
  /// "No focused window" ANRs seen in Play Console.
  bool get isMemoryConstrained =>
      isLowRamDevice || (totalMemMb > 0 && totalMemMb < _constrainedBelowMb);
}

/// Thin bridge to the Android side (see MainActivity.kt).
class NativeBridge {
  NativeBridge._();

  static const MethodChannel _channel = MethodChannel(
    'com.albukhari.hadith/native',
  );

  static DeviceProfile profile = DeviceProfile.unknown;

  static bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  /// Reads the device profile once. Never throws, never blocks for long.
  static Future<void> init() async {
    if (!_isAndroid) return;
    try {
      final map = await _channel
          .invokeMapMethod<String, dynamic>('getDeviceProfile')
          .timeout(const Duration(seconds: 2));
      if (map == null) return;
      profile = DeviceProfile(
        isLowRamDevice: map['isLowRamDevice'] == true,
        totalMemMb: (map['totalMemMb'] as num?)?.toInt() ?? 0,
        is64Bit: map['is64Bit'] != false,
      );
    } catch (e) {
      debugPrint('NativeBridge.init failed: $e');
    }
  }

  /// Streams an asset to [targetPath] on a native background thread with a
  /// 64 KB buffer. Returns `false` if unsupported or failed (caller falls back).
  static Future<bool> copyAssetToFile({
    required String assetKey,
    required String targetPath,
  }) async {
    if (!_isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('copyAsset', {
        'assetKey': assetKey,
        'targetPath': targetPath,
      });
      return ok == true;
    } catch (e) {
      debugPrint('NativeBridge.copyAssetToFile failed: $e');
      return false;
    }
  }
}
