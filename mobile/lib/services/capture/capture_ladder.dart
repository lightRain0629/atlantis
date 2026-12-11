import '../../models/capture_context.dart';
import 'capture_device_tier.dart';

enum CaptureRouteKind {
  /// Send the phone's operations; the server only validates them.
  device,

  /// Send the text for the server's LLM (tier 3).
  server,

  /// Keep it in the outbox (tier 4).
  queue,
}

/// Where one capture goes (docs/personal/ai-routing.md, "Choosing the tier").
class CaptureRoute {
  const CaptureRoute(this.kind, [this.device]);

  final CaptureRouteKind kind;

  /// The phone's operations: always for [CaptureRouteKind.device], and for a
  /// queued capture when they were good enough to send.
  final DeviceParseResult? device;
}

/// The phone side of the parse ladder: asks each on-device tier in order,
/// then picks the route. Mirrors the Swift `CaptureLadder`.
class CaptureLadder {
  /// Tier 0 only for now; an on-device model goes after it.
  const CaptureLadder({this.tiers = const [CaptureRulesTier()]});

  /// The confidence a device result needs to be sent instead of the text.
  static const autoThreshold = 0.85;

  final List<CaptureDeviceTier> tiers;

  /// The first tier result that is good enough to send, or null.
  Future<DeviceParseResult?> deviceResult(
    String text,
    CaptureContext? context, {
    required String today,
  }) async {
    if (context == null) return null;
    for (final tier in tiers) {
      final result = await tier.parse(text, context, today: today);
      if (result != null && usable(result)) return result;
    }
    return null;
  }

  /// [reachable]: online and the server not marked down by the breaker.
  static CaptureRoute route({
    required DeviceParseResult? device,
    required bool reachable,
  }) {
    final usableDevice = device != null && usable(device) ? device : null;
    if (reachable && usableDevice != null) {
      return CaptureRoute(CaptureRouteKind.device, usableDevice);
    }
    if (reachable) return const CaptureRoute(CaptureRouteKind.server);
    return CaptureRoute(CaptureRouteKind.queue, usableDevice);
  }

  static bool usable(DeviceParseResult result) =>
      result.operations.isNotEmpty && result.confidence >= autoThreshold;
}

/// `YYYY-MM-DD` of [date] on the phone's calendar.
String captureDay([DateTime? date]) {
  final d = date ?? DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}
