/// Running health of a motion stream: how fast samples arrive and whether any
/// went missing.
///
/// The recorder exists partly to answer "what does iOS actually deliver?"
/// (published figures for AirPods disagree: 25 Hz and 50 Hz), and "does it
/// keep delivering with the microphone on, or the screen locked?". Both
/// answers are read off this: the rate over the last [window], and every gap
/// longer than [gapThreshold].
class MotionStreamStats {
  MotionStreamStats({this.window = 2.0, this.gapThreshold = 0.25});

  /// Seconds of history the rate is measured over.
  final double window;

  /// An interval between consecutive samples longer than this, in seconds,
  /// counts as a gap. At 25 Hz samples are 40 ms apart, so a quarter of a
  /// second is six lost in a row: not jitter.
  final double gapThreshold;

  final List<double> _recent = [];
  double? _last;

  int _count = 0;
  int _gaps = 0;
  double _longestGap = 0;

  int get count => _count;
  int get gaps => _gaps;
  double get longestGap => _longestGap;

  /// Samples per second over the last [window] seconds of sample time, or 0
  /// before two samples have arrived.
  double get rate {
    if (_recent.length < 2) return 0;
    final span = _recent.last - _recent.first;
    if (span <= 0) return 0;
    return (_recent.length - 1) / span;
  }

  /// Records a sample's timestamp. Returns the gap it ended, in seconds, when
  /// it ended one, else null.
  double? add(double t) {
    _count++;
    double? gap;
    final last = _last;
    if (last != null) {
      final interval = t - last;
      if (interval > gapThreshold) {
        _gaps++;
        gap = interval;
        if (interval > _longestGap) _longestGap = interval;
      }
    }
    _last = t;
    _recent.add(t);
    while (_recent.isNotEmpty && _recent.first < t - window) {
      _recent.removeAt(0);
    }
    return gap;
  }

  void reset() {
    _recent.clear();
    _last = null;
    _count = 0;
    _gaps = 0;
    _longestGap = 0;
  }
}
