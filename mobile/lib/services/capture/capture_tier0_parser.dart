import '../../models/capture_context.dart';
import 'capture_device_tier.dart';
import 'capture_tier0_lexicon.dart';

/// Tier 0 of the capture parse ladder: plain rules plus the family's history,
/// no model. It handles one expense, one income, one transfer between two of
/// the person's own accounts named in the sentence, or one debt with a known
/// person and a clear direction, and returns null for anything else
/// (exchanges, new people, two amounts…), leaving it to the server.
///
/// The Swift copy (`ios/AtlantisCaptureCore/.../Tier0Parser.swift`) follows
/// the same steps; both run the shared vectors in
/// `test/fixtures/capture_tier0_cases.json`. Steps:
/// 1. Lowercase, `ё`→`е`, split into numbers, words and currency symbols.
/// 2. A debt cue (all its words present) → a debt, see [_debtResult].
///    Otherwise a block word or a known person's name → null.
/// 3. Account names (full, without the "(TMT)" part, cash aliases, a Turkmen
///    "-dan" ending) are taken out; more than two → null.
/// 4. Exactly one number left is the amount (`k`/`тыс` after it × 1000).
/// 5. Currency words anywhere (`m` only right after the amount) must agree,
///    and some account must hold that currency.
/// 6. Two accounts → a transfer, direction from from/to words.
/// 7. Otherwise a history name, then category names and keyword groups, give
///    the category; kind words must agree with it.
/// 8. Account: the named one, else history's (in the same currency), else the
///    everyday account for the currency.
/// Confidence is 0.9 at most; 0.8 without a currency word or with a guessed
/// kind; 0.7 without a category.
class CaptureTier0Parser {
  CaptureTier0Parser._();

  static const parserName = 'device:rules';
  static const maxConfidence = 0.9;
  static const _guessedConfidence = 0.8;
  static const _uncategorizedConfidence = 0.7;

  static final _tokenPattern =
      RegExp(r'[0-9]+(?:[.,][0-9]+)*|[\p{L}\p{M}]+|[$€₽₺]', unicode: true);
  static final _separator = RegExp(r'[.,]');
  static final _parenthetical = RegExp(r'\s*\(.*\)\s*$');
  static final _cashName = RegExp('cash|наличн|nagt');

  static final Map<String, String> _currencyWords = {
    for (final entry in CaptureTier0Lexicon.currencies.entries)
      for (final word in entry.value) word: entry.key,
  };
  static final _income = CaptureTier0Lexicon.incomeWords.toSet();
  static final _expense = CaptureTier0Lexicon.expenseWords.toSet();
  static final _transfer = CaptureTier0Lexicon.transferWords.toSet();
  static final _block = CaptureTier0Lexicon.blockWords.toSet();
  static final _from = CaptureTier0Lexicon.fromWords.toSet();
  static final _to = CaptureTier0Lexicon.toWords.toSet();
  static final _yesterday = CaptureTier0Lexicon.yesterdayWords.toSet();
  static final _multipliers = CaptureTier0Lexicon.multipliers.toSet();
  static final _debtNouns = CaptureTier0Lexicon.debtNouns.toSet();
  static final _meWords = CaptureTier0Lexicon.meWords.toSet();
  static final _selfWords = CaptureTier0Lexicon.selfWords.toSet();

  /// The same debt seen from the other person's side.
  static const _reversedDebt = {
    'borrow': 'lend',
    'lend': 'borrow',
    'repay_debt': 'collect_debt',
    'collect_debt': 'repay_debt',
  };
  static final _notNames = {
    ..._income,
    ..._expense,
    ..._from,
    ..._to,
    ..._yesterday,
    ..._multipliers,
    ...CaptureTier0Lexicon.fillerWords,
  };

