import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sure_mobile/models/capture_context.dart';
import 'package:sure_mobile/services/capture/capture_device_tier.dart';
import 'package:sure_mobile/services/capture/capture_tier0_lexicon.dart';
import 'package:sure_mobile/services/capture/capture_tier0_parser.dart';

/// Runs the vectors shared with the Swift parser.
void main() {
  final fixture = jsonDecode(
    File('test/fixtures/capture_tier0_cases.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final context =
      CaptureContext.fromJson(fixture['context'] as Map<String, dynamic>);
  final today = fixture['today'] as String;
  final cases = (fixture['cases'] as List).cast<Map<String, dynamic>>();

  test('has enough vectors', () {
    expect(cases.length, greaterThanOrEqualTo(40));
    expect(cases.where((c) => c['expect'] == null).length,
        greaterThanOrEqualTo(10));
  });

  for (final vector in cases) {
    final text = vector['text'] as String;
    test('vector: $text', () {
      final result = CaptureTier0Parser.parse(text, context, today: today);
      final expected = vector['expect'] as Map<String, dynamic>?;
      if (expected == null) {
        expect(result, isNull, reason: vector['note'] as String?);
        return;
      }
      expect(result, isNotNull, reason: vector['note'] as String?);
      expect(result!.parser, 'device:rules');
      expect(result.operations, hasLength(1));
      expect(result.operations.single, expected);
      expect(result.confidence, expected['confidence']);
    });
  }

  test('the lexicon matches the shared JSON', () {
    final shared = jsonDecode(
      File('test/fixtures/capture_tier0_lexicon.json').readAsStringSync(),
    ) as Map<String, dynamic>
      ..remove('about');
    expect(jsonDecode(jsonEncode(CaptureTier0Lexicon.toJson())), shared);
  });

  test('rules tier wraps the parser', () async {
    const tier = CaptureRulesTier();
    final result = await tier.parse('coffee 25 manat', context, today: today);
    expect(tier.parser, 'device:rules');
    expect(result?.confidence, 0.9);
    expect(await tier.parse('borrowed 5 tmt', context, today: today), isNull);
  });

  test('an empty context parses nothing it would have to guess', () {
    const empty = CaptureContext();
    expect(CaptureTier0Parser.parse('coffee 25 manat', empty, today: today),
        isNull);
  });
}
