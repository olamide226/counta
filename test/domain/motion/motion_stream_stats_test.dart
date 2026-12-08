import 'package:counta/domain/motion/motion_stream_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MotionStreamStats', () {
    test('measures the rate over the window', () {
      final stats = MotionStreamStats(window: 2);
      for (var i = 0; i <= 100; i++) {
        stats.add(i / 25);
      }
      expect(stats.rate, closeTo(25, 0.01));
      expect(stats.count, 101);
      expect(stats.gaps, 0);
    });

    test('reports no rate before two samples', () {
      final stats = MotionStreamStats();
      expect(stats.rate, 0);
      stats.add(1);
      expect(stats.rate, 0);
    });

    test('counts an interval longer than the threshold as a gap', () {
      final stats = MotionStreamStats(gapThreshold: 0.25);
      expect(stats.add(0), isNull);
      expect(stats.add(0.04), isNull);
      expect(stats.add(1.54), closeTo(1.5, 1e-9));
      expect(stats.add(1.58), isNull);
      expect(stats.add(1.9), closeTo(0.32, 1e-9));
      expect(stats.gaps, 2);
      expect(stats.longestGap, closeTo(1.5, 1e-9));
    });

    test('jitter under the threshold is not a gap', () {
      final stats = MotionStreamStats(gapThreshold: 0.25);
      for (final t in [0.0, 0.03, 0.09, 0.12, 0.2]) {
        stats.add(t);
      }
      expect(stats.gaps, 0);
    });

    test('reset forgets everything', () {
      final stats = MotionStreamStats()
        ..add(0)
        ..add(5)
        ..reset();
      expect(stats.count, 0);
      expect(stats.gaps, 0);
      expect(stats.longestGap, 0);
      expect(stats.rate, 0);
      // The first sample after a reset is not measured against the last one
      // before it.
      expect(stats.add(100), isNull);
    });
  });
}
