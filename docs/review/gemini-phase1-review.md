# Phase 1 변경 검토 (`c40ba9e..d6506fd` + `.github/workflows/ci.yml`)

> **검토 대상**: 브랜치 `phase1-hardening` (`git diff c40ba9e..d6506fd`, 31개 파일 변경) + 미커밋 `.github/workflows/ci.yml`
> **검토 기준**: [`docs/review/gemini-roadmap.md`](gemini-roadmap.md) 1절·Phase 1 범위 대비 누락/오수정, 신규 버그·경쟁 조건·회귀, 테스트 실효성, 직접 테스트 실행 결과, Phase 2 진입 전 필수 수정 분류

---

## 총평

전반적으로 Phase 1에서 요구한 큰 축(타임아웃 15s/20s 계층화, 장바구니 시트 스크롤, 추천 에러·거절·언어 전환 처리, 손상된 저장소 방어, 보안 헤더, 확인 다이얼로그, 테스트 11→22 / 13→20 확대)은 빠르게 잘 반영되었습니다.

다만 **보안·동시성·UI 엣지 케이스에서 눈에 띄는 허점과 새 경쟁 조건**이 몇 군데 생겼고, 새로 추가된 핵심 테스트 일부가 **우연히 통과(False Positive)**하고 있습니다. 특히 `api/translate.js`의 `v` 파라미터 무검증(캐시 버스팅 그대로 통과), `CheckoutNotifier`의 주문 중 장바구니 수정 경합, `RecommendNotifier`의 언어 전환 중 Riverpod 3 `UnmountedRefException` 위험, 실패 스낵바가 바텀시트 뒤에 가려지는 문제는 Phase 2로 넘어가기 전에 반드시 정리해야 합니다.

---

## 1. 리뷰 1절(Phase 1 범위) 중 빠졌거나 잘못 고친 항목

| 상태 | 위치 | 내용 |
|---|---|---|
| **잘못 고침 (높음)** | `api/translate.js:36, 40-41` | `ALLOWED_PARAMS = new Set(['lang', 'v'])`로 `v`를 미리 허용해 두었으나 **`query.v` 값 검증이 전혀 없음**. 공격자가 `?lang=en&v=1`, `?lang=en&v=2`… 를 보내면 400에 걸리지 않고 Vercel CDN 캐시를 매번 우회해 LLM을 호출함. Phase 1 캐시 버스팅 방지가 스스로 무력화됨. |
| **반쪽 수정 (높음)** | `lib/ui/customer_page.dart:105-121, 178-184, 228-235` | (1) `_cardHeight`가 `3 * line(bodySmall)` + `maxLines: 3`을 가정하지만, 360px 2열 카드(내부 텍스트 폭 126px)에서 영/베 긴 설명(`bibimbap` en 79자, `naengmyeon` vi 67자)은 4~5줄이 필요해 여전히 `...`로 잘림.<br>(2) `_QtyButton`(`228-235`)에 `tapTargetSize: MaterialTapTargetSize.shrinkWrap`이 없어 모바일 터치 환경(48×48px)에서 `qty > 0`이 되면 `-`(48) + 수량(~16) + `+`(48) = ~112px이 126px을 점유 → **가격 텍스트(`188-194`)가 ~14px로 압착되어 잘림**. |
| **누락 (중간)** | `lib/main.dart:15`, `lib/data/order_repository.dart:102` | `LocalOrderRepository.dispose()`를 추가했지만 `main.dart:15`(및 `test/app_test.dart:43`)가 여전히 `overrideWithValue(...)`를 사용해 **어디에서도 호출되지 않는 죽은 코드**임 (`overrideWith((ref) { ... ref.onDispose(repo.dispose); })` 필요). |
| **느슨한 수정 (중간)** | `api/translate.js:39` | `if (req.method && req.method !== 'GET')`로 작성해 `req.method`가 `undefined`이면 통과함(`api/recommend.js:38`은 `req.method !== 'POST'`로 엄격 검증). 기존 테스트 3건(`api_test/api.test.mjs:73, 82, 90`)에 `method: 'GET'`을 추가하지 않기 위한 타협으로 보임. |
| **누락 (중간)** | `api_test/api.test.mjs` | 1-4절에서 지적한 `translate` **503(`AiUnavailable`) vs 502(누락 검증 실패) 분기 테스트** 중 502만 있고 503 케이스가 여전히 누락됨. |
| **부분 누락 (낮음)** | `api/_lib/validate.js:35-36` | `"not hot"`, `"맵지 않"`은 추가됐으나 1절에서 명시한 `"안매워"` / `"안 매워"`는 `KEYWORDS.mild`에 누락됨(`"안매워"` 입력 시 빈 결과 반환). |
| **부분 누락 (낮음)** | `README.md:3, 40` | `README.md:40`에 `GEMINI_API_KEY가 있으면 AI` 문구가 잔존(1절 문서 동기화 누락). 또한 `README.md:3`에 CI 배지를 먼저 올렸는데 `.github/workflows/ci.yml`은 미커밋 상태라 푸시 전까지 배지가 비어 있음. |
| **정리 누락 (낮음)** | `lib/ui/customer_page.dart:340-341` | `_CartSheet`가 `menuTextsProvider`를 직접 watch하도록 바뀐 뒤에도 `_CartBar`에 사용하지 않는 `required this.texts` 파라미터가 남아 있음. |
| **경미 (낮음)** | `lib/ui/customer_page.dart:37` | `menuTextsProvider(lang)`만 실패했을 때 재시도 버튼이 `ref.invalidate(menuProvider)`만 호출함(현재는 `menuProvider.future` 의존으로 연쇄 재시도되긴 하나 `menuTextsProvider(lang)`도 명시적으로 무효화하는 편이 안전). |
| **미반영 (낮음)** | `lib/state/providers.dart:22, 54` | 1-2절에 언급한 `rootBundle.loadString(..., cache: false)`가 그대로 유지됨. |

