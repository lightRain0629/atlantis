import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sure_mobile/models/capture.dart';
import 'package:sure_mobile/services/api_config.dart';
import 'package:sure_mobile/services/capture_service.dart';

import '../support/capture_fixtures.dart';

void main() {
  setUp(() {
    ApiConfig.clearApiKeyAuth();
    ApiConfig.setBaseUrl('https://sure.test');
    ApiConfig.setCustomProxyHeaders([]);
  });

  http.Response json(Object body, int status, {Map<String, String>? headers}) {
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8', ...?headers},
    );
  }

  group('create', () {
    test('posts the text as an app capture and parses the draft', () async {
      late http.Request sent;
      final service = CaptureService(
        client: MockClient((request) async {
          sent = request;
          return json(captureJson(), 201);
        }),
      );

      final result = await service.create(
        accessToken: 'token',
        text: 'coffee 25 manat',
        clientRef: 'ref-1',
        locale: 'en',
      );

      expect(sent.method, 'POST');
      expect(sent.url.toString(), 'https://sure.test/api/v1/captures');
      expect(sent.headers['Authorization'], 'Bearer token');
      expect(sent.headers['Content-Type'], startsWith('application/json'));
      expect(jsonDecode(sent.body), {
        'text': 'coffee 25 manat',
        'source': 'app',
        'mode': 'auto',
        'client_ref': 'ref-1',
        'locale': 'en',
      });

      expect(result['success'], isTrue);
      final capture = result['capture'] as Capture;
      expect(capture.id, 'cap_1');
      expect(capture.isDraft, isTrue);
      final op = capture.operations.single;
      expect(op.kind, 'expense');
      expect(op.amount, '25.00');
      expect(op.currency, 'TMT');
      expect(op.accountId, 'acc_cash');
      expect(op.categoryId, 'cat_coffee');
      expect(op.summary, 'Expense 25 TMT · Coffee · Cash (TMT)');
    });

    test('uses the API key header in API key mode', () async {
      ApiConfig.setApiKeyAuth('key-123');
      late http.Request sent;
      final service = CaptureService(
        client: MockClient((request) async {
          sent = request;
          return json(captureJson(), 201);
        }),
      );

      await service.create(accessToken: 'key-123', text: 'x', clientRef: 'r');

      expect(sent.headers['X-Api-Key'], 'key-123');
      expect(sent.headers.containsKey('Authorization'), isFalse);
    });

    test('parses a failed capture over the daily quota', () async {
      final service = CaptureService(
        client: MockClient((_) async => json(
              captureJson(
                status: 'failed',
                operations: const [],
                speech: null,
                error: {
                  'code': 'quota_exceeded',
                  'message': 'Daily AI allowance used up',
                  'resets_at': '2026-12-08T19:00:00Z',
                },
              ),
              201,
            )),
      );

      final result =
          await service.create(accessToken: 't', text: 'x', clientRef: 'r');
      final capture = result['capture'] as Capture;

      expect(capture.isFailed, isTrue);
      expect(capture.error!.isQuotaExceeded, isTrue);
      expect(capture.error!.resetsAt, DateTime.utc(2026, 12, 8, 19));
    });

    test('waits out 409 capture_in_progress using Retry-After', () async {
      final bodies = <String>[];
      final waits = <Duration>[];
      var calls = 0;
      final service = CaptureService(
        sleep: (d) async => waits.add(d),
        client: MockClient((request) async {
          bodies.add(request.body);
          calls++;
          if (calls == 1) {
            return json(
              {'error': 'capture_in_progress', 'message': 'Still parsing'},
              409,
              headers: {'retry-after': '3'},
            );
          }
          return json(captureJson(status: 'auto_saved', autoSaved: true), 200);
        }),
      );

      final result =
          await service.create(accessToken: 't', text: 'x', clientRef: 'r');

      expect(calls, 2);
      expect(waits, [const Duration(seconds: 3)]);
      expect(bodies[0], bodies[1], reason: 'the retry reuses the client_ref');
      expect((result['capture'] as Capture).isSaved, isTrue);
    });

    test('gives up after repeated capture_in_progress', () async {
      var calls = 0;
      final service = CaptureService(
        sleep: (_) async {},
        client: MockClient((_) async {
          calls++;
          return json({'error': 'capture_in_progress'}, 409);
        }),
      );

      final result =
          await service.create(accessToken: 't', text: 'x', clientRef: 'r');

      expect(calls, CaptureService.maxInProgressRetries + 1);
      expect(result['success'], isFalse);
      expect(result['error'], 'capture_in_progress');
    });

    test('reports 422 validation errors with their details', () async {
      final service = CaptureService(
        client: MockClient((_) async => json({
              'error': 'validation_failed',
              'errors': ['text is too long'],
            }, 422)),
      );

      final result =
          await service.create(accessToken: 't', text: 'x', clientRef: 'r');

      expect(result['success'], isFalse);
      expect(result['error'], 'validation_failed');
      expect(result['message'], 'text is too long');
    });

    test('maps 401 to unauthorized', () async {
      final service = CaptureService(
        client: MockClient((_) async => json({'error': 'unauthorized'}, 401)),
      );
      final result =
          await service.create(accessToken: 't', text: 'x', clientRef: 'r');
      expect(result, {'success': false, 'error': 'unauthorized'});
    });

    test('maps a dropped connection to network_error', () async {
      final service = CaptureService(
        client: MockClient((_) async => throw const SocketException('down')),
      );
      final result =
          await service.create(accessToken: 't', text: 'x', clientRef: 'r');
      expect(result['success'], isFalse);
      expect(result['error'], 'network_error');
    });
  });

  group('follow-ups', () {
    test('answer sends the question id and text', () async {
      late http.Request sent;
      final service = CaptureService(
        client: MockClient((request) async {
          sent = request;
          return json(captureJson(), 200);
        }),
      );

      final result = await service.answer(
        accessToken: 't',
        captureId: 'cap_1',
        questionId: 'q1',
        text: 'Lent to him',
      );

      expect(sent.url.path, '/api/v1/captures/cap_1/answer');
      expect(jsonDecode(sent.body), {
        'answers': [
          {'question_id': 'q1', 'text': 'Lent to him'},
        ],
      });
      expect(result['success'], isTrue);
    });

    test('answer surfaces 502 family_ai_key_failed with its message', () async {
      final service = CaptureService(
        client: MockClient((_) async => json({
              'error': 'family_ai_key_failed',
              'message': 'Your Gemini key is out of credit.',
            }, 502)),
      );

      final result = await service.answer(
        accessToken: 't',
        captureId: 'cap_1',
        questionId: 'q1',
        text: 'a',
      );

      expect(result['error'], 'family_ai_key_failed');
      expect(result['message'], 'Your Gemini key is out of credit.');
    });

    test('retry re-parses with an empty answers list', () async {
      late http.Request sent;
      final service = CaptureService(
        client: MockClient((request) async {
          sent = request;
          return json(captureJson(), 200);
        }),
      );

      await service.retry(accessToken: 't', captureId: 'cap_1');

      expect(sent.url.path, '/api/v1/captures/cap_1/answer');
      expect(jsonDecode(sent.body), {'answers': <Object>[]});
    });

    test('confirm and undo post to their endpoints', () async {
      final paths = <String>[];
      final service = CaptureService(
        client: MockClient((request) async {
          paths.add('${request.method} ${request.url.path}');
          return json(
            captureJson(
              status: paths.length == 1 ? 'confirmed' : 'discarded',
            ),
            200,
          );
        }),
      );

      final confirmed =
          await service.confirm(accessToken: 't', captureId: 'cap_1');
      final undone = await service.undo(accessToken: 't', captureId: 'cap_1');

      expect(paths, [
        'POST /api/v1/captures/cap_1/confirm',
        'POST /api/v1/captures/cap_1/undo',
      ]);
      expect((confirmed['capture'] as Capture).isSaved, isTrue);
      expect((undone['capture'] as Capture).isDiscarded, isTrue);
    });

    test('discard deletes the capture', () async {
      late http.Request sent;
      final service = CaptureService(
        client: MockClient((request) async {
          sent = request;
          return http.Response('', 204);
        }),
      );

      final result = await service.discard(accessToken: 't', captureId: 'cap_1');

      expect(sent.method, 'DELETE');
      expect(sent.url.path, '/api/v1/captures/cap_1');
      expect(result, {'success': true});
    });
  });

  test('parses questions with options and counterparties', () {
    final capture = Capture.fromJson(captureJson(
      status: 'needs_input',
      operations: [borrowOperation()],
      questions: [
        {
          'id': 'q1',
          'text': 'Is Arslan a person you lent money to?',
          'options': ['Lent to him', 'Paid for something'],
          'operation_index': 0,
        },
      ],
    ));

    expect(capture.needsInput, isTrue);
    expect(capture.questions.single.options,
        ['Lent to him', 'Paid for something']);
    expect(capture.operations.single.counterpartyName, 'Batyr');
  });
}