  static DeviceParseResult? parse(
    String text,
    CaptureContext context, {
    required String today,
  }) {
    final tokens = _tokenize(text);
    if (tokens.isEmpty) return null;

    final cues = _debtCues(tokens);
    if (cues.isNotEmpty) return _debtResult(tokens, cues, context, today);
    if (tokens.any((t) => _block.contains(t.text))) return null;
    for (final person in context.counterparties) {
      for (final name in [person.name, ...person.aliases]) {
        final key = _keyTokens(name);
        if (key.isNotEmpty && _find(tokens, key, ignoreConsumed: true) >= 0) {
          return null;
        }
      }
    }

    final mentions = _accountMentions(tokens, context.accounts);
    if (mentions.length > 2) return null;

    final read = _readAmount(tokens, context);
    if (read == null) return null;
    final (amount, currency) = read;

    final free = tokens.where((t) => !t.consumed).map((t) => t.text).toList();
    final saysIncome = free.any(_income.contains);
    final saysExpense = free.any(_expense.contains);
    if (saysIncome && saysExpense) return null;
    final statedKind = saysIncome ? 'income' : (saysExpense ? 'expense' : null);
    final date =
        tokens.any((t) => _yesterday.contains(t.text)) ? _dayBefore(today) : today;

    if (mentions.length == 2) {
      return _transferResult(
        tokens: tokens,
        mentions: mentions,
        context: context,
        statedKind: statedKind,
        currency: currency,
        amount: amount,
        date: date,
      );
    }
    if (free.any(_transfer.contains)) return null;

    // Category: a history name first, then category names and keyword groups.
    final history = _historyMatch(tokens, context.history);
    if (history != null) {
      _consume(tokens, history.start, history.length);
      if (_historyMatch(tokens, context.history) != null) return null;
    }
    final categoryIds = <String>{
      if (history?.entry.categoryId != null) history!.entry.categoryId!,
    };
    final spans = <(int, int)>[];
    for (final category in context.categories) {
      final key = _keyTokens(category.name);
      if (key.isEmpty) continue;
      final start = _find(tokens, key);
      if (start < 0) continue;
      categoryIds.add(category.id);
      spans.add((start, key.length));
    }
    final groupKinds = <String>{};
    for (final group in CaptureTier0Lexicon.groups) {
      final hits = [
        for (var i = 0; i < tokens.length; i++)
          if (!tokens[i].consumed && group.words.contains(tokens[i].text)) i,
      ];
      if (hits.isEmpty) continue;
      groupKinds.add(group.kind);
      final category = _categoryForGroup(group, context.categories);
      if (category != null) categoryIds.add(category.id);
      for (final i in hits) {
        spans.add((i, 1));
      }
    }
    for (final (start, length) in spans) {
      _consume(tokens, start, length);
    }
    if (categoryIds.length > 1 || groupKinds.length > 1) return null;
    final categoryId = categoryIds.isEmpty ? null : categoryIds.first;
    final categoryHistory = categoryId == null
        ? null
        : _firstWhere(context.history, (h) => h.categoryId == categoryId);

    final hintedKind = history?.entry.kind ??
        (groupKinds.isNotEmpty ? groupKinds.first : categoryHistory?.kind);
    if (statedKind != null && hintedKind != null && statedKind != hintedKind) {
      return null;
    }
    final kind = statedKind ?? hintedKind ?? 'expense';
    if (kind != 'expense' && kind != 'income') return null;
    final kindGuessed = statedKind == null && hintedKind == null;

    final CaptureContextAccount account;
    final String opCurrency;
    final bool currencyKnown;
    if (mentions.length == 1) {
      final named = _resolve(mentions.single, currency);
      if (named == null) return null;
      account = named;
      opCurrency = currency ?? named.currency;
      currencyKnown = true;
    } else {
      final hintedId = history?.entry.accountId ?? categoryHistory?.accountId;
      final hinted = hintedId == null
          ? null
          : _firstWhere(context.accounts, (a) => a.id == hintedId);
      final resolvedCurrency =
          currency ?? hinted?.currency ?? context.familyCurrency;
      if (resolvedCurrency == null) return null;
      final picked = hinted != null && hinted.currency == resolvedCurrency
          ? hinted
          : _everyday(context.accounts, resolvedCurrency);
      if (picked == null) return null;
      account = picked;
      opCurrency = resolvedCurrency;
      currencyKnown = currency != null;
    }

    var confidence = maxConfidence;
    if (!currencyKnown || kindGuessed) confidence = _guessedConfidence;
    if (categoryId == null) confidence = _uncategorizedConfidence;

    final categoryName = categoryId == null
        ? null
        : _firstWhere(context.categories, (c) => c.id == categoryId)?.name;
    final name = history?.entry.name ?? categoryName ?? _leftoverName(tokens);

    return _result({
      'kind': kind,
      'amount': amount,
      'currency': opCurrency,
      'account_id': account.id,
      if (categoryId != null) 'category_id': categoryId,
      if (name != null) 'name': name,
      'date': date,
      'confidence': confidence,
    });
  }

