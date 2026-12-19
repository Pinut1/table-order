# Phase 2 구현 검토 보고서 (`main..phase2-realtime-orders`)

- **검토 대상**: `F:/orca/projects/table-order` (`phase2-realtime-orders` 브랜치, `git diff main..phase2-realtime-orders` 기준 생성 파일 제외)
- **전제**: `supabase/migrations/001_orders.sql`은 선행 SQL 검토 수정안이 적용되었고, `tool/verify-db.mjs`·`tool/verify-realtime.mjs` 및 브라우저 E2E 클릭 검증이 통과한 상태.
- **총평**: 핵심 보안 경계(DB 기준 가격 계산, `order_secrets` 분리, `X-Order-Token` 헤더 조회, RLS + WALRUS 차단, `create_order` 동시 멱등성)는 견고하게 구현되었다. 다만 **실사용·공개 데모 운영 시 치명적인 운영/복구 결함**(Realtime 에러 시 영구 정지, 폴링 429 충돌 및 404 무한 폴링, `OwnerPage` 예외 미처리, 데모 JWT 악용 경로, `.vercelignore` 누락)이 몇 가지 있어 Vercel prod 배포 전에 선별 수정이 필요하다.

---

## 1. Node API ↔ DB 함수 계약 불일치·에러 매핑·보안 구멍

### 1-1. [보안·중요] `PATCH`/`DELETE /api/orders`에 Rate Limit 누락
- **위치**: `api/orders.js:114-133`
- **내용**: `POST`(`limit: 20`, `api/orders.js:49`)와 `GET`(`limit: 60`, `api/orders.js:79`)에는 `allow()` 제한이 있지만, `PATCH`(`advance`)와 `DELETE`(`clearDemo`)에는 전혀 없다.
- **영향**: 공개 데모 특성상 누구나 `POST /api/demo-login`으로 유효한 사장님 JWT를 1개만 받아 두면 `PATCH`/`DELETE /api/orders`를 초당 수백 회 호출할 수 있다. 매 요청마다 Supabase로 2~3회 HTTP 호출(`/auth/v1/user` + `/rest/v1/owners` + RPC/DELETE)이 증폭된다.
- **권고**: `PATCH`/`DELETE`에도 IP(및/또는 `store`) 기준 rate limit을 추가한다 (예: `PATCH` 60/분, `DELETE` 5/분).

### 1-2. [에러 매핑·보안] `userFromJwt`가 Supabase Auth 장애(5xx/타임아웃)를 `401`로 오인 + `service_role` 키 불필요 전달
- **위치**: `api/_lib/supabase.js:39-51`, `api/orders.js:106-112`
- **내용**:
  1. `userFromJwt()`는 `!res.ok`뿐 아니라 `fetchImpl` 타임아웃/네트워크 예외(`catch`)와 Supabase Auth `5xx`까지 모두 `null`로 삼킨다(`api/_lib/supabase.js:47-50`). 결과적으로 `requireOwner()`가 `null`을 반환해 Supabase 장애가 `503 db_unavailable` 대신 `401 owner_only`로 응답된다 (`ownerStore()` 실패 시에는 `DbUnavailable` → `503`이라 동작이 일관되지 않다).
  2. `api/_lib/supabase.js:44`에서 `/auth/v1/user` 호출 시 `apikey` 헤더에 `SUPABASE_SERVICE_ROLE_KEY`를 보낸다. 현재 `authorization`에 사용자 JWT를 보내므로 권한 상승은 발생하지 않지만, 최소 권한 원칙상 `SUPABASE_ANON_KEY`로 충분하다. 또한 `auth.slice(7)`(`api/orders.js:108`)에 `.trim()`이 없어 공백 토큰을 불필요하게 원격 호출한다.
- **권고**: `res.status === 401 || res.status === 403`만 `null` 반환하고, `res.status >= 500`이나 네트워크 예외는 `DbUnavailable`을 던져 `503`으로 매핑한다. `apikey`는 가능하면 `SUPABASE_ANON_KEY`를 사용한다.

### 1-3. [에러 매핑] 잘못된 JSON 바디·`unknown_store`·`advance_order` 에러 매핑 누락
- **위치**: `api/orders.js:23-26`, `api/orders.js:50`, `api/orders.js:67-70`, `api/orders.js:123-124`, `api/_lib/supabase.js:27-28`
- **내용**:
  1. **잘못된 JSON 요청 → `500 db_unavailable`**: Vercel Node 런타임에서 `Content-Type: application/json`에 깨진 JSON을 보내면 `req.body` 접근 시(`api/orders.js:50, 118`) `SyntaxError`가 발생한다. `api/orders.js:25`의 `catch`가 이를 잡아 `500 { error: 'db_unavailable' }`로 응답한다(`dev-server.mjs:21`은 `400` 반환 → 로컬/프로덕션 불일치). 또한 `500`일 때도 에러 문자열이 `'db_unavailable'`로 고정돼 있다.
  2. **`unknown_store` / `invalid_store` → `400` 오매핑**: `supabase/migrations/001_orders.sql:223, 300`이 반환하는 `invalid_store`/`unknown_store`는 서버가 고정 주입하는 `STORE_ID` 설정·시드 오류인데, `api/orders.js:68`이 클라이언트 입력 오류인 `400`으로 매핑한다(`503`/`500`이 맞다).
  3. **`advance_order` 에러 매핑**: `api/orders.js:123-124`는 `not_found` 외 모든 DB 에러를 `409`로 묶는다. 현재는 `api/orders.js:119-120` 선검증 덕에 `stale`만 도달하지만, `result.error === 'stale'`만 명시적으로 `409`로 매핑하고 나머지는 `400`으로 분리하는 편이 안전하다.
  4. **PostgREST 에러 본문 미로깅 & `res.json()` 예외**: `api/_lib/supabase.js:27-28`에서 `!res.ok`일 때 상태 코드만 로깅해 장애 원인을 알기 어렵고, `res.json()` 파싱 실패 시 `DbUnavailable`이 아닌 `SyntaxError(500)`가 발생한다.

