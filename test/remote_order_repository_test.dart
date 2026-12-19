import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:table_order/data/order_repository.dart';
import 'package:table_order/data/remote_order_repository.dart';
import 'package:table_order/models/order.dart';

const _orderJson = {
  'id': '11111111-2222-4333-8444-555555555555',
  'table': 5,
  'status': 'received',
  'total': 19000,
  'createdAt': '2026-12-18T12:00:00Z',
  'lines': [
    {'itemId': 'bibimbap', 'nameKo': '비빔밥', 'unitPrice': 9500, 'qty': 2},
  ],
};

RemoteOrderRepository _repo(MockClient client) => RemoteOrderRepository(
  supabase: SupabaseClient('https://example.supabase.co', 'anon'),
  client: client,
  apiBase: Uri.parse('https://app.example/'),
);

const _lines = [OrderLine(itemId: 'bibimbap', nameKo: '비빔밥', unitPrice: 9500, qty: 2)];

void main() {
  test('주문은 Node API로 보내고 가격은 보내지 않는다, 응답의 token을 기억한다', () async {
    late http.Request sent;
    final repo = _repo(
      MockClient((req) async {
        sent = req;
        return http.Response(
          jsonEncode({'order': _orderJson, 'orderToken': 'tok-1'}),
          201,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final order = await repo.submit(idempotencyKey: 'key-12345678', table: 5, lines: _lines);
    expect(sent.url.toString(), 'https://app.example/api/orders');
    final body = jsonDecode(sent.body) as Map<String, dynamic>;
    expect(body['items'], [
      {'itemId': 'bibimbap', 'qty': 2},
    ]);
    expect(sent.body.contains('9500'), isFalse);
    expect(order.total, 19000);
    expect(order.lines.single.nameKo, '비빔밥');
    expect(order.token, 'tok-1');
  });

  test('품절이면 OrderRejected(sold_out, 품절 id)', () async {
    final repo = _repo(
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': 'sold_out',
            'itemIds': ['bibimbap'],
          }),
          409,
        ),
      ),
    );
    expect(
      () => repo.submit(idempotencyKey: 'key-12345678', table: 5, lines: _lines),
      throwsA(
        isA<OrderRejected>().having((e) => e.reason, 'reason', 'sold_out').having((e) => e.itemIds, 'ids', [
          'bibimbap',
        ]),
      ),
    );
  });

  test('상태 조회는 id + X-Order-Token 헤더로, 실패하면 null', () async {
    final repo = _repo(
      MockClient((req) async {
        expect(req.url.queryParameters.containsKey('token'), isFalse); // URL에 비밀값 없음
        if (req.headers['x-order-token'] != 'tok-1') return http.Response('{}', 404);
        return http.Response(
          jsonEncode({
            'order': {..._orderJson, 'status': 'cooking'},
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final mine = Order.fromServer(_orderJson, token: 'tok-1');
    expect((await repo.refresh(mine))!.status, OrderStatus.cooking);
    expect(await repo.refresh(Order.fromServer(_orderJson, token: 'wrong')), isNull);
    expect(await repo.refresh(Order.fromServer(_orderJson)), isNull); // token 없는 주문
  });

  test('DB 조회 모양(snake_case)도 같은 Order로', () {
    final o = Order.fromServer({
      'id': 'a1b2c3d4-0000-4000-8000-000000000000',
      'table_no': 2,
      'status': 'served',
      'total': 2500,
      'created_at': '2026-12-18T03:00:00+00:00',
      'items': [
        {'menu_id': 'cola', 'name_ko': '콜라', 'unit_price': 2500, 'qty': 1},
      ],
    });
    expect(o.table, 2);
    expect(o.status, OrderStatus.served);
    expect(o.lines.single.itemId, 'cola');
    expect(o.createdAt.isUtc, isFalse); // 화면에는 기기 시간대로
  });

  test('상태 조회: 404(지워진 주문)는 null, 서버 오류는 예외 — 잠깐 실패와 "없어짐"을 구분', () async {
    final gone = _repo(MockClient((_) async => http.Response('{}', 404)));
    expect(await gone.refresh(Order.fromServer(_orderJson, token: 'tok-1')), isNull);
    final down = _repo(MockClient((_) async => http.Response('{}', 503)));
    expect(() => down.refresh(Order.fromServer(_orderJson, token: 'tok-1')), throwsException);
  });
}
