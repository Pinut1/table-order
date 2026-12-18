import 'dart:async';
import 'dart:convert';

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
}

class LocalOrderRepository implements OrderRepository {
  LocalOrderRepository(this._prefs, {Duration latency = const Duration(milliseconds: 400)}) : _latency = latency {
    final raw = _prefs.getString(_key);
    if (raw != null) {
      _orders.addAll([for (final o in jsonDecode(raw) as List) Order.fromJson(o as Map<String, dynamic>)]);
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

  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) async {
    if (lines.isEmpty) throw ArgumentError('empty order');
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
    _orders.add(order);
    await _save();
    return order;
  }

  @override
  Future<void> advance(String orderId) async {
    final i = _orders.indexWhere((o) => o.id == orderId);
    if (i < 0) return;
    final next = switch (_orders[i].status) {
      OrderStatus.received => OrderStatus.cooking,
      OrderStatus.cooking => OrderStatus.served,
      OrderStatus.served => null,
    };
    if (next == null) return;
    _orders[i] = _orders[i].copyWith(status: next);
    await _save();
  }

  @override
  Future<void> clear() async {
    _orders.clear();
    await _save();
  }

  Future<void> _save() async {
    await _prefs.setString(_key, jsonEncode([for (final o in _orders) o.toJson()]));
    _changes.add(_snapshot);
  }
}
