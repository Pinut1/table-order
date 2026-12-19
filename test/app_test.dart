import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:table_order/data/menu_repository.dart';
import 'package:table_order/data/order_repository.dart';
import 'package:table_order/main.dart';
import 'package:table_order/models/menu.dart';
import 'package:table_order/models/order.dart';
import 'package:table_order/services/ai_api.dart';
import 'package:table_order/state/providers.dart';

/// 서버 없이 돌리는 가짜 API: 번역은 실패(→ 기본 번역), 추천은 정해 둔 결과
class FakeAiApi extends AiApi {
  FakeAiApi({this.recommendation});
  final Recommendation? recommendation;
  int recommendCalls = 0;

  @override
  Future<Map<String, LocalizedText>?> translate(String lang) async => null;

  @override
  Future<Recommendation> recommend(String query, String lang) async {
    recommendCalls++;
    return recommendation ?? const Recommendation(fromAi: false, message: '', picks: []);
  }
}

Future<LocalOrderRepository> pumpApp(
  WidgetTester tester, {
  AiApi? ai,
  Size size = const Size(1200, 1600),
  LocalOrderRepository Function(SharedPreferences prefs)? repoBuilder,
  MenuRepository? menuRepo,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final repo = repoBuilder?.call(prefs) ?? LocalOrderRepository(prefs, latency: const Duration(milliseconds: 300));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        orderRepositoryProvider.overrideWithValue(repo),
        aiApiProvider.overrideWithValue(ai ?? FakeAiApi()),
        if (menuRepo != null) menuRepositoryProvider.overrideWithValue(menuRepo),
      ],
      child: const TableOrderApp(),
    ),
  );
  // 에셋(rootBundle) 읽기는 실제 비동기라 가짜 시계로는 안 끝난다 → 실제로 잠깐씩 기다리며 로딩이 끝날 때까지
  for (var i = 0; i < 50 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
  return repo;
}

/// 언어 메뉴에서 [label] 선택
Future<void> setLang(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const Key('lang-menu')));
  // 메뉴 열림 애니메이션 — 추천 로딩 스피너가 돌면 settle이 안 되므로 프레임을 몇 번 직접 넘긴다
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.tap(find.text(label).last);
  // 언어가 바뀌면 메뉴 글자(기본 번역 에셋)를 새로 읽는다 → 실제 비동기를 잠깐 기다린다
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

/// 화면에 보이는 메뉴 카드 설명이 받은 높이 안에 다 들어가는지 (세로로 눌려 잘리지 않는지).
/// 최대 3줄 + 말줄임(…)은 의도한 디자인이라 여기서는 '3줄이 들어갈 자리를 받았는가'를 본다.
void expectDescriptionsFit(WidgetTester tester) {
  final descs = find.byWidgetPredicate(
    (w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('desc-'),
  );
  expect(descs, findsWidgets);
  for (final e in descs.evaluate()) {
    final rp = e.renderObject! as RenderParagraph;
    final needed = rp.getMaxIntrinsicHeight(rp.size.width);
    expect(rp.size.height + 0.5, greaterThanOrEqualTo(needed), reason: '${e.widget.key} 잘림');
  }
}

/// 가짜 시계에서 [future]가 끝날 때까지 조금씩 시간을 흘려보낸다
Future<T> drive<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  late T value;
  Object? error;
  future.then(
    (v) {
      value = v;
      done = true;
    },
    onError: (Object e) {
      error = e;
      done = true;
    },
  );
  for (var i = 0; i < 100 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  if (!done) fail('future did not complete');
  if (error != null) throw error!;
  return value;
}

/// 주문 저장을 테스트가 직접 끝내는 저장소 (보내는 중 상태를 만들기 위해)
class GatedRepo extends LocalOrderRepository {
  GatedRepo(super.prefs) : super(latency: Duration.zero);
  final gates = <Completer<void>>[];
  bool failNext = false;
  final keys = <String>[];

  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) async {
    keys.add(idempotencyKey);
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    if (failNext) {
      failNext = false;
      throw Exception('network');
    }
    return super.submit(idempotencyKey: idempotencyKey, table: table, lines: lines);
  }
}