---

## 2. 이번 변경이 새로 만든 버그 · 경쟁 조건 · 회귀

### 2-1. `lib/data/order_repository.dart`: `_inFlight` 공유 + `_commit` 저장 후 메모리 반영

1. **[높음 · 신규 경쟁 조건] `_commit(List<Order> next)`의 Read-Modify-Write Lost Update (`80, 96, 100, 105-112`)**
   - `submit`, `advance`, `clear`가 모두 **현재 `_orders`의 스냅샷 복사본**(`[..._orders, order]`, `updated`, `const []`)을 만들어 `_commit(next)`에 넘기고, `await _prefs.setString(...)`이 끝난 **뒤**에 `_orders..clear()..addAll(next)`로 통째로 덮어씀.
   - 쓰기 직렬화(큐/뮤텍스)가 없기 때문에:
     - 서로 다른 키의 `submit('A')`와 `submit('B')`가 겹치거나, `submit('A')`의 `_commit` 도중 `advance(id)` 또는 `clear()`가 실행되면, 두 번째 호출이 **`orderA`가 아직 반영되지 않은 `_orders`를 읽어 스냅샷을 생성**함.
     - 결과적으로 두 번째 `_commit`이 `orderA`를 메모리와 `SharedPreferences` 양쪽에서 **조용히 덮어써 유실**시킴(첫 `submit('A')`는 성공한 `Order`를 반환했는데 주문이 사라짐).
   - 기존 코드는 `await` 전에 메모리에 먼저 `add`해 최소한 인메모리 유실은 없었으므로, 이번 변경에서 새로 생긴 동시성 회귀임.
2. **[중간 · 신규 예외 위험] `dispose()` 이후 진행 중이던 `_commit` 완료 시 `StateError` (`102, 111`)**
   - `dispose()`가 `_changes.close()`를 호출하지만, `_commit`의 `111`줄 `_changes.add(_snapshot)`에 `if (!_changes.isClosed)` 가드가 없음.
   - 추후 `main.dart`나 테스트에서 `ref.onDispose(repo.dispose)`를 실제로 연결하면, 요청 중 화면/컨테이너가 정리될 때 `Bad state: Cannot add new events after calling close` 예외가 발생함.
3. **[낮음] `_inFlight`와 `clear()` 경합 (`58-82, 100`)**
   - `_submit`이 `_latency` 대기 중일 때 `clear()`가 호출되면, 대기 후 `_submit`이 완료되면서 데모 초기화 뒤에 주문이 부활함.
   - 참고: `_inFlight[idempotencyKey] = future` 뒤 `return future.whenComplete(...)` 구조 자체는 `whenComplete` 리스너가 동기적으로 먼저 등록되므로 동시 호출자 간 정리 타이밍 버그는 없음. 다만 동일 키·다른 `lines` 동시 요청에 대한 충돌 검증(`409 Conflict`)은 Phase 2 서버 구현에서 반드시 보완 필요.

