import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sure_mobile/services/connectivity_service.dart';

void main() {
  test('any interface is a connection, including a VPN reported as other', () {
    expect(
        ConnectivityService.hasConnection([ConnectivityResult.other]), isTrue);
    expect(
        ConnectivityService.hasConnection([ConnectivityResult.wifi]), isTrue);
    expect(
      ConnectivityService.hasConnection(
          [ConnectivityResult.mobile, ConnectivityResult.vpn]),
      isTrue,
    );
  });

  test('none or nothing is no connection', () {
    expect(
        ConnectivityService.hasConnection([ConnectivityResult.none]), isFalse);
    expect(ConnectivityService.hasConnection([]), isFalse);
  });
}