/// 추천 응답을 테스트가 직접 돌려주는 API
class GatedAiApi extends FakeAiApi {
  final pending = <Completer<Recommendation>>[];
  @override
  Future<Recommendation> recommend(String query, String lang) {
    final c = Completer<Recommendation>();
    pending.add(c);
    return c.future;
  }
}

/// 실패를 한 번 흉내 내는 저장소 (첫 submit은 예외)
class FlakyRepo extends LocalOrderRepository {
  FlakyRepo(super.prefs) : super(latency: Duration.zero);
  int calls = 0;
  final keys = <String>[];

  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) {
    calls++;
    keys.add(idempotencyKey);
    if (calls == 1) return Future.error(Exception('network'));
    return super.submit(idempotencyKey: idempotencyKey, table: table, lines: lines);
  }
}

class ThrowingAiApi extends FakeAiApi {
  @override
  Future<Recommendation> recommend(String query, String lang) async => throw Exception('500');
}

void main() {
  testWidgets('메뉴를 담으면 장바구니 합계가 맞다', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('menu-kimchi-jjigae')));
    await tester.tap(find.byKey(const Key('menu-kimchi-jjigae')));
    await tester.tap(find.byKey(const Key('menu-bibimbap')));
    await tester.pump();
    expect(find.text('3개 · 27,500원'), findsOneWidget);
  });

  testWidgets('주문 버튼을 연타해도 주문은 한 번만 들어간다', (tester) async {
    final repo = await pumpApp(tester);
    await tester.tap(find.byKey(const Key('menu-bulgogi')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('주문 중…'), findsOneWidget);
    await tester.tap(find.byKey(const Key('submit-order')), warnIfMissed: false);
    await tester.pumpAndSettle();

    final orders = await repo.watch().first;
    expect(orders.length, 1);
    expect(orders.single.total, 13000);
    expect(find.byKey(const Key('cart-summary')), findsNothing); // 장바구니 비움
  });

  testWidgets('사장님 화면에서 상태를 넘기고, 메뉴명은 한국어로 보인다', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('menu-naengmyeon')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();

    // 영어로 바꿔도 주방 화면은 한국어
    await tester.tap(find.byKey(const Key('lang-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Owner'));
    await tester.pumpAndSettle();

    expect(find.text('물냉면 × 1'), findsOneWidget);
    expect(find.text('New (1)'), findsOneWidget);
    await tester.tap(find.text('Start cooking'));
    await tester.pumpAndSettle();
    expect(find.text('Cooking (1)'), findsOneWidget);
  });

  testWidgets('AI 번역이 실패하면 기본 번역과 표시가 나온다', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('lang-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tiếng Việt').last);
    await tester.pumpAndSettle();
    expect(find.text('Canh kimchi'), findsOneWidget);
    expect(find.text('김치찌개'), findsOneWidget); // 원래 이름도 작게
    expect(find.text('Bản dịch có sẵn'), findsOneWidget);
  });

  testWidgets('추천 결과에서 바로 장바구니에 담는다', (tester) async {
    final ai = FakeAiApi(
      recommendation: const Recommendation(
        fromAi: true,
        message: '든든한 메뉴예요',
        picks: [(id: 'bulgogi', reason: '안 맵고 든든해요'), (id: 'unknown', reason: '')],
      ),
    );
    await pumpApp(tester, ai: ai);
    await tester.enterText(find.byKey(const Key('ask-field')), '안 매운 걸로 든든하게');
    await tester.tap(find.byKey(const Key('ask-button')));
    await tester.pumpAndSettle();

    expect(ai.recommendCalls, 1);
    expect(find.text('AI 추천'), findsOneWidget);
    expect(find.text('안 맵고 든든해요'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byKey(const Key('pick-bulgogi')), matching: find.byType(IconButton)));
    await tester.pump();
    expect(find.text('1개 · 13,000원'), findsOneWidget);
  });

  testWidgets('휴대폰 폭(360)에서도 화면이 넘치지 않는다', (tester) async {
    await pumpApp(tester, size: const Size(360, 740));
    await tester.tap(find.byKey(const Key('menu-kimchi-jjigae')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('사장님 화면'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('김치찌개 × 1'), findsOneWidget);
  });

  for (final (lang, label) in [('ko', '한국어'), ('en', 'English'), ('vi', 'Tiếng Việt')]) {
    testWidgets('360px · $lang: 메뉴 카드 설명이 눌려 잘리지 않는다', (tester) async {
      await pumpApp(tester, size: const Size(360, 1400));
      if (lang != 'ko') await setLang(tester, label);
      expect(tester.takeException(), isNull);
      expectDescriptionsFit(tester);
    });
  }

  testWidgets('글자 크기 130%에서도 카드 설명이 잘리지 않는다', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpApp(tester, size: const Size(360, 2400));
    await setLang(tester, 'Tiếng Việt');
    expect(tester.takeException(), isNull);
    expectDescriptionsFit(tester);
  });

  testWidgets('장바구니에 12종을 담아도 시트가 넘치지 않고 주문 버튼이 보인다', (tester) async {
    await pumpApp(tester, size: const Size(360, 640));
    final ids = [
      'kimchi-jjigae',
      'doenjang-jjigae',
      'bibimbap',
      'jeyuk',
      'bulgogi',
      'naengmyeon',
      'kimchi-jeon',
      'gyeran-mari',
      'tteokbokki',
      'sikhye',
      'omija',
      'cola',
    ];
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    for (final id in ids) {
      container.read(cartProvider.notifier).add(id);
    }
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('submit-order')).hitTestable(), findsOneWidget);
  });

  testWidgets('주문 실패 후 같은 장바구니로 다시 누르면 같은 키, 품목을 바꾸면 새 키', (tester) async {
    late FlakyRepo repo;
    await pumpApp(tester, repoBuilder: (prefs) => repo = FlakyRepo(prefs));
    await tester.tap(find.byKey(const Key('menu-bibimbap')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();
    // 실패 안내는 시트 안에 보여야 한다 (스낵바는 열린 시트 뒤에 가려진다)
    expect(find.byKey(const Key('order-error')).hitTestable(), findsOneWidget);

    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    final keyAfterFail = container.read(checkoutProvider.notifier).currentKey;
    expect(keyAfterFail, repo.keys.single); // 실패해도 키 유지 → 같은 장바구니 재시도는 같은 주문
    container.read(cartProvider.notifier).add('cola'); // 품목 변경
    await tester.pump();
    expect(container.read(checkoutProvider.notifier).currentKey, isNot(keyAfterFail));

    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();
    expect(repo.keys.last, isNot(keyAfterFail));
    expect((await repo.watch().first).single.lines.length, 2);
  });

  testWidgets('추천 서버 오류는 "못 찾음"이 아니라 오류로 안내, 거절 메시지에는 "못 찾음"을 덧붙이지 않는다', (tester) async {
    await pumpApp(tester, ai: ThrowingAiApi());
    await tester.enterText(find.byKey(const Key('ask-field')), '아무거나');
    await tester.tap(find.byKey(const Key('ask-button')));
    await tester.pumpAndSettle();
    expect(find.text('추천을 불러오지 못했어요. 잠시 후 다시 시도해 주세요'), findsOneWidget);
    expect(find.text('맞는 메뉴를 찾지 못했어요. 다르게 말해 보시겠어요?'), findsNothing);
  });

  testWidgets('AI가 메뉴에 없다고 거절하면 그 문장만 보인다', (tester) async {
    await pumpApp(
      tester,
      ai: FakeAiApi(
        recommendation: const Recommendation(fromAi: true, message: '피자는 메뉴에 없어요.', picks: []),
      ),
    );
    await tester.enterText(find.byKey(const Key('ask-field')), '피자');
    await tester.tap(find.byKey(const Key('ask-button')));
    await tester.pumpAndSettle();
    expect(find.text('피자는 메뉴에 없어요.'), findsOneWidget);
    expect(find.text('맞는 메뉴를 찾지 못했어요. 다르게 말해 보시겠어요?'), findsNothing);
  });

  testWidgets('언어를 바꾸면 이전 언어의 추천 문장은 사라진다', (tester) async {
    await pumpApp(
      tester,
      ai: FakeAiApi(
        recommendation: const Recommendation(fromAi: true, message: '든든한 메뉴예요', picks: []),
      ),
    );
    await tester.enterText(find.byKey(const Key('ask-field')), '든든');
    await tester.tap(find.byKey(const Key('ask-button')));
    await tester.pumpAndSettle();
    expect(find.text('든든한 메뉴예요'), findsOneWidget);
    await setLang(tester, 'English');
    expect(find.text('든든한 메뉴예요'), findsNothing);
  });

  testWidgets('데모 주문 지우기는 확인을 받은 뒤에만 지운다', (tester) async {
    final repo = await pumpApp(tester);
    // 저장소의 지연(가짜 시계)을 pump로 흘려보낸 뒤 결과를 기다린다
    final placed = repo.submit(
      idempotencyKey: 'k',
      table: 3,
      lines: const [OrderLine(itemId: 'cola', nameKo: '콜라', unitPrice: 2500, qty: 1)],
    );
    await tester.pump(const Duration(milliseconds: 400));
    await placed;
    await tester.tap(find.text('사장님 화면'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('데모 주문 지우기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect((await repo.watch().first).length, 1);
    await tester.tap(find.text('데모 주문 지우기'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-reset')));
    await tester.pumpAndSettle();
    expect((await repo.watch().first).length, 0);
  });

  testWidgets('실패 후 같은 장바구니로 다시 누르면 같은 키로 다시 보내고, 주문은 1건', (tester) async {
    late FlakyRepo repo;
    await pumpApp(tester, repoBuilder: (prefs) => repo = FlakyRepo(prefs));
    await tester.tap(find.byKey(const Key('menu-bibimbap')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();
    expect(repo.keys.length, 2);
    expect(repo.keys[1], repo.keys[0]);
    expect((await repo.watch().first).length, 1);
  });

  testWidgets('보내는 중에 더 담은 메뉴는 주문이 끝나도 장바구니에 남는다', (tester) async {
    late GatedRepo repo;
    await pumpApp(tester, repoBuilder: (prefs) => repo = GatedRepo(prefs));
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(cartProvider.notifier).add('bibimbap');
    final sent = container.read(checkoutProvider.notifier).submit();
    await tester.pump();
    container.read(cartProvider.notifier).add('cola'); // 보내는 중에 추가
    container.read(cartProvider.notifier).add('bibimbap');
    repo.gates.single.complete();
    await tester.pump();
    final order = await drive(tester, sent);
    expect(order!.lines.single.qty, 1);
    expect(container.read(cartProvider), {'cola': 1, 'bibimbap': 1});
  });

  testWidgets('보내는 중에 장바구니가 바뀌고 실패하면, 다음 주문은 새 키', (tester) async {
    late GatedRepo repo;
    await pumpApp(tester, repoBuilder: (prefs) => repo = GatedRepo(prefs));
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    final checkout = container.read(checkoutProvider.notifier);
    container.read(cartProvider.notifier).add('bibimbap');
    repo.failNext = true;
    final sent = checkout.submit();
    await tester.pump();
    container.read(cartProvider.notifier).add('cola');
    repo.gates.single.complete();
    await tester.pump();
    expect(await drive(tester, sent), isNull);
    expect(checkout.currentKey, isNot(repo.keys.single));
  });

  testWidgets('연타: 첫 탭에서 바로 "주문 중"이 되어 두 번째 탭은 무시된다', (tester) async {
    late GatedRepo repo;
    await pumpApp(tester, repoBuilder: (prefs) => repo = GatedRepo(prefs));
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(cartProvider.notifier).add('bibimbap');
    final checkout = container.read(checkoutProvider.notifier);
    final first = checkout.submit();
    final second = checkout.submit(); // await 없이 바로 두 번째
    expect(await drive(tester, second), isNull);
    await tester.pump();
    repo.gates.single.complete();
    await tester.pump();
    expect(await drive(tester, first), isNotNull);
    expect(repo.keys.length, 1);
  });

  testWidgets('추천을 기다리는 중 언어를 바꾸면, 늦게 온 이전 언어 답은 버린다', (tester) async {
    final ai = GatedAiApi();
    await pumpApp(tester, ai: ai);
    await tester.enterText(find.byKey(const Key('ask-field')), '든든');
    await tester.tap(find.byKey(const Key('ask-button')));
    await tester.pump();
    await setLang(tester, 'English');
    ai.pending.single.complete(const Recommendation(fromAi: true, message: '늦게 온 한국어 답', picks: []));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('늦게 온 한국어 답'), findsNothing);
  });

  testWidgets('손님 "내 주문": 지워진 주문(조회 결과 없음)은 목록에서 빠진다', (tester) async {
    final repo = await pumpApp(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(cartProvider.notifier).add('cola');
    final placed = await drive(tester, container.read(checkoutProvider.notifier).submit());
    expect(container.read(myOrdersProvider).single.id, placed!.id);
    await drive(tester, repo.clear()); // 데모 초기화
    await drive(tester, container.read(myOrdersProvider.notifier).refreshNow());
    expect(container.read(myOrdersProvider), isEmpty);
  });

  testWidgets('서버가 conflict(같은 키·다른 내용)로 거절하면 다음 주문은 새 키', (tester) async {
    late ConflictRepo repo;
    await pumpApp(tester, repoBuilder: (prefs) => repo = ConflictRepo(prefs));
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(cartProvider.notifier).add('cola');
    final checkout = container.read(checkoutProvider.notifier);
    final before = checkout.currentKey;
    expect(await drive(tester, checkout.submit()), isNull);
    expect(repo.calls, 1);
    expect(checkout.currentKey, isNot(before));
  });
  // ---- 3단계: 품절·서버 번역·메뉴 관리 ----
  testWidgets('품절 메뉴는 배지가 붙고 눌러도 담기지 않는다', (tester) async {
    await pumpApp(tester, menuRepo: FakeMenuRepo(soldOut: {'bibimbap'}));
    expect(find.byKey(const Key('sold-out-bibimbap')), findsOneWidget);
    await tester.tap(find.byKey(const Key('menu-bibimbap')));
    await tester.pump();
    expect(find.byKey(const Key('cart-summary')), findsNothing);
  });

  testWidgets('서버 번역: 한국어가 바뀌어 맞지 않는(stale) 번역은 손님에게 보여 주지 않고 한국어로', (tester) async {
    await pumpApp(tester, menuRepo: FakeMenuRepo());
    await setLang(tester, 'English');
    expect(find.text('Bibimbap (reviewed)'), findsOneWidget);
    expect(find.text('OLD Kimchi stew'), findsNothing);
    expect(find.text('김치찌개'), findsWidgets);
    expect(find.text('Store translation'), findsOneWidget);
  });

  testWidgets('주문 중 품절로 거절되면 그 메뉴는 장바구니에서 빠지고 이유가 보인다', (tester) async {
    await pumpApp(tester, repoBuilder: (prefs) => SoldOutRepo(prefs));
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(cartProvider.notifier).add('bibimbap');
    container.read(cartProvider.notifier).add('cola');
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();
    expect(container.read(cartProvider), {'cola': 1});
    expect(find.textContaining('품절된 메뉴가 있어요: 비빔밥'), findsOneWidget);
  });

  testWidgets('로컬 데모에서는 메뉴 관리 대신 안내만', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('메뉴 관리'));
    await tester.pumpAndSettle();
    expect(find.text('메뉴 관리는 서버에 연결된 배포 버전에서 할 수 있어요'), findsOneWidget);
  });

  testWidgets('메뉴 관리: 품절 스위치, AI 초안을 고쳐서 저장하면 고친 내용이 저장된다', (tester) async {
    final menuRepo = FakeMenuRepo(editable: true);
    await pumpApp(tester, menuRepo: menuRepo);
    await tester.tap(find.text('메뉴 관리'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sold-out-switch-cola')));
    await tester.pumpAndSettle();
    expect(menuRepo.updates.single, ('cola', true));

    await tester.tap(find.byKey(const Key('translate-bibimbap')));
    await tester.pumpAndSettle();
    expect(find.text('Draft name'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('draft-en-name')), 'Bibimbap (fixed)');
    await tester.tap(find.byKey(const Key('save-translation')));
    await tester.pumpAndSettle();
    expect(menuRepo.saved.single.$1, 'bibimbap');
    expect(menuRepo.saved.single.$2['en']!.name, 'Bibimbap (fixed)');
    expect(menuRepo.saved.single.$2['vi']!.name, 'Nháp');
    expect(menuRepo.savedHashes.single, 'hash-of-korean'); // 초안을 만든 원문의 해시를 같이 보낸다
  });

  testWidgets('장바구니에 품절 메뉴가 남아 있으면 주문 버튼이 꺼지고 빼라는 안내가 보인다', (tester) async {
    await pumpApp(tester, menuRepo: FakeMenuRepo(soldOut: {'bibimbap'}));
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(cartProvider.notifier).add('bibimbap'); // 담은 뒤 품절됐다고 가정
    container.read(cartProvider.notifier).add('cola');
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('remove-sold-out')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const Key('submit-order'))).onPressed, isNull);
  });

  testWidgets('서버가 바뀐 가격으로 주문을 받으면 바뀐 금액을 알려 준다', (tester) async {
    await pumpApp(tester, repoBuilder: (prefs) => RepricedRepo(prefs));
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(cartProvider.notifier).add('cola'); // 화면 가격 2,500원
    await tester.pump();
    await tester.tap(find.byKey(const Key('open-cart')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('submit-order')));
    await tester.pumpAndSettle();
    expect(find.textContaining('가격이 바뀌어 3,000원으로 주문됐어요'), findsOneWidget);
  });
}

/// 서버가 DB의 새 가격(3,000원)으로 주문을 만든 것처럼
class RepricedRepo extends LocalOrderRepository {
  RepricedRepo(super.prefs) : super(latency: Duration.zero);
  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) =>
      super.submit(
        idempotencyKey: idempotencyKey,
        table: table,
        lines: [for (final l in lines) OrderLine(itemId: l.itemId, nameKo: l.nameKo, unitPrice: 3000, qty: l.qty)],
      );
}

/// 서버 메뉴처럼 동작하는 가짜 (번역 상태 포함)
class FakeMenuRepo implements MenuRepository {
  FakeMenuRepo({this.soldOut = const {}, this.editable = false});
  final Set<String> soldOut;
  final bool editable;
  final updates = <(String, bool?)>[];
  final saved = <(String, Map<String, LocalizedText>)>[];

  @override
  Future<Menu> load() async {
    final base = await AssetMenuRepository().load();
    return Menu(
      storeName: base.storeName,
      table: base.table,
      version: base.version,
      categoryIds: base.categoryIds,
      items: [
        for (final i in base.items)
          MenuItem(
            id: i.id,
            category: i.category,
            name: i.name,
            description: i.description,
            price: i.price,
            tags: i.tags,
            emoji: i.emoji,
            isSoldOut: soldOut.contains(i.id),
          ),
      ],
      translations: {
        'en': {
          'bibimbap': const MenuTranslation('Bibimbap (reviewed)', 'rice', TranslationStatus.reviewed),
          'kimchi-jjigae': const MenuTranslation('OLD Kimchi stew', 'old', TranslationStatus.stale),
        },
        'vi': const {},
      },
    );
  }

  @override
  Stream<void> changes() => const Stream.empty();
  @override
  bool get canEdit => editable;
  @override
  Future<void> update(String id, {int? price, bool? isSoldOut, String? nameKo, String? descriptionKo}) async =>
      updates.add((id, isSoldOut));
  @override
  Future<TranslationDraft> draftTranslation(String id) async => const TranslationDraft({
    'en': LocalizedText('Draft name', 'draft desc'),
    'vi': LocalizedText('Nháp', 'mô tả'),
  }, 'hash-of-korean');
  final savedHashes = <String>[];
  @override
  Future<void> saveTranslation(String id, Map<String, LocalizedText> byLang, {required String sourceHash}) async {
    saved.add((id, byLang));
    savedHashes.add(sourceHash);
  }

  @override
  Future<void> resetDemo() async {}
}

class SoldOutRepo extends LocalOrderRepository {
  SoldOutRepo(super.prefs) : super(latency: Duration.zero);
  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) async =>
      throw const OrderRejected('sold_out', ['bibimbap']);
}

class ConflictRepo extends LocalOrderRepository {
  ConflictRepo(super.prefs) : super(latency: Duration.zero);
  int calls = 0;
  @override
  Future<Order> submit({required String idempotencyKey, required int table, required List<OrderLine> lines}) async {
    calls++;
    throw const OrderRejected('conflict');
  }
}