### 2-2. `lib/state/providers.dart`: 장바구니 변경 시 키 재발급(`ref.listen`) & 1분 `invalidateSelf` 타이머 & `RecommendNotifier`

1. **[높음 · 신규 경쟁 조건] 주문 진행 중(`isLoading`) 장바구니 수정 시 멱등성 키 재발급 누락 + 신규 품목 삭제 (`100-102, 120-132`)**
   - `CheckoutNotifier.build()`의 `ref.listen(cartProvider, ...)`가 `if (!state.isLoading) _key = _uuid.v4();`로 막혀 있음.
   - 그러나 주문 중에도 `_CartSheet`의 `-`/`+` 버튼(`lib/ui/customer_page.dart:445, 450`)이 비활성화되지 않았고, 시트를 닫고 메뉴 카드를 탭해 장바구니를 바꿀 수도 있음.
   - **시나리오 A (실패 시)**: `{bibimbap: 1}`로 키 `K1`을 전송 중(`isLoading == true`) → 손님이 `cola` 추가(`{bibimbap: 1, cola: 1}`) → `isLoading`이라 `_key`가 갱신 안 됨 → 첫 요청이 네트워크 오류로 실패(`130`줄) → 손님이 다시 주문 클릭 → **바뀐 장바구니 `{bibimbap, cola}`에 옛 키 `K1`을 재전송**해 Phase 1이 막으려던 멱등성 충돌 버그가 그대로 재현됨.
   - **시나리오 B (성공 시)**: 위 상태에서 첫 요청이 성공하면 `126`줄 `cartProvider.notifier.clear()`가 **방금 새로 추가한 `cola`까지 통째로 비워 버림**.
2. **[중간 · 신규 경쟁 조건] `CheckoutNotifier.submit()`의 `state = AsyncLoading()` 지연 (`110-120`)**
   - `if (state.isLoading) return null;`(`110`) 뒤에 `await ref.read(menuProvider.future)`(`111`)가 있고, `state = const AsyncLoading()`(`120`)은 그 **이후**에 실행됨.
   - `await`가 마이크로태스크를 양보하므로 연타 두 번이 모두 `110`줄을 통과할 수 있음. `_inFlight` 덕에 주문 자체는 1건만 생성되지만, 두 호출 모두 `Order`를 반환해 `_CartSheet`에서 `navigator.pop()`이 두 번 호출되거나 스낵바가 중복 출력될 여지가 있음.
3. **[높음 · 신규 크래시] `RecommendNotifier.ask()` 중 언어 변경 시 Riverpod 3 `UnmountedRefException` (`140-153`)**
   - `build()`에 `ref.watch(langProvider)`가 추가되어 언어가 바뀌면 `RecommendNotifier`가 재생성되고 이전 `ref`는 dispose됨.
   - `ask()`가 `151`줄 `await AsyncValue.guard(...)`를 기다리는 중에 언어를 바꾸면, 응답 도착 후 `state = ...`가 **이미 언마운트된 Notifier에서 실행**되어 Riverpod 3에서 예외가 나거나(또는 이전 언어 추천이 새 언어 화면을 덮어씀). `await` 직후 `if (!ref.mounted) return;` 가드 필수.
4. **[높음 · 운영 회귀] `menuTextsProvider` 1분 `invalidateSelf` 무한 폴링 (`50-53`)**
   - `menuTextsProvider`는 `autoDispose`가 아니므로, 사용자가 `en`→`ko`로 돌아와도 `menuTextsProvider('en')`가 메모리에 계속 남아 **앱을 닫을 때까지 영원히 매 1분마다 `/api/translate?lang=en`을 백그라운드 호출**함(`vi`도 한 번 열면 분당 2회).
   - 백오프·최대 재시도 횟수가 없고, 키 미설정(`503`)처럼 영구 실패인 상태에서도 계속 호출함. 실매장 Wi-Fi(공유 NAT IP)에 태블릿 10~20대가 켜져 있으면 분당 20회 제한(`api/translate.js:44`)에 걸려 `429`를 유발함.
   - 또한 `47`줄 `await translate(lang)` 대기 중 프로바이더가 이미 dispose된 경우 `ref.mounted` 확인 없이 `51-52`줄에서 타이머를 생성하는 엣지 케이스도 있음.