### 1-4. [보안·캐싱] `POST /api/orders` 응답에 `Cache-Control: no-store` 누락
- **위치**: `api/orders.js:71-75`, `api/orders.js:86`, `api/demo-login.js:26`
- **내용**: `GET /api/orders`와 `POST /api/demo-login`은 `Cache-Control: no-store`를 설정하지만, 비밀값 `orderToken`을 최초로 내려주는 `POST /api/orders`에는 `Cache-Control: no-store`가 빠져 있다.
- **권고**: `handler()` 초입이나 `POST`/`PATCH`에도 `Cache-Control: no-store`를 일괄 지정한다.

### 1-5. [계약 불일치·미세 이슈] Node ↔ DB 검증·정렬 계약 차이
- **위치**: `api/orders.js:30-42`, `api/orders.js:91-94`, `supabase/migrations/001_orders.sql:19, 183, 242, 273`
- **내용**:
  1. **총 수량 100개 상한**: DB는 총 수량 `> 100`을 `too_many_qty`로 거절(`001_orders.sql:273`)하지만 Node `normalizeItems()`(`api/orders.js:30-42`)는 품목 수(`<=30`)와 품목당 수량(`<=50`)만 검사한다. DB가 최종 방어하므로 보안 구멍은 아니나, 3개×50개 요청이 DB까지 왕복한 뒤 `400 too_many_qty`로 거절된다.
  2. **메뉴 ID 문자 제약**: DB는 `length(trim(id)) between 1 and 64`(`001_orders.sql:19`)이나 Node는 `/^[a-z0-9-]{1,40}$/`(`api/orders.js:36`)이다. Phase 3에서 사장님이 `_`나 대문자 또는 40자 초과 메뉴 ID를 만들 수 있게 되면 주문이 `400 invalid_items`로 막힌다.
  3. **`payloadHash` 정렬 기준**: `api/orders.js:41`은 `a.localeCompare(b)`를 사용한다. 런타임 로캘/ICU 버전에 따라 하이픈(`-`) 정렬 순서가 달라질 수 있으므로 결정적 코드포인트 비교(`a < b ? -1 : a > b ? 1 : 0`)가 안전하다.
  4. **`order_items` 정렬 누락**: `order_json()`(`001_orders.sql:183`)은 `order by it.id`로 정렬하지만, `GET /api/orders`(`api/orders.js:92`)와 Flutter `_fetchToday()`(`lib/data/remote_order_repository.dart:26`)는 `items:order_items(...)`에 정렬 지정(`order_items.order=id.asc`)이 없다.
  5. **`GET /api/orders` DB 왕복 2회**: `api/orders.js:88-95`는 매 폴링마다 `order_secrets` SELECT → `orders` SELECT로 2회 순차 호출한다. `order_id + order_token` 검증과 `order_json()` 조회를 묶은 `service_role` 전용 RPC 1회로 줄이면 지연·쿼리 비용이 절반이 된다(Phase 3 개선 가능).

### 1-6. [참고] `POST /api/demo-login`의 이중 Auth 호출 및 배포 파일 제외(`.vercelignore`)
- **위치**: `api/demo-login.js:15-27`, `lib/data/remote_order_repository.dart:131-137`, `.vercelignore:1-14`
- **내용**:
  1. `RemoteOrderRepository.signInDemoOwner()`(`remote_order_repository.dart:136`)가 `_sb.auth.setSession(refresh)`에 `accessToken`을 넘기지 않는다. 설치된 `gotrue-2.27.3`(`gotrue_client.dart:945-946`)은 `accessToken == null`이면 즉시 `/auth/v1/token?grant_type=refresh_token`을 한 번 더 호출한다. 즉 데모 로그인 1회당 Supabase Auth 토큰 발급이 2회(`password` + `refresh_token`) 발생한다. `setSession(refresh, accessToken: access)`로 넘기면 토큰 재발급을 피할 수 있다.
  2. **배포 위생(중요)**: `.gitignore:49`에는 `.env*`가 있지만 **`.vercelignore`에는 `.env*`, `/docs`, `/supabase`가 없다**. Vercel CLI는 `.vercelignore`가 존재하면 `.gitignore` 대신 `.vercelignore`를 기준으로 업로드 파일을 필터링한다. 현재 워크스페이스 루트에 `.env.local`이 실존하므로, `.vercelignore`에 `.env*`, `/docs`, `/supabase`를 명시적으로 추가해 로컬 비밀키 업로드 가능성을 원천 차단해야 한다.

