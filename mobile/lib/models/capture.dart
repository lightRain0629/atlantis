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
    this.explanation,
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

  /// How the parser read it. On an exchange whose received amount the server
  /// estimated from the rate table, it says so.
  final String? explanation;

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
      explanation: JsonParsing.parseString(json['explanation']),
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

/// One problem a `422 validation_failed` names by [code], from the body's
/// `details`: `currency_mismatch` (a transfer between accounts in different
/// currencies), `same_currency` (an exchange within one currency) or
/// `currency_not_source` (an amount the source account doesn't hold).
/// [message] is the server's own wording, in the capture's locale.
class CaptureErrorDetail {
  const CaptureErrorDetail({
    required this.code,
    this.operationIndex,
    this.message,
    this.accountName,
    this.accountCurrency,
    this.toAccountName,
    this.toAccountCurrency,
    this.currency,
  });

  final String code;
  final int? operationIndex;
  final String? message;
  final String? accountName;
  final String? accountCurrency;
  final String? toAccountName;
  final String? toAccountCurrency;

  /// The operation's currency, or the one both accounts share.
  final String? currency;

  /// "Trust Wallet (USDT)", or just the name when it already ends with its
  /// currency ("Cash (TMT)"), as the server writes it.
  static String? accountLabel(String? name, String? currency) {
    if (name == null || name.isEmpty) return null;
    if (currency == null || currency.isEmpty) return name;
    final suffix = '($currency)';
    return name.endsWith(suffix) ? name : '$name $suffix';
  }

  String? get accountLabelText => accountLabel(accountName, accountCurrency);
  String? get toAccountLabelText =>
      accountLabel(toAccountName, toAccountCurrency);

  /// The details of a 422 body; unknown shapes are skipped.
  static List<CaptureErrorDetail> listFromJson(dynamic value) {
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((item) => CaptureErrorDetail.fromJson(item.cast<String, dynamic>()))
        .where((detail) => detail.code.isNotEmpty)
        .toList();
  }

  factory CaptureErrorDetail.fromJson(Map<String, dynamic> json) {
    final account = json['account'];
    final toAccount = json['to_account'];
    return CaptureErrorDetail(
      code: JsonParsing.parseString(json['code']) ?? '',
      operationIndex: JsonParsing.parseInt(json['operation_index']),
      message: JsonParsing.parseString(json['message']),
      accountName:
          account is Map ? JsonParsing.parseString(account['name']) : null,
      accountCurrency:
          account is Map ? JsonParsing.parseString(account['currency']) : null,
      toAccountName:
          toAccount is Map ? JsonParsing.parseString(toAccount['name']) : null,
      toAccountCurrency: toAccount is Map
          ? JsonParsing.parseString(toAccount['currency'])
          : null,
      currency: JsonParsing.parseString(json['currency']),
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
