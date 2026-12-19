import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/menu_repository.dart';
import '../data/order_repository.dart';

import '../models/menu.dart';
import '../models/order.dart';
import '../services/ai_api.dart';

// main()에서 SharedPreferences를 연 뒤 override 한다 (테스트에서는 가짜 저장소로).
final orderRepositoryProvider = Provider<OrderRepository>((ref) => throw UnimplementedError());
final aiApiProvider = Provider<AiApi>((ref) {
  final api = AiApi();
  ref.onDispose(api.close);
  return api;
});

final menuRepositoryProvider = Provider<MenuRepository>((ref) => AssetMenuRepository());

/// 메뉴가 바뀌었다는 실시간 신호 (서버 모드: 품절·가격이 바뀌면 손님 화면이 바로 다시 읽는다)
final menuChangesProvider = StreamProvider<void>((ref) => ref.watch(menuRepositoryProvider).changes());

final menuProvider = FutureProvider<Menu>((ref) async {
  ref.watch(menuChangesProvider); // 신호가 오면 다시 읽는다 (그동안 화면은 이전 메뉴를 계속 보여 준다)
  return ref.watch(menuRepositoryProvider).load();
});

class LangNotifier extends Notifier<String> {
  static const supported = ['ko', 'en', 'vi'];

  /// ?lang=en 처럼 링크로 언어를 정할 수 있다 (외국인 손님용 QR 등)
  @override
  String build() {
    final q = Uri.base.queryParameters['lang'];
    return supported.contains(q) ? q! : 'ko';
  }

  void set(String lang) => state = lang;
}

final langProvider = NotifierProvider<LangNotifier, String>(LangNotifier.new);

/// QR 링크의 ?table=5 → 5번 테이블. 없으면 null (데모 첫 화면: 손님·사장님 화면을 둘 다 보여 줌)
final tableFromLinkProvider = Provider<int?>((ref) {
  final t = int.tryParse(Uri.base.queryParameters['table'] ?? '');
  return t != null && t >= 1 && t <= 99 ? t : null;
});

/// 링크에 table이 있으면 (값이 이상해도) 손님 전용 화면 — 잘못된 QR로 사장님 화면이 열리지 않게
final customerOnlyProvider = Provider<bool>((ref) => Uri.base.queryParameters.containsKey('table'));

/// AI 번역 재시도 횟수 (언어별). 성공하면 0으로.
final _translateRetries = <String, int>{};
const _maxTranslateRetries = 3;

/// 언어별 메뉴 글자: 한국어는 원문, 그 외는 AI 번역 → 실패하면 앱에 든 기본 번역.
/// autoDispose: 화면에서 안 보는 언어는 정리되어 재시도 타이머도 같이 멈춘다.
final menuTextsProvider = FutureProvider.autoDispose.family<MenuTexts, String>((ref, lang) async {
  final menu = await ref.watch(menuProvider.future);
  if (lang == 'ko') {
    return MenuTexts(TextSource.original, {for (final i in menu.items) i.id: LocalizedText(i.name, i.description)});
  }
  // 서버 메뉴: DB에 저장된 번역. 한국어가 바뀌어 맞지 않는 번역(stale)은 보여 주지 않고 한국어로 둔다.
  if (menu.translations case final all?) {
    final byId = all[lang] ?? const {};
    return MenuTexts(TextSource.server, {
      for (final e in byId.entries)
        if (e.value.status != TranslationStatus.stale) e.key: LocalizedText(e.value.name, e.value.description),
    });
  }
  final ai = await ref.read(aiApiProvider).translate(lang);
  if (ai != null) {
    _translateRetries.remove(lang);
    return MenuTexts(TextSource.ai, ai);
  }

  // AI 번역이 잠깐 안 됐던 것일 수 있으니 기본 번역을 보여 주고 1·2·4분 뒤 다시 시도한다 (최대 3번).
  // 키가 없거나 계속 실패하면 거기서 멈춘다 — 매장 태블릿 여러 대가 같은 IP로 계속 부르지 않게.
  final attempt = _translateRetries[lang] ?? 0;
  if (ref.mounted && attempt < _maxTranslateRetries) {
    _translateRetries[lang] = attempt + 1;
    final retry = Timer(Duration(minutes: 1 << attempt), ref.invalidateSelf);
    ref.onDispose(retry.cancel);
  }

  final raw = jsonDecode(await rootBundle.loadString('assets/menu_i18n.json', cache: false)) as Map<String, dynamic>;
  final table = raw[lang] as Map<String, dynamic>? ?? const {};
  return MenuTexts(TextSource.fallback, {
    for (final e in table.entries)
      e.key: LocalizedText((e.value as Map)['name'] as String, (e.value as Map)['description'] as String),
  });
});

