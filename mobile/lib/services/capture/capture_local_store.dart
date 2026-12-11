import 'dart:convert';

import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import 'capture_outbox.dart';

/// Where the capture ladder keeps its outbox and its parse context cache.
abstract class CaptureLocalStore {
  /// Oldest first.
  Future<List<CaptureOutboxItem>> outbox();

  /// Adds the item at the end, or replaces the one with its client_ref.
  Future<void> enqueue(CaptureOutboxItem item);

  Future<void> removeFromOutbox(String clientRef);

  Future<String?> readValue(String key);

  /// Writes [value], or removes the key when it's null.
  Future<void> writeValue(String key, String? value);
}

/// For tests and the web build (no sqflite there).
class MemoryCaptureLocalStore implements CaptureLocalStore {
  final _outbox = <CaptureOutboxItem>[];
  final _values = <String, String>{};

  @override
  Future<List<CaptureOutboxItem>> outbox() async => List.of(_outbox);

  @override
  Future<void> enqueue(CaptureOutboxItem item) async {
    final index = _outbox.indexWhere((i) => i.clientRef == item.clientRef);
    if (index >= 0) {
      _outbox[index] = item;
    } else {
      _outbox.add(item);
    }
  }

  @override
  Future<void> removeFromOutbox(String clientRef) async {
    _outbox.removeWhere((i) => i.clientRef == clientRef);
  }

  @override
  Future<String?> readValue(String key) async => _values[key];

  @override
  Future<void> writeValue(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

/// A database of its own (`atlantis_capture.db`), so the upstream offline
/// database and its migrations stay untouched.
class SqfliteCaptureLocalStore implements CaptureLocalStore {
  SqfliteCaptureLocalStore({this.fileName = 'atlantis_capture.db'});

  final String fileName;
  Future<Database>? _database;

  Future<Database> get _db => _database ??= _open();

  Future<Database> _open() async {
    final path = join(await getDatabasesPath(), fileName);
    return openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE capture_outbox (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            client_ref TEXT NOT NULL UNIQUE,
            payload TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE capture_values (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
      },
    );
  }

  @override
  Future<List<CaptureOutboxItem>> outbox() async {
    final rows = await (await _db).query('capture_outbox', orderBy: 'id');
    return rows
        .map((row) => _decode(row['payload']))
        .whereType<CaptureOutboxItem>()
        .toList();
  }

  @override
  Future<void> enqueue(CaptureOutboxItem item) async {
    final db = await _db;
    final payload = jsonEncode(item.toJson());
    final updated = await db.update(
      'capture_outbox',
      {'payload': payload},
      where: 'client_ref = ?',
      whereArgs: [item.clientRef],
    );
    if (updated == 0) {
      await db.insert(
        'capture_outbox',
        {'client_ref': item.clientRef, 'payload': payload},
      );
    }
  }

  @override
  Future<void> removeFromOutbox(String clientRef) async {
    await (await _db).delete(
      'capture_outbox',
      where: 'client_ref = ?',
      whereArgs: [clientRef],
    );
  }

  @override
  Future<String?> readValue(String key) async {
    final rows = await (await _db).query(
      'capture_values',
      where: 'key = ?',
      whereArgs: [key],
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  @override
  Future<void> writeValue(String key, String? value) async {
    final db = await _db;
    if (value == null) {
      await db.delete('capture_values', where: 'key = ?', whereArgs: [key]);
    } else {
      await db.insert(
        'capture_values',
        {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  static CaptureOutboxItem? _decode(Object? payload) {
    if (payload is! String) return null;
    try {
      return CaptureOutboxItem.fromJson(jsonDecode(payload));
    } on FormatException {
      return null;
    }
  }
}
