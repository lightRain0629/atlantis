import 'package:flutter_test/flutter_test.dart';
import 'package:sure_mobile/models/capture_context.dart';
import 'package:sure_mobile/services/capture/capture_circuit_breaker.dart';
import 'package:sure_mobile/services/capture/capture_device_tier.dart';
import 'package:sure_mobile/services/capture/capture_ladder.dart';
import 'package:sure_mobile/services/capture/capture_outbox.dart';

DeviceParseResult _result(double confidence, {String parser = 'device:rules'}) =>
    DeviceParseResult(
      parser: parser,
      confidence: confidence,
      operations: [
        {'kind': 'expense', 'amount': '25', 'confidence': confidence},
      ],
    );

class _FixedTier implements CaptureDeviceTier {
  _FixedTier(this.parser, this.result);

  @override
  final String parser;
  final DeviceParseResult? result;

  @override
  Future<DeviceParseResult?> parse(String text, CaptureContext context,
          {required String today}) async =>
      result;
}

void main() {
  group('route', () {
    final sure = _result(0.9);
    final unsure = _result(0.8);

    CaptureRoute route(DeviceParseResult? device, bool reachable) =>
        CaptureLadder.route(device: device, reachable: reachable);

    test('matches the Swift ladder', () {
      expect(route(sure, true).kind, CaptureRouteKind.device);
      expect(route(sure, true).device, sure);
      expect(route(unsure, true).kind, CaptureRouteKind.server);
      expect(route(null, true).kind, CaptureRouteKind.server);
      expect(route(sure, false).kind, CaptureRouteKind.queue);
      expect(route(sure, false).device, sure);
      expect(route(unsure, false).device, isNull);
      expect(route(null, false).kind, CaptureRouteKind.queue);
    });
  });

  test('tiers are asked in order and need the threshold', () async {
    final model = _result(0.88, parser: 'device:apple_fm');
    final ladder = CaptureLadder(tiers: [
      _FixedTier('device:rules', _result(0.8)),
      _FixedTier('device:apple_fm', model),
    ]);
    expect(await ladder.deviceResult('x', const CaptureContext(), today: 'd'),
        model);
    expect(await const CaptureLadder().deviceResult('x', null, today: 'd'),
        isNull);
  });

  test('captureDay formats the local date', () {
    expect(captureDay(DateTime(2026, 1, 5, 23, 59)), '2026-01-05');
  });

  test('the breaker opens after two failures and backs off', () {
    var now = DateTime.utc(2026, 12, 11);
    final breaker = CaptureCircuitBreaker(now: () => now)..recordFailure();
    expect(breaker.isOpen, isFalse);

    breaker.recordFailure();
    now = now.add(const Duration(seconds: 59));
    expect(breaker.isOpen, isTrue);
    now = now.add(const Duration(seconds: 1));
    expect(breaker.isOpen, isFalse);

    now = now.add(const Duration(seconds: 1));
    breaker.recordFailure();
    expect(breaker.openUntil, now.add(const Duration(seconds: 120)));

    for (var i = 0; i < 10; i++) {
      now = now.add(const Duration(minutes: 11));
      breaker.recordFailure();
    }
    expect(breaker.openUntil, now.add(const Duration(minutes: 10)));

    breaker.recordSuccess();
    expect(breaker.isOpen, isFalse);
    breaker.recordFailure();
    expect(breaker.isOpen, isFalse);
  });

  test('outbox items round-trip through JSON', () {
    final item = CaptureOutboxItem.queued(
      clientRef: 'r',
      text: 'coffee 25 tmt',
      source: 'app',
      locale: 'en',
      createdAt: DateTime.utc(2026, 12, 11, 9),
      device: _result(0.9),
    );
    final copy = CaptureOutboxItem.fromJson(item.toJson())!;
    expect(copy.toJson(), item.toJson());
    expect(copy.toJson()['created_at'], '2026-12-11T09:00:00.000Z');
    expect(CaptureOutboxItem.fromJson({'text': 'no ref'}), isNull);
  });

  test('outbox policy matches the Swift one', () {
    final item = CaptureOutboxItem.queued(
      clientRef: 'r',
      text: 't',
      source: 'app',
      createdAt: DateTime.utc(2026),
      device: _result(0.9),
    );
    expect(CaptureOutboxPolicy.step(CaptureSendOutcome.delivered, item),
        isA<CaptureOutboxRemove>());
    for (final outcome in [
      CaptureSendOutcome.unreachable,
      CaptureSendOutcome.unauthorized,
      CaptureSendOutcome.busy,
    ]) {
      final step = CaptureOutboxPolicy.step(outcome, item, error: 'e');
      expect(step, isA<CaptureOutboxStop>());
      expect((step as CaptureOutboxStop).item.attempts, 1);
      expect(step.item.operations, isNotNull);
    }
    final rejected =
        CaptureOutboxPolicy.step(CaptureSendOutcome.rejected, item);
    expect(rejected, isA<CaptureOutboxKeep>());
    final textOnly = (rejected as CaptureOutboxKeep).item;
    expect(textOnly.operations, isNull);
    expect(textOnly.parser, isNull);
    expect(CaptureOutboxPolicy.step(CaptureSendOutcome.rejected, textOnly),
        isA<CaptureOutboxRemove>());
  });
}
