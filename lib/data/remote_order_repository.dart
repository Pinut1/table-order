import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/order.dart';
import 'order_repository.dart';

/// 서버 주문 저장소.
/// - 손님: 주문·상태 조회는 우리 Node API(/api/orders)로만. DB에 직접 쓰지 않는다 (가격 위조 방지).
/// - 사장님: Supabase 로그인 → 자기 매장 주문을 Realtime으로 받는다 (RLS가 다른 매장 주문을 막음).
///   상태 변경·비우기도 Node API로, 로그인 토큰을 붙여서.
class RemoteOrderRepository implements OrderRepository {
  RemoteOrderRepository({required SupabaseClient supabase, http.Client? client, Uri? apiBase, this.storeId = 'hankki'})
    : _sb = supabase,
      _http = client ?? http.Client(),
      _base = apiBase ?? Uri.base;

  final SupabaseClient _sb;
  final http.Client _http;
  final Uri _base;
  final String storeId;

  static const _timeout = Duration(seconds: 15);
  static const _select = 'id,table_no,status,total,created_at,items:order_items(menu_id,name_ko,unit_price,qty)';

  List<Order> _latest = const [];

  @override
  Stream<List<Order>> watch() async* {
    if (_sb.auth.currentSession == null) {
      yield const [];
      return;
    }
    // Realtime 알림은 "바뀌었다"는 신호로만 쓰고, 항목까지 포함한 목록은 다시 읽는다
    await for (final _ in _sb.from('orders').stream(primaryKey: ['id']).eq('store_id', storeId)) {
      _latest = await _fetchToday();
      yield _latest;
    }
  }

  Future<List<Order>> _fetchToday() async {
    final now = DateTime.now();
    final since = DateTime(now.year, now.month, now.day).toUtc().toIso8601String();
    final rows = await _sb
        .from('orders')
        .select(_select)
        .eq('store_id', storeId)
        .gte('created_at', since)
        .order('created_at', ascending: false)
        .limit(200);
    return [for (final r in rows) Order.fromServer(r)];
  }

  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) async {
    if (lines.isEmpty) throw ArgumentError('empty order');
    final res = await _http
        .post(
          _base.resolve('/api/orders'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'table': table,
            'idempotencyKey': idempotencyKey,
            // 가격은 보내지 않는다 — 서버가 DB 메뉴로 계산
            'items': [
              for (final l in lines) {'itemId': l.itemId, 'qty': l.qty},
            ],
          }),
        )
        .timeout(_timeout);
    final body = _json(res);
    if (res.statusCode == 200 || res.statusCode == 201) {
      return Order.fromServer(body['order'] as Map<String, dynamic>, token: body['orderToken'] as String?);
    }
    if (res.statusCode == 409 || res.statusCode == 400) {
      throw OrderRejected(body['error'] as String? ?? 'rejected', List<String>.from(body['itemIds'] as List? ?? []));
    }
    throw Exception('order ${res.statusCode}');
  }

  @override
  Future<Order?> refresh(Order mine) async {
    if (mine.token == null) return null;
    // token은 URL이 아닌 헤더로 (URL은 방문 기록·서버 로그에 남는다)
    final res = await _http
        .get(
          _base.resolve('/api/orders').replace(queryParameters: {'id': mine.id}),
          headers: {'x-order-token': mine.token!},
        )
        .timeout(_timeout);
    if (res.statusCode != 200) return null;
    return Order.fromServer(_json(res)['order'] as Map<String, dynamic>, token: mine.token);
  }

  @override
  Future<void> advance(String orderId) async {
    final current = _latest.where((o) => o.id == orderId).firstOrNull;
    if (current == null || current.status == OrderStatus.served) return;
    final res = await _http
        .patch(
          _base.resolve('/api/orders').replace(queryParameters: {'id': orderId}),
          headers: {..._authHeader(), 'content-type': 'application/json'},
          body: jsonEncode({'from': current.status.name}),
        )
        .timeout(_timeout);
    // 409 = 다른 화면에서 먼저 바꿈 → Realtime이 곧 새 상태를 보내 주므로 그냥 둔다
    if (res.statusCode != 200 && res.statusCode != 409) throw Exception('advance ${res.statusCode}');
  }

  @override
  Future<void> clear() async {
    final res = await _http.delete(_base.resolve('/api/orders'), headers: _authHeader()).timeout(_timeout);
    if (res.statusCode != 204) throw Exception('clear ${res.statusCode}');
  }

  Map<String, String> _authHeader() {
    final token = _sb.auth.currentSession?.accessToken;
    return token == null ? const {} : {'authorization': 'Bearer $token'};
  }

  @override
  Stream<bool> ownerSignedIn() async* {
    yield _sb.auth.currentSession != null;
    yield* _sb.auth.onAuthStateChange.map((s) => s.session != null);
  }

  /// 데모 사장님 로그인은 서버(/api/demo-login)가 대신 하고 세션만 받는다 — 비밀번호가 앱에 없다
  @override
  Future<void> signInDemoOwner() async {
    final res = await _http.post(_base.resolve('/api/demo-login')).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('demo-login ${res.statusCode}');
    final refresh = _json(res)['refresh_token'] as String?;
    if (refresh == null) throw Exception('demo-login: no session');
    await _sb.auth.setSession(refresh);
  }

  @override
  Future<void> signOut() => _sb.auth.signOut();

  static Map<String, dynamic> _json(http.Response res) {
    try {
      return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }
}