### 2-3. `lib/ui/customer_page.dart`: `_cardHeight` 계산식 & 시트 닫힌 뒤 스낵바

1. **[높음 · 신규 UI 결함] 주문 실패 스낵바가 열린 `_CartSheet` 뒤에 가려져 안 보임 (`401-413`)**
   - `final messenger = ScaffoldMessenger.of(context);` 선점으로 **성공 후 시트를 닫았을 때 스낵바가 유실되는 버그는 해결됨**.
   - 하지만 **실패 분기(`410-412`)는 `navigator.pop()`을 호출하지 않아 `_CartSheet`가 열린 채로 남음**. `showModalBottomSheet`는 `Navigator` Overlay에 그려져 `HomePage`의 `Scaffold`를 덮기 때문에, `ScaffoldMessenger`가 띄우는 `t.orderFailed` 스낵바는 **바텀시트와 어두운 스크림 뒤에 완전히 가려짐**(특히 360×640이나 품목 3개 이상일 때 사용자에게 전혀 안 보임).
   - 추가로 `messenger.mounted` 체크 없이 `messenger.showSnackBar(...)`를 호출해 앱 종료/테스트 정리 시점에 예외 가능.
   - `showModalBottomSheet`(`369-374`)에 `useSafeArea: true`가 없어 `isScrollControlled: true` + 다수 품목 시 모바일 상단 상태바와 겹침.
2. **[중간] `_cardHeight` 계산식(`105-121`)의 한계**
   - `line(theme.titleSmall) > 48 ? ... : 48`로 Material 3 `IconButton`의 48px 터치 영역을 반영한 점은 정확하지만, 정작 `_QtyButton`(`228-235`)에 `tapTargetSize: MaterialTapTargetSize.shrinkWrap`을 주지 않아 **가로 방향에서 48px × 2 = 96px을 차지하며 가격을 뭉개는 문제**가 남음(1절 표 참조).
   - `fixed` 여유가 `4px`뿐이고 설명(`Expanded`)과 가격 행 사이에 간격이 없음. 실제 OS 이모지 폰트(Apple/Noto/Segoe Color Emoji)나 베트남어 성조 결합문자는 `fontSize * 1.2`보다 실제 glyph 높이가 크게 렌더되는 경우가 흔해 4px 완충은 아슬아슬함.

### 2-4. `api/_lib/ratelimit.js`: `prune` 방식 & `clientIp`

1. **[높음 · 신규 성능/CPU DoS 회귀] `prune()`의 O(N²) 전수 스캔 절벽 (`15, 20-28`)**
   - `hits.size`가 `MAX_TRACKED(5000)`을 넘었을 때 만료된 엔트리가 없으면, `prune()`은 **5,001개를 전부 순회**한 뒤 두 번째 루프에서 **딱 1개만 지워 `5000`으로 복귀**시킴.
   - 다음 새 IP 요청이 오면 `5001 > 5000`이 되어 **다시 5,001개를 전수 순회**하고 1개 삭제. 결과적으로 5,000 초과 이후 매 요청이 O(5000)이 되어 공격자 1명이 CPU를 고갈시킬 수 있음(실제 `npm test`의 스프레이 테스트 1건이 **802ms**를 소모).
   - `hits`가 최근 사용 순으로 정렬된다면, 만료 스캔은 **만료되지 않은 첫 항목을 만나면 즉시 `break`**하거나, 초과 퇴출 시 1개가 아니라 배치(예: 10~20%)로 지워야 O(1) 상환 복잡도가 됨.
2. **[중간 · 신규 논리 버그] 제한 초과 거부 시(`line 9`) LRU 순서 미갱신**
   - 허용 시(`13-14`)는 `hits.delete(ip); hits.set(ip, recent);`로 최신 위치로 옮기지만, 거부 시(`8-10`)는 `hits.set(ip, recent);`만 호출해 Map 내 순서를 유지함.
   - 그 결과 **이미 제한에 걸려 계속 두드리는 공격자 IP가 Map 앞쪽(가장 오래된 자리)에 머물러 LRU 퇴출 1순위가 됨** — 스프레이로 자기 IP를 가장 먼저 지우는 역설 발생.
