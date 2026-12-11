import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sure_mobile/models/capture_context.dart';
import 'package:sure_mobile/services/capture/capture_apple_fm_tier.dart';
import 'package:sure_mobile/services/capture/capture_device_tier.dart';
import 'package:sure_mobile/services/capture/capture_ladder.dart';

const _context = CaptureContext(
  version: 'v',
  familyCurrency: 'TMT',
  accounts: [
    CaptureContextAccount(
        id: 'acc-cash-tmt', name: 'Cash (TMT)', currency: 'TMT', everyday: true),
  ],
  categories: [CaptureContextCategory(id: 'cat-coffee', name: 'Coffee')],
  counterparties: [
    CaptureContextCounterparty(name: 'Batyr', aliases: ['Батыр']),
  ],
  history: [
    CaptureContextHistory(
        name: 'Coffee', categoryId: 'cat-coffee', accountId: 'acc-cash-tmt'),
  ],
);

Map<String, Object?> _parsed(double confidence) => {
      'parser': 'device:apple_fm',
      'confidence': confidence,
      'operations': [
        <Object?, Object?>{
          'kind': 'borrow',
          'amount': '120',
          'currency': 'TMT',
          'account_id': 'acc-cash-tmt',
          'counterparty': <Object?, Object?>{'id': null, 'name': 'Batyr'},
          'date': '2026-12-11',
          'confidence': confidence,
        },
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  // A channel per test, so the remembered availability doesn't leak.
  var channelCount = 0;
  late MethodChannel channel;
  late List<MethodCall> calls;

  setUp(() {
    channel = MethodChannel('atlantis/apple_fm_test_${channelCount++}');
    calls = [];
    CaptureAppleFmTier.resetAvailability();
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  void answer(Object? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return handler(call);
    });
  }

  CaptureAppleFmTier tier({bool isIOS = true, Duration? timeout}) =>
      CaptureAppleFmTier(
        channel: channel,
        isIOS: isIOS,
        timeout: timeout ?? const Duration(seconds: 6),
      );

  test('parses through the channel with the cached context', () async {
    answer((call) => call.method == 'availability'
        ? {'available': true}
        : _parsed(0.8));

    final result = await tier().parse('borrowed 120 tmt from Batyr', _context,
        today: '2026-12-11');

    expect(result?.parser, 'device:apple_fm');
    expect(result?.confidence, 0.8);
    expect(result?.operations.single['counterparty'], {
      'id': null,
      'name': 'Batyr',
    });
    expect(result?.operations.single, isA<Map<String, dynamic>>());
    final parse = calls.last;
    expect(parse.method, 'parse');
    final arguments = parse.arguments as Map;
    expect(arguments['text'], 'borrowed 120 tmt from Batyr');
    expect(arguments['today'], '2026-12-11');
    expect(arguments['context'], _context.toJson());
  });

  test('unavailable model: asked once, then skipped', () async {
    answer((call) => {'available': false, 'reason': 'appleIntelligenceNotEnabled'});
    final t = tier();

    expect(await t.parse('coffee 25', _context, today: 'd'), isNull);
    expect(await t.parse('coffee 25', _context, today: 'd'), isNull);
    await t.prewarm(_context);

    expect(calls.map((c) => c.method), ['availability']);
  });

  test('no native side (Android, older builds): unavailable', () async {
    // No handler: MissingPluginException.
    expect(await tier().parse('coffee 25', _context, today: 'd'), isNull);
  });

  test('not iOS: the channel is never called', () async {
    answer((call) => {'available': true});
    expect(await tier(isIOS: false).parse('coffee 25', _context, today: 'd'),
        isNull);
    expect(calls, isEmpty);
  });

  test('errors, nil, foreign parsers and timeouts give no result', () async {
    var reply = 'error';
    answer((call) async {
      if (call.method == 'availability') return {'available': true};
      switch (reply) {
        case 'error':
          throw PlatformException(code: 'boom');
        case 'nil':
          return null;
        case 'foreign':
          return {..._parsed(0.9), 'parser': 'device:rules'};
        default:
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return _parsed(0.9);
      }
    });
    final t = tier(timeout: const Duration(milliseconds: 50));

    for (final kind in ['error', 'nil', 'foreign', 'slow']) {
      reply = kind;
      expect(await t.parse('coffee 25', _context, today: 'd'), isNull,
          reason: kind);
    }
  });

  test('prewarm sends the context when available', () async {
    answer((call) => call.method == 'availability' ? {'available': true} : null);
    await tier().prewarm(_context);
    expect(calls.map((c) => c.method), ['availability', 'prewarm']);
    expect((calls.last.arguments as Map)['context'], _context.toJson());
  });

  test('the ladder falls through an unavailable tier 1', () async {
    final ladder = CaptureLadder(
      tiers: [const CaptureRulesTier(), tier(isIOS: false)],
    );
    final result = await ladder.run('lunch 40', _context, today: '2026-12-11');
    expect(result.usable, isNull);
    expect(result.trail.last, startsWith('device:apple_fm - '));
  });

  test('the context round-trips through JSON', () {
    final again = CaptureContext.fromJson(_context.toJson());
    expect(again.toJson(), _context.toJson());
    expect(again.accounts.single.everyday, isTrue);
    expect(again.counterparties.single.aliases, ['Батыр']);
  });

  test('the default ladder has tier 0 then tier 1', () {
    final tiers = const CaptureLadder().tiers;
    expect(tiers.map((t) => t.parser), ['device:rules', 'device:apple_fm']);
    expect(tiers.last, isA<CaptureDeviceTier>());
  });
}