---

## 2. Flutter 구현 검토

### 2-1. Realtime 구독: 재연결·로그아웃·토큰 갱신·전체 재조회 비용

#### (A) [치명] Realtime 에러·타임아웃 시 스트림 영구 종료 + UI 무표시
- **위치**: `lib/data/remote_order_repository.dart:31-41`, `lib/ui/owner_page.dart:100`
- **원인** (`supabase-2.16.6` `supabase_stream_builder.dart:207-221` 확인):
  - WebSocket 타임아웃(`timedOut`), 채널 오류(`channelError`), 초기 조회 실패 시 `SupabaseStreamBuilder`는 스트림에 `RealtimeSubscribeException` 에러를 방출한다. `closed` 상태가 되면 스트림을 닫는다.
  - `RemoteOrderRepository.watch()`(`remote_order_repository.dart:37`)는 `await for (final _ in _sb.from('orders').stream(...))`로 직접 순회하므로, **에러가 1회라도 발생하면 `watch()` 제너레이터가 즉시 종료**되고 `ordersProvider`가 `AsyncError` 상태로 영구 고착된다(`closed`면 마지막 값 그대로 영구 완료).
  - `_OwnerBoard`(`lib/ui/owner_page.dart:100`)는 `ref.watch(ordersProvider).value ?? const <Order>[]`만 읽고 **`hasError`/`isLoading`을 전혀 검사하지 않는다**. Riverpod 3에서 `AsyncError`는 이전 `.value`를 유지하므로, **사장님 화면은 옛 주문 목록에 조용히 멈춘 채 영원히 새 주문을 받지 못하며**, 페이지 새로고침 전까지 복구할 수 없다.

#### (B) [높음] `stream()`의 숨은 무제한 전체 조회 + 매 이벤트/대량 삭제 시 폭주 비용
- **위치**: `lib/data/remote_order_repository.dart:36-54`
- **원인** (`supabase_stream_builder.dart:148-299` 확인):
  1. **초기/재연결 시 이중 조회 + 무제한 테이블 스캔**: `_sb.from('orders').stream(primaryKey: ['id']).eq('store_id', storeId)`는 시작 시와 재연결 시(`_wasSubscribed` 분기) 내부적으로 **`SELECT * FROM orders WHERE store_id = 'hankki'`를 날짜 필터·`limit` 없이 실행**(PostgREST 기본 최대 1,000행)한 뒤 이벤트를 1회 방출한다. 그런데 `remote_order_repository.dart:38`은 그 결과를 버리고(`final _`) 곧바로 `_fetchToday()`를 다시 호출한다.
  2. **대량 삭제·동시 주문 시 N회 연쇄 재조회**: "데모 주문 지우기"(`DELETE /api/orders`)로 주문 50건을 지우면 Postgres WAL이 50건의 개별 `DELETE` 이벤트를 방출하고, `SupabaseStreamBuilder`가 50번 스트림을 방출한다. `watch()`에 디바운스/병합이 없어 `_fetchToday()`(주문 최대 200건 + `order_items` 조인)가 **50회 연속 실행**된다.
  3. **자정 경계 누락**: `_fetchToday()`(`remote_order_repository.dart:45, 50`)는 `created_at >= 오늘 00:00`만 조회한다. 23:55에 접수되어 조리 중인 주문이 00:01에 상태 변경되거나 재조회되면 **미완료(`received`/`cooking`) 상태인데도 칸반에서 사라진다**. `001_orders.sql:53-55`에 이미 만들어 둔 `orders_store_active` 부분 인덱스를 살려 `or('status.neq.served,created_at.gte.$since')`로 조회하는 편이 맞다.
- **권고**: `from('orders').stream(...)` 대신 `_sb.channel(...).onPostgresChanges(...)`를 직접 구독해 초기 1회 `_fetchToday()` + 이벤트 수신 시 200~300ms 디바운스 후 재조회(재연결/에러 시 지수 백오프 재구독 + UI 연결 끊김 배너) 구조로 바꾸면 이중 조회·무제한 스캔·50회 연쇄 조회·영구 정지 4가지가 한꺼번에 해결된다.

#### (C) [높음] 토큰 만료 시 `advance()`/`clear()` 401 실패 + `OwnerPage` 예외 미처리
- **위치**: `lib/data/remote_order_repository.dart:98-121`, `lib/ui/owner_page.dart:161, 244`
- **내용**:
  1. `_authHeader()`(`remote_order_repository.dart:118-121`)는 동기 프로퍼티 `_sb.auth.currentSession?.accessToken`을 그대로 사용한다. 태블릿/브라우저 탭이 1시간 이상 절전/백그라운드에 있다 깨어나면 자동 갱신 타이머가 지연되어 **만료된 access_token**이 그대로 전송될 수 있다(참고: `supabase_client.dart:287`은 자체 REST 호출 전 `await auth.getSession()`으로 만료 시 선갱신한다).
  2. `owner_page.dart:244`(`advance`)과 `owner_page.dart:161`(`clear`)에는 **`try/catch`도 로딩/중복 클릭 방지도 없다**. `401`/`503`/타임아웃이 나면 Unhandled Exception이 떨어지고 사용자는 버튼을 눌러도 아무 피드백을 받지 못한다.