3. **[낮음 · 기존 구조 유지]** `/api/recommend`(limit 10)와 `/api/translate`(limit 20)가 단일 `hits` Map을 공유해 엔드포인트 간 카운트가 섞임(예: `translate` 10회 호출 후 같은 IP의 `recommend`가 즉시 429).

### 2-5. `api/_lib/ollama.js` `extractJson` & `api/_lib/gemini.js` 출력 토큰 상한

1. **[높음 · 신규 회귀 위험] `MAX_OUTPUT_TOKENS = 2048` + `gemini-2.5-flash` Thinking 토큰 잠식 (`api/_lib/gemini.js:7, 14, 28`)**
   - `gemini-2.5-flash`는 기본값이 Thinking 활성화 모델이며 `maxOutputTokens` 예산에 **내부 추론(thoughts) 토큰이 포함**됨.
   - `thinkingConfig: { thinkingBudget: 0 }` 설정 없이 `maxOutputTokens: 2048`을 걸면, 12개 메뉴 번역 JSON을 생성하다 추론 토큰이 예산을 소진해 **JSON이 중간에 잘려 502/503을 낼 위험이 큼**(Phase 3에서 메뉴 수가 늘어나면 더 확실히 터짐).
2. **[중간] `extractJson`의 앞선 유효 JSON 조각 오탐 및 불필요한 O(N²) 스캔 (`api/_lib/ollama.js:46-62`)**
   - 설명문에 작은 유효 JSON(예: `Format: {"id":"x"}. Answer: {"message":"...","items":[...]}`)이 먼저 있으면 첫 번째 유효 객체(`{"id":"x"}`)를 즉시 반환해 실제 응답을 버림.
   - `49`줄 정규식이 non-global이라 코드 펜스가 여러 개일 때 첫 펜스만 검사함.
   - 99%의 정상 응답(`text.trim()`이 이미 완전한 JSON)에서도 `51-54`줄 루프가 응답 내 모든 `{`(메뉴 12개 번역이면 13개 이상)에 대해 `matchBrace`와 `text.slice`를 미리 다 실행해 배열을 만든 뒤에야 `JSON.parse(candidates[0])`을 시도함. `text.trim()` → 펜스 → `{` 지연 탐색 순으로 즉시 반환하면 깔끔하게 해결됨.

### 2-6. `api/translate.js` 파라미터 허용 목록

- 1절 표에 기술한 대로 **`v`가 `ALLOWED_PARAMS`에 무검증으로 포함(`36, 41`)**되어 `?lang=en&v=<임의값>`으로 CDN 캐시를 무제한 우회 가능. Phase 1에서는 `v`를 허용 목록에서 빼거나 `query.v !== String(menu.store.version)`이면 `400`을 반환해야 함.

---

## 3. 테스트 실효성 점검 (약하거나 우연히 통과하는 테스트)

