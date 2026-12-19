import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../models/capture.dart';
import '../providers/accounts_provider.dart';
import '../providers/auth_provider.dart';
import '../providers/categories_provider.dart';
import '../services/capture/capture_coordinator.dart';
import '../services/capture/capture_local_store.dart';
import '../services/capture_service.dart';
import '../theme/sure_colors.dart';
import '../theme/sure_spacing.dart';
import '../widgets/sure_button.dart';
import '../widgets/sure_card.dart';
import '../widgets/sure_chip.dart';
import '../widgets/sure_text_field.dart';

/// Type (or dictate with the keyboard mic) what happened in your own words;
/// the server's capture API turns it into records, shown here to save,
/// discard or answer a follow-up question. Auto-saved records can be undone.
/// Simple sentences are parsed on the phone first, and without a server the
/// capture waits in the outbox ([CaptureCoordinator]).
class QuickCaptureScreen extends StatefulWidget {
  const QuickCaptureScreen({
    super.key,
    this.initialText,
    this.service,
    this.coordinator,
    this.accessTokenLoader,
  });

  /// Route name, so a deep link can replace an open capture screen.
  static const routeName = '/capture';

  static Route<void> route({String? initialText}) {
    return MaterialPageRoute<void>(
      settings: const RouteSettings(name: routeName),
      builder: (_) => QuickCaptureScreen(initialText: initialText),
    );
  }

  /// Prefills the field (from `sureapp://capture?text=...`).
  final String? initialText;

  /// Injected for tests.
  final CaptureService? service;

  /// Injected for tests; defaults to the app's [CaptureCoordinator].
  final CaptureCoordinator? coordinator;

  /// Injected for tests; defaults to [AuthProvider.getValidAccessToken].
  final Future<String?> Function()? accessTokenLoader;

  @override
  State<QuickCaptureScreen> createState() => _QuickCaptureScreenState();
}

class _QuickCaptureScreenState extends State<QuickCaptureScreen> {
  late final CaptureService _service;
  late final CaptureCoordinator _coordinator;
  bool _ownsCoordinator = false;
  final _textController = TextEditingController();
  final _answerController = TextEditingController();
  final _textFocus = FocusNode();

  Capture? _capture;
  bool _busy = false;
  String? _error;

  /// The last capture went to the outbox instead of the server.
  bool _queued = false;

  /// Unconfirmed captures from earlier (a synced outbox draft, say).
  List<Capture> _waiting = const [];

  /// Reused while the same text is re-sent after a failed request, so the
  /// server returns the capture it may already have made.
  String? _clientRef;
  String? _clientRefText;

  Map<String, String> _accountNames = const {};
  Map<String, String> _categoryNames = const {};