/// 장바구니: 메뉴 id → 수량
class CartNotifier extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() => const {};

  void add(String id) => state = {...state, id: (state[id] ?? 0) + 1};

  void remove(String id) {
    final q = (state[id] ?? 0) - 1;
    state = q > 0 ? {...state, id: q} : ({...state}..remove(id));
  }

  void clear() => state = const {};

  /// 주문한 수량만큼만 뺀다. 주문을 보내는 동안 손님이 더 담은 것은 남는다.
  void subtract(Map<String, int> ordered) {
    final next = {...state};
    ordered.forEach((id, qty) {
      final left = (next[id] ?? 0) - qty;
      if (left > 0) {
        next[id] = left;
      } else {
        next.remove(id);
      }
    });
    state = next;
  }
}

final cartProvider = NotifierProvider<CartNotifier, Map<String, int>>(CartNotifier.new);

final cartTotalProvider = Provider<({int count, int total})>((ref) {
  final cart = ref.watch(cartProvider);
  final menu = ref.watch(menuProvider).value;
  var count = 0, total = 0;
  for (final e in cart.entries) {
    count += e.value;
    total += (menu?.byId(e.key)?.price ?? 0) * e.value;
  }
  return (count: count, total: total);
});

/// 주문 보내기. 같은 장바구니에는 같은 idempotency 키를 써서, 연타하거나
/// 응답을 못 받고 다시 눌러도 주문은 한 번만 들어간다.
/// 장바구니 내용이 바뀌면 다른 주문이므로 키를 새로 만든다 (실패 후 품목을 고쳐 다시 주문하는 경우).
class CheckoutNotifier extends Notifier<AsyncValue<Order?>> {
  final _uuid = const Uuid();
  late String _key;

  @override
  AsyncValue<Order?> build() {
    _key = _uuid.v4();
    ref.listen(cartProvider, (prev, next) {
      // 보내는 중에 바뀌면 지금 키는 보낸 장바구니 몫이니 표시만 해 두고, 끝난 뒤 새 키를 만든다
      if (state.isLoading) {
        _changedWhileSending = true;
      } else {
        _key = _uuid.v4();
        if (state.hasError) state = const AsyncData(null); // 장바구니를 고쳤으면 이전 실패 안내는 지운다
      }
    });
    return const AsyncData(null);
  }

  bool _changedWhileSending = false;

  bool get lastFailed => state.hasError;
  String get currentKey => _key; // 테스트용

  Future<Order?> submit() async {
    if (state.isLoading) return null; // 버튼 연타 — await 전에 바로 loading으로 바꿔서 두 번째 탭이 여기서 걸린다
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return null;
    state = const AsyncLoading();
    _changedWhileSending = false;
    try {
      final menu = await ref.read(menuProvider.future);
      final lines = [
        for (final e in cart.entries)
          if (menu.byId(e.key) case final item?)
            OrderLine(itemId: item.id, nameKo: item.name, unitPrice: item.price, qty: e.value),
      ];
      if (lines.isEmpty) {
        state = const AsyncData(null); // 장바구니에 없어진 메뉴만 남은 경우
        return null;
      }
      final table = ref.read(tableFromLinkProvider) ?? menu.table;
      final order = await ref.read(orderRepositoryProvider).submit(idempotencyKey: _key, table: table, lines: lines);
      if (!ref.mounted) return order;
      ref.read(myOrdersProvider.notifier).track(order);
      _key = _uuid.v4();
      ref.read(cartProvider.notifier).subtract({for (final l in lines) l.itemId: l.qty});
      state = AsyncData(order);
      return order;
    } catch (e, st) {
      if (!ref.mounted) return null;
      // 담아 둔 사이에 품절된 메뉴는 장바구니에서 빼고 메뉴를 다시 읽는다 (안내 문구는 화면이 이유와 함께 보여 준다)
      if (e is OrderRejected && e.reason == 'sold_out') {
        ref.read(cartProvider.notifier).subtract({for (final id in e.itemIds) id: 1 << 30});
        ref.invalidate(menuProvider);
      }
      // 같은 장바구니로 다시 누르면 같은 키(= 같은 주문), 보내는 동안 장바구니가 바뀌었으면 새 주문이므로 새 키.
      // 서버가 "같은 키·다른 내용"(conflict)이라고 하면 이 키는 더 못 쓰므로 새 키.
      if (_changedWhileSending || (e is OrderRejected && e.reason == 'conflict')) _key = _uuid.v4();
      state = AsyncError(e, st);
      return null;
    }
  }
}