  static DeviceParseResult? _transferResult({
    required List<_Token> tokens,
    required List<_Mention> mentions,
    required CaptureContext context,
    required String? statedKind,
    required String? currency,
    required String amount,
    required String date,
  }) {
    if (statedKind != null) return null;
    if (_historyMatch(tokens, context.history) != null) return null;
    if (context.categories.any((c) {
      final key = _keyTokens(c.name);
      return key.isNotEmpty && _find(tokens, key) >= 0;
    })) {
      return null;
    }
    if (tokens.any((t) =>
        !t.consumed &&
        CaptureTier0Lexicon.groups.any((g) => g.words.contains(t.text)))) {
      return null;
    }

    final a = mentions[0];
    final b = mentions[1];
    final _Mention source;
    final _Mention destination;
    if (a.marker == _Marker.from && b.marker != _Marker.from) {
      (source, destination) = (a, b);
    } else if (b.marker == _Marker.from && a.marker != _Marker.from) {
      (source, destination) = (b, a);
    } else if (a.marker == _Marker.to && b.marker != _Marker.to) {
      (source, destination) = (b, a);
    } else if (b.marker == _Marker.to && a.marker != _Marker.to) {
      (source, destination) = (a, b);
    } else {
      return null;
    }

    var from = _resolve(source, currency);
    var to = _resolve(destination, currency);
    if (currency == null) {
      if (from != null && to == null) to = _resolve(destination, from.currency);
      if (to != null && from == null) from = _resolve(source, to.currency);
    }
    if (from == null || to == null) return null;
    if (from.id == to.id || from.currency != to.currency) return null;

    return _result({
      'kind': 'transfer',
      'amount': amount,
      'currency': from.currency,
      'account_id': from.id,
      'to_account_id': to.id,
      'date': date,
      'confidence': maxConfidence,
    });
  }

