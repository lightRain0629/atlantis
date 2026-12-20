import 'package:flutter_test/flutter_test.dart';
import 'package:sure_mobile/providers/accounts_provider.dart';

const _settle = Duration(milliseconds: 40);

/// Records server fetches instead of making them.
class _CountingAccountsProvider extends AccountsProvider {
  _CountingAccountsProvider() : super(settleDelay: _settle);

  final forcedFetches = <String>[];

  @override
  Future<bool> fetchAccounts({
    required String accessToken,
    bool forceSync = false,
  }) async {
    if (forceSync) forcedFetches.add(accessToken);
    return true;
  }
}

Future<void> _wait([int times = 1]) => Future.delayed(_settle * times * 2);

void main() {
  test('reloads balances at once and again once the server has settled',
      () async {
    final provider = _CountingAccountsProvider();

    await provider.refreshAfterMutation(accessToken: 't');
    expect(provider.forcedFetches, ['t']);

    await _wait();
    expect(provider.forcedFetches, ['t', 't']);
  });

  test('changes close together share the second reload', () async {
    final provider = _CountingAccountsProvider();

    await provider.refreshAfterMutation(accessToken: 't');
    await provider.refreshAfterMutation(accessToken: 't');
    await _wait(2);

    expect(provider.forcedFetches, hasLength(3));
  });

  test('a disposed provider skips the second reload', () async {
    final provider = _CountingAccountsProvider();

    await provider.refreshAfterMutation(accessToken: 't');
    provider.dispose();
    await _wait();

    expect(provider.forcedFetches, ['t']);
  });
}
