import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:counta/core/services/motion/motion_recording.dart';
import 'package:counta/domain/motion/headphone_motion_sample.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('motion_recording_test');
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<MotionRecording> start({bool withAudio = false}) =>
      MotionRecording.start(
        root: root,
        condition: 'silent_seated',
        startedAt: DateTime(2026, 11, 26, 14, 30, 5),
        meta: {'phrase': 'thank you'},
        withAudio: withAudio,
      );

  test('names the folder for when it started and what it records', () async {
    final recording = await start();
    expect(
      recording.directory.path,
      '${root.path}/20261126-143005-silent_seated',
    );
    expect(
      MotionRecording.folderName(DateTime(2026, 1, 2, 3, 4, 5), 'a b/c'),
      '20260102-030405-a_b_c',
    );
    await recording.finish();
  });

  test('writes samples with their arrival time', () async {
    final recording = await start();
    recording.addSample(
      const HeadphoneMotionSample(
        t: 10.25,
        rx: 0.5,
        location: HeadphoneSensorLocation.left,
      ),
      10.3,
    );
    await recording.finish();

    final lines = await File(
      '${recording.directory.path}/motion.csv',
    ).readAsLines();
    expect(lines.first, '${HeadphoneMotionSample.csvHeader},arrival');
    expect(lines, hasLength(2));
    final row = lines[1].split(',');
    expect(
      row,
      hasLength(HeadphoneMotionSample.csvHeader.split(',').length + 1),
    );
    expect(row.first, '10.25');
    expect(row[4], '0.5');
    expect(row[row.length - 2], 'left');
    expect(row.last, '10.3');
  });

  test(
    'counts reps, keeps undone ones in the log, and quotes details',
    () async {
      final recording = await start();
      recording
        ..addEvent(1, 'start', 'in: BluetoothHFP (AirPods, Pro)')
        ..addEvent(2, 'rep')
        ..addEvent(3, 'rep')
        ..undoRep(3.5)
        ..addEvent(4, 'rep');
      expect(recording.reps, 2);
      await recording.finish({'knownCount': 2});

      final lines = await File(
        '${recording.directory.path}/events.csv',
      ).readAsLines();
      expect(lines, [
        't,kind,detail',
        '1.0,start,"in: BluetoothHFP (AirPods, Pro)"',
        '2.0,rep,',
        '3.0,rep,',
        '3.5,unrep,',
        '4.0,rep,',
      ]);

      final meta =
          jsonDecode(
                await File(
                  '${recording.directory.path}/meta.json',
                ).readAsString(),
              )
              as Map<String, Object?>;
      expect(meta['condition'], 'silent_seated');
      expect(meta['phrase'], 'thank you');
      expect(meta['reps'], 2);
      expect(meta['knownCount'], 2);
      expect(meta.containsKey('audioBytes'), isFalse);
    },
  );

  test('undo never takes the count below zero', () async {
    final recording = await start();
    recording.undoRep(1);
    expect(recording.reps, 0);
    await recording.finish();
    final lines = await File(
      '${recording.directory.path}/events.csv',
    ).readAsLines();
    expect(lines, ['t,kind,detail']);
  });

  test('writes a WAV whose header carries the final size', () async {
    final recording = await start(withAudio: true);
    final first = Uint8List.fromList(List.filled(320, 1));
    final second = Uint8List.fromList(List.filled(160, 2));
    recording
      ..addAudio(first)
      ..addAudio(second);
    await recording.finish();

    final bytes = await File(
      '${recording.directory.path}/audio.wav',
    ).readAsBytes();
    expect(bytes, hasLength(44 + 480));
    final header = ByteData.sublistView(bytes, 0, 44);
    expect(ascii.decode(bytes.sublist(0, 4)), 'RIFF');
    expect(header.getUint32(4, Endian.little), 36 + 480);
    expect(ascii.decode(bytes.sublist(8, 12)), 'WAVE');
    expect(header.getUint16(22, Endian.little), 1);
    expect(header.getUint32(24, Endian.little), 16000);
    expect(header.getUint32(28, Endian.little), 32000);
    expect(header.getUint16(34, Endian.little), 16);
    expect(ascii.decode(bytes.sublist(36, 40)), 'data');
    expect(header.getUint32(40, Endian.little), 480);
    expect(bytes.sublist(44, 364), everyElement(1));
    expect(bytes.sublist(364), everyElement(2));

    final meta =
        jsonDecode(
              await File(
                '${recording.directory.path}/meta.json',
              ).readAsString(),
            )
            as Map<String, Object?>;
    expect(meta['audioBytes'], 480);
    expect(meta['audioSampleRate'], 16000);
  });

  test('ignores writes after finishing, and finishing twice', () async {
    final recording = await start(withAudio: true);
    await recording.finish();
    recording
      ..addSample(const HeadphoneMotionSample(t: 1), 1)
      ..addEvent(1, 'rep')
      ..addAudio(Uint8List(10));
    await recording.finish({'late': true});

    expect(recording.samples, 0);
    expect(recording.reps, 0);
    final meta =
        jsonDecode(
              await File(
                '${recording.directory.path}/meta.json',
              ).readAsString(),
            )
            as Map<String, Object?>;
    expect(meta.containsKey('late'), isFalse);
  });
}
