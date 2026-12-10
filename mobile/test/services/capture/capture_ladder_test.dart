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

class _CountingTier implements CaptureDeviceTier {
  _CountingTier(this.onParse);

  final void Function() onParse;

  @override
  String get parser => 'device:apple_fm';

  @override
  Future<DeviceParseResult?> parse(String text, CaptureContext context,
      {required String today}) async {
    onParse();
    return null;
  }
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

  test('tier 0 sure: tier 1 is not asked', () async {
    var asked = 0;
    final ladder = CaptureLadder(tiers: [
      _FixedTier('device:rules', _result(0.9)),
      _CountingTier(() => asked++),
    ]);
    final result = await ladder.run('x', const CaptureContext(), today: 'd');
    expect(result.usable?.parser, 'device:rules');
    expect(asked, 0);
  });

  test('below the threshold the best result is kept as a fallback', () async {
    final debt = _result(0.8, parser: 'device:apple_fm');
    final ladder = CaptureLadder(tiers: [
      _FixedTier('device:rules', _result(0.7)),
      _FixedTier('device:apple_fm', debt),
    ]);
    final result = await ladder.run('x', const CaptureContext(), today: 'd');
    expect(result.usable, isNull);
    expect(result.fallback, debt);
    expect(result.trail.last, startsWith('device:apple_fm 0.80 '));

    final online = CaptureLadder.routeFor(result, reachable: true);
    expect(online.kind, CaptureRouteKind.server);
    expect(online.fallback, debt);
    final offline = CaptureLadder.routeFor(result, reachable: false);
    expect(offline.kind, CaptureRouteKind.queue);
    expect(offline.device, isNull);
  });

  test('server reply check matches the Swift one', () {
    final debt = _result(0.8, parser: 'device:apple_fm');
    CaptureServerReplyAction action(String status, int ops,
            [DeviceParseResult? fallback]) =>
        CaptureServerReplyCheck.action(
            status: status, operationCount: ops, fallback: fallback ?? debt);
    expect(action('draft', 1), CaptureServerReplyAction.keep);
    expect(action('needs_input', 0), CaptureServerReplyAction.keep);
    expect(action('auto_saved', 1), CaptureServerReplyAction.keep);
    expect(action('failed', 0), CaptureServerReplyAction.resendWithDevice);
    expect(action('draft', 0), CaptureServerReplyAction.patchWithDevice);
    expect(
        CaptureServerReplyCheck.action(
            status: 'failed', operationCount: 0, fallback: null),
        CaptureServerReplyAction.keep);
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