  @override
  void initState() {
    super.initState();
    _coordinator = widget.coordinator ?? _defaultCoordinator();
    _service = widget.service ?? _coordinator.service;
    _textController.text = widget.initialText ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_coordinator.prewarm());
      unawaited(_syncAndLoadWaiting());
    });
  }

  /// The app's coordinator, or a throwaway one (tests, or no provider).
  CaptureCoordinator _defaultCoordinator() {
    if (widget.service == null) {
      try {
        return Provider.of<CaptureCoordinator>(context, listen: false);
      } on ProviderNotFoundException {
        // Falls through to a coordinator of its own.
      }
    }
    _ownsCoordinator = true;
    return CaptureCoordinator(
      service: widget.service,
      store: MemoryCaptureLocalStore(),
      isOnline: () async => true,
    );
  }

  @override
  void dispose() {
    if (_ownsCoordinator) _coordinator.dispose();
    _textController.dispose();
    _answerController.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  Future<String?> _accessToken() {
    final loader = widget.accessTokenLoader;
    if (loader != null) return loader();
    return context.read<AuthProvider>().getValidAccessToken();
  }

  /// Runs [call] with a valid token, tracking progress. Returns the result on
  /// success; on failure shows the error and returns null.
  Future<Map<String, dynamic>?> _request(
    Future<Map<String, dynamic>> Function(String token) call,
  ) async {
    final l = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    final token = await _accessToken();
    if (!mounted) return null;
    if (token == null) {
      setState(() {
        _busy = false;
        _error = l.captureSessionExpired;
      });
      return null;
    }

    final result = await call(token);
    if (!mounted) return null;
    setState(() {
      _busy = false;
      if (result['success'] != true) _error = _errorText(l, result);
    });
    return result['success'] == true ? result : null;
  }

  String _errorText(AppLocalizations l, Map<String, dynamic> result) {
    final message = result['message'] as String?;
    switch (result['error']) {
      case 'unauthorized':
        return l.captureSessionExpired;
      case 'network_error':
        return l.captureNetworkError;
      case 'capture_in_progress':
        return l.captureStillWorking;
      case 'quota_exceeded':
        final resetsAt = result['resets_at'] as DateTime?;
        if (resetsAt != null) return l.captureQuotaExceeded(_formatReset(resetsAt));
        return message ?? l.captureGenericError;
      case 'validation_failed':
        return _validationText(l, result) ?? message ?? l.captureGenericError;
      default:
        return message ?? l.captureGenericError;
    }
  }

  /// The first concrete reason a capture was refused: a problem the server
  /// names by code in the app's words, else its own text for that problem,
  /// else its first per-operation error.
  static String? _validationText(
    AppLocalizations l,
    Map<String, dynamic> result,
  ) {
    final details = result['details'];
    if (details is List<CaptureErrorDetail> && details.isNotEmpty) {
      final detail = details.first;
      return _detailText(l, detail) ?? detail.message;
    }
    final errors = result['errors'];
    if (errors is List && errors.isNotEmpty) return errors.first.toString();
    return null;
  }

  static String? _detailText(AppLocalizations l, CaptureErrorDetail detail) {
    final account = detail.accountLabelText;
    final toAccount = detail.toAccountLabelText;
    final currency = detail.currency;
    switch (detail.code) {
      case 'currency_mismatch':
        if (account == null || toAccount == null) return null;
        return l.captureErrorCurrencyMismatch(account, toAccount);
      case 'same_currency':
        if (account == null || toAccount == null || currency == null) {
          return null;
        }
        return l.captureErrorSameCurrency(account, toAccount, currency);
      case 'currency_not_source':
        final accountCurrency = detail.accountCurrency;
        if (account == null || accountCurrency == null || currency == null) {
          return null;
        }
        return l.captureErrorCurrencyNotSource(
            account, accountCurrency, currency);
      default:
        return null;
    }
  }

  String _failureText(AppLocalizations l, CaptureError? error) {
    if (error == null) return l.captureGenericError;
    final resetsAt = error.resetsAt;
    if (error.isQuotaExceeded && resetsAt != null) {
      return l.captureQuotaExceeded(_formatReset(resetsAt));
    }
    return error.message ?? l.captureGenericError;
  }

  String _formatReset(DateTime resetsAt) {
    final local = resetsAt.toLocal();
    final now = DateTime.now();
    final locale = Localizations.localeOf(context).toString();
    final sameDay =
        local.year == now.year && local.month == now.month && local.day == now.day;
    return sameDay
        ? DateFormat.jm(locale).format(local)
        : DateFormat.MMMd(locale).add_jm().format(local);
  }

  Future<void> _submit() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _busy || _capture != null || _queued) return;

    if (_clientRef == null || _clientRefText != text) {
      _clientRef = CaptureService.newClientRef();
      _clientRefText = text;
    }
    final clientRef = _clientRef!;
    final locale = Localizations.localeOf(context).languageCode;

    final result = await _request(
      (token) => _coordinator.submit(
        accessToken: token,
        text: text,
        clientRef: clientRef,
        locale: locale,
      ),
    );
    if (result == null) return;
    // The capture exists (or waits in the outbox under this client_ref) now;
    // sending the same text again is a new capture.
    _clientRef = null;
    _clientRefText = null;
    if (result['queued'] == true) {
      setState(() => _queued = true);
      return;
    }
    _apply(result['capture'] as Capture);
  }

  /// Refreshes the parse context, sends the outbox and lists the captures
  /// still waiting for a confirmation.
  Future<void> _syncAndLoadWaiting({bool force = false}) async {
    final token = await _accessToken();
    if (token == null || !mounted) return;
    if (force) {
      await _coordinator.flush(accessToken: token, force: true);
    } else {
      await _coordinator.sync(accessToken: token);
    }
    final waiting = await _coordinator.waiting(accessToken: token);
    if (mounted) setState(() => _waiting = waiting);
  }

  Future<void> _syncNow() async {
    if (_busy) return;
    setState(() => _busy = true);
    await _syncAndLoadWaiting(force: true);
    if (mounted) setState(() => _busy = false);
  }

  void _openWaiting(Capture capture) {
    if (_busy) return;
    setState(() {
      _waiting = _waiting.where((c) => c.id != capture.id).toList();
      _error = null;
    });
    _apply(capture);
  }

  Future<void> _answer(CaptureQuestion question, String text) async {
    final capture = _capture;
    final answer = text.trim();
    if (capture == null || answer.isEmpty || _busy) return;
    final result = await _request(
      (token) => _service.answer(
        accessToken: token,
        captureId: capture.id,
        questionId: question.id,
        text: answer,
      ),
    );
    if (result == null) return;
    _answerController.clear();
    _apply(result['capture'] as Capture);
  }

  Future<void> _confirm() async {
    final capture = _capture;
    if (capture == null || _busy) return;
    final result = await _request(
      (token) => _service.confirm(accessToken: token, captureId: capture.id),
    );
    if (result != null) _apply(result['capture'] as Capture);
  }

  Future<void> _retry() async {
    final capture = _capture;
    if (capture == null || _busy) return;
    final result = await _request(
      (token) => _service.retry(accessToken: token, captureId: capture.id),
    );
    if (result != null) _apply(result['capture'] as Capture);
  }

  /// Throws the capture away and goes back to the field, text kept, so it can
  /// be rephrased.
  Future<void> _discard() async {
    final capture = _capture;
    if (capture == null || _busy) return;
    final result = await _request(
      (token) => _service.discard(accessToken: token, captureId: capture.id),
    );
    if (result == null || !mounted) return;
    setState(() => _capture = null);
    _textFocus.requestFocus();
    unawaited(_syncAndLoadWaiting());
  }

  Future<void> _undo() async {
    final capture = _capture;
    if (capture == null || _busy) return;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final result = await _request(
      (token) => _service.undo(accessToken: token, captureId: capture.id),
    );
    if (result == null || !mounted) return;
    setState(() => _capture = null);
    _refreshAccounts();
    messenger?.showSnackBar(SnackBar(content: Text(l.captureUndone)));
  }

  void _logAnother() {
    setState(() {
      _capture = null;
      _queued = false;
      _error = null;
    });
    _textController.clear();
    _answerController.clear();
    _textFocus.requestFocus();
    unawaited(_syncAndLoadWaiting());
  }

  void _apply(Capture capture) {
    if (!mounted) return;
    _loadNames();
    setState(() => _capture = capture.isDiscarded ? null : capture);
    if (capture.isSaved) _refreshAccounts();
  }

  /// Account and category names the app already has, so operations can show
  /// them next to the server's summary. Missing providers (tests) are fine.
  void _loadNames() {
    try {
      final accounts = Provider.of<AccountsProvider>(context, listen: false);
      _accountNames = {for (final a in accounts.accounts) a.id: a.name};
    } on ProviderNotFoundException {
      _accountNames = const {};
    }
    try {
      final categories =
          Provider.of<CategoriesProvider>(context, listen: false);
      _categoryNames = {
        for (final c in categories.categories) c.id: c.displayName,
      };
    } on ProviderNotFoundException {
      _categoryNames = const {};
    }
  }

  /// Balances on the dashboard changed after a save or an undo.
  void _refreshAccounts() {
    final AccountsProvider accounts;
    try {
      accounts = Provider.of<AccountsProvider>(context, listen: false);
    } on ProviderNotFoundException {
      return;
    }
    unawaited(() async {
      final token = await _accessToken();
      if (token != null) {
        await accounts.refreshAfterMutation(accessToken: token);
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final capture = _capture;

    return Scaffold(
      appBar: AppBar(title: Text(l.captureTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            SureSpacing.xl,
            SureSpacing.lg,
            SureSpacing.xl,
            SureSpacing.huge,
          ),
          children: [
            _buildInput(l),
            if (_busy) ...[
              const SizedBox(height: SureSpacing.lg),
              const LinearProgressIndicator(),
              const SizedBox(height: SureSpacing.sm),
              Text(
                l.captureParsing,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: SureSpacing.lg),
              _Notice(
                icon: Icons.error_outline,
                color: SureColors.of(context).palette.destructive,
                text: _error!,
              ),
            ],
            if (capture != null) ...[
              const SizedBox(height: SureSpacing.xxxl),
              ..._buildCapture(l, capture),
            ],
            if (_queued) ...[
              const SizedBox(height: SureSpacing.xxxl),
              _buildQueued(l),
            ],
            ListenableBuilder(
              listenable: _coordinator,
              builder: (context, _) => _buildPending(l),
            ),
            if (capture == null && !_queued && _waiting.isNotEmpty)
              ..._buildWaiting(l),
          ],
        ),
      ),
    );
  }

  Widget _buildQueued(AppLocalizations l) {
    final palette = SureColors.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SureCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Notice(
                icon: Icons.cloud_off_outlined,
                color: palette.textSecondary,
                text: l.captureQueuedTitle,
                emphasized: true,
              ),
              const SizedBox(height: SureSpacing.md),
              Text(l.captureQueuedBody),
            ],
          ),
        ),
        const SizedBox(height: SureSpacing.lg),
        _actions([
          SureButton(
            label: l.captureLogAnother,
            leading: const Icon(Icons.add),
            onPressed: _busy ? null : _logAnother,
          ),
        ]),
      ],
    );
  }

  /// "2 waiting to sync" with a button that sends them now.
  Widget _buildPending(AppLocalizations l) {
    final count = _coordinator.pendingCount;
    if (count == 0) return const SizedBox.shrink();
    final palette = SureColors.of(context).palette;
    return Padding(
      padding: const EdgeInsets.only(top: SureSpacing.lg),
      child: Row(
        children: [
          Icon(Icons.cloud_upload_outlined,
              size: 18, color: palette.textSecondary),
          const SizedBox(width: SureSpacing.md),
          Expanded(
            child: Text(
              l.capturePendingCount(count),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: palette.textSecondary),
            ),
          ),
          TextButton(
            onPressed: _busy ? null : _syncNow,
            child: Text(l.captureSyncNow),
          ),
        ],
      ),
    );
  }

  /// Earlier captures that still need a confirmation; tap one to finish it.
  List<Widget> _buildWaiting(AppLocalizations l) {
    final textTheme = Theme.of(context).textTheme;
    final palette = SureColors.of(context).palette;
    return [
      const SizedBox(height: SureSpacing.xxxl),
      Text(l.captureWaitingTitle, style: textTheme.titleSmall),
      const SizedBox(height: SureSpacing.md),
      for (final capture in _waiting)
        Padding(
          padding: const EdgeInsets.only(bottom: SureSpacing.md),
          child: InkWell(
            onTap: _busy ? null : () => _openWaiting(capture),
            borderRadius: BorderRadius.circular(SureSpacing.md),
            child: SureCard(
              padding: const EdgeInsets.all(SureSpacing.lg),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _waitingLabel(capture),
                      style: textTheme.bodyMedium,
                    ),
                  ),
                  Icon(Icons.chevron_right, color: palette.textSecondary),
                ],
              ),
            ),
          ),
        ),
    ];
  }

  static String _waitingLabel(Capture capture) {
    final summaries = capture.operations
        .map((op) => op.summary)
        .whereType<String>()
        .where((s) => s.isNotEmpty);
    if (summaries.isNotEmpty) return summaries.join('; ');
    if (capture.questions.isNotEmpty) return capture.questions.first.text;
    return capture.speech ?? '';
  }

  Widget _buildInput(AppLocalizations l) {
    final editable = _capture == null && !_queued && !_busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SureTextField(
          controller: _textController,
          focusNode: _textFocus,
          label: l.captureInputLabel,
          hint: l.captureInputHint,
          autofocus: true,
          enabled: editable,
          minLines: 2,
          maxLines: 5,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.send,
          onFieldSubmitted: (_) => _submit(),
        ),
        if (_capture == null && !_queued) ...[
          const SizedBox(height: SureSpacing.lg),
          Align(
            alignment: Alignment.centerRight,
            child: SureButton(
              label: l.captureSend,
              leading: const Icon(Icons.send),
              onPressed: _busy ? null : _submit,
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildCapture(AppLocalizations l, Capture capture) {
    if (capture.isSaved) return [_buildSaved(l, capture)];
    if (capture.isFailed) return [_buildFailed(l, capture)];
    if (capture.needsInput && capture.questions.isNotEmpty) {
      return [
        ..._buildOperations(l, capture),
        _buildQuestion(l, capture.questions.first),
        const SizedBox(height: SureSpacing.lg),
        Align(
          alignment: Alignment.centerLeft,
          child: SureButton(
            label: l.captureDiscard,
            variant: SureButtonVariant.outline,
            onPressed: _busy ? null : _discard,
          ),
        ),
      ];
    }
    return [
      Text(l.captureDraftTitle, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: SureSpacing.md),
      if (capture.operations.isEmpty)
        Text(l.captureNoOperations)
      else
        ..._buildOperations(l, capture),
      const SizedBox(height: SureSpacing.lg),
      _actions([
        SureButton(
          label: l.captureDiscard,
          variant: SureButtonVariant.outline,
          onPressed: _busy ? null : _discard,
        ),
        SureButton(
          label: l.commonSave,
          leading: const Icon(Icons.check),
          onPressed:
              _busy || capture.operations.isEmpty || !capture.isDraft ? null : _confirm,
        ),
      ]),
    ];
  }

  List<Widget> _buildOperations(AppLocalizations l, Capture capture) {
    return [
      for (final op in capture.operations)
        Padding(
          padding: const EdgeInsets.only(bottom: SureSpacing.md),
          child: _OperationCard(
            operation: op,
            kindLabel: _kindLabel(l, op.kind),
            accountName: _accountLabel(op),
            categoryName:
                op.categoryId == null ? null : _categoryNames[op.categoryId],
          ),
        ),
    ];
  }

  String? _accountLabel(CaptureOperation op) {
    final from = op.accountId == null ? null : _accountNames[op.accountId];
    final to = op.toAccountId == null ? null : _accountNames[op.toAccountId];
    if (from != null && to != null) return '$from → $to';
    return from ?? to;
  }

  Widget _buildQuestion(AppLocalizations l, CaptureQuestion question) {
    final textTheme = Theme.of(context).textTheme;
    return SureCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(question.text, style: textTheme.titleSmall),
          if (question.options.isNotEmpty) ...[
            const SizedBox(height: SureSpacing.lg),
            Wrap(
              spacing: SureSpacing.md,
              runSpacing: SureSpacing.md,
              children: [
                for (final option in question.options)
                  SureChip(
                    label: option,
                    enabled: !_busy,
                    onSelected: (_) => _answer(question, option),
                  ),
              ],
            ),
          ],
          const SizedBox(height: SureSpacing.lg),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: SureTextField(
                  controller: _answerController,
                  hint: l.captureAnswerHint,
                  enabled: !_busy,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.send,
                  onFieldSubmitted: (value) => _answer(question, value),
                ),
              ),
              const SizedBox(width: SureSpacing.md),
              IconButton.filled(
                tooltip: l.captureAnswerSend,
                icon: const Icon(Icons.send),
                onPressed: _busy
                    ? null
                    : () => _answer(question, _answerController.text),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSaved(AppLocalizations l, Capture capture) {
    final palette = SureColors.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SureCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Notice(
                icon: Icons.check_circle,
                color: palette.success,
                text: capture.autoSaved
                    ? l.captureAutoSavedTitle
                    : l.captureSavedTitle,
                emphasized: true,
              ),
              if (capture.speech != null && capture.speech!.isNotEmpty) ...[
                const SizedBox(height: SureSpacing.md),
                Text(capture.speech!),
              ],
            ],
          ),
        ),
        const SizedBox(height: SureSpacing.lg),
        _actions([
          SureButton(
            label: l.commonUndo,
            variant: SureButtonVariant.outline,
            leading: const Icon(Icons.undo),
            onPressed: _busy ? null : _undo,
          ),
          SureButton(
            label: l.captureLogAnother,
            leading: const Icon(Icons.add),
            onPressed: _busy ? null : _logAnother,
          ),
        ]),
      ],
    );
  }

  Widget _buildFailed(AppLocalizations l, Capture capture) {
    final palette = SureColors.of(context).palette;
    final error = capture.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SureCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Notice(
                icon: Icons.error_outline,
                color: palette.destructive,
                text: l.captureFailedTitle,
                emphasized: true,
              ),
              const SizedBox(height: SureSpacing.md),
              Text(_failureText(l, error)),
            ],
          ),
        ),
        const SizedBox(height: SureSpacing.lg),
        _actions([
          SureButton(
            label: l.captureDiscard,
            variant: SureButtonVariant.outline,
            onPressed: _busy ? null : _discard,
          ),
          // Before the reset a retry would only fail on the quota again.
          if (error == null || !error.isQuotaExceeded)
            SureButton(
              label: l.commonTryAgain,
              leading: const Icon(Icons.refresh),
              onPressed: _busy ? null : _retry,
            ),
        ]),
      ],
    );
  }

  Widget _actions(List<Widget> buttons) {
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: SureSpacing.md,
      runSpacing: SureSpacing.md,
      children: buttons,
    );
  }

  static String _kindLabel(AppLocalizations l, String kind) {
    switch (kind) {
      case 'expense':
        return l.captureKindExpense;
      case 'income':
        return l.captureKindIncome;
      case 'transfer':
        return l.captureKindTransfer;
      case 'exchange':
        return l.captureKindExchange;
      case 'borrow':
        return l.captureKindBorrow;
      case 'lend':
        return l.captureKindLend;
      case 'repay_debt':
        return l.captureKindRepayDebt;
      case 'collect_debt':
        return l.captureKindCollectDebt;
      default:
        return kind;
    }
  }
}