- **확인된 양호한 동작**:
  - **로그아웃**: `gotrue-2.27.3`(`gotrue_client.dart:1078`)의 `signOut()` 기본값은 `SignOutScope.local`이므로 한 방문자가 로그아웃해도 다른 방문자의 데모 세션은 끊기지 않는다. 로그아웃 시 `ownerSignedInProvider`가 `false`로 바뀌어 `ordersProvider`가 재실행되면서 기존 `stream()` 구독이 `onCancel` → `_channel.unsubscribe()`로 정상 해제된다. (소소한 누락: `remote_order_repository.dart:32-34`에서 로그아웃 시 `_latest = const []` 초기화가 빠져 있다.)
  - **토큰 갱신**: `supabase_client.dart:403-435`가 `tokenRefreshed` 시 `realtime.setAuth(token)`을 자동 호출하고, `ownerSignedInProvider`는 `true` → `true` 동일 값이라 `ordersProvider` 스트림을 불필요하게 끊지 않는다.
  - **주의**: `HomePage`(`lib/ui/home_page.dart:30-32, 53`)가 손님 탭(`_tab == 0`)에서도 `ordersProvider`를 `watch`하고 `IndexedStack`으로 `OwnerPage`를 마운트한다. `supabase_flutter`가 세션을 `localStorage`에 영속화하므로, 한 번 데모 사장님 로그인을 했던 브라우저는 다음 방문 시 손님 탭만 보고 있어도 즉시 Realtime WebSocket을 연다(데모에서는 뱃지 표시 의도로 수용 가능하나, 동시 접속 수 절약 관점에선 인지 필요).

---

### 2-2. 손님 "내 주문" 5초 폴링: 새로고침·실패 처리·백그라운드·Rate Limit

- **위치**: `lib/state/providers.dart:195-228`, `lib/data/remote_order_repository.dart:84-95`, `lib/ui/customer_page.dart:352-402`, `api/orders.js:79`

1. **[높음] `GET /api/orders` Rate Limit(60회/분)과 5초 폴링 충돌**:
   - 미완료 주문 1건당 1분에 12회 폴링한다(`60 / 5 = 12`).
   - **같은 IP에서 미완료 주문이 6건만 되어도** (한 사람이 6번 주문하거나, 매장 공용 Wi-Fi / 사내 NAT 뒤에서 6명이 각 1건씩 주문) `6 × 12 = 72회/분 > 60`이 되어 **`429 rate_limited`에 즉시 걸린다**.
   - `remote_order_repository.dart:93`이 `429`를 `null`로 삼키므로, 손님 화면의 "내 주문" 상태가 아무 경고 없이 멈춘다.
2. **[높음] 삭제된 주문(404) 무한 폴링 + 실패 구분 불가**:
   - 사장님이 "데모 주문 지우기"(`DELETE /api/orders`)를 누르면 이후 `GET /api/orders`는 영구히 `404`를 반환한다.
   - 그러나 `remote_order_repository.dart:93`은 `404`와 `429`/`503`을 모두 `null`로 반환하고, `MyOrdersNotifier.refreshNow()`(`providers.dart:219-223`)는 `null`을 무시하므로, **삭제된 주문 칩이 `#XXXX · 접수`로 영구 잔류하며 탭을 닫을 때까지 5초마다 영원히 폴링**한다.
   - 주문이 끝내 `served`로 안 바뀌는 경우(방치된 탭)에도 최대 지속 시간(예: 2~3시간) 제한이 없어 1탭당 하루 17,280회 서버리스 함수 + 34,560회 PostgREST 쿼리를 소비한다.
3. **[중간] `refreshNow()` 재진입(중첩) 방지 없음**:
   - 타이머 주기는 5초(`providers.dart:207`)인데 HTTP 타임아웃은 15초(`remote_order_repository.dart:25`)이고 미완료 주문을 `for` 루프로 순차 조회한다(`providers.dart:218`). 네트워크가 느리거나 주문이 여러 건이면 앞선 `refreshNow()`가 끝나기 전에 다음 5초 틱이 겹쳐 실행되며 요청이 누적된다.
   - 또한 `_MyOrdersBar`(`customer_page.dart:379`)는 최대 3건(`mine.take(3)`)만 표시하는데, `refreshNow()`는 화면에 보이지 않는 4번째 이후 미완료 주문까지 전부 폴링한다.
4. **[중간] 페이지 새로고침 시 "내 주문" 소실**:
   - `MyOrdersNotifier`가 메모리(`const []`)에만 상태를 보관하고(`providers.dart:202`), `Order.toJson()`(`lib/models/order.dart:57-64`)에도 `token`이 직렬화되지 않는다.
   - 모바일 QR 웹(`?table=N`)에서는 카카오톡·카메라 전환 후 브라우저가 탭을 리로드하는 일이 잦아 주문 진행 상태와 `orderToken`이 통째로 사라진다. (데모에서는 수용 가능하나 실매장/Phase 3에서는 `sessionStorage` 또는 TTL이 있는 `SharedPreferences` 저장 필요.)
