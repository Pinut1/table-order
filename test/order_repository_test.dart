import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:table_order/data/order_repository.dart';
import 'package:table_order/models/order.dart';

const _lines = [OrderLine(itemId: 'bibimbap', nameKo: '비빔밥', unitPrice: 9500, qty: 2)];

Future<LocalOrderRepository> _repo() async =>
    LocalOrderRepository(await SharedPreferences.getInstance(), latency: const Duration(milliseconds: 10));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('같은 키로 동시에 두 번 보내도 주문은 하나', () async {
    final repo = await _repo();
    final results = await Future.wait([
      repo.submit(idempotencyKey: 'k1', table: 3, lines: _lines),
      repo.submit(idempotencyKey: 'k1', table: 3, lines: _lines),
    ]);
    expect(results[0].id, results[1].id);
    expect((await repo.watch().first).length, 1);
  });

  test('다른 키면 다른 주문, 합계는 단가×수량', () async {
    final repo = await _repo();
    await repo.submit(idempotencyKey: 'a', table: 3, lines: _lines);
    final b = await repo.submit(idempotencyKey: 'b', table: 3, lines: _lines);
    expect(b.total, 19000);
    expect((await repo.watch().first).length, 2);
  });

  test('상태는 접수 → 조리 중 → 완료에서 멈춘다', () async {
    final repo = await _repo();
    final o = await repo.submit(idempotencyKey: 'a', table: 3, lines: _lines);
    Future<OrderStatus> status() async => (await repo.watch().first).single.status;
    await repo.advance(o.id);
    expect(await status(), OrderStatus.cooking);
    await repo.advance(o.id);
    await repo.advance(o.id);
    expect(await status(), OrderStatus.served);
  });

  test('앱을 다시 열어도 주문이 남아 있다', () async {
    final first = await _repo();
    await first.submit(idempotencyKey: 'a', table: 3, lines: _lines);
    final reopened = await _repo();
    final orders = await reopened.watch().first;
    expect(orders.single.lines.single.nameKo, '비빔밥');
  });

  test('빈 주문은 거절', () async {
    final repo = await _repo();
    expect(() => repo.submit(idempotencyKey: 'x', table: 3, lines: const []), throwsArgumentError);
  });

  test('저장된 값이 깨져 있어도 앱이 죽지 않고 빈 목록으로 시작', () async {
    SharedPreferences.setMockInitialValues({'orders.v1': '{not json'});
    final repo = await _repo();
    expect(await repo.watch().first, isEmpty);
    SharedPreferences.setMockInitialValues({'orders.v1': '[{"id":1}]'});
    expect(await (await _repo()).watch().first, isEmpty);
  });

  test('다른 키 주문 둘이 동시에 와도, 주문과 상태 변경이 겹쳐도 하나도 잃지 않는다', () async {
    final repo = await _repo();
    final first = await repo.submit(idempotencyKey: 'a', table: 3, lines: _lines);
    await Future.wait([
      repo.submit(idempotencyKey: 'b', table: 3, lines: _lines),
      repo.submit(idempotencyKey: 'c', table: 3, lines: _lines),
      repo.advance(first.id),
    ]);
    final orders = await repo.watch().first;
    expect(orders.map((o) => o.idempotencyKey).toSet(), {'a', 'b', 'c'});
    expect(orders.firstWhere((o) => o.id == first.id).status, OrderStatus.cooking);
    // 다시 열어도(디스크에서 읽어도) 셋 다 있다
    expect((await (await _repo()).watch().first).length, 3);
  });

  test('dispose 뒤에 끝난 저장은 예외 없이 무시된다', () async {
    final repo = await _repo();
    final pending = repo.submit(idempotencyKey: 'z', table: 3, lines: _lines);
    repo.dispose();
    await pending;
  });
}
