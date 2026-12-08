import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/services/counting/audio_source.dart';
import '../../../core/services/motion/headphone_motion_source.dart';
import '../../../core/services/motion/motion_recording.dart';
import '../../../domain/motion/headphone_motion_sample.dart';
import '../../../domain/motion/motion_stream_stats.dart';

/// What a recording is of. Positives are the phrase, said some way;
/// negatives are everything a counter must not count.
enum MotionCondition {
  silentSeated(
    'silent_seated',
    'Silent, seated',
    'Mouth the phrase without sound, head still.',
  ),
  silentWalking(
    'silent_walking',
    'Silent, walking',
    'Mouth the phrase while walking.',
  ),
  silentReseated(
    'silent_reseated',
    'Silent, after reseating',
    'Take the AirPods out, put them back, then mouth the phrase.',
  ),
  silentLocked(
    'silent_locked',
    'Silent, screen locked',
    'Start, lock the phone, mouth a known number of times, unlock, enter the count, stop. '
        'Do it once with the microphone off and once with it on: the microphone is what keeps Counta running while locked.',
  ),
  whisperSeated(
    'whisper_seated',
    'Whisper, seated',
    'Whisper the phrase, head still.',
  ),
  spokenSeated(
    'spoken_seated',
    'Spoken, seated',
    'Say the phrase aloud, head still.',
  ),
  talking(
    'neg_talking',
    'Negative: talking',
    'Talk normally about anything. No phrase. No taps.',
  ),
  chewing(
    'neg_chewing',
    'Negative: chewing',
    'Chew (gum, food). No phrase. No taps.',
  ),
  headMoves(
    'neg_head',
    'Negative: head moves',
    'Nod, turn, look around. No phrase. No taps.',
  ),
  still('neg_still', 'Negative: still', 'Sit still, mouth closed. No taps.');

  const MotionCondition(this.id, this.label, this.instructions);

  final String id;
  final String label;
  final String instructions;
}

/// Where the microphone records from during a recording, if at all. AirPods
/// motion is reported to stop while the AirPods microphone is in use, which
/// is exactly the route voice counting takes today, so this is one of the
/// things the recorder has to measure.
enum MicChoice {
  off('Off'),
  airpods('AirPods'),
  iphone('iPhone');

  const MicChoice(this.label);
  final String label;
}

/// Dev-only: records AirPods motion alongside a tap for every repetition, to
/// find out whether a silently mouthed phrase can be counted from the
/// earbuds' motion before any counter is designed around it.
///
/// Recordings land in `Documents/motion_recordings`; `make
/// pull-motion-recordings` copies them to the Mac.
class MotionRecorderScreen extends StatefulWidget {
  const MotionRecorderScreen({super.key, this.source});

  final HeadphoneMotionSource? source;

  @override
  State<MotionRecorderScreen> createState() => _MotionRecorderScreenState();
}

class _MotionRecorderScreenState extends State<MotionRecorderScreen> {
  static const double _traceSeconds = 10;

  late final HeadphoneMotionSource _source =
      widget.source ?? HeadphoneMotionSource();

  final _phraseController = TextEditingController(text: 'thank you');
  final _knownCountController = TextEditingController();
  final _notesController = TextEditingController();

  MotionCondition _condition = MotionCondition.silentSeated;
  MicChoice _mic = MicChoice.off;

  HeadphoneMotionStatus? _status;
  bool? _connected;
  HeadphoneSensorLocation? _location;
  AudioRoute _route = const AudioRoute();
  String? _lastError;

  final MotionStreamStats _liveStats = MotionStreamStats();
  final MotionStreamStats _recordingStats = MotionStreamStats();
  final ListQueue<HeadphoneMotionSample> _trace = ListQueue();

  StreamSubscription<HeadphoneMotionEvent>? _events;
  Timer? _repaint;
  bool _dirty = false;

  /// The phone's uptime when [_clock] last started: motion samples are stamped
  /// on uptime, so Dart-side events (taps, lifecycle) are placed on it too.
  double _uptimeBase = 0;
  final Stopwatch _clock = Stopwatch();

