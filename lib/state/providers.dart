import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/order_repository.dart';
import '../models/menu.dart';
import '../models/order.dart';
import '../services/ai_api.dart';

// main()에서 SharedPreferences를 연 뒤 override 한다 (테스트에서는 가짜 저장소로).
final orderRepositoryProvider = Provider<OrderRepository>((ref) => throw UnimplementedError());
final aiApiProvider = Provider<AiApi>((ref) => AiApi());

final menuProvider = FutureProvider<Menu>((ref) async {
  final raw = await rootBundle.loadString('assets/menu.json', cache: false);
  return Menu.fromJson(jsonDecode(raw) as Map<String, dynamic>);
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

/// 언어별 메뉴 글자: 한국어는 원문, 그 외는 AI 번역 → 실패하면 앱에 든 기본 번역.
final menuTextsProvider = FutureProvider.family<MenuTexts, String>((ref, lang) async {
  final menu = await ref.watch(menuProvider.future);
  if (lang == 'ko') {
    return MenuTexts(TextSource.original, {for (final i in menu.items) i.id: LocalizedText(i.name, i.description)});
  }
  final ai = await ref.read(aiApiProvider).translate(lang);
  if (ai != null) return MenuTexts(TextSource.ai, ai);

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
/// 응답을 못 받고 다시 눌러도 주문은 한 번만 들어간다. 성공하면 키를 새로 만든다.
class CheckoutNotifier extends Notifier<AsyncValue<Order?>> {
  final _uuid = const Uuid();
  late String _key;

  @override
  AsyncValue<Order?> build() {
    _key = _uuid.v4();
    return const AsyncData(null);
  }

  Future<Order?> submit() async {
    if (state.isLoading) return null; // 버튼 연타
    final menu = await ref.read(menuProvider.future);
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return null;
    final lines = [
      for (final e in cart.entries)
        if (menu.byId(e.key) case final item?)
          OrderLine(itemId: item.id, nameKo: item.name, unitPrice: item.price, qty: e.value),
    ];
    state = const AsyncLoading();
    try {
      final order = await ref
          .read(orderRepositoryProvider)
          .submit(idempotencyKey: _key, table: menu.table, lines: lines);
      _key = _uuid.v4();
      ref.read(cartProvider.notifier).clear();
      state = AsyncData(order);
      return order;
    } catch (e, st) {
      state = AsyncError(e, st); // 키는 그대로 → 다시 눌러도 같은 주문
      return null;
    }
  }
}

final checkoutProvider = NotifierProvider<CheckoutNotifier, AsyncValue<Order?>>(CheckoutNotifier.new);

final ordersProvider = StreamProvider<List<Order>>((ref) => ref.watch(orderRepositoryProvider).watch());

class RecommendNotifier extends Notifier<AsyncValue<Recommendation?>> {
  @override
  AsyncValue<Recommendation?> build() => const AsyncData(null);

  Future<void> ask(String query) async {
    if (query.trim().isEmpty || state.isLoading) return;
    state = const AsyncLoading();
    state = await AsyncValue.guard(() => ref.read(aiApiProvider).recommend(query, ref.read(langProvider)));
  }
}

final recommendProvider =
    NotifierProvider<RecommendNotifier, AsyncValue<Recommendation?>>(RecommendNotifier.new);
