import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../models/capture.dart';
import 'api_config.dart';
import 'capture/capture_http_client.dart';
import 'capture/capture_outbox.dart';

/// Client for the capture API (`/api/v1/captures`, contract in
/// `docs/personal/capture-api.md`).
///
/// Results use the same `{'success': bool, ...}` map shape as the other
/// services. A success carries `'capture'` (a [Capture]; [discard] has none).
/// A failure carries `'error'` (the server's code, `'unauthorized'` for a 401,
/// `'network_error'` when the server wasn't reached or didn't answer in
/// time), `'status'` when there was a response, and, when known, `'message'`
/// (safe to show), `'errors'` (the server's per-operation messages),
/// `'details'` (a `List<CaptureErrorDetail>` for a 422 the server knows by
/// code) and `'resets_at'` (a [DateTime]).
///
/// It fails fast: connecting gives up after 4 seconds (see
/// [createCaptureHttpClient]), so a capture can queue instead of hanging.
class CaptureService {
  CaptureService({
    http.Client? client,
    Future<void> Function(Duration)? sleep,
  })  : _client = client ?? createCaptureHttpClient(),
        _sleep = sleep ?? Future<void>.delayed;

  final http.Client _client;
  final Future<void> Function(Duration) _sleep;

  /// Create (with text) and answer run the server's parser inside the
  /// request. A capture that times out is queued with its client_ref, and
  /// sending it again later returns the capture the server made meanwhile.
  static const Duration _parseTimeout = Duration(seconds: 30);
  static const Duration _timeout = Duration(seconds: 15);

  /// Server error codes that are answers, not an unreachable server.
  static const _answeredErrors = {'parse_failed', 'family_ai_key_failed'};

  /// How often a `409 capture_in_progress` is waited out before giving up.
  static const int maxInProgressRetries = 10;

  /// A fresh idempotency key. Reuse it when re-sending the same text, so a
  /// retry after a dropped connection returns the same capture.
  static String newClientRef() => const Uuid().v4();

  Future<Map<String, dynamic>> create({
    required String accessToken,
    required String text,
    required String clientRef,
    String? locale,
    String source = 'app',
    String mode = 'auto',
    List<Map<String, dynamic>>? operations,
    String? parser,
  }) {
    final parsed =
        operations != null && operations.isNotEmpty && parser != null;
    return _send(
      'POST',
      '/api/v1/captures',
      accessToken,
      body: {
        'text': text,
        'source': source,
        'mode': mode,
        'client_ref': clientRef,
        if (locale != null) 'locale': locale,
        if (parsed) 'operations': operations,
        if (parsed) 'parser': parser,
      },
      // Phone-parsed operations skip the server's parser.
      timeout: parsed ? _timeout : _parseTimeout,
    );
  }

  /// Answers one of the capture's questions; the server parses again.
  Future<Map<String, dynamic>> answer({
    required String accessToken,
    required String captureId,
    required String questionId,
    required String text,
  }) {
    return _send(
      'POST',
      '${_path(captureId)}/answer',
      accessToken,
      body: {
        'answers': [
          {'question_id': questionId, 'text': text},
        ],
      },
      timeout: _parseTimeout,
    );
  }

  /// Parses a `failed` capture again (an empty answers list).
  Future<Map<String, dynamic>> retry({
    required String accessToken,
    required String captureId,
  }) {
    return _send(
      'POST',
      '${_path(captureId)}/answer',
      accessToken,
      body: {'answers': <Object>[]},
      timeout: _parseTimeout,
    );
  }

  /// Replaces a draft's operations (`PATCH /captures/:id`).
  Future<Map<String, dynamic>> update({
    required String accessToken,
    required String captureId,
    required List<Map<String, dynamic>> operations,
  }) {
    return _send(
      'PATCH',
      _path(captureId),
      accessToken,
      body: {'operations': operations},
    );
  }

  Future<Map<String, dynamic>> confirm({
    required String accessToken,
    required String captureId,
  }) {
    return _send(
      'POST',
      '${_path(captureId)}/confirm',
      accessToken,
      body: const {},
    );
  }

  /// Removes the records of an `auto_saved` / `confirmed` capture (within the
  /// server's undo window); the capture comes back `discarded`.
  Future<Map<String, dynamic>> undo({
    required String accessToken,
    required String captureId,
  }) {
    return _send(
      'POST',
      '${_path(captureId)}/undo',
      accessToken,
      body: const {},
    );
  }

  /// Discards a `draft`, `needs_input` or `failed` capture.
  Future<Map<String, dynamic>> discard({
    required String accessToken,
    required String captureId,
  }) {
    return _send('DELETE', _path(captureId), accessToken);
  }

  /// The parse context for the phone's own parser. With [etag] (the last
  /// response's `ETag`), an unchanged context comes back as
  /// `{'success': true, 'not_modified': true}`; otherwise the result has
  /// `'context'` (the JSON map) and `'etag'`.
  Future<Map<String, dynamic>> context({
    required String accessToken,
    String? etag,
  }) async {
    final result = await _exchange(
      'GET',
      '/api/v1/captures/context',
      accessToken,
      headers: {if (etag != null) 'If-None-Match': etag},
    );
    final response = result.response;
    if (response == null) return result.failure!;
    if (response.statusCode == 304) {
      return {'success': true, 'not_modified': true};
    }
    final payload = _decode(response.body);
    if (payload is! Map) return {'success': false, 'error': 'invalid_response'};
    return {
      'success': true,
      'context': payload.cast<String, dynamic>(),
      'etag': response.headers['etag'],
    };
  }

