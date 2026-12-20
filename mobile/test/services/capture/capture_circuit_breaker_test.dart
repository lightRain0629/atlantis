import 'package:flutter_test/flutter_test.dart';
import 'package:sure_mobile/services/capture/capture_circuit_breaker.dart';

void main() {
  test('reset closes an open breaker and starts the backoff over', () {
    var now = DateTime(2026, 12, 20, 9);
    final breaker = CaptureCircuitBreaker(now: () => now)
      ..recordFailure()
      ..recordFailure()
      ..recordFailure();
    expect(breaker.isOpen, isTrue);

    breaker.reset();
    expect(breaker.isOpen, isFalse);

    breaker
      ..recordFailure()
      ..recordFailure();
    expect(breaker.openUntil, now.add(CaptureCircuitBreaker.baseDelay));
  });
}
