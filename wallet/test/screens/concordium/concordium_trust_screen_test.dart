import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/screens/concordium/concordium_trust_screen.dart';
import 'package:ibiti_guardian/services/concordium/agent_payment_policy.dart';
import 'package:ibiti_guardian/services/concordium/concordium_bridge.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The «Concordium Trust» screen renders on a narrow phone, shows the
/// offline state, and shows a failed badge check as «Do not trust».
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final status = {
    'network': 'Concordium testnet',
    'guardian': {
      'badge': 'JyP9UYjXwJwQ4Zd3rRsYy',
      'verdict': {
        'badge': 'JyP9UYjXwJwQ4Zd3rRsYy',
        'ok': true,
        'checks': {'trustedRegistry': true, 'active': true, 'sameUrl': true, 'sameBytes': true, 'sameOwner': true},
        'issues': [],
      },
    },
    'oracle': {'badge': 'JyP9UZq1sLSKtgrt5NhHA', 'price': '1000000'},
    'agentWallet': {
      'address': '3ge8aTavLmgrzsnpszX92mEGx8ycwkaGSjuondrJM26Pu8acWp',
      'balanceMicroCcd': null,
      'url': 'https://ccdexplorer.io/testnet/account/3ge8a',
    },
    'owner': {
      'address': '4n9fxhXWVdpkb8Z5YbASnoLSuyN4fgJxrHz3gui5kZP9vd71i1',
      'proof': {
        'verified': true,
        'statements': ['age >= 18', 'nationality not in a sanctions list'],
        'at': '2026-11-30T00:30:11.248Z',
        'pinned': {'recordUrl': 'https://r', 'sha256': 'ab', 'tx': 'https://t'},
      },
    },
    'audit': {
      'entries': 3,
      'intact': true,
      'lastAnchor': {'seq': 2, 'head': 'ab', 'tx': 'cd', 'url': 'https://a', 'ts': '2026-11-30T00:07:43Z'},
    },
  };
  final audit = {
    'entries': [
      {'seq': 0, 'ts': '2026-11-30T00:01:00Z', 'type': 'badge_check', 'details': {'counterparty': 'JyP9UZq1sLSKtgrt5NhHA', 'ok': true}, 'hash': 'a'},
      {'seq': 1, 'ts': '2026-11-30T00:02:00Z', 'type': 'payment', 'details': {'amountMicroCcd': '1000000', 'service': 'risk-reading'}, 'hash': 'b'},
      {'seq': 2, 'ts': '2026-11-30T00:03:00Z', 'type': 'payment_refused', 'details': {'reason': 'daily limit reached'}, 'hash': 'c'},
    ],
    'anchors': [],
    'intact': true,
  };

  http.Response json(Object body, [int code = 200]) => http.Response(jsonEncode(body), code,
      headers: const {'content-type': 'application/json; charset=utf-8'});

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AgentPaymentPolicy.instance.resetForTest();
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360 * 3, 780 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: ConcordiumTrustScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('renders every section on a 360 dp phone', (tester) async {
    ConcordiumBridge.instance.client = MockClient((req) async {
      if (req.url.path == '/status') return json(status);
      if (req.url.path == '/audit') return json(audit);
      return json({'error': 'unexpected'}, 404);
    });
    await pumpScreen(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Guardian agent'), findsOneWidget);
    expect(find.text('Verified'), findsOneWidget);
    expect(find.text('—'), findsOneWidget, reason: 'unknown balance shows a dash, not 0 CCD');

    final list = find.byType(Scrollable).first;
    for (final title in ['Owner proof', 'Wallet address on EVM chains', 'Agent payment limits', 'Check another agent', 'IBITI Risk Oracle', 'Audit log']) {
      await tester.scrollUntilVisible(find.text(title), 300, scrollable: list);
      expect(find.text(title), findsOneWidget);
      expect(tester.takeException(), isNull);
      if (title == 'Owner proof') {
        await tester.scrollUntilVisible(find.text('Owner is 18 or older'), 200, scrollable: list);
      }
      if (title == 'Agent payment limits') {
        await tester.scrollUntilVisible(find.text('2 CCD'), 200, scrollable: list);
      }
      expect(find.textContaining('{seq}'), findsNothing);
    }
    await tester.scrollUntilVisible(find.textContaining('Refused: daily limit reached'), 300, scrollable: list);
    expect(find.textContaining('entry #2'), findsOneWidget);
  });

  testWidgets('shows the offline state when the bridge is not reachable', (tester) async {
    ConcordiumBridge.instance.client = MockClient((_) async => throw http.ClientException('refused'));
    await pumpScreen(tester);
    expect(find.text('Bridge not reachable'), findsOneWidget);
    expect(find.textContaining('adb reverse'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed badge check reads «Do not trust»', (tester) async {
    ConcordiumBridge.instance.client = MockClient((req) async {
      if (req.url.path == '/status') return json(status);
      if (req.url.path == '/audit') return json(audit);
      if (req.url.path == '/badge/check') {
        return json({
          'badge': 'Fake',
          'ok': false,
          'checks': {'trustedRegistry': false, 'active': false, 'sameUrl': false, 'sameBytes': false, 'sameOwner': false},
          'issues': ['not a CIS-8004 badge'],
        });
      }
      return json({}, 404);
    });
    await pumpScreen(tester);
    final list = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.byType(TextField), 300, scrollable: list);
    await tester.enterText(find.byType(TextField), 'Fake');
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Check'));
    await tester.tap(find.widgetWithText(FilledButton, 'Check'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.scrollUntilVisible(find.text('Do not trust'), 200, scrollable: list);
    expect(find.text('Do not trust'), findsOneWidget);
    expect(find.textContaining('not a CIS-8004 badge'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
