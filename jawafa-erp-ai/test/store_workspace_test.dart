import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jawafa_erp_ai/src/network/store_gateway.dart';
import 'package:jawafa_erp_ai/src/ui/store_workspace.dart';

void main() {
  testWidgets('opens an authenticated, branch-scoped report on a phone', (
    tester,
  ) async {
    const branch = '33333333-3333-4333-8333-333333333332';
    final claims = base64Url.encode(
      utf8.encode(jsonEncode({'sub': 'test-accountant'})),
    );
    final token = 'header.$claims.signature';
    final authorization = Completer<void>();
    var reportReads = 0;
    final gateway = StoreGateway(
      Uri.parse('https://erp.example.test'),
      '33333333-3333-4333-8333-333333333331',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/session/poll'))
          await authorization.future;
        final payload = switch (request.url.path) {
          '/v1/store/session/start' => {
            'userCode': 'JAWAFA-TEST',
            'handle': 'handle',
            'verificationUrl': 'https://identity.example.test/verify',
            'interval': 0,
          },
          '/v1/store/session/poll' => {
            'status': 'active',
            'accessToken': token,
          },
          '/v1/store/branches' => {
            'role': 'accountant',
            'items': [
              {'branch_id': branch, 'name': 'فرع الاختبار'},
            ],
          },
          '/v1/store/reports' => {
            'from': '2026-11-30',
            'to': '2026-11-30',
            'grossSalesFils': '1800',
            'refundsFils': '0',
            'netSalesFils': '1800',
            'paymentsFils': {'cash': '1000', 'card': '800', 'transfer': '0'},
            'purchasesFils': '600',
            'expensesFils': '200',
            'knownCostFils': '300',
            'grossProfitFils': '1500',
            'netResultFils': '1300',
            'costsComplete': true,
          },
          _ => throw StateError('unexpected request'),
        };
        if (request.url.path.endsWith('/reports')) {
          reportReads++;
          expect(request.headers['authorization'], 'Bearer $token');
          expect(request.headers['x-erp-branch-id'], branch);
        }
        return http.Response(
          jsonEncode(payload),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(gateway.close);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: StoreWorkspace(gateway: gateway, area: StoreArea.reports),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('تسجيل الدخول'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data == 'JAWAFA-TEST',
      ),
      findsOneWidget,
    );
    await tester.runAsync(() async {
      authorization.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    expect(find.text('فرع الاختبار'), findsOneWidget);
    expect(find.text('صافي المبيعات'), findsOneWidget);
    expect(find.text('1.800 د.أ'), findsWidgets);
    await tester.tap(find.text('الوضع النهاري'));
    await tester.pump();
    expect(find.text('الوضع الليلي'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('store_update')));
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(reportReads, 2);
    expect(find.textContaining('تم تحديث البيانات.'), findsOneWidget);
    expect(find.textContaining('تعذّر تأكيد إصدار البرنامج.'), findsOneWidget);
  });
}