  late final AppLifecycleListener _lifecycle;

  MotionRecording? _recording;
  AudioSource? _audio;
  StreamSubscription<Uint8List>? _audioFrames;
  bool _audioStarted = false;
  double? _firstSampleT;
  double? _lastSampleT;
  final Set<String> _locationsSeen = {};
  bool _busy = false;

  List<_RecordingInfo> _recordings = const [];

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
    _repaint = Timer.periodic(const Duration(milliseconds: 66), (_) {
      if (_dirty && mounted) {
        _dirty = false;
        setState(() {});
      }
    });
    unawaited(_init());
  }

  Future<void> _init() async {
    try {
      _uptimeBase = await _source.uptime();
      _clock.start();
      final status = await _source.status();
      final route = await _source.audioRoute();
      if (!mounted) return;
      setState(() {
        _status = status;
        _route = route;
      });
      _events = _source.events().listen(
        _onEvent,
        onError: (Object error) => _noteError('Motion stream: $error'),
      );
    } catch (e) {
      _noteError('Could not start motion: $e');
    }
    await _loadRecordings();
  }

  double _now() => _uptimeBase + _clock.elapsedMicroseconds / 1e6;

  /// Re-reads the uptime clock and restarts [_clock] from it, returning how
  /// far the two had drifted apart (seconds).
  Future<double> _resyncClock() async {
    final expected = _now();
    final actual = await _source.uptime();
    _uptimeBase = actual;
    _clock
      ..reset()
      ..start();
    return actual - expected;
  }

  void _onLifecycle(AppLifecycleState state) {
    _recording?.addEvent(_now(), 'lifecycle', state.name);
    if (state == AppLifecycleState.resumed) {
      unawaited(
        _resyncClock().then(
          (drift) => _recording?.addEvent(_now(), 'clock_resync', '$drift'),
        ),
      );
    }
  }

  void _onEvent(HeadphoneMotionEvent event) {
    final now = _now();
    switch (event) {
      case HeadphoneMotionReading(:final sample):
        _liveStats.add(sample.t);
        _trace.addLast(sample);
        while (_trace.isNotEmpty && _trace.first.t < sample.t - _traceSeconds) {
          _trace.removeFirst();
        }
        if (_location != sample.location) {
          if (_location != null) {
            _recording?.addEvent(now, 'location', sample.location.name);
          }
          _location = sample.location;
        }
        _connected = true;
        final recording = _recording;
        if (recording != null) {
          final gap = _recordingStats.add(sample.t);
          if (gap != null) {
            recording.addEvent(sample.t, 'gap', gap.toStringAsFixed(3));
          }
          _firstSampleT ??= sample.t;
          _lastSampleT = sample.t;
          _locationsSeen.add(sample.location.name);
          recording.addSample(sample, now);
        }
        _dirty = true;
      case HeadphoneConnectionChanged(:final connected):
        _recording?.addEvent(
          now,
          'connection',
          connected ? 'connected' : 'disconnected',
        );
        setState(() => _connected = connected);
      case AudioRouteChanged(:final route, :final reason):
        _recording?.addEvent(
          now,
          'route',
          '${route.describe()} (reason $reason)',
        );
        setState(() => _route = route);
      case HeadphoneMotionFailure(:final code, :final message):
        _recording?.addEvent(now, 'motion_error', '$code $message');
        _noteError('Motion error $code: $message');
    }
  }

  void _noteError(String message) {
    debugPrint('MotionRecorder: $message');
    if (mounted) setState(() => _lastError = message);
  }

  Future<void> _start() async {
    if (_busy || _recording != null) return;
    setState(() => _busy = true);
    try {
      final root = await MotionRecording.rootDirectory();
      final recording = await MotionRecording.start(
        root: root,
        condition: _condition.id,
        startedAt: DateTime.now(),
        withAudio: _mic != MicChoice.off,
        meta: {
          'phrase': _phraseController.text.trim(),
          'conditionLabel': _condition.label,
          'mic': _mic.name,
          'startUptime': _now(),
          'routeAtStart': _route.describe(),
          'sensorLocationAtStart': _location?.name,
          'motionAuthorization': _status?.authorization.name,
        },
      );
      _recordingStats.reset();
      _firstSampleT = null;
      _lastSampleT = null;
      _locationsSeen.clear();
      _audioStarted = false;
      recording.addEvent(_now(), 'start', _route.describe());
      setState(() => _recording = recording);
      if (_mic != MicChoice.off) _startAudio(recording);
    } catch (e) {
      _noteError('Could not start recording: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startAudio(MotionRecording recording) {
    final audio = AudioSource();
    _audio = audio;
    _audioFrames = audio
        .start(sampleRate: recording.audioSampleRate)
        .listen(
          (chunk) {
            if (!_audioStarted) {
              _audioStarted = true;
              recording.addEvent(
                _now(),
                'audio_first_chunk',
                '${chunk.length}',
              );
              // Steering to the iPhone mic only sticks once `record` has set
              // up the audio session, which the first frame proves.
              if (_mic == MicChoice.iphone) {
                unawaited(
                  _source
                      .preferBuiltInMic(true)
                      .then(
                        (ok) => recording.addEvent(
                          _now(),
                          'prefer_builtin_mic',
                          '$ok',
                        ),
                      ),
                );
              }
            }
            recording.addAudio(chunk);
          },
          onError: (Object error) {
            recording.addEvent(_now(), 'mic_error', '$error');
            _noteError('Microphone: $error');
          },
        );
  }

  Future<void> _stop() async {
    final recording = _recording;
    if (_busy || recording == null) return;
    setState(() => _busy = true);
    try {
      recording.addEvent(_now(), 'stop', _route.describe());
      await _stopAudio();
      final drift = await _resyncClock();
      final first = _firstSampleT;
      final last = _lastSampleT;
      final span = first != null && last != null ? last - first : 0.0;
      await recording.finish({
        'endedAt': DateTime.now().toIso8601String(),
        'endUptime': _now(),
        'knownCount': int.tryParse(_knownCountController.text.trim()),
        'notes': _notesController.text.trim(),
        'measuredRateHz': span > 0 ? (recording.samples - 1) / span : null,
        'gaps': _recordingStats.gaps,
        'longestGapSeconds': _recordingStats.longestGap,
        'sensorLocations': _locationsSeen.toList(),
        'routeAtEnd': _route.describe(),
        'clockDriftSeconds': drift,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Saved ${recording.reps} reps, ${recording.samples} samples',
            ),
          ),
        );
      }
    } catch (e) {
      _noteError('Could not finish recording: $e');
    } finally {
      _recording = null;
      _knownCountController.clear();
      if (mounted) setState(() => _busy = false);
      await _loadRecordings();
    }
  }

  Future<void> _stopAudio() async {
    final audio = _audio;
    if (audio == null) return;
    _audio = null;
    await _audioFrames?.cancel();
    _audioFrames = null;
    await audio.dispose();
    if (_mic == MicChoice.iphone) await _source.preferBuiltInMic(false);
  }

  void _rep() {
    final recording = _recording;
    if (recording == null) return;
    recording.addEvent(_now(), 'rep');
    HapticFeedback.lightImpact();
    setState(() {});
  }

  void _undoRep() {
    _recording?.undoRep(_now());
    setState(() {});
  }

  Future<void> _loadRecordings() async {
    try {
      final root = await MotionRecording.rootDirectory();
      if (!await root.exists()) {
        if (mounted) setState(() => _recordings = const []);
        return;
      }
      final folders = await root
          .list()
          .where((entry) => entry is Directory)
          .cast<Directory>()
          .toList();
      final infos = await Future.wait(folders.map(_RecordingInfo.read));
      infos.sort((a, b) => b.name.compareTo(a.name));
      if (mounted) setState(() => _recordings = infos);
    } catch (e) {
      _noteError('Could not list recordings: $e');
    }
  }

  Future<void> _delete(_RecordingInfo info) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete recording?'),
        content: Text(info.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await info.directory.delete(recursive: true);
    await _loadRecordings();
  }

  @override
  void dispose() {
    _repaint?.cancel();
    _lifecycle.dispose();
    unawaited(_events?.cancel());
    final recording = _recording;
    if (recording != null) {
      recording.addEvent(_now(), 'stop', 'screen closed');
      unawaited(
        _stopAudio().whenComplete(
          () => recording.finish({'notes': 'Ended by leaving the screen'}),
        ),
      );
    }
    _phraseController.dispose();
    _knownCountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final recording = _recording;
    final recordingNow = recording != null;
    return Scaffold(
      appBar: AppBar(title: const Text('AirPods Motion Recorder')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _statusCard(context),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 160,
                    child: CustomPaint(
                      painter: _TracePainter(
                        samples: _trace.toList(growable: false),
                        seconds: _traceSeconds,
                        colors: Theme.of(context).colorScheme,
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Rotation x / y / z (rad/s) and |acceleration| × 5 (g), last 10 s',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  ..._setup(context, recordingNow),
                  const SizedBox(height: 24),
                  _recordingsList(context),
                ],
              ),
            ),
            _controls(context, recording),
          ],
        ),
      ),
    );
  }

  Widget _statusCard(BuildContext context) {
    final status = _status;
    final style = Theme.of(context).textTheme.bodyMedium;
    String line(String label, Object? value) => '$label: ${value ?? '—'}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: DefaultTextStyle.merge(
          style: style,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                line(
                  'Motion',
                  status == null
                      ? null
                      : status.available
                      ? status.authorization.name
                      : 'unavailable on this phone',
                ),
              ),
              Text(
                line(
                  'AirPods',
                  _connected == null
                      ? 'waiting for a sample'
                      : _connected!
                      ? 'connected (${_location?.name ?? '?'} bud)'
                      : 'disconnected',
                ),
              ),
              Text(
                line(
                  'Rate',
                  '${_liveStats.rate.toStringAsFixed(1)} Hz · '
                      '${_liveStats.count} samples · '
                      '${_liveStats.gaps} gaps (longest '
                      '${_liveStats.longestGap.toStringAsFixed(2)} s)',
                ),
              ),
              Text(line('Audio route', _route.describe())),
              if (_lastError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _lastError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _setup(BuildContext context, bool recordingNow) => [
    DropdownButtonFormField<MotionCondition>(
      initialValue: _condition,
      decoration: const InputDecoration(labelText: 'Condition'),
      items: [
        for (final condition in MotionCondition.values)
          DropdownMenuItem(value: condition, child: Text(condition.label)),
      ],
      onChanged: recordingNow
          ? null
          : (value) => setState(() => _condition = value ?? _condition),
    ),
    const SizedBox(height: 4),
    Text(_condition.instructions, style: Theme.of(context).textTheme.bodySmall),
    const SizedBox(height: 12),
    TextField(
      controller: _phraseController,
      enabled: !recordingNow,
      decoration: const InputDecoration(labelText: 'Phrase'),
    ),
    const SizedBox(height: 12),
    Text('Microphone', style: Theme.of(context).textTheme.labelLarge),
    const SizedBox(height: 4),
    SegmentedButton<MicChoice>(
      segments: [
        for (final choice in MicChoice.values)
          ButtonSegment(value: choice, label: Text(choice.label)),
      ],
      selected: {_mic},
      onSelectionChanged: recordingNow
          ? null
          : (selection) => setState(() => _mic = selection.first),
    ),
    const SizedBox(height: 12),
    TextField(
      controller: _knownCountController,
      keyboardType: TextInputType.number,
      decoration: const InputDecoration(
        labelText: 'Known count (optional)',
        helperText: 'How many you did, when you could not tap each one',
      ),
    ),
    const SizedBox(height: 12),
    TextField(
      controller: _notesController,
      decoration: const InputDecoration(
        labelText: 'Notes (optional)',
        helperText: 'Noise, posture, one bud only, anything unusual',
      ),
    ),
  ];

  Widget _recordingsList(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Recordings', style: theme.textTheme.titleMedium),
        Text(
          'On the Mac: make pull-motion-recordings',
          style: theme.textTheme.bodySmall,
        ),
        if (_recordings.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('None yet'),
          ),
        for (final info in _recordings)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(info.name),
            subtitle: Text(info.summary),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete recording',
              onPressed: _recording == null ? () => _delete(info) : null,
            ),
          ),
      ],
    );
  }

  Widget _controls(BuildContext context, MotionRecording? recording) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      elevation: 4,
      color: colors.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: double.infinity,
              height: 120,
              child: FilledButton(
                onPressed: recording == null ? null : _rep,
                child: Text(
                  recording == null ? 'Rep' : 'Rep  ${recording.reps}',
                  style: const TextStyle(fontSize: 32),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: recording == null
                      ? FilledButton.tonalIcon(
                          onPressed: _busy || _status?.available != true
                              ? null
                              : _start,
                          icon: const Icon(Icons.fiber_manual_record),
                          label: const Text('Start recording'),
                        )
                      : FilledButton.tonalIcon(
                          onPressed: _busy ? null : _stop,
                          icon: const Icon(Icons.stop),
                          label: Text('Stop · ${recording.samples} samples'),
                        ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.undo),
                  tooltip: 'Undo last rep',
                  onPressed: recording == null || recording.reps == 0
                      ? null
                      : _undoRep,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _RecordingInfo {
  const _RecordingInfo(this.directory, this.name, this.summary);

  final Directory directory;
  final String name;
  final String summary;

  static Future<_RecordingInfo> read(Directory directory) async {
    final name = directory.uri.pathSegments
        .where((segment) => segment.isNotEmpty)
        .last;
    final metaFile = File('${directory.path}/meta.json');
    if (!await metaFile.exists()) {
      return _RecordingInfo(directory, name, 'unfinished (no meta.json)');
    }
    try {
      final meta =
          jsonDecode(await metaFile.readAsString()) as Map<String, Object?>;
      final rate = meta['measuredRateHz'];
      final parts = [
        '${meta['reps']} reps',
        if (meta['knownCount'] != null) 'known ${meta['knownCount']}',
        '${meta['samples']} samples',
        if (rate is num) '${rate.toStringAsFixed(1)} Hz',
        '${meta['gaps']} gaps',
        'mic ${meta['mic']}',
      ];
      return _RecordingInfo(directory, name, parts.join(' · '));
    } catch (_) {
      return _RecordingInfo(directory, name, 'unreadable meta.json');
    }
  }
}

/// The last few seconds of motion, so it is visible on the spot whether
/// mouthing the phrase moves anything at all.
class _TracePainter extends CustomPainter {
  _TracePainter({
    required this.samples,
    required this.seconds,
    required this.colors,
  });

  final List<HeadphoneMotionSample> samples;
  final double seconds;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final background = Paint()..color = colors.surfaceContainerHighest;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(8)),
      background,
    );
    final mid = size.height / 2;
    canvas.drawLine(
      Offset(0, mid),
      Offset(size.width, mid),
      Paint()
        ..color = colors.outlineVariant
        ..strokeWidth = 1,
    );
    if (samples.length < 2) return;

    final end = samples.last.t;
    final channels = <(Color, double Function(HeadphoneMotionSample))>[
      (colors.primary, (s) => s.rx),
      (colors.tertiary, (s) => s.ry),
      (colors.secondary, (s) => s.rz),
      (colors.error, (s) => s.accelerationMagnitude * 5),
    ];
    var peak = 0.05;
    for (final sample in samples) {
      for (final (_, value) in channels) {
        peak = math.max(peak, value(sample).abs());
      }
    }
    final scale = (size.height / 2 - 4) / peak;
    for (final (color, value) in channels) {
      final path = Path();
      for (var i = 0; i < samples.length; i++) {
        final sample = samples[i];
        final x = size.width * (1 - (end - sample.t) / seconds);
        final y = mid - value(sample) * scale;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_TracePainter old) => true;
}
