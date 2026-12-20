import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sure_mobile/models/capture.dart';
import 'package:sure_mobile/models/capture_context.dart';
import 'package:sure_mobile/services/api_config.dart';
import 'package:sure_mobile/services/capture/capture_circuit_breaker.dart';
import 'package:sure_mobile/services/capture/capture_coordinator.dart';
import 'package:sure_mobile/services/capture/capture_device_tier.dart';
import 'package:sure_mobile/services/capture/capture_ladder.dart';
import 'package:sure_mobile/services/capture/capture_local_store.dart';
import 'package:sure_mobile/services/capture/capture_outbox.dart';
import 'package:sure_mobile/services/capture_service.dart';

import '../../support/capture_fixtures.dart';

/// A capture API that answers from queues per endpoint and records requests.
class _Api {
  final requests = <http.Request>[];
  final _responses = <String, List<http.Response Function()>>{};

  void on(String key, http.Response Function() respond) =>
      _responses.putIfAbsent(key, () => []).add(respond);

  List<Map<String, dynamic>> get posts => [
        for (final r in requests)
          if (r.method == 'POST') jsonDecode(r.body) as Map<String, dynamic>,
      ];

  CaptureService service() => CaptureService(
        sleep: (_) async {},
        client: MockClient((request) async {
          requests.add(request);
          final queue = _responses['${request.method} ${request.url.path}'];
          if (queue == null || queue.isEmpty) {
            if (request.url.path.endsWith('/context')) {
              return http.Response('', 304);
            }
            return http.Response('unexpected', 500);
          }
          return queue.removeAt(0)();
        }),
      );
}

http.Response _json(Object body, int status, {Map<String, String>? headers}) =>
    http.Response(jsonEncode(body), status, headers: {
      'content-type': 'application/json; charset=utf-8',
      ...?headers,
    });

http.Response _drop() => throw const SocketException('down');

/// A device tier that always answers with [result].
class _FixedTier implements CaptureDeviceTier {
  _FixedTier(this.result);

  final DeviceParseResult result;

  @override
  String get parser => result.parser;

  @override
  Future<DeviceParseResult?> parse(String text, CaptureContext context,
          {required String today}) async =>
      result;
}

