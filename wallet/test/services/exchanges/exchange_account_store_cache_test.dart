// ExchangeAccountStore.isConnected remembers its answer (each secure-storage
// read costs ~0.2 s on Android and the assistant asks on every question).
// Saving or removing keys must never leave a stale answer behind, also when
// a check runs while the keys are being written.

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_account_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = ExchangeAccountStore.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    store.clearTestOverrides();
  });

  test('keys saved after a "not connected" answer are seen', () async {
    expect(await store.isConnected('mexc'), isFalse);
    await store.saveCredentials('mexc', 'key', 'secret');
    expect(await store.isConnected('mexc'), isTrue);
  });

  test('the answer is remembered between checks', () async {
    await store.saveCredentials('binance', 'key', 'secret');
    expect(await store.isConnected('binance'), isTrue);
    // Changed behind the store's back: the remembered answer stays.
    FlutterSecureStorage.setMockInitialValues({});
    expect(await store.isConnected('binance'), isTrue);
  });

  test('a check made while keys are being saved is not remembered', () async {
    final saving = store.saveCredentials('gateio', 'key', 'secret');
    final during = store.isConnected('gateio');
    await Future.wait([saving, during]);
    expect(await store.isConnected('gateio'), isTrue);
  });

  test('disconnect is seen at once, also mid-check', () async {
    await store.saveCredentials('okx', 'key', 'secret', passphrase: 'p');
    expect(await store.isConnected('okx'), isTrue);
    final removing = store.disconnect('okx');
    final during = store.isConnected('okx');
    await Future.wait([removing, during]);
    expect(await store.isConnected('okx'), isFalse);
  });
}
