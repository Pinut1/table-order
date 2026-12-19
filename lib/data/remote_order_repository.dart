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

  /// 사장님 칸반. Realtime 알림은 "바뀌었다"는 신호로만 쓰고, 항목까지 포함한 목록은 다시 읽는다.
  /// - 알림이 몰려오면(데모 주문 50건 삭제 등) 250ms 모아서 한 번만 다시 읽는다
  /// - 연결이 끊기거나 오류가 나면 화면에 알리고(addError) 1·2·4…30초 간격으로 다시 연결한다
  ///   (예전에는 한 번 끊기면 주방 화면이 조용히 멈춰 있었다)
  @override
  Stream<List<Order>> watch() {
    late final StreamController<List<Order>> out;
    StreamSubscription<List<Map<String, dynamic>>>? sub;
    Timer? debounce;
    Timer? retry;
    var attempt = 0;

    void refetch() {
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 250), () async {
        try {
          final list = await _fetchActive();
          if (out.isClosed) return;
          _latest = list;
          out.add(list);
        } catch (e) {
          if (!out.isClosed) out.addError(e);
        }
      });
    }

    late void Function() connect;
    void scheduleReconnect(Object error) {
      if (out.isClosed) return;
      out.addError(error);
      sub?.cancel();
      retry?.cancel();
      final wait = Duration(seconds: attempt >= 5 ? 30 : 1 << attempt);
      attempt++;
      retry = Timer(wait, connect);
    }

    connect = () {
      sub?.cancel();
      sub = _sb
          .from('orders')
          .stream(primaryKey: ['id'])
          .eq('store_id', storeId)
          .listen(
            (_) {
              attempt = 0;
              refetch();
            },
            onError: scheduleReconnect,
            onDone: () => scheduleReconnect(StateError('realtime closed')),
          );
    };

    out = StreamController<List<Order>>(
      onListen: () {
        if (_sb.auth.currentSession == null) {
          _latest = const [];
          out.add(const []);
          return;
        }
        connect();
      },
      onCancel: () {
        sub?.cancel();
        debounce?.cancel();
        retry?.cancel();
      },
    );
    return out.stream;
  }

  /// 오늘 들어온 주문 + 아직 끝나지 않은 주문 (자정 전에 들어와 조리 중인 주문이 사라지지 않게)
  Future<List<Order>> _fetchActive() async {
    final now = DateTime.now();
    final since = DateTime(now.year, now.month, now.day).toUtc().toIso8601String();
    final rows = await _sb
        .from('orders')
        .select(_select)
        .eq('store_id', storeId)
        .or('created_at.gte.$since,status.neq.served')
        .order('created_at', ascending: false)
        .order('id', referencedTable: 'order_items', ascending: true)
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
    if (res.statusCode == 404) return null; // 지워진 주문(데모 초기화 등) → 더 묻지 않는다
    if (res.statusCode != 200) throw Exception('order status ${res.statusCode}'); // 잠깐 실패 → 다음에 다시
    return Order.fromServer(_json(res)['order'] as Map<String, dynamic>, token: mine.token);
  }

  @override
  Future<void> advance(String orderId) async {
    final current = _latest.where((o) => o.id == orderId).firstOrNull;
    if (current == null || current.status == OrderStatus.served) return;
    final res = await _http
        .patch(
          _base.resolve('/api/orders').replace(queryParameters: {'id': orderId}),
          headers: {...await _authHeader(), 'content-type': 'application/json'},
          body: jsonEncode({'from': current.status.name}),
        )
        .timeout(_timeout);
    if (res.statusCode == 401) throw const OwnerSessionExpired();
    // 409 = 다른 화면에서 먼저 바꿈 → Realtime이 곧 새 상태를 보내 주므로 그냥 둔다
    if (res.statusCode != 200 && res.statusCode != 409) throw Exception('advance ${res.statusCode}');
  }

  @override
  Future<void> clear() async {
    final res = await _http.delete(_base.resolve('/api/orders'), headers: await _authHeader()).timeout(_timeout);
    if (res.statusCode == 401) throw const OwnerSessionExpired();
    if (res.statusCode != 204) throw Exception('clear ${res.statusCode}');
  }

  /// 노트북이 잠들었다 깨면 토큰이 만료돼 있을 수 있다 → 보내기 전에 갱신
  Future<Map<String, String>> _authHeader() async {
    var session = _sb.auth.currentSession;
    if (session != null && session.isExpired) {
      try {
        session = (await _sb.auth.refreshSession()).session;
      } catch (_) {
        throw const OwnerSessionExpired();
      }
    }
    final token = session?.accessToken;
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
    final body = _json(res);
    final refresh = body['refresh_token'] as String?;
    if (refresh == null) throw Exception('demo-login: no session');
    // access token도 같이 넘겨서 토큰을 한 번 더 발급받는 왕복을 줄인다
    await _sb.auth.setSession(refresh, accessToken: body['access_token'] as String?);
  }

  @override
  Future<void> signOut() async {
    _latest = const [];
    await _sb.auth.signOut();
  }

  static Map<String, dynamic> _json(http.Response res) {
    try {
      return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }
}
