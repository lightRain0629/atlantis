import '../utils/json_parsing.dart';

/// A capture from `/api/v1/captures`: free text the server parsed into
/// operations (see `docs/personal/capture-api.md`). Parsing is lenient so a
/// field added to the contract later never breaks the screen.
class Capture {
  const Capture({
    required this.id,
    required this.status,
    this.operations = const [],
    this.questions = const [],
    this.speech,
    this.error,
    this.autoSaved = false,
    this.entryIds = const [],
  });

  final String id;

  /// `parsing`, `failed`, `draft`, `needs_input`, `auto_saved`, `confirmed`
  /// or `discarded`.
  final String status;
  final List<CaptureOperation> operations;
  final List<CaptureQuestion> questions;

  /// One sentence in the request's locale that covers every operation.
  final String? speech;
  final CaptureError? error;
  final bool autoSaved;
  final List<String> entryIds;

  bool get isDraft => status == 'draft';
  bool get needsInput => status == 'needs_input';
  bool get isFailed => status == 'failed';
  bool get isDiscarded => status == 'discarded';
  bool get isSaved => status == 'auto_saved' || status == 'confirmed';

  factory Capture.fromJson(Map<String, dynamic> json) {
    return Capture(
      id: JsonParsing.parseRequiredString(json['id'], 'id'),
      status: JsonParsing.parseString(json['status']) ?? '',
      operations: _objects(json['operations'])
          .map(CaptureOperation.fromJson)
          .toList(),
      questions: _objects(json['questions'])
          .map(CaptureQuestion.fromJson)
          .where((q) => q.id.isNotEmpty)
          .toList(),
      speech: JsonParsing.parseString(json['speech']),
      error: json['error'] is Map
          ? CaptureError.fromJson((json['error'] as Map).cast<String, dynamic>())
          : null,
      autoSaved: json['auto_saved'] == true,
      entryIds: json['entry_ids'] is List
          ? (json['entry_ids'] as List).map((e) => e.toString()).toList()
          : const [],
    );
  }

  static List<Map<String, dynamic>> _objects(dynamic value) {
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
  }
}

class CaptureOperation {
  const CaptureOperation({
    required this.kind,
    this.amount,
    this.currency,
    this.accountId,
    this.toAccountId,
    this.categoryId,
    this.counterpartyName,
    this.date,
    this.name,
    this.summary,
  });

  /// `expense`, `income`, `transfer`, `exchange`, `borrow`, `lend`,
  /// `repay_debt` or `collect_debt`.
  final String kind;

  /// A positive decimal string such as `"25.00"`.
  final String? amount;
  final String? currency;
  final String? accountId;
  final String? toAccountId;
  final String? categoryId;
  final String? counterpartyName;

  /// `YYYY-MM-DD` in the family's timezone.
  final String? date;
  final String? name;

  /// Written by the server, e.g. "Expense 25 TMT · Coffee · Cash (TMT)".
  final String? summary;

  factory CaptureOperation.fromJson(Map<String, dynamic> json) {
    final counterparty = json['counterparty'];
    return CaptureOperation(
      kind: JsonParsing.parseString(json['kind']) ?? '',
      amount: JsonParsing.parseString(json['amount']),
      currency: JsonParsing.parseString(json['currency']),
      accountId: JsonParsing.parseString(json['account_id']),
      toAccountId: JsonParsing.parseString(json['to_account_id']),
      categoryId: JsonParsing.parseString(json['category_id']),
      counterpartyName: counterparty is Map
          ? JsonParsing.parseString(counterparty['name'])
          : null,
      date: JsonParsing.parseString(json['date']),
      name: JsonParsing.parseString(json['name']),
      summary: JsonParsing.parseString(json['summary']),
    );
  }
}

class CaptureQuestion {
  const CaptureQuestion({
    required this.id,
    required this.text,
    this.options = const [],
  });

  final String id;
  final String text;
  final List<String> options;

  factory CaptureQuestion.fromJson(Map<String, dynamic> json) {
    final options = json['options'];
    return CaptureQuestion(
      id: JsonParsing.parseString(json['id']) ?? '',
      text: JsonParsing.parseString(json['text']) ?? '',
      options: options is List
          ? options
              .map((o) => o?.toString() ?? '')
              .where((o) => o.isNotEmpty)
              .toList()
          : const [],
    );
  }
}

/// Why a capture is `failed`. [message] is safe to show as is.
class CaptureError {
  const CaptureError({required this.code, this.message, this.resetsAt});

  /// `parse_failed`, `family_ai_key_failed` or `quota_exceeded`.
  final String code;
  final String? message;

  /// For `quota_exceeded`: when the family's daily AI allowance starts over.
  final DateTime? resetsAt;

  bool get isQuotaExceeded => code == 'quota_exceeded';

  factory CaptureError.fromJson(Map<String, dynamic> json) {
    return CaptureError(
      code: JsonParsing.parseString(json['code']) ?? 'parse_failed',
      message: JsonParsing.parseString(json['message']),
      resetsAt: JsonParsing.parseDateTime(json['resets_at']),
    );
  }
}
