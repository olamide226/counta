/// The free trial: a few voice minutes, once per device, so a new user can
/// try voice counting before buying any.
///
/// The server pays it only against proof that this is a genuine copy of the
/// app on a real device: Apple's DeviceCheck on iOS, which also marks the
/// device so a reinstall cannot claim again, and Google's Play Integrity on
/// Android, which cannot mark a device, so there the claim is once per
/// account. The app never decides eligibility itself.
library;

/// A proof of a genuine device, as the trial route reads it.
class DeviceProof {
  const DeviceProof({
    required this.platform,
    required this.field,
    required this.token,
  });

  /// `ios` or `android`.
  final String platform;

  /// The request field the server reads the token from.
  final String field;
  final String token;
}

sealed class TrialOutcome {
  const TrialOutcome();
}

/// Paid now.
class TrialGranted extends TrialOutcome {
  const TrialGranted({required this.credits, this.balance});
  final int credits;
  final int? balance;
}

/// This account or device has had it already.
class TrialAlreadyClaimed extends TrialOutcome {
  const TrialAlreadyClaimed();
}

/// This build or device will not pass. Asking again would be refused again.
class TrialRefused extends TrialOutcome {
  const TrialRefused();
}

/// Not offered right now: the server has no gate for this platform yet, or
/// the gate could not decide. Worth asking again on a later launch.
class TrialNotOffered extends TrialOutcome {
  const TrialNotOffered();
}

abstract class TrialClaimer {
  /// Throws a `BlockFailure` when the server cannot be reached.
  Future<TrialOutcome> claimTrial(DeviceProof proof);
}