5. **[중간] 탭 백그라운드 처리 없음**:
   - `AppLifecycleListener` / `visibilitychange` 연동이 없다. 데스크톱 비활성 탭에서는 5초 폴링이 계속 돌아 Vercel 호출·DB 쿼리를 낭비하고, 모바일에서 탭을 다시 열었을 때는 즉시 갱신(`refreshNow()`)되지 않고 다음 타이머까지 대기한다.
6. **[보너스·소소] `409 conflict` 시 `CheckoutNotifier` 키 고착 & 장바구니 수량 상한 미체크**:
   - `CheckoutNotifier.submit()`(`providers.dart:174-180`)는 에러 시 `_changedWhileSending`이 아니면 `_key`를 유지한다. 만약 `OrderRejected('conflict')`가 발생하면 사용자가 재시도 버튼을 눌러도 같은 충돌 키를 무한 재전송한다(`conflict`일 때는 키를 새로 발급해야 함).
   - `CartNotifier.add()`(`providers.dart:86`)는 품목당 50개·총 100개 제한이 없어 초과 시 서버 `400` → 일반 "주문에 실패했어요. 다시 눌러 주세요" 메시지가 떠 재시도해도 계속 실패한다.

---

### 2-3. `?table=N` 손님 전용 모드에서 사장님 화면 진입 가능 여부

- **앱 UI 내부 경로 확인 결과**:
  - `tableFromLinkProvider`(`lib/state/providers.dart:42-45`)가 `1..99`를 반환하면 `HomePage`(`lib/ui/home_page.dart:29-70`)는 `customerOnly = true`가 되어 `body`에 `CustomerPage()`만 렌더링하고 `bottomNavigationBar`를 `null`로 제거한다. `ordersProvider`도 `watch`하지 않는다.
  - `CustomerPage`(`lib/ui/customer_page.dart`)와 `TableOrderApp`(`lib/main.dart:46-54`)에 `OwnerPage`로 이동하는 버튼·링크·네임드 라우트는 **없다**.
- **그러나 실제로 열려 있는 우회 경로·경계 케이스 3가지**:
  1. **URL 쿼리 제거로 즉시 우회 (웹 데모 구조적 한계)**: QR 링크가 `https://<host>/?table=1`이므로, 손님이 브라우저 주소창에서 `?table=1`만 지우면 즉시 `HomePage` 데모 모드(사장님 탭 노출) → "체험 사장님으로 로그인"(`/api/demo-login`)으로 사장님 화면에 진입할 수 있다. 공개 포트폴리오 데모에서는 의도된 체험 동선이지만, **실매장 전환 시에는 반드시 `/api/demo-login` 제거 및 사장님 앱/경로 분리 + 실제 비밀번호 인증**이 필요하다.
  2. **잘못된 `?table=` 값의 Fail-Open 동작 (`lib/state/providers.dart:42-45`)**: `?table=0`, `?table=100`, `?table=abc`처럼 `table` 파라미터가 존재하지만 범위를 벗어나면 `tableFromLinkProvider`가 `null`을 반환해 **사장님 탭이 보이는 데모 모드로 폴백**한다. `Uri.base.queryParameters.containsKey('table')`이면 잘못된 테이블 안내 화면을 띄우거나 손님 전용 모드를 유지하는 편이 안전하다.
  3. **공용 브라우저 `localStorage` 세션 잔존 (`lib/main.dart:22`)**: 같은 브라우저에서 사장님 로그인을 한 뒤 `?table=1`로 열면 UI는 `CustomerPage`만 보이지만, `Supabase.initialize()`가 `localStorage`의 사장님 JWT를 복원해 메모리에 들고 있으며 자동 갱신도 계속 돈다.
  4. *(소소한 코드 이슈)* `_TableQrDialog.linkFor()`(`lib/ui/owner_page.dart:260-269`)는 `port: base.port`를 무조건 넘기므로 `file://` 등 비-HTTP 환경(예: 위젯 테스트의 `Uri.base`)에서 `port: 0`이 붙을 수 있다. `base.replace(queryParameters: {'table': '$table'}, fragment: '')`가 더 깔끔하다.

---

## 3. 데모 공개 운영 위험 (Vercel Prod + Supabase Free)

