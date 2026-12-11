import 'capture_device_tier.dart';

/// How one capture request ended, as far as the ladder cares.
enum CaptureSendOutcome {
  /// The server answered with the capture (whatever its status).
  delivered,

  /// No answer: offline, a timeout, a dropped connection or a 5xx. Counts
  /// against the circuit breaker.
  unreachable,

  /// The session is gone (401); retry after the person signs in again.
  unauthorized,

  /// Try later without counting a failure (409 still parsing, 429).
  busy,

  /// The server refused the request itself (another 4xx).
  rejected,
}

/// A capture waiting in the outbox (tier 4). Sending it again is safe:
/// create is idempotent on [clientRef]. The JSON matches the Swift
/// `OutboxItem`.
class CaptureOutboxItem {
  const CaptureOutboxItem({
    required this.clientRef,
    required this.text,
    required this.source,
    required this.createdAt,
    this.mode = 'auto',
    this.locale,
    this.operations,
    this.parser,
    this.attempts = 0,
    this.lastError,
  });

  factory CaptureOutboxItem.queued({
    required String clientRef,
    required String text,
    required String source,
    required DateTime createdAt,
    String mode = 'auto',
    String? locale,
    DeviceParseResult? device,
  }) {
    return CaptureOutboxItem(
      clientRef: clientRef,
      text: text,
      source: source,
      createdAt: createdAt,
      mode: mode,
      locale: locale,
      operations: device?.operations,
      parser: device?.parser,
    );
  }

  final String clientRef;
  final String text;
  final String source;
  final String mode;
  final String? locale;

  /// The phone's operations, when a device tier was sure enough.
  final List<Map<String, dynamic>>? operations;
  final String? parser;
  final DateTime createdAt;
  final int attempts;
  final String? lastError;

  CaptureOutboxItem retried({
    String? error,
    bool dropOperations = false,
  }) {
    return CaptureOutboxItem(
      clientRef: clientRef,
      text: text,
      source: source,
      createdAt: createdAt,
      mode: mode,
      locale: locale,
      operations: dropOperations ? null : operations,
      parser: dropOperations ? null : parser,
      attempts: attempts + 1,
      lastError: error,
    );
  }

  Map<String, dynamic> toJson() => {
        'client_ref': clientRef,
        'text': text,
        'source': source,
        'mode': mode,
        if (locale != null) 'locale': locale,
        if (operations != null) 'operations': operations,
        if (parser != null) 'parser': parser,
        'created_at': createdAt.toUtc().toIso8601String(),
        'attempts': attempts,
        if (lastError != null) 'last_error': lastError,
      };

  static CaptureOutboxItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final clientRef = json['client_ref'];
    final text = json['text'];
    if (clientRef is! String || text is! String) return null;
    final operations = json['operations'];
    return CaptureOutboxItem(
      clientRef: clientRef,
      text: text,
      source: json['source'] as String? ?? 'app',
      mode: json['mode'] as String? ?? 'auto',
      locale: json['locale'] as String?,
      operations: operations is List
          ? operations
              .whereType<Map>()
              .map((op) => op.cast<String, dynamic>())
              .toList()
          : null,
      parser: json['parser'] as String?,
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
      attempts: json['attempts'] is num ? (json['attempts'] as num).toInt() : 0,
      lastError: json['last_error'] as String?,
    );
  }
}

/// What sending the outbox does after each item. Shared with the Swift
/// `OutboxPolicy`.
sealed class CaptureOutboxStep {
  const CaptureOutboxStep();
}

/// Remove the item and go on with the next.
class CaptureOutboxRemove extends CaptureOutboxStep {
  const CaptureOutboxRemove();
}

/// Keep [item] and go on with the next.
class CaptureOutboxKeep extends CaptureOutboxStep {
  const CaptureOutboxKeep(this.item);
  final CaptureOutboxItem item;
}

/// Keep [item] and stop for now.
class CaptureOutboxStop extends CaptureOutboxStep {
  const CaptureOutboxStop(this.item);
  final CaptureOutboxItem item;
}

class CaptureOutboxPolicy {
  CaptureOutboxPolicy._();

  static CaptureOutboxStep step(
    CaptureSendOutcome outcome,
    CaptureOutboxItem item, {
    String? error,
  }) {
    switch (outcome) {
      case CaptureSendOutcome.delivered:
        return const CaptureOutboxRemove();
      case CaptureSendOutcome.unreachable:
      case CaptureSendOutcome.unauthorized:
      case CaptureSendOutcome.busy:
        return CaptureOutboxStop(item.retried(error: error));
      case CaptureSendOutcome.rejected:
        // Phone operations the server refuses: let it parse the text instead.
        if (item.operations == null) return const CaptureOutboxRemove();
        return CaptureOutboxKeep(
          item.retried(error: error, dropOperations: true),
        );
    }
  }
}