final checkoutProvider = NotifierProvider<CheckoutNotifier, AsyncValue<Order?>>(CheckoutNotifier.new);

/// 사장님 로그인 상태 (로컬 데모는 항상 로그인)
final ownerSignedInProvider = StreamProvider<bool>((ref) => ref.watch(orderRepositoryProvider).ownerSignedIn());

/// 사장님 화면의 주문 목록 — 로그인 상태가 바뀌면 구독을 새로 연다
final ordersProvider = StreamProvider<List<Order>>((ref) {
  ref.watch(ownerSignedInProvider);
  return ref.watch(orderRepositoryProvider).watch();
});

/// 이 기기(손님)가 넣은 주문과 그 상태. 완료되지 않은 주문은 5초마다 다시 읽는다.
class MyOrdersNotifier extends Notifier<List<Order>> {
  Timer? _timer;

  @override
  List<Order> build() {
    ref.onDispose(() => _timer?.cancel());
    return const [];
  }

  void track(Order order) {
    state = [order, ...state.where((o) => o.id != order.id)];
    _timer ??= Timer.periodic(const Duration(seconds: 5), (_) => refreshNow());
  }

  bool _refreshing = false;

  Future<void> refreshNow() async {
    if (_refreshing) return; // 응답이 5초보다 늦으면 겹쳐서 부르지 않게
    final repo = ref.read(orderRepositoryProvider);
    final pending = state.where((o) => o.status != OrderStatus.served).toList();
    if (pending.isEmpty) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _refreshing = true;
    try {
      for (final mine in pending) {
        Order? fresh;
        try {
          fresh = await repo.refresh(mine);
        } catch (_) {
          continue; // 잠깐 실패 → 다음 차례에 다시
        }
        if (!ref.mounted) return;
        if (fresh == null) {
          state = state.where((o) => o.id != mine.id).toList(); // 지워진 주문은 목록에서 빼고 더 묻지 않는다
        } else if (fresh.status != mine.status) {
          state = [for (final o in state) o.id == fresh.id ? fresh : o];
        }
      }
    } finally {
      _refreshing = false;
    }
  }
}

final myOrdersProvider = NotifierProvider<MyOrdersNotifier, List<Order>>(MyOrdersNotifier.new);

class RecommendNotifier extends Notifier<AsyncValue<Recommendation?>> {
  // 언어를 바꾸면 이전 언어로 된 추천 문장은 지운다
  @override
  AsyncValue<Recommendation?> build() {
    ref.watch(langProvider);
    _generation++;
    return const AsyncData(null);
  }

  int _generation = 0;

  Future<void> ask(String query) async {
    if (query.trim().isEmpty || state.isLoading) return;
    final asked = _generation;
    state = const AsyncLoading();
    final result = await AsyncValue.guard(() => ref.read(aiApiProvider).recommend(query, ref.read(langProvider)));
    if (!ref.mounted || asked != _generation) return; // 기다리는 동안 언어가 바뀜 → 이전 언어 답은 버림
    state = result;
  }
}

final recommendProvider = NotifierProvider<RecommendNotifier, AsyncValue<Recommendation?>>(RecommendNotifier.new);
