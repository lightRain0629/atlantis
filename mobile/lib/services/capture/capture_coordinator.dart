import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../models/capture.dart';
import '../../models/capture_context.dart';
import '../capture_service.dart';
import '../connectivity_service.dart';
import 'capture_apple_fm_tier.dart';
import 'capture_circuit_breaker.dart';
import 'capture_device_tier.dart';
import 'capture_ladder.dart';
import 'capture_local_store.dart';
import 'capture_outbox.dart';

/// Runs the phone side of the capture parse ladder for the app
/// (docs/personal/ai-routing.md): tier 0 and tier 1 on the cached parse
/// context, the server when it's reachable, the outbox when it isn't. It keeps the context
/// fresh and sends the outbox, in order, when the phone comes back online,
/// when the app resumes and after each capture that reached the server.
///
/// [submit] answers like [CaptureService.create], plus
/// `{'success': true, 'queued': true, 'client_ref': ...}` for a capture that
/// went to the outbox.
class CaptureCoordinator extends ChangeNotifier {
  CaptureCoordinator({
    CaptureService? service,
    CaptureLocalStore? store,
    CaptureCircuitBreaker? breaker,
    CaptureLadder ladder = const CaptureLadder(),
    Future<bool> Function()? isOnline,
    DateTime Function()? now,
  })  : service = service ?? CaptureService(),
        _store = store ??
            (kIsWeb ? MemoryCaptureLocalStore() : SqfliteCaptureLocalStore()),
        _breaker = breaker ?? CaptureCircuitBreaker(now: now),
        _ladder = ladder,
        _isOnline = isOnline,
        _now = now ?? DateTime.now;

  static const _contextKey = 'context';

  final CaptureService service;
  final CaptureLocalStore _store;
  final CaptureCircuitBreaker _breaker;
  final CaptureLadder _ladder;
  final Future<bool> Function()? _isOnline;
  final DateTime Function() _now;

  ConnectivityService? _connectivity;
  Future<String?> Function()? _tokenLoader;
  Listenable? _session;
  bool _startupSyncDone = false;
  bool _wasOnline = true;

  CaptureContext? _context;
  String? _etag;
  bool _contextLoaded = false;
  bool _flushing = false;
  int _pendingCount = 0;

  /// Captures waiting in the outbox.
  int get pendingCount => _pendingCount;

  /// Called after a capture reached the server, sent at once or from the
  /// outbox, so screens that show balances can reload them.
  VoidCallback? onDelivered;

  bool get serverMarkedDown => _breaker.isOpen;

  /// Follows [connectivity] (sending the outbox when it comes back), gets
  /// tokens from [tokenLoader], and syncs once as soon as [session] (the
  /// auth provider) has a token, since a cold start isn't a resume. Called
  /// once by the app.
  void attach({
    ConnectivityService? connectivity,
    Future<String?> Function()? tokenLoader,
    Listenable? session,
  }) {
    _connectivity?.removeListener(_onConnectivityChanged);
    _session?.removeListener(_onSessionChanged);
    _connectivity = connectivity;
    _tokenLoader = tokenLoader;
    _session = session;
    _wasOnline = connectivity?.isOnline ?? true;
    connectivity?.addListener(_onConnectivityChanged);
    session?.addListener(_onSessionChanged);
    unawaited(refreshPendingCount());
    if (session != null) _onSessionChanged();
  }

  @override
  void dispose() {
    _connectivity?.removeListener(_onConnectivityChanged);
    _session?.removeListener(_onSessionChanged);
    super.dispose();
  }

  /// Deferred, so loading the token never notifies auth listeners while the
  /// widget tree is building or the auth provider is notifying.
  void _onSessionChanged() {
    if (!_startupSyncDone) unawaited(Future.microtask(_startupSync));
  }

  Future<void> _startupSync() async {
    final token = await _tokenLoader?.call();
    if (token == null || _startupSyncDone) return;
    _startupSyncDone = true;
    _session?.removeListener(_onSessionChanged);
    await sync(accessToken: token);
  }

  void _onConnectivityChanged() {
    final online = _connectivity?.isOnline ?? true;
    final cameBack = online && !_wasOnline;
    _wasOnline = online;
    if (cameBack) {
      _breaker.reset();
      unawaited(sync());
    }
  }

