import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:table_order/data/order_repository.dart';
import 'package:table_order/main.dart';
import 'package:table_order/models/menu.dart';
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

Future<LocalOrderRepository> pumpApp(WidgetTester tester, {AiApi? ai, Size size = const Size(1200, 1600)}) async {
  SharedPreferences.setMockInitialValues({});
  final repo = LocalOrderRepository(await SharedPreferences.getInstance(),
      latency: const Duration(milliseconds: 300));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      orderRepositoryProvider.overrideWithValue(repo),
      aiApiProvider.overrideWithValue(ai ?? FakeAiApi()),
    ],
    child: const TableOrderApp(),
  ));
  // 에셋(rootBundle) 읽기는 실제 비동기라 가짜 시계로는 안 끝난다 → 실제로 잠깐씩 기다리며 로딩이 끝날 때까지
  for (var i = 0; i < 50 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
  return repo;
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
}
