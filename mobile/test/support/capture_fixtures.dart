import 'dart:convert';

/// A capture as `/api/v1/captures` renders it (docs/personal/capture-api.md).
Map<String, dynamic> captureJson({
  String id = 'cap_1',
  String status = 'draft',
  List<Map<String, dynamic>>? operations,
  List<Map<String, dynamic>> questions = const [],
  String? speech = 'Expense 25 TMT · Coffee · Cash (TMT). Save?',
  Map<String, dynamic>? error,
  bool autoSaved = false,
  List<String> entryIds = const [],
}) {
  return {
    'id': id,
    'status': status,
    'source': 'app',
    'parser': 'server:llm',
    'input': {'text': 'coffee 25 manat', 'files': <Object>[]},
    'operations': operations ?? [coffeeOperation()],
    'questions': questions,
    'speech': speech,
    'error': error,
    'auto_saved': autoSaved,
    'entry_ids': entryIds,
    'created_at': '2026-12-08T10:15:00Z',
    'confirmed_at': null,
  };
}

Map<String, dynamic> coffeeOperation() => {
      'index': 0,
      'kind': 'expense',
      'amount': '25.00',
      'currency': 'TMT',
      'account_id': 'acc_cash',
      'to_account_id': null,
      'counterparty': null,
      'category_id': 'cat_coffee',
      'date': '2026-12-08',
      'name': 'Coffee',
      'confidence': 0.93,
      'summary': 'Expense 25 TMT · Coffee · Cash (TMT)',
    };

Map<String, dynamic> borrowOperation() => {
      'index': 0,
      'kind': 'borrow',
      'amount': '120.00',
      'currency': 'TMT',
      'account_id': 'acc_cash',
      'counterparty': {'id': null, 'name': 'Batyr'},
      'date': '2026-12-08',
      'summary': 'Borrowed 120 TMT from Batyr · Cash (TMT)',
    };

String encodeCapture(Map<String, dynamic> json) => jsonEncode(json);