  /// The app came back to the foreground: try the server again even if it
  /// was marked down, then send the outbox.
  Future<void> resumed() {
    _breaker.reset();
    return sync();
  }

  /// Refreshes the context and sends the outbox, with the attached token
  /// loader. Quietly does nothing while signed out or offline.
  Future<void> sync({String? accessToken}) async {
    try {
      final token = accessToken ?? await _tokenLoader?.call();
      if (token == null || !await _online()) return;
      await refreshContext(accessToken: token);
      await flush(accessToken: token);
    } catch (e) {
      debugPrint('CaptureCoordinator.sync failed: $e');
    }
  }

  /// Loads tier 1's model ahead of a parse (the quick capture screen
  /// opening). Does nothing where there is no such model.
  Future<void> prewarm() async {
    final context = await loadContext();
    if (context == null) return;
    for (final tier in _ladder.tiers.whereType<CapturePrewarmable>()) {
      await tier.prewarm(context);
    }
  }

  /// Parses on the phone when it can, otherwise sends the text, otherwise
  /// queues. A send that can't reach the server queues the capture with the
  /// same [clientRef], so nothing is lost and nothing is recorded twice.
  /// When the server parses, the best device result below the threshold is
  /// kept and used if the server can't parse at all.
  Future<Map<String, dynamic>> submit({
    required String accessToken,
    required String text,
    required String clientRef,
    String? locale,
    String source = 'app',
    String mode = 'auto',
  }) async {
    final context = await loadContext();
    final ladder = await _ladder.run(text, context, today: captureDay(_now()));
    final reachable = await _online() && !_breaker.isOpen;
    final route = CaptureLadder.routeFor(ladder, reachable: reachable);
    debugPrint('Capture ladder: ${ladder.trail.join(', ')} -> ${route.kind.name}');

    Future<Map<String, dynamic>> queue() => _enqueue(
          CaptureOutboxItem.queued(
            clientRef: clientRef,
            text: text,
            source: source,
            mode: mode,
            locale: locale,
            createdAt: _now(),
            device: route.device,
          ),
        );

    if (route.kind == CaptureRouteKind.queue) return queue();

    final result = await service.create(
      accessToken: accessToken,
      text: text,
      clientRef: clientRef,
      locale: locale,
      source: source,
      mode: mode,
      operations: route.device?.operations,
      parser: route.device?.parser,
    );
    switch (CaptureService.outcomeOf(result)) {
      case CaptureSendOutcome.delivered:
        _breaker.recordSuccess();
        onDelivered?.call();
        unawaited(sync(accessToken: accessToken));
        return _keepBetter(
          result,
          fallback: route.fallback,
          resend: (device) => service.create(
            accessToken: accessToken,
            text: text,
            clientRef: clientRef,
            locale: locale,
            source: source,
            mode: mode,
            operations: device.operations,
            parser: device.parser,
          ),
          patch: (captureId, device) => service.update(
            accessToken: accessToken,
            captureId: captureId,
            operations: device.operations,
          ),
        );
      case CaptureSendOutcome.unreachable:
        _breaker.recordFailure();
        return queue();
      default:
        return result;
    }
  }

  /// The server's capture, unless it couldn't parse and the phone has
  /// operations of its own ([CaptureServerReplyCheck]). A failed second
  /// request keeps the server's answer.
  Future<Map<String, dynamic>> _keepBetter(
    Map<String, dynamic> result, {
    required DeviceParseResult? fallback,
    required Future<Map<String, dynamic>> Function(DeviceParseResult) resend,
    required Future<Map<String, dynamic>> Function(String, DeviceParseResult)
        patch,
  }) async {
    final capture = result['capture'];
    if (fallback == null || capture is! Capture) return result;
    final action = CaptureServerReplyCheck.action(
      status: capture.status,
      operationCount: capture.operations.length,
      fallback: fallback,
    );
    final Map<String, dynamic> better;
    switch (action) {
      case CaptureServerReplyAction.keep:
        return result;
      case CaptureServerReplyAction.resendWithDevice:
        better = await resend(fallback);
      case CaptureServerReplyAction.patchWithDevice:
        better = await patch(capture.id, fallback);
    }
    return better['success'] == true ? better : result;
  }

