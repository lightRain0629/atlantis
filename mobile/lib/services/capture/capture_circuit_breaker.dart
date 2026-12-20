import 'dart:math' as math;

/// Marks the server down after repeated connection failures or 5xx answers,
/// so the next capture queues at once instead of waiting for a timeout.
/// Two failures in a row open it for 60 s; each failure after it reopens
/// doubles that, up to 10 minutes. A success closes it and starts over.
/// The Swift `CircuitBreaker` (AtlantisCaptureCore) behaves the same.
class CaptureCircuitBreaker {
  CaptureCircuitBreaker({DateTime Function()? now})
      : _now = now ?? DateTime.now;

  static const failureThreshold = 2;
  static const baseDelay = Duration(seconds: 60);
  static const maxDelay = Duration(minutes: 10);

  final DateTime Function() _now;
  int _failures = 0;
  int _trips = 0;
  DateTime? _openUntil;

  DateTime? get openUntil => _openUntil;

  bool get isOpen {
    final until = _openUntil;
    return until != null && _now().isBefore(until);
  }

  void recordSuccess() => reset();

  /// Gives the server a fresh chance, e.g. when the connection comes back
  /// or the app is opened again.
  void reset() {
    _failures = 0;
    _trips = 0;
    _openUntil = null;
  }

  void recordFailure() {
    _failures++;
    // After it has opened once, the next failure (the trial request) reopens it.
    if (_failures < failureThreshold && _trips == 0) return;
    final seconds = math.min(
      baseDelay.inSeconds * math.pow(2, _trips),
      maxDelay.inSeconds,
    );
    _trips++;
    _failures = 0;
    _openUntil = _now().add(Duration(seconds: seconds.toInt()));
  }
}
