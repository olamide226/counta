import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/counting/trial.dart';

/// Asks the platform for proof that this is a genuine copy of Counta on a
/// real device, for the free trial: a DeviceCheck token on iOS
/// (`AppDelegate.swift`), a Play Integrity token on Android
/// (`MainActivity.kt`). Null on any other platform, or when the platform
/// could not produce one.
class DeviceProofService {
  static const _channel = MethodChannel('com.ruachtech.counta/device_proof');

  /// Whether this platform can prove itself at all.
  bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  Future<DeviceProof?> prove() async {
    if (!supported) return null;
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    try {
      final token = await _channel.invokeMethod<String>('token');
      if (token == null || token.isEmpty) return null;
      return DeviceProof(
        platform: ios ? 'ios' : 'android',
        field: ios ? 'device_token' : 'integrity_token',
        token: token,
      );
    } catch (e) {
      debugPrint('No device proof for the trial: $e');
      return null;
    }
  }
}
