import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sure_mobile/l10n/app_localizations.dart';
import 'package:sure_mobile/screens/quick_capture_screen.dart';
import 'package:sure_mobile/services/api_config.dart';
import 'package:sure_mobile/services/capture_service.dart';
import 'package:sure_mobile/theme/sure_theme.dart';

import '../support/capture_fixtures.dart';

/// Answers capture API calls from a per-endpoint queue and records them.
/// The screen's background reads (the parse context and the waiting list)
/// get "unchanged" and "none" unless a test queues answers for them, and
/// aren't recorded.
class _FakeCaptureApi {
  final requests = <http.Request>[];
  final _responses = <String, List<Future<http.Response> Function()>>{};

  static const _backgroundReads = {
    'GET /api/v1/captures/context',
    'GET /api/v1/captures',
  };

  void on(String method, String path, Object? body, {int status = 200}) {
    onAsync(method, path, () async => _json(body, status));
  }

  void onAsync(
    String method,
    String path,
    Future<http.Response> Function() respond,
  ) {
    _responses.putIfAbsent('$method $path', () => []).add(respond);
  }

  List<String> get calls =>
      requests.map((r) => '${r.method} ${r.url.path}').toList();

  CaptureService service() {
    return CaptureService(
      sleep: (_) async {},
      client: MockClient((request) async {
        final base = '${request.method} ${request.url.path}';
        final status = request.url.queryParameters['status'];
        final queue = _responses[status == null ? base : '$base?status=$status'];
        if (_backgroundReads.contains(base) &&
            (queue == null || queue.isEmpty)) {
          return base.endsWith('/context')
              ? http.Response('', 304)
              : _json({'captures': <Object>[]}, 200);
        }
        requests.add(request);
        if (queue == null || queue.isEmpty) {
          return http.Response('unexpected ${request.url.path}', 500);
        }
        return queue.removeAt(0)();
      }),
    );
  }

  static http.Response _json(Object? body, int status) {
    if (body == null) return http.Response('', status);
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }
}