### 3-1. `/api/demo-login` 남용 및 공용 데모 계정 파괴 위험
- **인메모리 Rate Limit 한계 (`api/_lib/ratelimit.js:4`)**: Vercel Serverless 인스턴스마다 별도 `Map`을 가지므로 콜드 스타트나 동시 요청 분산 시 IP당 5회/분 제한이 쉽게 우회된다.
- **Vercel 단일 송신 IP → Supabase Auth 한도 소진**: 여러 방문자(서로 다른 클라이언트 IP)가 `/api/demo-login`을 호출해도 모두 Vercel 서버에서 **동일한 `DEMO_OWNER_EMAIL`**로 `/auth/v1/token?grant_type=password`를 호출한다(+ Flutter의 `setSession(refresh)`가 `grant_type=refresh_token` 1회 추가). 봇이 IP를 바꿔 가며 `/api/demo-login`을 두드리면 Supabase Auth rate limit에 걸려 **모든 정상 방문자의 데모 로그인이 `503`으로 마비**된다.
- **[치명적 주의] 데모 JWT로 가능한 Supabase Auth 계정 파괴 벡터**:
  - `api/demo-login.js:3` 주석처럼 "Secure password change"로 비밀번호 변경은 막았더라도, 발급받은 유효한 `access_token`으로 공격자가 직접 Supabase Auth API에 요청할 수 있다:
    1. **`PUT /auth/v1/user`에 대용량 `data` (`user_metadata`) 주입 → 영구 DoS**: `user_metadata`는 이후 발급되는 **모든 Access Token JWT 페이로드에 그대로 포함**된다. 공격자가 16KB 이상 쓰레기 값을 넣으면 모든 방문자의 JWT가 HTTP 헤더 크기 한도(8~16KB)를 초과해 `/api/orders`와 Realtime이 영구 불능 상태가 된다.
    2. **`PUT /auth/v1/user`로 이메일 변경 시도**: Supabase Free 내장 SMTP 한도(시간당 2통) 소진 또는 설정 미흡 시 계정 탈취 위험.
    3. **`POST /auth/v1/logout?scope=global`**: 한 명이 호출하면 현재 접속 중인 **모든 데모 방문자의 사장님 세션을 일괄 만료**시킨다.
    4. **주문 일괄 삭제/상태 변조 트롤링**: `DELETE /api/orders`(rate limit 없음)를 반복 호출해 다른 체험자의 주문을 계속 지워버릴 수 있다.
- **대응 방향**:
  - 데모 배포 전: Supabase Auth 대시보드에서 **Signups 비활성화**, **Secure password change 활성화**, **이메일 변경 이중 확인(Double confirm)** 확인. `DELETE`/`PATCH`에 rate limit 추가, Flutter `setSession(refresh, accessToken: access)`로 Auth 호출 절반 절감.
  - 구조적 보강(선택/Phase 3): 데모 계정의 `raw_user_meta_data` 크기를 제한하는 Postgres 트리거(`auth.users` 수정 불가 시 주기적 정리 스크립트 또는 `tool/seed.mjs`에서 `user_metadata: {}` 초기화)를 두거나, **데모용 사장님 Realtime/API를 서버 프록시로 감싸고 클라이언트에 직접 GoTrue 세션을 노출하지 않거나**, 실매장 전환 시 `/api/demo-login` 자체를 제거한다.

### 3-2. 데모 주문 누적 문제 (자동 정리 필요 여부)
- **결론: 자동 정리가 반드시 필요하다.**
- **이유**:
  1. 현재는 누군가 수동으로 "데모 주문 지우기"를 누르지 않으면 `orders`·`order_items`·`order_secrets`가 영구 누적된다(IP당 20건/분 × 60분 = 시간당 1,200건 스팸 가능).
  2. `SupabaseStreamBuilder`가 `stream()` 시작마다 날짜 필터 없이 최대 1,000건을 긁어가므로(`remote_order_repository.dart:37`) 주문이 쌓일수록 사장님 로그인 속도와 egress가 악화된다.
  3. 당일 주문이 200건을 넘기면 `_fetchToday()`의 `.limit(200)`(`remote_order_repository.dart:52`) 때문에 "오늘 주문 N건 · 매출 X원" 집계가 틀어지고 오래된 미완료 주문이 화면에서 밀려난다.
  4. Supabase Free 저장 용량(500 MB) 및 Realtime 월 200만 메시지·동시 200연결 한도를 보호해야 한다.
- **권고**: 하루 1회(예: KST 새벽 4시) `created_at < now() - interval '24 hours'` 주문을 삭제하는 **Vercel Cron**(또는 GitHub Actions 스케줄 + 비밀 헤더 보호 엔드포인트 / Supabase `pg_cron`)을 둔다.

### 3-3. Supabase Free 7일 비활성 일시정지(Pause)
- **위험이 생각보다 크다**: 현재 Flutter의 `menuProvider`(`lib/state/providers.dart:21-24`)는 Supabase `menus` 테이블이 아니라 로컬 번들 `assets/menu.json`을 읽는다. 따라서 방문자가 데모 사이트를 열어서 메뉴만 구경하고 나가면 **Supabase DB 쿼리가 0건** 발생한다. 포트폴리오 링크를 7일간 아무도 주문/로그인하지 않으면 프로젝트가 자동 일시정지되어 면접관·방문자가 접속했을 때 `503` 오류가 난다.
- **권고**: 위 **일일 데모 주문 정리 Cron(또는 3~5일 주기 keep-alive Cron)**을 붙이면 "오래된 데모 주문 정리"와 "Supabase 7일 비활성 일시정지 방지" 두 문제를 작업 하나로 동시에 해결할 수 있다. (단, Supabase Free에서 `pg_cron`은 프로젝트가 이미 pause된 뒤에는 실행되지 않으므로 **외부(Vercel Cron 또는 GitHub Actions)**에서 호출해야 확실하다.)

