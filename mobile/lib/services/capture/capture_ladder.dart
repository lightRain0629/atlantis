import '../../models/capture_context.dart';
import 'capture_apple_fm_tier.dart';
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
  const CaptureRoute(this.kind, [this.device, this.fallback]);

  final CaptureRouteKind kind;

  /// The phone's operations: always for [CaptureRouteKind.device], and for a
  /// queued capture when they were good enough to send.
  final DeviceParseResult? device;

  /// For [CaptureRouteKind.server]: the best on-device result below the
  /// threshold, used if the server can't parse.
  final DeviceParseResult? fallback;
}

/// What the on-device tiers made of one sentence.
class CaptureLadderResult {
  const CaptureLadderResult({this.usable, this.fallback, this.trail = const []});

  /// The first result at or above the auto threshold.
  final DeviceParseResult? usable;

  /// The best result below it, when there's no usable one.
  final DeviceParseResult? fallback;

  /// What each tier answered and how long it took, for the log.
  final List<String> trail;
}

/// The phone side of the parse ladder: asks each on-device tier in order,
/// then picks the route. Mirrors the Swift `CaptureLadder`.
class CaptureLadder {
  /// Tier 0 rules, then tier 1 (Apple Foundation Models, iOS only).
  const CaptureLadder({
    this.tiers = const [CaptureRulesTier(), CaptureAppleFmTier()],
  });

  /// The confidence a device result needs to be sent instead of the text.
  static const autoThreshold = 0.85;

  final List<CaptureDeviceTier> tiers;

  /// Asks the tiers in order until one is sure enough. Below the threshold
  /// the most confident result is kept (the earlier tier on a tie).
  Future<CaptureLadderResult> run(
    String text,
    CaptureContext? context, {
    required String today,
  }) async {
    if (context == null) {
      return const CaptureLadderResult(trail: ['no context']);
    }
    DeviceParseResult? fallback;
    final trail = <String>[];
    for (final tier in tiers) {
      final watch = Stopwatch()..start();
      final result = await tier.parse(text, context, today: today);
      trail.add('${tier.parser} '
          '${result?.confidence.toStringAsFixed(2) ?? '-'} '
          '${watch.elapsedMilliseconds}ms');
      if (result == null || result.operations.isEmpty) continue;
      if (usable(result)) {
        return CaptureLadderResult(usable: result, trail: trail);
      }
      if (fallback == null || result.confidence > fallback.confidence) {
        fallback = result;
      }
    }
    return CaptureLadderResult(fallback: fallback, trail: trail);
  }

  /// The first tier result that is good enough to send, or null.
  Future<DeviceParseResult?> deviceResult(
    String text,
    CaptureContext? context, {
    required String today,
  }) async =>
      (await run(text, context, today: today)).usable;

  /// [reachable]: online and the server not marked down by the breaker.
  static CaptureRoute routeFor(
    CaptureLadderResult result, {
    required bool reachable,
  }) {
    final usableDevice = result.usable;
    if (reachable && usableDevice != null) {
      return CaptureRoute(CaptureRouteKind.device, usableDevice);
    }
    if (reachable) {
      return CaptureRoute(CaptureRouteKind.server, null, result.fallback);
    }
    return CaptureRoute(CaptureRouteKind.queue, usableDevice);
  }

  /// The same, for a single device result.
  static CaptureRoute route({
    required DeviceParseResult? device,
    required bool reachable,
  }) {
    final result = device == null
        ? const CaptureLadderResult()
        : usable(device)
            ? CaptureLadderResult(usable: device)
            : CaptureLadderResult(
                fallback: device.operations.isEmpty ? null : device);
    return routeFor(result, reachable: reachable);
  }

  static bool usable(DeviceParseResult result) =>
      result.operations.isNotEmpty && result.confidence >= autoThreshold;
}

/// What to do with the server's capture when the phone also had a result
/// below the threshold. Mirrors the Swift `ServerReplyCheck`.
enum CaptureServerReplyAction {
  /// Keep the server's capture.
  keep,

  /// It `failed` (parse error, family key failure, daily quota): send the
  /// same `client_ref` again with the phone's operations.
  resendWithDevice,

  /// A draft without operations (the server has no AI): PATCH the phone's in.
  patchWithDevice,
}

/// "On-device result below 0.85 and online: also send the text to the server
/// and keep the better result." The server's parse wins whenever it produced
/// something; the phone's operations are used only when it couldn't parse.
class CaptureServerReplyCheck {
  static CaptureServerReplyAction action({
    required String status,
    required int operationCount,
    required DeviceParseResult? fallback,
  }) {
    if (fallback == null || fallback.operations.isEmpty) {
      return CaptureServerReplyAction.keep;
    }
    if (status == 'failed') return CaptureServerReplyAction.resendWithDevice;
    if (status == 'draft' && operationCount == 0) {
      return CaptureServerReplyAction.patchWithDevice;
    }
    return CaptureServerReplyAction.keep;
  }
}

/// `YYYY-MM-DD` of [date] on the phone's calendar.
String captureDay([DateTime? date]) {
  final d = date ?? DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}
