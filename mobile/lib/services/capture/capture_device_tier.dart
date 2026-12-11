import '../../models/capture_context.dart';
import 'capture_tier0_parser.dart';

/// Operations a phone-side parser produced, in the shape
/// `POST /api/v1/captures` accepts in `operations` (with [parser]).
class DeviceParseResult {
  const DeviceParseResult({
    required this.parser,
    required this.confidence,
    required this.operations,
  });

  /// `device:rules`, `device:apple_fm` or `device:local_model`.
  final String parser;

  /// The lowest confidence of [operations].
  final double confidence;
  final List<Map<String, dynamic>> operations;

  Map<String, dynamic> toJson() => {
        'parser': parser,
        'confidence': confidence,
        'operations': operations,
      };

  static DeviceParseResult? fromJson(Object? json) {
    if (json is! Map) return null;
    final parser = json['parser'];
    final confidence = json['confidence'];
    final operations = json['operations'];
    if (parser is! String || confidence is! num || operations is! List) {
      return null;
    }
    return DeviceParseResult(
      parser: parser,
      confidence: confidence.toDouble(),
      operations: operations
          .whereType<Map>()
          .map((op) => op.cast<String, dynamic>())
          .toList(),
    );
  }
}

/// One rung of the on-device part of the parse ladder
/// (`docs/personal/ai-routing.md`). The ladder asks each tier in order and
/// uses the first result at or above the auto threshold. Tier 1 (an on-device
/// model) slots in after [CaptureRulesTier].
abstract class CaptureDeviceTier {
  /// The `parser` value its operations are sent with.
  String get parser;

  /// Parses [text] against the cached [context]; null when it can't.
  /// [today] is the phone's `YYYY-MM-DD`.
  Future<DeviceParseResult?> parse(
    String text,
    CaptureContext context, {
    required String today,
  });
}

/// Tier 0: amount, currency and keyword rules plus the family's history.
class CaptureRulesTier implements CaptureDeviceTier {
  const CaptureRulesTier();

  @override
  String get parser => CaptureTier0Parser.parserName;

  @override
  Future<DeviceParseResult?> parse(
    String text,
    CaptureContext context, {
    required String today,
  }) async {
    return CaptureTier0Parser.parse(text, context, today: today);
  }
}
