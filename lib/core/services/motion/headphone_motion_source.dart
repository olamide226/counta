import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../domain/motion/headphone_motion_sample.dart';

/// Whether this app may read headphone motion. iOS asks the user the first
/// time motion updates start.
enum HeadphoneMotionAuthorization {
  notDetermined,
  restricted,
  denied,
  authorized,
}

class HeadphoneMotionStatus {
  const HeadphoneMotionStatus({
    required this.available,
    required this.authorization,
  });

  static const unavailable = HeadphoneMotionStatus(
    available: false,
    authorization: HeadphoneMotionAuthorization.notDetermined,
  );

  /// False on a phone that cannot stream headphone motion at all. True does
  /// not mean AirPods are connected: that arrives as a
  /// [HeadphoneConnectionChanged] once updates start.
  final bool available;
  final HeadphoneMotionAuthorization authorization;
}

/// One input or output of the current audio route, as iOS names it
/// (`MicrophoneBuiltIn`, `BluetoothHFP`, `BluetoothA2DPOutput`, ...).
class AudioPort {
  const AudioPort({required this.type, required this.name});

  final String type;
  final String name;

  @override
  String toString() => '$type ($name)';
}

class AudioRoute {
  const AudioRoute({this.inputs = const [], this.outputs = const []});

  final List<AudioPort> inputs;
  final List<AudioPort> outputs;

  /// "in: BluetoothHFP (AirPods Pro) / out: BluetoothHFP (AirPods Pro)".
  String describe() =>
      'in: ${inputs.isEmpty ? 'none' : inputs.join(', ')}'
      ' / out: ${outputs.isEmpty ? 'none' : outputs.join(', ')}';

  static AudioRoute fromMap(Map<Object?, Object?> map) {
    List<AudioPort> ports(Object? raw) => [
      for (final port in (raw as List<Object?>? ?? const []))
        if (port is Map)
          AudioPort(
            type: port['type'] as String? ?? '',
            name: port['name'] as String? ?? '',
          ),
    ];
    return AudioRoute(
      inputs: ports(map['inputs']),
      outputs: ports(map['outputs']),
    );
  }
}

/// What the motion event stream delivers.
sealed class HeadphoneMotionEvent {
  const HeadphoneMotionEvent();
}

class HeadphoneMotionReading extends HeadphoneMotionEvent {
  const HeadphoneMotionReading(this.sample);
  final HeadphoneMotionSample sample;
}

class HeadphoneConnectionChanged extends HeadphoneMotionEvent {
  const HeadphoneConnectionChanged(this.connected);
  final bool connected;
}

class AudioRouteChanged extends HeadphoneMotionEvent {
  const AudioRouteChanged(this.route, this.reason);
  final AudioRoute route;

  /// `AVAudioSession.RouteChangeReason` raw value (1 new device available, 2
  /// old device unavailable, 3 category change, 4 override, ...).
  final int reason;
}

class HeadphoneMotionFailure extends HeadphoneMotionEvent {
  const HeadphoneMotionFailure(this.code, this.message);
  final int code;
  final String message;
}

/// AirPods head motion, through `HeadphoneMotionChannel.swift`.
///
/// iOS only: everywhere else [status] reports unavailable and [events] is
/// empty.
class HeadphoneMotionSource {
  HeadphoneMotionSource({bool? supported})
    : _supported =
          supported ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  final bool _supported;

  static const _methods = MethodChannel(
    'com.ruachtech.counta/headphone_motion',
  );
  static const _events = EventChannel(
    'com.ruachtech.counta/headphone_motion/events',
  );

  Future<HeadphoneMotionStatus> status() async {
    if (!_supported) return HeadphoneMotionStatus.unavailable;
    final raw = await _methods.invokeMapMethod<Object?, Object?>('status');
    if (raw == null) return HeadphoneMotionStatus.unavailable;
    return HeadphoneMotionStatus(
      available: raw['available'] == true,
      authorization: HeadphoneMotionAuthorization.values.firstWhere(
        (value) => value.name == raw['authorization'],
        orElse: () => HeadphoneMotionAuthorization.notDetermined,
      ),
    );
  }

  /// Seconds since the phone booted: the clock motion samples are stamped on.
  Future<double> uptime() async {
    if (!_supported) return 0;
    return await _methods.invokeMethod<double>('uptime') ?? 0;
  }

  Future<AudioRoute> audioRoute() async {
    if (!_supported) return const AudioRoute();
    final raw = await _methods.invokeMapMethod<Object?, Object?>('audioRoute');
    return raw == null ? const AudioRoute() : AudioRoute.fromMap(raw);
  }

  /// Records from the iPhone's own microphone instead of the AirPods, or
  /// hands the choice back to iOS. False when it could not be changed.
  Future<bool> preferBuiltInMic(bool builtIn) async {
    if (!_supported) return false;
    return await _methods.invokeMethod<bool>('preferBuiltInMic', {
          'builtIn': builtIn,
        }) ??
        false;
  }

  /// Listening starts motion updates (and the permission prompt, the first
  /// time); cancelling the subscription stops them.
  Stream<HeadphoneMotionEvent> events() {
    if (!_supported) return const Stream.empty();
    return _events
        .receiveBroadcastStream()
        .map(decode)
        .where((event) => event != null)
        .cast<HeadphoneMotionEvent>();
  }

  /// Decodes one message from the native event stream; null for anything
  /// unrecognised, so a newer native side cannot break an older Dart one.
  @visibleForTesting
  static HeadphoneMotionEvent? decode(Object? raw) {
    if (raw is! Map) return null;
    switch (raw['type']) {
      case 'sample':
        final values = raw['v'];
        if (values is! Float64List || values.length < 17) return null;
        return HeadphoneMotionReading(
          HeadphoneMotionSample(
            t: values[0],
            ax: values[1],
            ay: values[2],
            az: values[3],
            rx: values[4],
            ry: values[5],
            rz: values[6],
            qw: values[7],
            qx: values[8],
            qy: values[9],
            qz: values[10],
            pitch: values[11],
            roll: values[12],
            yaw: values[13],
            gx: values[14],
            gy: values[15],
            gz: values[16],
            location: switch (raw['loc']) {
              1 => HeadphoneSensorLocation.left,
              2 => HeadphoneSensorLocation.right,
              _ => HeadphoneSensorLocation.unknown,
            },
          ),
        );
      case 'connection':
        return HeadphoneConnectionChanged(raw['connected'] == true);
      case 'route':
        return AudioRouteChanged(
          AudioRoute.fromMap(raw.cast<Object?, Object?>()),
          raw['reason'] as int? ?? 0,
        );
      case 'error':
        return HeadphoneMotionFailure(
          raw['code'] as int? ?? 0,
          raw['message'] as String? ?? '',
        );
    }
    return null;
  }
}