---

## 4. 자동화 테스트 공백

이미 `tool/verify-db.mjs`·`tool/verify-realtime.mjs`로 실제 DB 핵심 보안 규칙을 잘 검증했지만, 리팩터링·회귀를 CI에서 자동으로 잡기 위해 아래 자동 테스트가 비어 있다.

### 4-1. Node API 단위 테스트 (`api_test/orders.test.mjs`)
- **인증은 됐으나 `owners` 테이블에 없는 일반 사용자** → `401 owner_only` 검증(현재 `ownerRoutes`는 항상 `[{ store_id: 'hankki' }]`만 반환).
- **`userFromJwt`의 Supabase Auth 5xx/타임아웃** → `503 db_unavailable` 검증(현재 버그 수정 후 회귀 방지).
- **`POST`/`GET`/`PATCH`/`DELETE` 각각의 `429 rate_limited`** 테스트(현재 `demo-login`만 429 테스트 있음).
- **`POST /api/orders`의 나머지 DB 에러 코드**: `too_many_qty`, `total_exceeded`, `unknown_store`(503/500), 잘못된 JSON 바디(400).
- **`GET /api/orders` 경계 케이스**: `order_secrets` 일치 직후 `orders`가 삭제돼 빈 배열일 때 `404`, 대소문자 혼합 UUID 토큰 일치 검증.
- **`PATCH /api/orders`**: 비-UUID `id` → `400`, `stale` 외 DB 에러 매핑.
- **`demo-login`**: Supabase가 `400`/`429`/`500` 반환 또는 네트워크 예외 시 `503`, `Cache-Control: no-store` 헤더 단언 추가(`api_test/orders.test.mjs:200-214`에 누락).

### 4-2. Flutter 저장소·Provider 단위 테스트 (`test/remote_order_repository_test.dart` 등)
- **`RemoteOrderRepository` 미테스트 메서드 전체**:
  - `advance()`: 200 성공, 409 stale 무시, 401/500 예외, 목록에 없거나 이미 `served`인 주문 no-op, `Authorization` 헤더 전송.
  - `clear()`: 204 성공, 401/500 예외.
  - `signInDemoOwner()`: 200 세션 설정, 429/503 예외, `refresh_token` 누락 예외.
  - `submit()`: 200 duplicate, 400 `unknown_item` / 409 `conflict` → `OrderRejected`, 429/503 → `Exception`.
  - `watch()`: 미로그인 시 빈 목록, 에러/재연결 복구 동작, 디바운스 동작.
- **`MyOrdersNotifier` (`lib/state/providers.dart:196-228`)**: 테스트 전무. 5초 폴링 상태 전이, 전체 `served` 시 타이머 정지, `dispose` 시 타이머 해제, `404` 삭제 주문 처리, 느린 응답 시 중첩 호출 방지.
- **`tableFromLinkProvider`**: 유효 범위(`1..99`) 및 경계값(`0`, `100`, `'abc'`, 누락).

### 4-3. Flutter 위젯 테스트 (`test/app_test.dart`)
- **`?table=N` 손님 전용 모드**: `tableFromLinkProvider.overrideWithValue(5)`로 `NavigationBar` 미렌더링, `OwnerPage` 미마운트, `AppBar` "5번 테이블" 표시, 주문 제출 시 `table == 5` 전달 확인.
- **사장님 로그인/로그아웃 흐름 (`_OwnerLogin` ↔ `_OwnerBoard`)**: `ownerSignedIn()`이 `false` → 로그인 카드 표시 → 실패 시 `loginFailed` 문구 → 성공 시 칸반 전환 → `signOut` 복귀.
- **`_MyOrdersBar` & 품절 에러 표시**: 주문 후 `#XXXX · 접수` 칩 표시 및 상태 변경 반영; `OrderRejected('sold_out', ['bibimbap'])` 시 현지화된 메뉴명(`품절된 메뉴가 있어요: 비빔밥`) 노출 확인.
- **`_OwnerBoard` 오류 UX**: `advance()`/`clear()` 실패 시 SnackBar 안내, `ordersProvider` 에러 시 오류/재연결 UI 표시.
- **`_TableQrDialog` 360px 반응형**: 모바일 폭(360px)에서 QR 다이얼로그 열었을 때 오버플로우 없음 검증(`owner_page.dart:277` `width: 520` 확인).

### 4-4. DB 검증 스크립트 보강 (`tool/verify-db.mjs`)
- **멀티 매장 격리(Store A 사장님 vs Store B 주문)**: `SELECT`, `advance_order(404)`, `DELETE`, Realtime 격리 검증.
- **비사장님 인증 사용자(`authenticated`이지만 `owners` 미등록)**: `orders` 읽기/Realtime/API 차단 검증.

---

## 5. 배포 전 필수 수정 vs Phase 3 이연 구분

### A. Vercel Prod 배포 전에 꼭 고칠 것 (Must-Fix)