void main() {
  final fixtureContext = (jsonDecode(
    File('test/fixtures/capture_tier0_cases.json').readAsStringSync(),
  ) as Map<String, dynamic>)['context'] as Map<String, dynamic>;

  late _Api api;
  late MemoryCaptureLocalStore store;
  late DateTime now;
  late bool online;

  setUp(() {
    ApiConfig.clearApiKeyAuth();
    ApiConfig.setBaseUrl('https://sure.test');
    api = _Api();
    store = MemoryCaptureLocalStore();
    now = DateTime(2026, 12, 11, 9);
    online = true;
  });

  CaptureCoordinator coordinator({CaptureCircuitBreaker? breaker}) =>
      CaptureCoordinator(
        service: api.service(),
        store: store,
        breaker: breaker ?? CaptureCircuitBreaker(now: () => now),
        isOnline: () async => online,
        now: () => now,
      );

  Future<CaptureCoordinator> withContext() async {
    api.on('GET /api/v1/captures/context',
        () => _json(fixtureContext, 200, headers: {'etag': 'W/"v1"'}));
    final c = coordinator();
    await c.refreshContext(accessToken: 't');
    api.requests.clear();
    return c;
  }

  Future<Map<String, dynamic>> submit(CaptureCoordinator c, String text,
          {String ref = 'ref-1'}) =>
      c.submit(accessToken: 't', text: text, clientRef: ref, locale: 'en');

  group('submit', () {
    test('a sure tier 0 parse is sent as operations', () async {
      final c = await withContext();
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));

      final result = await submit(c, 'coffee 25 manat');

      expect(result['success'], isTrue);
      final body = api.posts.single;
      expect(body['parser'], 'device:rules');
      expect(body['client_ref'], 'ref-1');
      expect(body['operations'], [
        {
          'kind': 'expense',
          'amount': '25',
          'currency': 'TMT',
          'account_id': 'acc-cash-tmt',
          'category_id': 'cat-coffee',
          'name': 'Coffee',
          'date': '2026-12-11',
          'confidence': 0.9,
        },
      ]);
    });

    test('an unsure or unknown sentence goes to the server as text', () async {
      final c = await withContext();
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));

      await submit(c, 'coffee 25');
      await submit(c, 'borrowed 120 TMT from Merdan', ref: 'ref-2');

      expect(api.posts.map((p) => p.containsKey('operations')), [false, false]);
      expect(api.posts.map((p) => p['text']),
          ['coffee 25', 'borrowed 120 TMT from Merdan']);
    });

    test('offline: queues at once, with the operations when sure', () async {
      final c = await withContext();
      online = false;

      final sure = await submit(c, 'coffee 25 manat');
      final unsure = await submit(c, 'coffee 25', ref: 'ref-2');

      expect(sure, {'success': true, 'queued': true, 'client_ref': 'ref-1'});
      expect(unsure['queued'], isTrue);
      expect(api.requests, isEmpty);
      final outbox = await store.outbox();
      expect(outbox.map((i) => i.clientRef), ['ref-1', 'ref-2']);
      expect(outbox.first.parser, 'device:rules');
      expect(outbox.first.operations, hasLength(1));
      expect(outbox.last.operations, isNull);
      expect(c.pendingCount, 2);
    });

    test('an unreachable server queues with the same client_ref and two '
        'failures mark it down', () async {
      final c = coordinator();
      api.on('POST /api/v1/captures', _drop);
      api.on('POST /api/v1/captures',
          () => _json({'error': 'bad_gateway'}, 502));

      expect((await submit(c, 'a 1'))['queued'], isTrue);
      expect(c.serverMarkedDown, isFalse);
      expect((await submit(c, 'b 2', ref: 'ref-2'))['queued'], isTrue);
      expect(c.serverMarkedDown, isTrue);

      // Marked down: the next one queues without trying.
      expect((await submit(c, 'c 3', ref: 'ref-3'))['queued'], isTrue);
      expect(api.posts, hasLength(2));
      expect((await store.outbox()).map((i) => i.clientRef),
          ['ref-1', 'ref-2', 'ref-3']);

      now = now.add(const Duration(seconds: 61));
      expect(c.serverMarkedDown, isFalse);
    });

    group('keeps the better of server and phone', () {
      const phone = DeviceParseResult(
        parser: 'device:apple_fm',
        confidence: 0.8,
        operations: [
          {
            'kind': 'borrow',
            'amount': '120',
            'currency': 'TMT',
            'account_id': 'acc-cash-tmt',
            'counterparty': {'id': null, 'name': 'Batyr'},
            'date': '2026-12-11',
            'confidence': 0.8,
          },
        ],
      );

      Future<CaptureCoordinator> withPhoneResult() async {
        api.on('GET /api/v1/captures/context',
            () => _json(fixtureContext, 200, headers: {'etag': 'W/"v1"'}));
        final c = CaptureCoordinator(
          service: api.service(),
          store: store,
          breaker: CaptureCircuitBreaker(now: () => now),
          ladder: CaptureLadder(tiers: [_FixedTier(phone)]),
          isOnline: () async => online,
          now: () => now,
        );
        await c.refreshContext(accessToken: 't');
        api.requests.clear();
        return c;
      }

      test('a server parse with operations wins', () async {
        final c = await withPhoneResult();
        api.on('POST /api/v1/captures',
            () => _json(captureJson(operations: [borrowOperation()]), 201));

        final result = await submit(c, 'borrowed 120 tmt from Batyr');

        expect(api.posts, hasLength(1));
        expect(api.posts.single.containsKey('operations'), isFalse);
        expect((result['capture'] as Capture).operations.single.kind, 'borrow');
      });

      test('a failed server parse is sent again with the phone operations',
          () async {
        final c = await withPhoneResult();
        api.on(
            'POST /api/v1/captures',
            () => _json(
                captureJson(status: 'failed', operations: [], error: {
                  'code': 'quota_exceeded',
                  'message': 'Daily AI allowance used up',
                  'resets_at': '2026-12-11T19:00:00Z',
                }),
                201));
        api.on('POST /api/v1/captures',
            () => _json(captureJson(operations: [borrowOperation()]), 200));

        final result = await submit(c, 'borrowed 120 tmt from Batyr');

        expect(api.posts, hasLength(2));
        expect(api.posts.last['client_ref'], 'ref-1');
        expect(api.posts.last['parser'], 'device:apple_fm');
        expect(api.posts.last['operations'], phone.operations);
        expect((result['capture'] as Capture).status, 'draft');
      });

      test('an empty server draft gets the phone operations by PATCH',
          () async {
        final c = await withPhoneResult();
        api.on('POST /api/v1/captures',
            () => _json(captureJson(operations: []), 201));
        api.on('PATCH /api/v1/captures/cap_1',
            () => _json(captureJson(operations: [borrowOperation()]), 200));

        final result = await submit(c, 'borrowed 120 tmt from Batyr');

        final patch = api.requests.singleWhere((r) => r.method == 'PATCH');
        expect(jsonDecode(patch.body), {'operations': phone.operations});
        expect((result['capture'] as Capture).operations, hasLength(1));
      });

      test('if the second request fails, the server answer stays', () async {
        final c = await withPhoneResult();
        api.on('POST /api/v1/captures',
            () => _json(captureJson(status: 'failed', operations: []), 201));
        api.on('POST /api/v1/captures',
            () => _json({'error': 'validation_failed'}, 422));

        final result = await submit(c, 'borrowed 120 tmt from Batyr');

        expect((result['capture'] as Capture).status, 'failed');
      });
    });

    test('other failures are returned, not queued', () async {
      final c = coordinator();
      api.on('POST /api/v1/captures',
          () => _json({'error': 'unauthorized'}, 401));

      final result = await submit(c, 'coffee 25 manat');

      expect(result['error'], 'unauthorized');
      expect(await store.outbox(), isEmpty);
    });
  });

  group('flush', () {
    CaptureOutboxItem item(String ref, {bool withOperations = false}) =>
        CaptureOutboxItem(
          clientRef: ref,
          text: 'text $ref',
          source: 'app',
          createdAt: now,
          operations: withOperations
              ? [
                  {'kind': 'expense', 'amount': '1', 'account_id': 'x'},
                ]
              : null,
          parser: withOperations ? 'device:rules' : null,
        );

    test('sends oldest first and stops at the first unreachable', () async {
      await store.enqueue(item('a'));
      await store.enqueue(item('b'));
      await store.enqueue(item('c'));
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
      api.on('POST /api/v1/captures', _drop);
      final c = coordinator();

      expect(await c.flush(accessToken: 't'), 1);

      expect(api.posts.map((p) => p['client_ref']), ['a', 'b']);
      final left = await store.outbox();
      expect(left.map((i) => i.clientRef), ['b', 'c']);
      expect(left.first.attempts, 1);
      expect(c.pendingCount, 2);
    });

    test('drafts stay drafts: nothing is confirmed', () async {
      await store.enqueue(item('a'));
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));

      await coordinator().flush(accessToken: 't');

      expect(api.requests.map((r) => r.url.path), ['/api/v1/captures']);
      expect(await store.outbox(), isEmpty);
    });

    test('refused operations are retried as text; refused text is dropped',
        () async {
      await store.enqueue(item('a', withOperations: true));
      await store.enqueue(item('b'));
      final refused = _json({'error': 'validation_failed'}, 422);
      api.on('POST /api/v1/captures', () => refused);
      api.on('POST /api/v1/captures', () => refused);
      final c = coordinator();

      await c.flush(accessToken: 't');

      final left = await store.outbox();
      expect(left.map((i) => i.clientRef), ['a']);
      expect(left.single.operations, isNull);
      expect(left.single.lastError, 'validation_failed');
    });

    test('waits while the server is marked down unless forced', () async {
      await store.enqueue(item('a'));
      final breaker = CaptureCircuitBreaker(now: () => now)
        ..recordFailure()
        ..recordFailure();
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
      final c = coordinator(breaker: breaker);

      expect(await c.flush(accessToken: 't'), 0);
      expect(api.requests, isEmpty);
      expect(await c.flush(accessToken: 't', force: true), 1);
      expect(breaker.isOpen, isFalse, reason: 'a success closes it');
    });
  });

  group('after a delivery', () {
    test('tells the app when a capture reached the server, not when queued',
        () async {
      final c = await withContext();
      var delivered = 0;
      c.onDelivered = () => delivered++;
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));

      await submit(c, 'coffee 25 manat');
      expect(delivered, 1);

      online = false;
      await submit(c, 'tea 5 manat', ref: 'ref-2');
      expect(delivered, 1);
    });

    test('tells the app once when the outbox sent something', () async {
      await store.enqueue(CaptureOutboxItem.queued(
          clientRef: 'a',
          text: 'taxi 15',
          source: 'app',
          mode: 'auto',
          locale: 'en',
          createdAt: now));
      await store.enqueue(CaptureOutboxItem.queued(
          clientRef: 'b',
          text: 'bread 4',
          source: 'app',
          mode: 'auto',
          locale: 'en',
          createdAt: now));
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
      final c = coordinator();
      var delivered = 0;
      c.onDelivered = () => delivered++;

      expect(await c.flush(accessToken: 't'), 2);
      expect(delivered, 1);
      expect(await c.flush(accessToken: 't'), 0);
      expect(delivered, 1);
    });

    test('opening the app again tries a server that was marked down', () async {
      await store.enqueue(CaptureOutboxItem.queued(
          clientRef: 'a',
          text: 'taxi 15',
          source: 'app',
          mode: 'auto',
          locale: 'en',
          createdAt: now));
      final breaker = CaptureCircuitBreaker(now: () => now)
        ..recordFailure()
        ..recordFailure();
      api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
      final c = coordinator(breaker: breaker)
        ..attach(tokenLoader: () async => 't');

      await c.resumed();

      expect(breaker.isOpen, isFalse);
      expect(await store.outbox(), isEmpty);
    });
  });

  group('context', () {
    test('is cached with its ETag and revalidated', () async {
      final c = await withContext();
      await c.refreshContext(accessToken: 't');
      expect(api.requests.single.headers['If-None-Match'], 'W/"v1"');

      final reopened = coordinator();
      final context = await reopened.loadContext();
      expect(context?.accounts, hasLength(9));
      expect(context?.history.first.name, 'Coffee');
    });

    test('a failed refresh keeps the cached copy', () async {
      final c = await withContext();
      api.on('GET /api/v1/captures/context', _drop);
      await c.refreshContext(accessToken: 't');
      expect((await c.loadContext())?.familyCurrency, 'TMT');
    });
  });

  test('syncs once, as soon as the session has a token', () async {
    await store.enqueue(CaptureOutboxItem(
      clientRef: 'old',
      text: 'taxi 15',
      source: 'siri',
      createdAt: now,
    ));
    api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
    final session = ValueNotifier(0);
    String? token;
    final c = coordinator()
      ..attach(tokenLoader: () async => token, session: session);
    await pumpEventQueue();
    expect(api.requests, isEmpty, reason: 'signed out: nothing to do');

    token = 't';
    session.value++;
    await pumpEventQueue();
    session.value++;
    await pumpEventQueue();

    expect(api.posts.map((p) => p['client_ref']), ['old']);
    expect(
      api.requests.where((r) => r.url.path.endsWith('/context')),
      hasLength(1),
    );
    expect(c.pendingCount, 0);
  });

  test('sync after a delivered capture sends the outbox', () async {
    final c = coordinator();
    await store.enqueue(CaptureOutboxItem(
      clientRef: 'old',
      text: 'taxi 15',
      source: 'siri',
      createdAt: now,
    ));
    api.on('POST /api/v1/captures', () => _json(captureJson(), 201));
    api.on('POST /api/v1/captures', () => _json(captureJson(id: 'c2'), 201));

    await submit(c, 'water 5');
    await pumpEventQueue();

    expect(api.posts.map((p) => p['client_ref']), ['ref-1', 'old']);
    expect(await store.outbox(), isEmpty);
  });
}
