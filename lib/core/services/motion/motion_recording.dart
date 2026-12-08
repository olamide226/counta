import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../../domain/motion/headphone_motion_sample.dart';

/// One motion-recorder session on disk, in its own folder:
///
/// - `motion.csv`: every sample ([HeadphoneMotionSample.csvHeader]) plus
///   `arrival`, when Dart received it, on the same uptime clock. Arrival
///   against `t` shows batching: samples held back while the app was in the
///   background arrive together, late.
/// - `events.csv`: `t,kind,detail`, on the same clock. `rep` rows are the
///   user's taps, one per repetition: the ground truth a counter is scored
///   against.
/// - `audio.wav`: PCM16 mono, when the microphone was recorded.
/// - `meta.json`: what was recorded and how, written when the session ends.
///
/// Pulled off the phone with `make pull-motion-recordings`.
class MotionRecording {
  MotionRecording._(
    this.directory,
    this._motion,
    this._events,
    this._audio,
    this._meta,
    this.audioSampleRate,
  );

  final Directory directory;
  final IOSink _motion;
  final IOSink _events;
  final IOSink? _audio;
  final Map<String, Object?> _meta;
  final int audioSampleRate;

  int _samples = 0;
  int _reps = 0;
  int _audioBytes = 0;
  bool _finished = false;

  int get samples => _samples;
  int get reps => _reps;
  int get audioBytes => _audioBytes;

  static const String _wavName = 'audio.wav';
  static const int _wavHeaderBytes = 44;

  /// Where every recording lives: `Documents/motion_recordings`.
  static Future<Directory> rootDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory('${documents.path}/motion_recordings');
  }

  /// Opens a new recording folder under [root], named for when it started and
  /// the [condition] being recorded (`silent_seated`, `chewing`, ...).
  static Future<MotionRecording> start({
    required Directory root,
    required String condition,
    required DateTime startedAt,
    Map<String, Object?> meta = const {},
    bool withAudio = false,
    int audioSampleRate = 16000,
  }) async {
    final directory = Directory(
      '${root.path}/${folderName(startedAt, condition)}',
    );
    await directory.create(recursive: true);

    final motion = File('${directory.path}/motion.csv').openWrite()
      ..writeln('${HeadphoneMotionSample.csvHeader},arrival');
    final events = File('${directory.path}/events.csv').openWrite()
      ..writeln('t,kind,detail');
    IOSink? audio;
    if (withAudio) {
      // Sizes are patched in when the recording ends; until then the header
      // says "empty", which is still a valid file if the app is killed.
      audio = File('${directory.path}/$_wavName').openWrite()
        ..add(wavHeader(dataBytes: 0, sampleRate: audioSampleRate));
    }

    return MotionRecording._(directory, motion, events, audio, {
      'condition': condition,
      'startedAt': startedAt.toIso8601String(),
      ...meta,
    }, audioSampleRate);
  }

  /// `20261126-143005-silent_seated`: sorts by time, says what it is.
  static String folderName(DateTime at, String condition) {
    String two(int v) => v.toString().padLeft(2, '0');
    final safe = condition.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return '${at.year}${two(at.month)}${two(at.day)}-'
        '${two(at.hour)}${two(at.minute)}${two(at.second)}-$safe';
  }

  void addSample(HeadphoneMotionSample sample, double arrival) {
    if (_finished) return;
    _samples++;
    _motion.writeln('${sample.toCsvRow()},$arrival');
  }

  void addEvent(double t, String kind, [String detail = '']) {
    if (_finished) return;
    if (kind == 'rep') _reps++;
    _events.writeln('$t,$kind,${csvField(detail)}');
  }

  /// Removes the last repetition from the count; the `rep` row stays and an
  /// `unrep` row follows it, so the file still says what happened.
  void undoRep(double t) {
    if (_finished || _reps == 0) return;
    _reps--;
    _events.writeln('$t,unrep,');
  }

  void addAudio(Uint8List bytes) {
    final audio = _audio;
    if (_finished || audio == null) return;
    _audioBytes += bytes.length;
    audio.add(bytes);
  }

  /// Closes every file and writes `meta.json` with [summary] added. Safe to
  /// call twice; the second call does nothing.
  Future<void> finish([Map<String, Object?> summary = const {}]) async {
    if (_finished) return;
    _finished = true;
    await Future.wait([
      _motion.close(),
      _events.close(),
      if (_audio != null) _audio.close(),
    ]);
    if (_audio != null) await _patchWavHeader();
    final meta = {
      ..._meta,
      'samples': _samples,
      'reps': _reps,
      if (_audio != null) ...{
        'audioBytes': _audioBytes,
        'audioSampleRate': audioSampleRate,
      },
      ...summary,
    };
    await File(
      '${directory.path}/meta.json',
    ).writeAsString(const JsonEncoder.withIndent('  ').convert(meta));
  }

  Future<void> _patchWavHeader() async {
    final file = await File(
      '${directory.path}/$_wavName',
    ).open(mode: FileMode.append);
    try {
      await file.setPosition(0);
      await file.writeFrom(
        wavHeader(dataBytes: _audioBytes, sampleRate: audioSampleRate),
      );
    } finally {
      await file.close();
    }
  }

  /// A canonical 44-byte header for PCM16 mono at [sampleRate].
  static Uint8List wavHeader({
    required int dataBytes,
    required int sampleRate,
  }) {
    const channels = 1;
    const bitsPerSample = 16;
    const blockAlign = channels * bitsPerSample ~/ 8;
    final header = ByteData(_wavHeaderBytes);
    void ascii(int offset, String text) {
      for (var i = 0; i < text.length; i++) {
        header.setUint8(offset + i, text.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    header.setUint32(4, 36 + dataBytes, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little); // PCM
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, sampleRate * blockAlign, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);
    ascii(36, 'data');
    header.setUint32(40, dataBytes, Endian.little);
    return header.buffer.asUint8List();
  }

  /// Quotes a CSV field when it needs it.
  static String csvField(String value) {
    if (!value.contains(RegExp(r'[",\n]'))) return value;
    return '"${value.replaceAll('"', '""')}"';
  }
}