  /// The newest captures with [status] (`draft`, `needs_input`…), as
  /// `'captures'` (a list of [Capture]).
  Future<Map<String, dynamic>> list({
    required String accessToken,
    String? status,
    int perPage = 10,
  }) async {
    final query = Uri(queryParameters: {
      if (status != null) 'status': status,
      'per_page': '$perPage',
    }).query;
    final result =
        await _exchange('GET', '/api/v1/captures?$query', accessToken);
    final response = result.response;
    if (response == null) return result.failure!;
    final payload = _decode(response.body);
    final items = payload is Map ? payload['captures'] : null;
    if (items is! List) return {'success': false, 'error': 'invalid_response'};
    final captures = <Capture>[];
    for (final item in items.whereType<Map>()) {
      try {
        captures.add(Capture.fromJson(item.cast<String, dynamic>()));
      } on FormatException {
        continue;
      }
    }
    return {'success': true, 'captures': captures};
  }

  /// How a result of this service ended, for the parse ladder: whether the
  /// server answered, couldn't be reached (a network error, a timeout, a 5xx,
  /// or a 2xx that isn't the API, like a captive portal), or refused.
  static CaptureSendOutcome outcomeOf(Map<String, dynamic> result) {
    if (result['success'] == true) return CaptureSendOutcome.delivered;
    final error = result['error'];
    final status = result['status'];
    if (error == 'network_error' || error == 'invalid_response') {
      return CaptureSendOutcome.unreachable;
    }
    if (error == 'unauthorized') return CaptureSendOutcome.unauthorized;
    if (status is int && status >= 500 && !_answeredErrors.contains(error)) {
      return CaptureSendOutcome.unreachable;
    }
    if (error == 'capture_in_progress' || status == 409 || status == 429) {
      return CaptureSendOutcome.busy;
    }
    return CaptureSendOutcome.rejected;
  }

  static String _path(String captureId) =>
      '/api/v1/captures/${Uri.encodeComponent(captureId)}';

  Future<Map<String, dynamic>> _send(
    String method,
    String path,
    String accessToken, {
    Map<String, dynamic>? body,
    Duration timeout = _timeout,
  }) async {
    final result = await _exchange(
      method,
      path,
      accessToken,
      body: body,
      timeout: timeout,
    );
    final response = result.response;
    if (response == null) return result.failure!;
    if (response.statusCode == 204) return {'success': true};

    final payload = _decode(response.body);
    if (payload is! Map) return {'success': false, 'error': 'invalid_response'};
    try {
      return {
        'success': true,
        'capture': Capture.fromJson(payload.cast<String, dynamic>()),
      };
    } on FormatException {
      return {'success': false, 'error': 'invalid_response'};
    }
  }

  /// Sends one request, waiting out `409 capture_in_progress`. Gives the 2xx
  /// or 304 response, or the failure result for anything else.
  Future<({http.Response? response, Map<String, dynamic>? failure})>
      _exchange(
    String method,
    String path,
    String accessToken, {
    Map<String, dynamic>? body,
    Map<String, String> headers = const {},
    Duration timeout = _timeout,
  }) async {
    final url = Uri.parse('${ApiConfig.baseUrl}$path');
    final allHeaders = {
      ...ApiConfig.getAuthHeaders(accessToken),
      'Content-Type': 'application/json',
      ...headers,
    };

    for (var attempt = 0; attempt <= maxInProgressRetries; attempt++) {
      final http.Response response;
      try {
        final request = http.Request(method, url)..headers.addAll(allHeaders);
        if (body != null) request.body = jsonEncode(body);
        final streamed = await _client.send(request).timeout(timeout);
        response = await http.Response.fromStream(streamed).timeout(timeout);
      } catch (e) {
        return (
          response: null,
          failure: <String, dynamic>{
            'success': false,
            'error': 'network_error',
            'message': e is TimeoutException ? null : e.toString(),
          },
        );
      }

      final status = response.statusCode;
      if ((status >= 200 && status < 300) || status == 304) {
        return (response: response, failure: null);
      }
      if (status == 401) {
        return (
          response: null,
          failure: <String, dynamic>{
            'success': false,
            'error': 'unauthorized',
            'status': status,
          },
        );
      }

      final payload = _decode(response.body);
      final code = payload is Map ? payload['error']?.toString() : null;
      if (status == 409 &&
          code == 'capture_in_progress' &&
          attempt < maxInProgressRetries) {
        await _sleep(_retryAfter(response));
        continue;
      }

      return (
        response: null,
        failure: <String, dynamic>{
          'success': false,
          'error': code ?? 'http_$status',
          'status': status,
          'message': _message(payload),
          if (payload is Map && payload['errors'] is List)
            'errors': (payload['errors'] as List)
                .map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList(),
          if (payload is Map && payload['details'] is List)
            'details': CaptureErrorDetail.listFromJson(payload['details']),
          if (payload is Map && payload['resets_at'] != null)
            'resets_at': DateTime.tryParse(payload['resets_at'].toString()),
        },
      );
    }
    // Unreachable: the last attempt always returns above.
    return (
      response: null,
      failure: <String, dynamic>{
        'success': false,
        'error': 'capture_in_progress',
      },
    );
  }

  static Duration _retryAfter(http.Response response) {
    final seconds = int.tryParse(response.headers['retry-after'] ?? '');
    return Duration(seconds: (seconds ?? 2).clamp(1, 30));
  }

  static dynamic _decode(String body) {
    if (body.isEmpty) return null;
    try {
      return jsonDecode(body);
    } on FormatException {
      return null;
    }
  }

  static String? _message(dynamic payload) {
    if (payload is! Map) return null;
    final message = payload['message']?.toString();
    if (message != null && message.isNotEmpty) return message;
    final errors = payload['errors'];
    if (errors is List && errors.isNotEmpty) return errors.join(', ');
    return null;
  }
}