void main() {
  late _FakeCaptureApi api;

  setUp(() {
    ApiConfig.clearApiKeyAuth();
    ApiConfig.setBaseUrl('https://sure.test');
    api = _FakeCaptureApi();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    String? initialText,
    Future<String?> Function()? loader,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: SureTheme.light,
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: QuickCaptureScreen(
          initialText: initialText,
          service: api.service(),
          accessTokenLoader: loader ?? () async => 'token',
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
  }

  String fieldText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField).first).controller!.text;

  testWidgets('draft: shows the operations, then saves on confirm',
      (tester) async {
    api.on('POST', '/api/v1/captures', captureJson(), status: 201);
    api.on(
      'POST',
      '/api/v1/captures/cap_1/confirm',
      captureJson(
        status: 'confirmed',
        speech: 'Saved: expense 25 TMT · Coffee · Cash (TMT).',
        entryIds: ['e1'],
      ),
    );
    await pumpScreen(tester);

    await send(tester, 'coffee 25 manat');

    final body = jsonDecode(api.requests.first.body) as Map<String, dynamic>;
    expect(body['text'], 'coffee 25 manat');
    expect(body['source'], 'app');
    expect(body['mode'], 'auto');
    expect(body['locale'], 'en');
    expect(body['client_ref'], isNotEmpty);

    expect(find.text("Here's what I understood"), findsOneWidget);
    expect(find.text('Expense 25 TMT · Coffee · Cash (TMT)'), findsOneWidget);
    expect(find.text('25.00 TMT'), findsOneWidget);
    expect(find.text('Expense · 2026-12-08'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(api.calls.last, 'POST /api/v1/captures/cap_1/confirm');
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Saved: expense 25 TMT · Coffee · Cash (TMT).'),
        findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);

    await tester.tap(find.text('Log another'));
    await tester.pumpAndSettle();

    expect(fieldText(tester), isEmpty);
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('shows progress while the server parses', (tester) async {
    final response = Completer<http.Response>();
    api.onAsync('POST', '/api/v1/captures', () => response.future);
    await pumpScreen(tester);

    await tester.enterText(find.byType(TextField).first, 'coffee 25 manat');
    await tester.tap(find.text('Send'));
    await tester.pump();

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Working it out…'), findsOneWidget);

    response.complete(http.Response(
      jsonEncode(captureJson()),
      201,
      headers: {'content-type': 'application/json; charset=utf-8'},
    ));
    await tester.pumpAndSettle();

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text("Here's what I understood"), findsOneWidget);
  });

  testWidgets('needs_input: a chip answers the question', (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      captureJson(
        status: 'needs_input',
        operations: [borrowOperation()],
        questions: [
          {
            'id': 'q1',
            'text': 'Is Batyr lending to you or paying you back?',
            'options': ['He lent me', 'He paid me back'],
            'operation_index': 0,
          },
        ],
      ),
      status: 201,
    );
    api.on(
      'POST',
      '/api/v1/captures/cap_1/answer',
      captureJson(operations: [borrowOperation()]),
    );
    await pumpScreen(tester);

    await send(tester, 'got 120 TMT from Batyr');

    expect(find.text('Is Batyr lending to you or paying you back?'),
        findsOneWidget);
    expect(find.text('Borrowed · Batyr · 2026-12-08'), findsOneWidget);

    await tester.tap(find.text('He lent me'));
    await tester.pumpAndSettle();

    expect(jsonDecode(api.requests.last.body), {
      'answers': [
        {'question_id': 'q1', 'text': 'He lent me'},
      ],
    });
    expect(find.text("Here's what I understood"), findsOneWidget);
    expect(find.text('Borrowed 120 TMT from Batyr · Cash (TMT)'),
        findsOneWidget);
  });

  testWidgets('needs_input: a typed answer is sent too', (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      captureJson(
        status: 'needs_input',
        operations: const [],
        questions: [
          {'id': 'q1', 'text': 'Which account?', 'options': <String>[]},
        ],
      ),
      status: 201,
    );
    api.on('POST', '/api/v1/captures/cap_1/answer', captureJson());
    await pumpScreen(tester);

    await send(tester, 'coffee 25');
    await tester.enterText(find.byType(TextField).last, 'Cash');
    await tester.tap(find.byTooltip('Answer'));
    await tester.pumpAndSettle();

    expect(jsonDecode(api.requests.last.body)['answers'][0]['text'], 'Cash');
    expect(find.text("Here's what I understood"), findsOneWidget);
  });

  testWidgets('auto_saved: shows the speech and undoes', (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      captureJson(
        status: 'auto_saved',
        autoSaved: true,
        speech: 'Saved: expense 25 TMT · Coffee.',
        entryIds: ['e1'],
      ),
      status: 201,
    );
    api.on(
      'POST',
      '/api/v1/captures/cap_1/undo',
      captureJson(status: 'discarded'),
    );
    await pumpScreen(tester);

    await send(tester, 'coffee 25 manat');

    expect(find.text('Saved automatically'), findsOneWidget);
    expect(find.text('Saved: expense 25 TMT · Coffee.'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(api.calls.last, 'POST /api/v1/captures/cap_1/undo');
    expect(find.text('Undone. Nothing was saved.'), findsOneWidget);
    expect(find.text('Saved automatically'), findsNothing);
    expect(fieldText(tester), 'coffee 25 manat');
  });

  testWidgets('discard goes back to the field with the text kept',
      (tester) async {
    api.on('POST', '/api/v1/captures', captureJson(), status: 201);
    api.on('DELETE', '/api/v1/captures/cap_1', null, status: 204);
    await pumpScreen(tester);

    await send(tester, 'coffee 25 manat');
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();

    expect(api.calls.last, 'DELETE /api/v1/captures/cap_1');
    expect(find.text("Here's what I understood"), findsNothing);
    expect(fieldText(tester), 'coffee 25 manat');
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('failed over the quota: shows the reset time, no retry',
      (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      captureJson(
        status: 'failed',
        operations: const [],
        speech: null,
        error: {
          'code': 'quota_exceeded',
          'message': 'Daily AI allowance used up.',
          'resets_at': '2026-12-08T19:00:00Z',
        },
      ),
      status: 201,
    );
    await pumpScreen(tester);

    await send(tester, 'coffee 25 manat');

    expect(find.text("Couldn't process that"), findsOneWidget);
    expect(
      find.textContaining("Today's AI allowance is used up. It resets at"),
      findsOneWidget,
    );
    expect(find.text('Try Again'), findsNothing);
  });

  testWidgets('failed on the family key: shows its message and retries',
      (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      captureJson(
        status: 'failed',
        operations: const [],
        speech: null,
        error: {
          'code': 'family_ai_key_failed',
          'message': 'Your Gemini key was refused. Fix it in Settings.',
        },
      ),
      status: 201,
    );
    api.on('POST', '/api/v1/captures/cap_1/answer', captureJson());
    await pumpScreen(tester);

    await send(tester, 'coffee 25 manat');

    expect(find.text('Your Gemini key was refused. Fix it in Settings.'),
        findsOneWidget);

    await tester.tap(find.text('Try Again'));
    await tester.pumpAndSettle();

    expect(jsonDecode(api.requests.last.body), {'answers': <Object>[]});
    expect(find.text("Here's what I understood"), findsOneWidget);
  });

  testWidgets('a 502 on answer keeps the question and shows the message',
      (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      captureJson(
        status: 'needs_input',
        questions: [
          {'id': 'q1', 'text': 'Which account?', 'options': ['Cash']},
        ],
      ),
      status: 201,
    );
    api.on(
      'POST',
      '/api/v1/captures/cap_1/answer',
      {'error': 'parse_failed', 'message': 'The AI is not available.'},
      status: 502,
    );
    await pumpScreen(tester);

    await send(tester, 'coffee 25');
    await tester.tap(find.text('Cash'));
    await tester.pumpAndSettle();

    expect(find.text('The AI is not available.'), findsOneWidget);
    expect(find.text('Which account?'), findsOneWidget);
  });

  testWidgets(
      'an unreachable server queues the capture; syncing sends the same '
      'client_ref and the draft waits for a confirmation', (tester) async {
    api.onAsync('POST', '/api/v1/captures', () async => throw Exception('x'));
    api.on('POST', '/api/v1/captures', captureJson(), status: 201);
    await pumpScreen(tester);
    // The drafts list, after "Sync now" and after "Log another".
    for (var i = 0; i < 2; i++) {
      api.on('GET', '/api/v1/captures?status=draft', {
        'captures': [captureJson()],
      });
    }

    await send(tester, 'coffee 25 manat');
    expect(find.text('Saved offline, will sync'), findsOneWidget);
    expect(find.text('1 entry waiting to sync'), findsOneWidget);
    expect(find.text('Send'), findsNothing);

    await tester.tap(find.text('Sync now'));
    await tester.pumpAndSettle();

    final refs = api.requests
        .where((r) => r.method == 'POST')
        .map((r) => (jsonDecode(r.body) as Map)['client_ref'])
        .toList();
    expect(refs, hasLength(2));
    expect(refs[0], refs[1]);
    expect(find.text('1 entry waiting to sync'), findsNothing);

    await tester.tap(find.text('Log another'));
    await tester.pumpAndSettle();
    expect(find.text('Waiting for you'), findsOneWidget);

    await tester.tap(find.text('Expense 25 TMT · Coffee · Cash (TMT)'));
    await tester.pumpAndSettle();
    expect(find.text("Here's what I understood"), findsOneWidget);
    expect(find.text('Waiting for you'), findsNothing);
  });

  testWidgets('a rejected request still shows its error', (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      {'error': 'validation_failed', 'message': 'text is too long'},
      status: 422,
    );
    await pumpScreen(tester);

    await send(tester, 'coffee 25 manat');

    expect(find.text('text is too long'), findsOneWidget);
    expect(find.text('Saved offline, will sync'), findsNothing);
  });

  Map<String, dynamic> currencyMismatch() => {
        'error': 'validation_failed',
        'message': 'Server wording of the problem.',
        'errors': [
          'operations[0].to_account_id has a different currency (USD); use kind exchange',
        ],
        'details': [
          {
            'operation_index': 0,
            'field': 'to_account_id',
            'code': 'currency_mismatch',
            'message': 'Server wording of the problem.',
            'account': {'id': 'a1', 'name': 'Trust Wallet', 'currency': 'USDT'},
            'to_account': {'id': 'a2', 'name': 'RedotPay', 'currency': 'USD'},
          },
        ],
      };

  Map<String, dynamic> usdtTransfer() => {
        'index': 0,
        'kind': 'transfer',
        'amount': '15.00',
        'currency': 'USDT',
        'account_id': 'a1',
        'to_account_id': 'a2',
        'date': '2026-12-11',
        'summary': 'Transfer 15 USDT · Trust Wallet · → RedotPay',
      };

  testWidgets('a refused confirm says which accounts differ in currency',
      (tester) async {
    api.on('POST', '/api/v1/captures',
        captureJson(operations: [usdtTransfer()]), status: 201);
    api.on('POST', '/api/v1/captures/cap_1/confirm', currencyMismatch(),
        status: 422);
    await pumpScreen(tester);

    await send(tester, '15 usdt transfered from trust wallet to redot pay');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(
      find.text('Trust Wallet (USDT) and RedotPay (USD) use different '
          'currencies. Say how much arrived, or record it as an exchange.'),
      findsOneWidget,
    );
    expect(find.text('Capture operations are invalid'), findsNothing);
  });

  testWidgets('the currency reason is in Russian too', (tester) async {
    api.on('POST', '/api/v1/captures',
        captureJson(operations: [usdtTransfer()]), status: 201);
    api.on('POST', '/api/v1/captures/cap_1/confirm', currencyMismatch(),
        status: 422);
    await pumpScreen(
      tester,
      initialText: '15 usdt с trust wallet на redot pay',
      locale: const Locale('ru'),
    );

    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(
      find.text('У Trust Wallet (USDT) и RedotPay (USD) разные валюты. '
          'Скажите, сколько пришло, или запишите это как обмен.'),
      findsOneWidget,
    );
  });

  testWidgets('an unmapped refusal shows the first concrete server error',
      (tester) async {
    api.on('POST', '/api/v1/captures', captureJson(), status: 201);
    api.on(
      'POST',
      '/api/v1/captures/cap_1/confirm',
      {
        'error': 'validation_failed',
        'message': 'Capture operations are invalid',
        'errors': ['operations[0].amount must be greater than 0'],
      },
      status: 422,
    );
    await pumpScreen(tester);

    await send(tester, 'coffee 25 manat');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('operations[0].amount must be greater than 0'),
        findsOneWidget);
  });

  testWidgets('an exchange shows how its received amount was worked out',
      (tester) async {
    api.on(
      'POST',
      '/api/v1/captures',
      captureJson(operations: [
        {
          ...usdtTransfer(),
          'kind': 'exchange',
          'to_amount': '14.99',
          'summary': 'Exchange 15 USDT → 14.99 USD · Trust Wallet · → RedotPay',
          'explanation': 'Received amount estimated at 1 USDT = 0.99912 USD.',
        },
      ]),
      status: 201,
    );
    await pumpScreen(tester);

    await send(tester, '15 usdt from trust wallet to redot pay');

    expect(find.text('Exchange 15 USDT → 14.99 USD · Trust Wallet · → RedotPay'),
        findsOneWidget);
    expect(find.text('Received amount estimated at 1 USDT = 0.99912 USD.'),
        findsOneWidget);
  });

  testWidgets('asks to log in again without a session', (tester) async {
    await pumpScreen(tester, loader: () async => null);

    await send(tester, 'coffee 25 manat');

    expect(find.text('Your session has expired. Please log in again.'),
        findsOneWidget);
    expect(api.requests, isEmpty);
  });

  testWidgets('prefills the text and speaks Russian', (tester) async {
    api.on('POST', '/api/v1/captures', captureJson(), status: 201);
    await pumpScreen(
      tester,
      initialText: 'кофе 25 манат',
      locale: const Locale('ru'),
    );

    expect(find.text('Быстрая запись'), findsOneWidget);
    expect(fieldText(tester), 'кофе 25 манат');

    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();

    expect(jsonDecode(api.requests.single.body)['locale'], 'ru');
    expect(find.text('Вот что я понял'), findsOneWidget);
    expect(find.text('Сохранить'), findsOneWidget);
  });
}