/// One parsed operation: the server's summary, with kind, account, category,
/// person and date underneath and the amount on the right.
class _OperationCard extends StatelessWidget {
  const _OperationCard({
    required this.operation,
    required this.kindLabel,
    this.accountName,
    this.categoryName,
  });

  final CaptureOperation operation;
  final String kindLabel;
  final String? accountName;
  final String? categoryName;

  IconData get _icon {
    switch (operation.kind) {
      case 'expense':
        return Icons.arrow_downward;
      case 'income':
        return Icons.arrow_upward;
      case 'transfer':
        return Icons.swap_horiz;
      case 'exchange':
        return Icons.currency_exchange;
      default:
        return Icons.handshake_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = SureColors.of(context).palette;
    final textTheme = Theme.of(context).textTheme;
    final amount = [operation.amount, operation.currency]
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .join(' ');
    final summary = operation.summary;
    final title = (summary != null && summary.isNotEmpty)
        ? summary
        : [kindLabel, amount].where((s) => s.isNotEmpty).join(' ');
    final details = [
      kindLabel,
      accountName,
      categoryName,
      operation.counterpartyName,
      operation.date,
    ].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
    // On an exchange it says how the received amount was worked out (the
    // server may have estimated it from the rate table).
    final explanation = operation.explanation;
    final note = operation.kind == 'exchange' &&
            explanation != null &&
            explanation.isNotEmpty
        ? explanation
        : null;

    return SureCard(
      padding: const EdgeInsets.all(SureSpacing.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(_icon, size: 20, color: palette.textSecondary),
          const SizedBox(width: SureSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: textTheme.bodyLarge),
                if (details.isNotEmpty) ...[
                  const SizedBox(height: SureSpacing.xs),
                  Text(
                    details,
                    style: textTheme.bodySmall
                        ?.copyWith(color: palette.textSecondary),
                  ),
                ],
                if (note != null) ...[
                  const SizedBox(height: SureSpacing.xs),
                  Text(
                    note,
                    style: textTheme.bodySmall
                        ?.copyWith(color: palette.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (amount.isNotEmpty) ...[
            const SizedBox(width: SureSpacing.lg),
            Text(
              amount,
              style: textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.color,
    required this.text,
    this.emphasized = false,
  });

  final IconData icon;
  final Color color;
  final String text;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: SureSpacing.md),
        Expanded(
          child: Text(
            text,
            style: emphasized ? textTheme.titleSmall : textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }
}
