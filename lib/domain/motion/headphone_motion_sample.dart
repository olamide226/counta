import 'dart:math' as math;

/// Which earbud a [HeadphoneMotionSample] came from. AirPods report from one
/// bud at a time and can switch mid-session (when one is taken out, say), and
/// a switch changes the signal's axes, so every sample records it.
enum HeadphoneSensorLocation { unknown, left, right }

/// One processed motion reading from a pair of headphones with head tracking
/// (AirPods Pro, here).
///
/// Values are what iOS hands third-party apps: already fused, gravity
/// removed from [ax]/[ay]/[az]. Nothing raw is available.
class HeadphoneMotionSample {
  const HeadphoneMotionSample({
    required this.t,
    this.ax = 0,
    this.ay = 0,
    this.az = 0,
    this.rx = 0,
    this.ry = 0,
    this.rz = 0,
    this.qw = 1,
    this.qx = 0,
    this.qy = 0,
    this.qz = 0,
    this.pitch = 0,
    this.roll = 0,
    this.yaw = 0,
    this.gx = 0,
    this.gy = 0,
    this.gz = -1,
    this.location = HeadphoneSensorLocation.unknown,
  });

  /// Seconds on the phone's uptime clock (time since boot), the clock every
  /// other event in a recording is placed on.
  final double t;

  /// User acceleration in g, gravity removed.
  final double ax, ay, az;

  /// Rotation rate in rad/s.
  final double rx, ry, rz;

  /// Attitude quaternion.
  final double qw, qx, qy, qz;

  /// Attitude as Euler angles, in radians.
  final double pitch, roll, yaw;

  /// Gravity vector in g.
  final double gx, gy, gz;

  final HeadphoneSensorLocation location;

  double get rotationMagnitude => math.sqrt(rx * rx + ry * ry + rz * rz);

  double get accelerationMagnitude => math.sqrt(ax * ax + ay * ay + az * az);

  static const String csvHeader =
      't,ax,ay,az,rx,ry,rz,qw,qx,qy,qz,pitch,roll,yaw,gx,gy,gz,loc';

  /// One CSV row matching [csvHeader]. Full precision is kept: the analysis
  /// is about small signals, and rounding is a decision for later.
  String toCsvRow() => [
    t,
    ax,
    ay,
    az,
    rx,
    ry,
    rz,
    qw,
    qx,
    qy,
    qz,
    pitch,
    roll,
    yaw,
    gx,
    gy,
    gz,
    location.name,
  ].join(',');
}