| 위치 | 문제점 | 실제로 놓친 버그 |
|---|---|---|
| `test/app_test.dart:70-80, 201-217` (`expectDescriptionsFit`) | **우연히 통과 (False Positive)**: `desc-*` 위젯은 `maxLines: 3`이 걸려 있음(`customer_page.dart:182`). `RenderParagraph.getMaxIntrinsicHeight(width)`는 **`maxLines: 3`이 적용된 상태의 최대 3줄 높이**만 반환하므로, 4~5줄이 필요한 설명이 `...`로 잘려도(`rp.didExceedMaxLines == true`) 항상 통과함. 또한 130% 확대 테스트(`213`)가 모바일 360px이 아닌 `Size(800, 2400)`으로 실행되고, `SliverGrid` 지연 빌드로 뷰포트 밖 하단 카드는 검증되지 않음. | 360px `en`/`vi` 긴 설명의 3줄 초과 잘림, 360px 130% 확대 레이아웃 |
| `test/app_test.dart:246-269` (실패 후 키 유지/변경) | (1) 실패 후 **같은 장바구니로 실제 `submit-order`를 다시 눌러 재시도하는 흐름**을 테스트하지 않고 `currentKey` 게터만 확인.<br>(2) `256`줄 `expect(find.text('주문에 실패했어요...'), findsOneWidget)`에 `.hitTestable()`이 없어 스낵바 가시성을 검증하지 못함.<br>(3) 주문 중(`isLoading`) 장바구니 수정 시나리오 없음. | 바텀시트 뒤에 가려진 실패 스낵바, 주문 중 장바구니 수정 시 키 충돌·품목 증발 |
| `api_test/api.test.mjs:192-200` (rate limit 스프레이) | `busy-ip` 이후 스프레이 횟수가 `4500`(`< 5000`)이라 우연히 통과. `busy-ip`가 거부된 뒤 `hits.set`이 LRU를 갱신하지 않는 경로를 검증하지 못함. 한편 이 테스트 1개가 **802ms** 걸린 자체가 `prune()` O(N²) 병목의 증거. | 거부 IP의 LRU 미갱신(우선 퇴출), `prune()` O(N²) CPU 절벽 |
| `api_test/api.test.mjs:159-166` (`translate` 캐시 우회) | `rand: '1'`만 검사하고 `ALLOWED_PARAMS`에 들어 있는 `v: 'random'`은 검사하지 않음. `method: undefined`도 미검사. | `?lang=en&v=<random>` CDN 캐시 버스팅 우회 |
| **누락된 회귀 테스트** | - `test/order_repository_test.dart`: `_prefs.setString` 실패(`false`) 시 메모리 불변, 동시 `submit` 2건 / `submit`+`advance` Lost Update, `dispose()` 이후 동작.<br>- `test/app_test.dart`: 360px에서 `qty > 0`일 때 가격 텍스트 가독성, 시트 닫힌 뒤 완료 스낵바, `CustomerPage` 에러/재시도 UI, `OwnerPage` 어제 vs 오늘 날짜 필터, `RecommendNotifier` 요청 중 언어 전환, `menuTextsProvider` 1분 재시도 타이머.<br>- `api_test/api.test.mjs`: `translate` 503(`AiUnavailable`) 분기, LLM 타임아웃(`AbortError`) → 키워드 폴백, `keywordRecommend` `"안매워"`, `extractJson` 앞선 유효 JSON 조각. | 위 2절에 열거한 경쟁 조건·회귀 다수 |

---

## 4. 직접 실행한 검증 결과

실행 환경: Windows / Flutter `3.38.9` (Dart `3.10.8`) / Node `v24.15.0`

| 명령 | 결과 | 소요 시간 | 비고 |
|---|---|---|---|
| `npm test` | **20 / 20 통과** | 932ms | `rate limit` 스프레이 테스트 1건이 **802.2ms** 차지(나머지 19건 합계 ~130ms) |
| `flutter analyze` | **No issues found!** (0건) | 3.8s | 경고·린트 이슈 없음 |
| `flutter test` | **22 / 22 통과** | ~13s | `order_repository_test.dart` 6건 + `app_test.dart` 16건 전원 통과 |

- `.github/workflows/ci.yml` 검토: `flutter-version: 3.38.9` / `node-version: 24`로 로컬 환경과 일치하며 구성이 깔끔함. 다만 현재 미커밋 상태라 `README.md:3` CI 배지가 동작하지 않으며, Phase 2에서 Node 패키지를 추가할 때 `api` job에 `npm ci` 단계를 추가해야 함(`permissions: contents: read` 명시도 권장).

---

## 5. Phase 2(Supabase + Node REST API) 전 필수 수정 vs 나중 항목

### Phase 2 진입 전 꼭 고칠 것 (권장 수정 순서)

1. **`api/translate.js:36, 39` — `v` 캐시 버스팅 차단 & 메서드 검증 엄격화**
   - Phase 1에서는 `ALLOWED_PARAMS`에서 `v`를 빼거나 `query.v !== String(menu.store.version)`일 때 `400` 반환. `req.method !== 'GET'`로 통일하고 기존 테스트 3건에 `method: 'GET'` 추가.
2. **`lib/state/providers.dart:100-132` — `CheckoutNotifier` 주문 중 장바구니 경합 & 연타 틈 제거**
   - `state = const AsyncLoading()`을 `await menuProvider.future` 앞으로 이동(또는 동기 가드).
   - 주문 중 장바구니가 수정되면 실패 시 반드시 새 `_key`를 발급하고, 성공 시에는 제출한 품목만 비우거나(또는 주문 중 장바구니 수정 자체를 차단). Phase 2에서 실제 네트워크 지연(1~3초)이 생기면 바로 터지는 버그.
