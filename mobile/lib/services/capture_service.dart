import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../models/capture.dart';
import 'api_config.dart';

/// Client for the capture API (`/api/v1/captures`, contract in
/// `docs/personal/capture-api.md`).
///
/// Results use the same `{'success': bool, ...}` map shape as the other
/// services. A success carries `'capture'` (a [Capture]; [discard] has none).
/// A failure carries `'error'` (the server's code, `'unauthorized'` for a 401,
/// `'network_error'` when the server wasn't reached) and, when known,
/// `'message'` (safe to show) and `'resets_at'` (a [DateTime]).
class CaptureService {
  CaptureService({
    http.Client? client,
    Future<void> Function(Duration)? sleep,
  })  : _client = client ?? http.Client(),
        _sleep = sleep ?? Future<void>.delayed;

  final http.Client _client;
  final Future<void> Function(Duration) _sleep;

  /// Create and answer run the parser inside the request, which can take a
  /// while on a slow model.
  static const Duration _parseTimeout = Duration(seconds: 90);
  static const Duration _timeout = Duration(seconds: 30);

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
  }) {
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
      },
      timeout: _parseTimeout,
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

  static String _path(String captureId) =>
      '/api/v1/captures/${Uri.encodeComponent(captureId)}';

  Future<Map<String, dynamic>> _send(
    String method,
    String path,
    String accessToken, {
    Map<String, dynamic>? body,
    Duration timeout = _timeout,
  }) async {
    final url = Uri.parse('${ApiConfig.baseUrl}$path');
    final headers = {
      ...ApiConfig.getAuthHeaders(accessToken),
      'Content-Type': 'application/json',
    };

    for (var attempt = 0; attempt <= maxInProgressRetries; attempt++) {
      final http.Response response;
      try {
        final request = http.Request(method, url)..headers.addAll(headers);
        if (body != null) request.body = jsonEncode(body);
        final streamed = await _client.send(request).timeout(timeout);
        response = await http.Response.fromStream(streamed).timeout(timeout);
      } catch (e) {
        return {
          'success': false,
          'error': 'network_error',
          'message': e is TimeoutException ? null : e.toString(),
        };
      }

      final status = response.statusCode;
      final payload = _decode(response.body);

      if (status == 204) return {'success': true};
      if (status >= 200 && status < 300) {
        if (payload is! Map) {
          return {'success': false, 'error': 'invalid_response'};
        }
        try {
          return {
            'success': true,
            'capture': Capture.fromJson(payload.cast<String, dynamic>()),
          };
        } on FormatException {
          return {'success': false, 'error': 'invalid_response'};
        }
      }
      if (status == 401) return {'success': false, 'error': 'unauthorized'};

      final code = payload is Map ? payload['error']?.toString() : null;
      if (status == 409 &&
          code == 'capture_in_progress' &&
          attempt < maxInProgressRetries) {
        await _sleep(_retryAfter(response));
        continue;
      }

      return {
        'success': false,
        'error': code ?? 'http_$status',
        'message': _message(payload),
        if (payload is Map && payload['resets_at'] != null)
          'resets_at': DateTime.tryParse(payload['resets_at'].toString()),
      };
    }
    // Unreachable: the last attempt always returns above.
    return {'success': false, 'error': 'capture_in_progress'};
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