| 우선순위 | 항목 | 위치 | 이유 |
|---|---|---|---|
| **P0** | `.vercelignore`에 `.env*`, `/docs`, `/supabase` 추가 | `.vercelignore` | 워크스페이스 `.env.local`(service_role 키 등) 업로드 위험 차단 |
| **P0** | Realtime 스트림 에러/끊김 시 영구 정지 복구 + `_OwnerBoard` 에러/재연결 UI | `lib/data/remote_order_repository.dart:31-41`, `lib/ui/owner_page.dart:100` | 일시적 네트워크 끊김 1회로 주방 화면이 조용히 영구 정지되는 장애 방지 |
| **P0** | `OwnerPage`의 `advance()`/`clear()` 예외 처리(`try/catch` + SnackBar + 중복 클릭 방지) 및 `_authHeader()` 만료 토큰 갱신 | `lib/ui/owner_page.dart:161, 244`, `lib/data/remote_order_repository.dart:118-121` | 1시간 후 절전 복귀·네트워크 실패 시 버튼 무반응/Unhandled Exception 방지 |
| **P0** | 손님 폴링 3종 수정: `GET /api/orders` rate limit 상향(예: 240/분), `404` 시 삭제 주문 제거·중단, `refreshNow()` 재진입 가드 | `api/orders.js:79`, `lib/data/remote_order_repository.dart:84-95`, `lib/state/providers.dart:196-226` | 공용 Wi-Fi/다건 주문 시 429 먹통, 데모 초기화 후 404 무한 폴링 방지 |
| **P1** | Node API 보안·에러 매핑 정리: `PATCH`/`DELETE` rate limit 추가, `userFromJwt` 5xx/타임아웃→`503`, `unknown_store`→`503`, 잘못된 JSON→`400`, `POST` `Cache-Control: no-store` | `api/orders.js:23-26, 68, 71, 114-133`, `api/_lib/supabase.js:39-51` | 데모 JWT 남용 방어 및 장애/입력 오류 응답 정확성 확보 |
| **P1** | `watch()`를 `onPostgresChanges` + 디바운스(200~300ms)로 전환 & 자정 경계 미완료 주문 포함(`status <> 'served'`) | `lib/data/remote_order_repository.dart:37-53` | 초기화 50건 삭제 시 50회 연쇄 재조회·초기 무제한 스캔·자정 주문 증발 방지 |
| **P1** | 일일 데모 주문 자동 정리 + Supabase 7일 비활성 일시정지 방지용 외부 Cron 1개 추가(GitHub Actions 또는 Vercel Cron) + Supabase Auth 설정 재확인(회원가입 차단, Secure password change, 이메일 변경 보호) | 신규 cron 또는 워크플로우, Supabase 대시보드 | 공개 데모 방치 시 7일 pause 및 DB 누적 방지 |
| **P2** | `signInDemoOwner()`에서 `setSession(refresh, accessToken: access)` 전달, `?table=invalid` fail-closed 처리, `409 conflict` 시 `CheckoutNotifier` 키 회전 | `lib/data/remote_order_repository.dart:134-136`, `lib/state/providers.dart:42-45, 174-180` | Auth 호출 절반 절감, 잘못된 QR 파라미터의 사장님 탭 노출 및 충돌 키 고착 방지 |

### B. Phase 3로 미뤄도 되는 것 (Can-Defer)

- **메뉴 DB 실시간 연동** (`menuProvider`를 `assets/menu.json` → Supabase `menus` 조회로 전환, 품절 배지/가격 실시간 반영): 데모 메뉴가 고정인 Phase 2에서는 정적 JSON으로도 시연 가능(단, DB에서 수동으로 품절/가격을 바꾸면 제출 전까지 UI에 안 보인다는 점만 인지).
- **손님 "내 주문" 새로고침 영속화** (`sessionStorage`/`SharedPreferences` + TTL/정리) 및 **탭 백그라운드 폴링 일시정지**(`AppLifecycleListener`) / 손님 상태 Realtime·SSE 전환.
- **분산 Rate Limit 도입** (Upstash Redis / Vercel KV / WAF) — 공개 데모 초기에는 인메모리 보강으로 충분.
- **실매장용 사장님 인증 전환**: 이메일·비밀번호 로그인 UI, `/api/demo-login` 제거(또는 환경변수 플래그), `?table=N`과 사장님 경로 물리 분리, `STORE_ID` 멀티 매장 동적화, 데모 계정의 `user_metadata` 남용 구조적 제거(실제 개별 사장님 계정으로 대체되면서 자연 해소).
- **세부 리팩터링 및 최적화**: `GET /api/orders` 단일 RPC(`get_order_by_token`)로 왕복 2회→1회 축소, `order_items.order=id.asc` 명시, `normalizeItems`의 `localeCompare` → 코드포인트 비교, `menu.id` 정규식 계약 문서화, `_TableQrDialog.linkFor`의 `Uri.base.replace(...)` 정리, `RemoteOrderRepository.dispose()` 추가, 장바구니 클라이언트 수량 상한(50/100) 안내.
- **비핵심 자동화 테스트 확충**: 멀티 매장/비사장님 DB 검증 스크립트, QR 다이얼로그 360px 위젯 테스트 등(단, 위 Must-Fix 항목 수정 시 해당 회귀 단위 테스트는 함께 추가 권장).
