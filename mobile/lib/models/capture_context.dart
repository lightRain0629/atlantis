import '../utils/json_parsing.dart';

/// What the phone's own capture parser knows about the family, from
/// `GET /api/v1/captures/context` (see `docs/personal/capture-api.md`).
/// Parsing is lenient, so a field added to the contract never breaks it.
class CaptureContext {
  const CaptureContext({
    this.version,
    this.today,
    this.familyCurrency,
    this.accounts = const [],
    this.categories = const [],
    this.counterparties = const [],
    this.history = const [],
  });

  final String? version;

  /// `YYYY-MM-DD` in the family's timezone when the server built it.
  final String? today;
  final String? familyCurrency;
  final List<CaptureContextAccount> accounts;
  final List<CaptureContextCategory> categories;
  final List<CaptureContextCounterparty> counterparties;

  /// Recent entry names, most frequent first.
  final List<CaptureContextHistory> history;

  factory CaptureContext.fromJson(Map<String, dynamic> json) {
    return CaptureContext(
      version: JsonParsing.parseString(json['version']),
      today: JsonParsing.parseString(json['today']),
      familyCurrency: JsonParsing.parseString(json['family_currency']),
      accounts: _objects(json['accounts'])
          .map(CaptureContextAccount.fromJson)
          .where((a) => a.id.isNotEmpty)
          .toList(),
      categories: _objects(json['categories'])
          .map(CaptureContextCategory.fromJson)
          .where((c) => c.id.isNotEmpty)
          .toList(),
      counterparties: _objects(json['counterparties'])
          .map(CaptureContextCounterparty.fromJson)
          .where((c) => c.name.isNotEmpty)
          .toList(),
      history: _objects(json['history'])
          .map(CaptureContextHistory.fromJson)
          .where((h) => h.name.isNotEmpty)
          .toList(),
    );
  }

  /// The same JSON shape the server sends, for the native tier 1 parser.
  Map<String, dynamic> toJson() => {
        if (version != null) 'version': version,
        if (today != null) 'today': today,
        if (familyCurrency != null) 'family_currency': familyCurrency,
        'accounts': [for (final a in accounts) a.toJson()],
        'categories': [for (final c in categories) c.toJson()],
        'counterparties': [for (final c in counterparties) c.toJson()],
        'history': [for (final h in history) h.toJson()],
      };

  static List<Map<String, dynamic>> _objects(dynamic value) {
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
  }
}

class CaptureContextAccount {
  const CaptureContextAccount({
    required this.id,
    required this.name,
    required this.currency,
    this.type,
    this.everyday = false,
  });

  final String id;
  final String name;
  final String currency;
  final String? type;

  /// The account everyday spending in its currency comes from.
  final bool everyday;

  factory CaptureContextAccount.fromJson(Map<String, dynamic> json) {
    return CaptureContextAccount(
      id: JsonParsing.parseString(json['id']) ?? '',
      name: JsonParsing.parseString(json['name']) ?? '',
      currency: JsonParsing.parseString(json['currency']) ?? '',
      type: JsonParsing.parseString(json['type']),
      everyday: json['everyday'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'currency': currency,
        if (type != null) 'type': type,
        'everyday': everyday,
      };
}

class CaptureContextCategory {
  const CaptureContextCategory({required this.id, required this.name});

  final String id;
  final String name;

  factory CaptureContextCategory.fromJson(Map<String, dynamic> json) {
    return CaptureContextCategory(
      id: JsonParsing.parseString(json['id']) ?? '',
      name: JsonParsing.parseString(json['name']) ?? '',
    );
  }

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

class CaptureContextCounterparty {
  const CaptureContextCounterparty({required this.name, this.aliases = const []});

  final String name;
  final List<String> aliases;

  factory CaptureContextCounterparty.fromJson(Map<String, dynamic> json) {
    final aliases = json['aliases'];
    return CaptureContextCounterparty(
      name: JsonParsing.parseString(json['name']) ?? '',
      aliases: aliases is List
          ? aliases
              .map((a) => a?.toString() ?? '')
              .where((a) => a.isNotEmpty)
              .toList()
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {'name': name, 'aliases': aliases};
}

class CaptureContextHistory {
  const CaptureContextHistory({
    required this.name,
    this.categoryId,
    this.accountId,
    this.kind,
    this.amount,
    this.currency,
    this.count = 0,
  });

  final String name;
  final String? categoryId;
  final String? accountId;

  /// `expense` or `income`, from its latest entry.
  final String? kind;
  final String? amount;
  final String? currency;
  final int count;

  factory CaptureContextHistory.fromJson(Map<String, dynamic> json) {
    return CaptureContextHistory(
      name: JsonParsing.parseString(json['name']) ?? '',
      categoryId: JsonParsing.parseString(json['category_id']),
      accountId: JsonParsing.parseString(json['account_id']),
      kind: JsonParsing.parseString(json['kind']),
      amount: JsonParsing.parseString(json['amount']),
      currency: JsonParsing.parseString(json['currency']),
      count: json['count'] is num ? (json['count'] as num).toInt() : 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'category_id': categoryId,
        'account_id': accountId,
        'kind': kind,
        'amount': amount,
        'currency': currency,
        'count': count,
      };
}
