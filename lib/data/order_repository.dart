import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/order.dart';

/// 주문 저장소. 데모는 기기 안(LocalOrderRepository)에 저장하고,
/// 실서비스라면 같은 인터페이스로 서버(Supabase 등) 구현을 끼운다.
abstract class OrderRepository {
  Stream<List<Order>> watch();

  /// 같은 [idempotencyKey]로 두 번 들어오면 새 주문을 만들지 않고 처음 주문을 돌려준다
  /// (버튼 연타·네트워크 재시도로 주문이 두 번 들어가는 것 방지).
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines});

  /// 접수 → 조리 중 → 완료 순서로만 넘어간다.
  Future<void> advance(String orderId);

  Future<void> clear();

  /// 손님이 자기 주문의 지금 상태를 다시 읽는다 (서버 주문이면 token으로).
  /// null = 주문이 없어짐(지워짐). 예외 = 잠깐 실패(다음에 다시).
  Future<Order?> refresh(Order mine);

  /// 사장님 화면을 볼 수 있는지 (로컬 데모는 항상 true, 서버 모드는 로그인해야 true)
  Stream<bool> ownerSignedIn();

  Future<void> signInDemoOwner();

  Future<void> signOut();
}

/// 사장님 로그인이 만료·취소됨 (공개 데모라 누군가 전체 로그아웃을 했을 수도 있다) → 다시 로그인
class OwnerSessionExpired implements Exception {
  const OwnerSessionExpired();
}

/// 서버가 주문을 거절한 이유 (품절·같은 키 다른 내용·모르는 메뉴)
class OrderRejected implements Exception {
  const OrderRejected(this.reason, [this.itemIds = const []]);
  final String reason;
  final List<String> itemIds;
  @override
  String toString() => 'OrderRejected($reason, $itemIds)';
}

class LocalOrderRepository implements OrderRepository {
  LocalOrderRepository(this._prefs, {Duration latency = const Duration(milliseconds: 400)}) : _latency = latency {
    final raw = _prefs.getString(_key);
    if (raw == null) return;
    // 저장된 값이 깨졌거나 예전 형식이면 앱이 켜지지도 않는 것보다 빈 목록으로 시작하는 게 낫다
    try {
      _orders.addAll([for (final o in jsonDecode(raw) as List) Order.fromJson(o as Map<String, dynamic>)]);
    } catch (e) {
      debugPrint('[orders] stored data unreadable, starting empty: $e');
      _orders.clear();
    }
  }

  static const _key = 'orders.v1';
  final SharedPreferences _prefs;
  final Duration _latency; // 네트워크가 있는 것처럼 약간 기다려서 "주문 중" 상태와 연타를 재현
  final List<Order> _orders = [];
  final _changes = StreamController<List<Order>>.broadcast();
  final _uuid = const Uuid();

  List<Order> get _snapshot => List.unmodifiable(_orders.reversed);

  @override
  Stream<List<Order>> watch() async* {
    yield _snapshot;
    yield* _changes.stream;
  }

  // 같은 키로 처리 중인 요청이 있으면 그 결과를 같이 기다린다.
  // (저장이 끝나기 전에 두 번째 요청이 중복 검사를 통과해 주문이 2건 생기는 것 방지)
  final _inFlight = <String, Future<Order>>{};

  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) {
    if (lines.isEmpty) throw ArgumentError('empty order');
    final pending = _inFlight[idempotencyKey];
    if (pending != null) return pending;
    final future = _submit(idempotencyKey, table, lines);
    _inFlight[idempotencyKey] = future;
    return future.whenComplete(() => _inFlight.remove(idempotencyKey));
  }

  Future<Order> _submit(String idempotencyKey, int table, List<OrderLine> lines) async {
    await Future<void>.delayed(_latency);
    for (final o in _orders) {
      if (o.idempotencyKey == idempotencyKey) return o;
    }
    final order = Order(
      id: _uuid.v4(),
      idempotencyKey: idempotencyKey,
      table: table,
      lines: lines,
      createdAt: DateTime.now(),
      status: OrderStatus.received,
    );
    Order? existing;
    await _commitWith((current) {
      // 줄을 선 사이에 같은 키 주문이 저장됐을 수 있으니 저장 직전에 한 번 더 확인
      for (final o in current) {
        if (o.idempotencyKey == idempotencyKey) {
          existing = o;
          return current;
        }
      }
      return [...current, order];
    });
    return existing ?? order;
  }

  @override
  Future<void> advance(String orderId) => _commitWith((current) {
    final i = current.indexWhere((o) => o.id == orderId);
    if (i < 0) return current;
    final next = switch (current[i].status) {
      OrderStatus.received => OrderStatus.cooking,
      OrderStatus.cooking => OrderStatus.served,
      OrderStatus.served => null,
    };
    if (next == null) return current;
    return [...current]..[i] = current[i].copyWith(status: next);
  });

  @override
  Future<void> clear() => _commitWith((_) => const []);

  void dispose() => _changes.close();

  @override
  Future<Order?> refresh(Order mine) async {
    for (final o in _orders) {
      if (o.id == mine.id) return o;
    }
    return null;
  }

  @override
  Stream<bool> ownerSignedIn() => Stream.value(true);

  @override
  Future<void> signInDemoOwner() async {}

  @override
  Future<void> signOut() async {}

  // 쓰기는 한 번에 하나씩: 앞의 쓰기가 끝난 뒤의 목록을 보고 다음 변경을 만든다.
  // (동시에 둘이 같은 옛 목록을 복사해 저장하면 먼저 저장한 주문이 사라진다)
  Future<void> _writes = Future.value();

  Future<void> _commitWith(List<Order> Function(List<Order> current) change) {
    final done = _writes.then((_) async {
      final next = change(List.of(_orders));
      // 먼저 저장하고, 저장이 성공한 뒤에만 메모리를 바꾼다 (저장 실패 시 화면과 저장소가 어긋나지 않게)
      final ok = await _prefs.setString(_key, jsonEncode([for (final o in next) o.toJson()]));
      if (!ok) throw StateError('failed to save orders');
      _orders
        ..clear()
        ..addAll(next);
      if (!_changes.isClosed) _changes.add(_snapshot);
    });
    _writes = done.catchError((_) {}); // 실패해도 다음 쓰기는 진행
    return done;
  }
}