3. **`lib/state/providers.dart:143-152` — `RecommendNotifier.ask()` `ref.mounted` 가드**
   - `await AsyncValue.guard(...)` 직후 `if (!ref.mounted) return;` 추가해 언어 전환 중 크래시/이전 언어 덮어쓰기 방지.
4. **`lib/ui/customer_page.dart:401-413` — 주문 실패 피드백 가시화 + `messenger.mounted` 체크**
   - `_CartSheet`가 열려 있을 때는 시트 내부(주문 버튼 위)에 인라인 에러 메시지를 표시하고, 시트가 닫힌 상태(`!context.mounted`)일 때만 `messenger.mounted` 확인 후 스낵바 표시. `showModalBottomSheet`에 `useSafeArea: true` 추가.
5. **`lib/state/providers.dart:50-53` — `menuTextsProvider` 1분 무한 폴링 제한**
   - 백오프 + 최대 재시도 횟수(예: 2~3회) 제한, `ref.mounted` 확인 후 타이머 등록, 현재 선택 언어가 아닐 때는 재시도하지 않도록 제어(또는 `_SourceBadge` 탭 수동 재시도 병행).
6. **`api/_lib/ratelimit.js:8-28` — `prune()` O(N²) 해소 + 거부 시 LRU 갱신 + 엔드포인트 버킷 분리**
   - 거부 분기(`line 9`)에서도 `delete`→`set`으로 LRU 순서 유지, `prune()`은 만료되지 않은 첫 항목에서 중단하거나 초과 시 배치(예: 20%) 삭제. 키를 `${bucket}:${ip}`로 분리.
7. **`api/_lib/gemini.js:7, 28` — `gemini-2.5-flash` 출력 토큰 절단 방지**
   - `thinkingConfig: { thinkingBudget: 0 }` 지정(번역/추천 JSON 추출에 과도한 추론 불필요) 또는 `MAX_OUTPUT_TOKENS` 상향(예: 4096).
8. **`.github/workflows/ci.yml` 커밋/푸시**
   - GitHub 토큰에 `workflow` 권한 부여 후 커밋·푸시해 Phase 2 작업부터 CI 자동 검증 활성화.

### Phase 2 이후 또는 자연스럽게 함께 처리해도 되는 것

1. **`lib/data/order_repository.dart` `_commit` 직렬화 & `dispose()` 배선(`main.dart:15`, `_changes.isClosed` 가드)**
   - Phase 2에서 실제 주문 저장소가 `RemoteOrderRepository`로 교체되므로 서비스 블로커는 아님. 다만 테스트 안정성을 위해 `LocalOrderRepository`에 간단한 Future 체인 직렬화(3~4줄)와 `isClosed` 가드는 가볍게 넣어 두는 것을 권장.
2. **`lib/ui/customer_page.dart:228-235` `_QtyButton` 360px 가로 가격 압착 & 4줄 이상 영/베 설명 잘림**
   - `_QtyButton`에 `tapTargetSize: MaterialTapTargetSize.shrinkWrap` + `visualDensity: VisualDensity.compact` 추가는 2줄짜리라 지금 고쳐도 좋음. 카드 높이/설명 줄 수(및 `didExceedMaxLines` 테스트 보강)는 Phase 2~3에서 품절 배지 UI를 추가할 때 함께 조정 가능.
3. **`lib/ui/owner_page.dart:21` `o.createdAt.toLocal()` 변환**
   - Phase 1은 로컬 `DateTime.now()`라 문제없지만, Phase 2에서 Supabase가 UTC ISO 타임스탬프를 내려주면 자정~오전 9시(KST) 요약이 어긋나므로 Phase 2 모델 파싱 시 함께 반영.
4. **`api/_lib/ollama.js:46-62` `extractJson` 지연 평가 & 다중 펜스/후보 개선**
   - Phase 4 LLM 골든 Eval에서 실제 모델 응답 로그를 보며 함께 고도화해도 무방.
5. **경미 정리**: `api/_lib/validate.js:35` `"안매워"`/`"안 매워"` 추가, `README.md:40` 문구 정리, `_CartBar` 미사용 `texts` 제거, `providers.dart:22, 54` `cache: false` 제거, `test/app_test.dart:271` 테스트 제목 정리, `api_test/api.test.mjs` 503·타임아웃 테스트 보강.
