import 'dart:typed_data';

import 'package:counta/core/services/motion/headphone_motion_source.dart';
import 'package:counta/domain/motion/headphone_motion_sample.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HeadphoneMotionSource.decode', () {
    test('decodes a sample in the native wire order', () {
      final values = Float64List.fromList([
        for (var i = 0; i < 17; i++) i + 0.5,
      ]);
      final event = HeadphoneMotionSource.decode({
        'type': 'sample',
        'v': values,
        'loc': 2,
      });

      expect(event, isA<HeadphoneMotionReading>());
      final sample = (event! as HeadphoneMotionReading).sample;
      expect(sample.t, 0.5);
      expect([sample.ax, sample.ay, sample.az], [1.5, 2.5, 3.5]);
      expect([sample.rx, sample.ry, sample.rz], [4.5, 5.5, 6.5]);
      expect(
        [sample.qw, sample.qx, sample.qy, sample.qz],
        [7.5, 8.5, 9.5, 10.5],
      );
      expect([sample.pitch, sample.roll, sample.yaw], [11.5, 12.5, 13.5]);
      expect([sample.gx, sample.gy, sample.gz], [14.5, 15.5, 16.5]);
      expect(sample.location, HeadphoneSensorLocation.right);
    });

    test('maps the sensor location codes', () {
      HeadphoneSensorLocation location(Object? code) =>
          (HeadphoneMotionSource.decode({
                    'type': 'sample',
                    'v': Float64List(17),
                    'loc': code,
                  })!
                  as HeadphoneMotionReading)
              .sample
              .location;

      expect(location(0), HeadphoneSensorLocation.unknown);
      expect(location(1), HeadphoneSensorLocation.left);
      expect(location(2), HeadphoneSensorLocation.right);
      expect(location(null), HeadphoneSensorLocation.unknown);
    });

    test('ignores a sample with too few values', () {
      expect(
        HeadphoneMotionSource.decode({'type': 'sample', 'v': Float64List(16)}),
        isNull,
      );
    });

    test('decodes connection, route and error messages', () {
      final connection = HeadphoneMotionSource.decode({
        'type': 'connection',
        'connected': false,
      });
      expect((connection! as HeadphoneConnectionChanged).connected, isFalse);

      final route = HeadphoneMotionSource.decode({
        'type': 'route',
        'reason': 3,
        'inputs': [
          {'type': 'BluetoothHFP', 'name': 'AirPods Pro'},
        ],
        'outputs': [
          {'type': 'BluetoothHFP', 'name': 'AirPods Pro'},
        ],
      });
      route as AudioRouteChanged;
      expect(route.reason, 3);
      expect(
        route.route.describe(),
        'in: BluetoothHFP (AirPods Pro) / out: BluetoothHFP (AirPods Pro)',
      );

      final error = HeadphoneMotionSource.decode({
        'type': 'error',
        'code': 105,
        'message': 'Not authorized',
      });
      error as HeadphoneMotionFailure;
      expect(error.code, 105);
      expect(error.message, 'Not authorized');
    });

    test('ignores anything it does not recognise', () {
      expect(HeadphoneMotionSource.decode(null), isNull);
      expect(HeadphoneMotionSource.decode('sample'), isNull);
      expect(HeadphoneMotionSource.decode({'type': 'later'}), isNull);
    });
  });

  group('HeadphoneMotionSource off iOS', () {
    test('reports unavailable without touching the channel', () async {
      final source = HeadphoneMotionSource(supported: false);
      final status = await source.status();
      expect(status.available, isFalse);
      expect(await source.uptime(), 0);
      expect(await source.preferBuiltInMic(true), isFalse);
      expect(await source.events().isEmpty, isTrue);
    });
  });

  group('HeadphoneMotionSource on iOS', () {
    const channel = MethodChannel('com.ruachtech.counta/headphone_motion');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('reads status and route from the platform', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'status' => {'available': true, 'authorization': 'authorized'},
              'audioRoute' => {
                'inputs': [
                  {'type': 'MicrophoneBuiltIn', 'name': 'iPhone Microphone'},
                ],
                'outputs': <Object?>[],
              },
              'preferBuiltInMic' => true,
              'uptime' => 1234.5,
              _ => null,
            };
          });

      final source = HeadphoneMotionSource(supported: true);
      final status = await source.status();
      expect(status.available, isTrue);
      expect(status.authorization, HeadphoneMotionAuthorization.authorized);
      expect(
        (await source.audioRoute()).describe(),
        'in: MicrophoneBuiltIn (iPhone Microphone) / out: none',
      );
      expect(await source.uptime(), 1234.5);
      expect(await source.preferBuiltInMic(true), isTrue);
      expect(calls.last.arguments, {'builtIn': true});
    });

    test('an unknown authorization reads as not determined', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => {'available': true, 'authorization': 'someday'},
          );
      final status = await HeadphoneMotionSource(supported: true).status();
      expect(status.authorization, HeadphoneMotionAuthorization.notDetermined);
    });
  });
}
