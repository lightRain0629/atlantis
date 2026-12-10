import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/capture_context.dart';
import 'capture_device_tier.dart';

/// A tier that can load its model ahead of a parse.
abstract class CapturePrewarmable {
  Future<void> prewarm(CaptureContext context);
}

/// Tier 1: Apple Foundation Models on the phone, through the native
/// `atlantis/apple_fm` channel (`mobile/ios/Runner/Capture/AppleFMChannel.swift`).
/// The native side checks the model's availability and the sentence's
/// language, runs guided generation limited to [CaptureContext]'s names and
/// returns operations with `parser: device:apple_fm` (debts capped below the
/// auto threshold). On Android, the web, iOS before 26, or a phone without
/// Apple Intelligence it reports "unavailable" and the ladder skips it.
class CaptureAppleFmTier implements CaptureDeviceTier, CapturePrewarmable {
  const CaptureAppleFmTier({
    MethodChannel channel = defaultChannel,
    this.timeout = const Duration(seconds: 6),
    bool? isIOS,
  })  : _channel = channel,
        _isIOS = isIOS;

  static const parserName = 'device:apple_fm';
  static const defaultChannel = MethodChannel('atlantis/apple_fm');

  final MethodChannel _channel;
  final bool? _isIOS;

  /// The native side gives up after 5 s; this covers the channel too.
  final Duration timeout;

  /// Per channel: once the model reports itself unavailable it isn't asked
  /// again this run (Apple Intelligence doesn't switch on mid-capture).
  static final Map<String, bool> _available = {};

  @visibleForTesting
  static void resetAvailability() => _available.clear();

  @override
  String get parser => parserName;

  bool get _platformCanRun =>
      _isIOS ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  /// Whether the native model can run, asked once.
  Future<bool> available() async {
    if (!_platformCanRun) return false;
    final known = _available[_channel.name];
    if (known != null) return known;
    var available = false;
    try {
      final answer = await _channel
          .invokeMapMethod<String, dynamic>('availability')
          .timeout(timeout);
      available = answer?['available'] == true;
    } catch (e) {
      // MissingPluginException, PlatformException or a timeout: unavailable.
      debugPrint('CaptureAppleFmTier: unavailable ($e)');
    }
    _available[_channel.name] = available;
    return available;
  }

  @override
  Future<void> prewarm(CaptureContext context) async {
    if (!await available()) return;
    try {
      await _channel
          .invokeMethod<void>('prewarm', {'context': context.toJson()});
    } catch (e) {
      debugPrint('CaptureAppleFmTier: prewarm failed ($e)');
    }
  }

  @override
  Future<DeviceParseResult?> parse(
    String text,
    CaptureContext context, {
    required String today,
  }) async {
    if (!await available()) return null;
    try {
      final answer = await _channel.invokeMethod<Object?>('parse', {
        'text': text,
        'today': today,
        'context': context.toJson(),
      }).timeout(timeout);
      // Channel maps are Map<Object?, Object?> all the way down; JSON makes
      // them plain String-keyed maps, as the outbox and the API expect.
      final result = DeviceParseResult.fromJson(jsonDecode(jsonEncode(answer)));
      if (result == null || result.parser != parserName) return null;
      return result;
    } catch (e) {
      debugPrint('CaptureAppleFmTier: parse failed ($e)');
      return null;
    }
  }
}