  /// The one amount ("25", `k` after it × 1000) and the currency the words
  /// say, which some account must hold, taking their tokens.
  static (String, String?)? _readAmount(
    List<_Token> tokens,
    CaptureContext context,
  ) {
    final numbers = [
      for (var i = 0; i < tokens.length; i++)
        if (tokens[i].isNumber && !tokens[i].consumed) i,
    ];
    if (numbers.length != 1) return null;
    final amountIndex = numbers.single;
    var amount = _parseNumber(tokens[amountIndex].text);
    if (amount == null) return null;
    tokens[amountIndex].consumed = true;
    var amountEnd = amountIndex;
    if (amountIndex + 1 < tokens.length &&
        !tokens[amountIndex + 1].consumed &&
        _multipliers.contains(tokens[amountIndex + 1].text)) {
      amount = _times1000(amount);
      amountEnd = amountIndex + 1;
      tokens[amountEnd].consumed = true;
    }
    if (!_isPositive(amount) || _fractionDigits(amount) > 4) return null;

    final codes = <String>{};
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (token.consumed) continue;
      final code = _currencyWords[token.text] ??
          (i == amountEnd + 1
              ? CaptureTier0Lexicon.adjacentCurrencies[token.text]
              : null);
      if (code == null) continue;
      codes.add(code);
      token.consumed = true;
    }
    if (codes.length > 1) return null;
    final currency = codes.isEmpty ? null : codes.first;
    if (currency != null &&
        !context.accounts.any((a) => a.currency == currency)) {
      return null;
    }
    return (amount, currency);
  }

  static DeviceParseResult _result(Map<String, dynamic> operation) {
    return DeviceParseResult(
      parser: parserName,
      confidence: operation['confidence'] as double,
      operations: [operation],
    );
  }

  // Tokens

  static List<_Token> _tokenize(String text) {
    final normalized = text.toLowerCase().replaceAll('ё', 'е');
    return _tokenPattern.allMatches(normalized).map((m) {
      final value = m.group(0)!;
      final first = value.codeUnitAt(0);
      return _Token(value, isNumber: first >= 0x30 && first <= 0x39);
    }).toList();
  }

  /// The words of a name, as they'd appear in a sentence (numbers left out).
  static List<String> _keyTokens(String name) {
    return _tokenize(name)
        .where((t) => !t.isNumber)
        .map((t) => t.text)
        .toList();
  }

  /// Where [key] starts among the tokens not taken yet, or -1.
  static int _find(
    List<_Token> tokens,
    List<String> key, {
    bool ignoreConsumed = false,
  }) {
    for (var i = 0; i + key.length <= tokens.length; i++) {
      if (_matchesAt(tokens, i, key, ignoreConsumed: ignoreConsumed)) return i;
    }
    return -1;
  }

  static bool _matchesAt(
    List<_Token> tokens,
    int start,
    List<String> key, {
    bool ignoreConsumed = false,
  }) {
    if (start + key.length > tokens.length) return false;
    for (var j = 0; j < key.length; j++) {
      final token = tokens[start + j];
      if ((!ignoreConsumed && token.consumed) || token.text != key[j]) {
        return false;
      }
    }
    return true;
  }

  static void _consume(List<_Token> tokens, int start, int length) {
    for (var i = start; i < start + length; i++) {
      tokens[i].consumed = true;
    }
  }

  // Accounts

  static List<_Mention> _accountMentions(
    List<_Token> tokens,
    List<CaptureContextAccount> accounts,
  ) {
    final keys = <(List<String>, CaptureContextAccount)>[];
    for (final account in accounts) {
      final full = _keyTokens(account.name);
      if (full.isNotEmpty) keys.add((full, account));
      final base = _keyTokens(account.name.replaceFirst(_parenthetical, ''));
      if (base.isNotEmpty && base.join(' ') != full.join(' ')) {
        keys.add((base, account));
      }
      if (_cashName.hasMatch(account.name.toLowerCase())) {
        for (final alias in CaptureTier0Lexicon.cashAliases) {
          keys.add(([alias], account));
        }
      }
    }

    final mentions = <_Mention>[];
    var i = 0;
    while (i < tokens.length) {
      var length = 0;
      var candidates = <CaptureContextAccount>[];
      _Marker? marker;
      for (final (key, account) in keys) {
        if (key.length < length || !_matchesAt(tokens, i, key)) continue;
        if (key.length > length) {
          length = key.length;
          candidates = [account];
        } else if (!candidates.contains(account)) {
          candidates.add(account);
        }
      }
      if (length == 0 && !tokens[i].isNumber && !tokens[i].consumed) {
        final word = tokens[i].text;
        for (final suffix in CaptureTier0Lexicon.ablativeSuffixes) {
          if (word.length <= suffix.length + 1 || !word.endsWith(suffix)) {
            continue;
          }
          final stem = word.substring(0, word.length - suffix.length);
          for (final (key, account) in keys) {
            if (key.length == 1 &&
                key.first == stem &&
                !candidates.contains(account)) {
              candidates.add(account);
            }
          }
          if (candidates.isNotEmpty) {
            length = 1;
            marker = _Marker.from;
            break;
          }
        }
      }
      if (length == 0) {
        i++;
        continue;
      }
      if (marker == null && i > 0) {
        final previous = tokens[i - 1].text;
        if (_from.contains(previous)) {
          marker = _Marker.from;
        } else if (_to.contains(previous)) {
          marker = _Marker.to;
        }
      }
      mentions.add(_Mention(candidates, marker));
      _consume(tokens, i, length);
      i += length;
    }
    return mentions;
  }

  /// The one account the mention can mean in [currency] (any when null).
  static CaptureContextAccount? _resolve(_Mention mention, String? currency) {
    final candidates = currency == null
        ? mention.candidates
        : mention.candidates.where((a) => a.currency == currency).toList();
    return candidates.length == 1 ? candidates.first : null;
  }

  static CaptureContextAccount? _everyday(
    List<CaptureContextAccount> accounts,
    String currency,
  ) {
    return _firstWhere(accounts, (a) => a.everyday && a.currency == currency);
  }

  // Categories

  static _HistoryMatch? _historyMatch(
    List<_Token> tokens,
    List<CaptureContextHistory> history,
  ) {
    _HistoryMatch? best;
    for (final entry in history) {
      final key = _keyTokens(entry.name);
      if (key.isEmpty || (best != null && key.length <= best.length)) continue;
      final start = _find(tokens, key);
      if (start >= 0) best = _HistoryMatch(entry, start, key.length);
    }
    return best;
  }

  static CaptureContextCategory? _categoryForGroup(
    CaptureTier0Group group,
    List<CaptureContextCategory> categories,
  ) {
    for (final name in group.names) {
      for (final category in categories) {
        if (_keyTokens(category.name).join(' ') == name) return category;
      }
    }
    return null;
  }

  static String? _leftoverName(List<_Token> tokens) {
    final words = tokens
        .where((t) =>
            !t.consumed &&
            !t.isNumber &&
            !_currencyWords.containsKey(t.text) &&
            !_notNames.contains(t.text))
        .map((t) => t.text)
        .toList();
    if (words.isEmpty) return null;
    final name = words.join(' ');
    return name[0].toUpperCase() + name.substring(1);
  }

  // Debts

  /// One debt with one known person: the cue gives the kind, the rest is
  /// read as for spending. Anything else a debt sentence says (another block
  /// word, spending or income words) leaves it to the server.
  static DeviceParseResult? _debtResult(
    List<_Token> tokens,
    List<CaptureTier0DebtCue> cues,
    CaptureContext context,
    String today,
  ) {
    final people = _people(tokens, context.counterparties);
    if (people.isEmpty || people.any((p) => p.name != people.first.name)) {
      return null;
    }
    final direction = _debtDirection(tokens, cues, people);
    if (direction == null) return null;
    final (kind, cue) = direction;
    final allowed = {...cue.words, ..._debtNouns};
    if (tokens.any((t) =>
        (_block.contains(t.text) ||
            _income.contains(t.text) ||
            _expense.contains(t.text) ||
            _transfer.contains(t.text)) &&
        !allowed.contains(t.text))) {
      return null;
    }
    for (final match in people) {
      _consume(tokens, match.start, match.length);
    }

    final mentions = _accountMentions(tokens, context.accounts);
    if (mentions.length > 1) return null;
    final read = _readAmount(tokens, context);
    if (read == null) return null;
    final (amount, saidCurrency) = read;
    final CaptureContextAccount account;
    final String currency;
    if (mentions.isNotEmpty) {
      final named = _resolve(mentions.single, saidCurrency);
      if (named == null) return null;
      account = named;
      currency = saidCurrency ?? named.currency;
    } else {
      final resolved = saidCurrency ?? context.familyCurrency;
      if (resolved == null) return null;
      final picked = _everyday(context.accounts, resolved);
      if (picked == null) return null;
      account = picked;
      currency = resolved;
    }
    final currencyKnown = saidCurrency != null || mentions.isNotEmpty;
    final date =
        tokens.any((t) => _yesterday.contains(t.text)) ? _dayBefore(today) : today;

    return _result({
      'kind': kind,
      'amount': amount,
      'currency': currency,
      'account_id': account.id,
      'date': date,
      'confidence': currencyKnown ? maxConfidence : _guessedConfidence,
      'counterparty': {'id': null, 'name': people.first.name},
    });
  }

  /// The debt cues whose words all appear.
  static List<CaptureTier0DebtCue> _debtCues(List<_Token> tokens) {
    final words = tokens.map((t) => t.text).toSet();
    return [
      for (final cue in CaptureTier0Lexicon.debtCues)
        if (cue.words.every(words.contains)) cue,
    ];
  }

  /// The kind the longest cue says, as seen by the writer. The writer is the
  /// one acting unless "me" is the one paid or lent to, or a known person is
  /// named as is before the verb ("Batyr lent 100"): then it's reversed.
  /// Null when the longest cues disagree, or when nothing says who acted
  /// (no "I", the verb not first and no known person).
  static (String, CaptureTier0DebtCue)? _debtDirection(
    List<_Token> tokens,
    List<CaptureTier0DebtCue> cues,
    List<_PersonMatch> people,
  ) {
    final longest =
        cues.map((c) => c.words.length).reduce((a, b) => a > b ? a : b);
    final top = cues.where((c) => c.words.length == longest).toList();
    final cue = top.first;
    if (top.any((c) => c.kind != cue.kind)) return null;
    if (cue.fixed) return (cue.kind, cue);
    final verb = tokens.indexWhere((t) => cue.words.contains(t.text));

    final writerReceives = tokens.any((t) => _meWords.contains(t.text)) ||
        people.any((p) => p.exact && p.start < verb);
    final reversed = _reversedDebt[cue.kind];
    if (writerReceives && reversed != null) return (reversed, cue);
    final writerActs = verb == 0 ||
        tokens.any((t) => _selfWords.contains(t.text)) ||
        people.isNotEmpty;
    return writerActs ? (cue.kind, cue) : null;
  }

  /// Known people the words name; the last word of a name may carry a case
  /// ending of up to three letters ("Batyrdan", "Батыру", "Merdana").
  static List<_PersonMatch> _people(
    List<_Token> tokens,
    List<CaptureContextCounterparty> counterparties,
  ) {
    final matches = <_PersonMatch>[];
    for (final person in counterparties) {
      for (final spelling in [person.name, ...person.aliases]) {
        final key = _keyTokens(spelling);
        if (key.isEmpty) continue;
        final last = key.last;
        for (var i = 0; i + key.length <= tokens.length; i++) {
          final word = tokens[i + key.length - 1].text;
          final exact = word == last;
          final inflected = last.length >= 3 &&
              word.startsWith(last) &&
              word.length - last.length <= 3;
          var head = true;
          for (var j = 0; j < key.length - 1; j++) {
            if (tokens[i + j].text != key[j]) head = false;
          }
          if ((exact || inflected) && head) {
            matches.add(_PersonMatch(person.name, i, key.length, exact: exact));
          }
        }
      }
    }
    return matches;
  }

  // Numbers and dates

  /// A canonical positive decimal string ("1000", "25.5"), or null.
  static String? _parseNumber(String raw) {
    final groups = raw.split(_separator);
    final separators =
        _separator.allMatches(raw).map((m) => m.group(0)!).toList();
    if (separators.isEmpty) return _canonical(raw, '');

    final last = groups.last;
    final head = groups.sublist(0, groups.length - 1);
    if (last.length == 3 &&
        separators.toSet().length == 1 &&
        _isGrouping(groups)) {
      return _canonical(groups.join(), '');
    }
    if (separators.length == 1 && last.length <= 4) {
      return _canonical(groups.first, last);
    }
    final leading = separators.sublist(0, separators.length - 1).toSet();
    if (last.length <= 4 &&
        leading.length == 1 &&
        !leading.contains(separators.last) &&
        _isGrouping(head)) {
      return _canonical(head.join(), last);
    }
    return null;
  }

  /// "1,000,000": a non-zero first group of 1–3 digits, then groups of 3.
  static bool _isGrouping(List<String> groups) {
    final first = groups.first;
    return first.isNotEmpty &&
        first.length <= 3 &&
        first.replaceAll('0', '').isNotEmpty &&
        groups.skip(1).every((g) => g.length == 3);
  }

  static String _canonical(String integer, String fraction) {
    var whole = integer.replaceFirst(RegExp(r'^0+'), '');
    if (whole.isEmpty) whole = '0';
    final decimals = fraction.replaceFirst(RegExp(r'0+$'), '');
    return decimals.isEmpty ? whole : '$whole.$decimals';
  }

  static String _times1000(String value) {
    final parts = value.split('.');
    final whole = parts.first;
    final fraction = parts.length > 1 ? parts[1] : '';
    if (fraction.length >= 3) {
      return _canonical(whole + fraction.substring(0, 3), fraction.substring(3));
    }
    return _canonical(whole + fraction.padRight(3, '0'), '');
  }

  static bool _isPositive(String value) =>
      value.replaceAll(RegExp(r'[0.]'), '').isNotEmpty;

  static int _fractionDigits(String value) {
    final dot = value.indexOf('.');
    return dot < 0 ? 0 : value.length - dot - 1;
  }

  static String _dayBefore(String day) {
    final parts = day.split('-');
    if (parts.length != 3) return day;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final date = int.tryParse(parts[2]);
    if (year == null || month == null || date == null) return day;
    final previous =
        DateTime.utc(year, month, date).subtract(const Duration(days: 1));
    String two(int n) => n.toString().padLeft(2, '0');
    return '${previous.year.toString().padLeft(4, '0')}-'
        '${two(previous.month)}-${two(previous.day)}';
  }

  static T? _firstWhere<T>(Iterable<T> items, bool Function(T) test) {
    for (final item in items) {
      if (test(item)) return item;
    }
    return null;
  }
}

class _Token {
  _Token(this.text, {required this.isNumber});

  final String text;
  final bool isNumber;

  /// Taken by an account, the amount, a currency or a category.
  bool consumed = false;
}

enum _Marker { from, to }

class _Mention {
  _Mention(this.candidates, this.marker);

  final List<CaptureContextAccount> candidates;
  final _Marker? marker;
}

class _HistoryMatch {
  _HistoryMatch(this.entry, this.start, this.length);

  final CaptureContextHistory entry;
  final int start;
  final int length;
}

class _PersonMatch {
  _PersonMatch(this.name, this.start, this.length, {required this.exact});

  /// The person's own name, not the spelling in the sentence.
  final String name;
  final int start;
  final int length;

  /// Written as is, without a case ending ("Batyr", not "Batyrdan").
  final bool exact;
}