  /// Sends the outbox oldest first. Stops at the first capture that can't
  /// reach the server. A capture the server returns as a draft stays a draft:
  /// it shows up in [waiting] for the person to confirm. Returns how many
  /// were sent. Waits for the circuit breaker unless [force] is set.
  Future<int> flush({required String accessToken, bool force = false}) async {
    if (_flushing || (!force && _breaker.isOpen)) return 0;
    _flushing = true;
    var sent = 0;
    try {
      for (final item in await _store.outbox()) {
        final result = await service.create(
          accessToken: accessToken,
          text: item.text,
          clientRef: item.clientRef,
          locale: item.locale,
          source: item.source,
          mode: item.mode,
          operations: item.operations,
          parser: item.parser,
        );
        final outcome = CaptureService.outcomeOf(result);
        if (outcome == CaptureSendOutcome.delivered) _breaker.recordSuccess();
        if (outcome == CaptureSendOutcome.unreachable) _breaker.recordFailure();

        final step = CaptureOutboxPolicy.step(
          outcome,
          item,
          error: result['error']?.toString(),
        );
        if (step is CaptureOutboxRemove) {
          await _store.removeFromOutbox(item.clientRef);
          if (outcome == CaptureSendOutcome.delivered) sent++;
        } else if (step is CaptureOutboxKeep) {
          await _store.enqueue(step.item);
        } else if (step is CaptureOutboxStop) {
          await _store.enqueue(step.item);
          break;
        }
      }
    } finally {
      _flushing = false;
      await refreshPendingCount();
    }
    if (sent > 0) onDelivered?.call();
    return sent;
  }

  /// Unconfirmed captures (drafts and open questions), newest first, for the
  /// person to finish in the app.
  Future<List<Capture>> waiting({required String accessToken}) async {
    final results = await Future.wait([
      service.list(accessToken: accessToken, status: 'draft', perPage: 5),
      service.list(accessToken: accessToken, status: 'needs_input', perPage: 5),
    ]);
    return [
      for (final result in results)
        if (result['success'] == true) ...result['captures'] as List<Capture>,
    ];
  }

  /// The cached parse context, read from the store once.
  Future<CaptureContext?> loadContext() async {
    if (_contextLoaded) return _context;
    _contextLoaded = true;
    try {
      final raw = await _store.readValue(_contextKey);
      if (raw != null) {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        _etag = json['etag'] as String?;
        final context = json['context'];
        if (context is Map) {
          _context = CaptureContext.fromJson(context.cast<String, dynamic>());
        }
      }
    } catch (e) {
      debugPrint('CaptureCoordinator: unreadable context cache: $e');
    }
    return _context;
  }

  /// Fetches the parse context unless the server says it's unchanged.
  /// Never throws; a failure keeps the cached copy.
  Future<void> refreshContext({required String accessToken}) async {
    await loadContext();
    final result = await service.context(accessToken: accessToken, etag: _etag);
    if (result['success'] != true || result['not_modified'] == true) return;
    final json = result['context'] as Map<String, dynamic>;
    _context = CaptureContext.fromJson(json);
    _etag = result['etag'] as String?;
    await _store.writeValue(
      _contextKey,
      jsonEncode({
        'etag': _etag,
        'fetched_at': _now().toUtc().toIso8601String(),
        'context': json,
      }),
    );
  }

  Future<void> refreshPendingCount() async {
    final int count;
    try {
      count = (await _store.outbox()).length;
    } catch (e) {
      debugPrint('CaptureCoordinator: outbox unavailable: $e');
      return;
    }
    if (count == _pendingCount) return;
    _pendingCount = count;
    notifyListeners();
  }

  Future<Map<String, dynamic>> _enqueue(CaptureOutboxItem item) async {
    await _store.enqueue(item);
    await refreshPendingCount();
    return {'success': true, 'queued': true, 'client_ref': item.clientRef};
  }

  Future<bool> _online() async {
    final check = _isOnline;
    if (check != null) return check();
    return _connectivity?.isOnline ?? true;
  }
}
