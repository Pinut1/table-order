# Phase 2 DB 설계 검토 (`supabase/migrations/001_orders.sql`)

> **검토 대상**: `supabase/migrations/001_orders.sql` (브랜치 `phase2-realtime-orders`, DB 미적용 초안)  
> **전제 아키텍처**: 손님(비로그인)은 Vercel Node API(`service_role`) → PostgREST RPC(`create_order`)·주문 상태 조회만 사용 / 사장님은 Supabase Auth 로그인(데모 1클릭 포함) + Realtime `orders` 구독(RLS) + `PATCH /api/orders` → `advance_order`  
> **범위**: 읽기 전용 검토 문서 (코드·마이그레이션 파일 직접 수정 없음)

---

## 0. 총평 및 우선순위 요약

전체 골격(**손님 직접 DB 쓰기 차단 + 서버 가격/품절 계산 + 멱등성 키 + 사장님 RLS + Realtime**)은 Phase 2 방향성에 정확히 부합합니다. 특히 Supabase 기본 함수 권한을 의식해 `public, anon, authenticated` 3곳에서 모두 `REVOKE`한 점과 `gen_random_uuid()` 선택은 실무 감각이 좋습니다.

다만 **DB에 적용하기 전에 반드시 고쳐야 할 치명적·중요 이슈 7건**이 있습니다.

| 우선순위 | 분류 | 핵심 문제 |
|---|---|---|
| **P0 (필수)** | 보안 / Realtime | `orders.order_token`이 `orders` 테이블 컬럼에 있어 **사장님(공개 데모 계정 포함)의 `SELECT *` 및 Realtime WebSocket 페이로드로 모든 손님의 비밀 토큰이 그대로 노출**됨 → `order_secrets` 테이블 분리 필요 |
| **P0 (필수)** | 정합성 / 보안 | `idempotency_key`가 전역 UNIQUE이고 재사용 시 `store_id`·`table_no`를 비교하지 않음. `payload_hash`가 `items`만 해시하면 **다른 테이블/다른 매장의 동일 키 요청이 기존 주문과 `order_token`을 반환**함 |
| **P0 (필수)** | 동시성 (TOCTOU) | `create_order`가 `menus`를 잠금 없이 3번 조회(`READ COMMITTED`) → (1) 품절 체크~INSERT 사이 품절 통과, (2) 가격 변경 시 **`orders.total` ≠ `sum(order_items.unit_price * qty)` 회계 불일치** → `ORDER BY m.id FOR SHARE` 필요 |
| **P0 (필수)** | SQL 버그 / 제약 | `p_items = NULL` 시 검증 통과 후 크래시, `qty` 비정수/오버플로우 미처리, **`order_items` 중복 `menu_id` 허용으로 `qty <= 50` 상한 우회** |
| **P1 (권장)** | 보안 / Supabase | `SECURITY DEFINER` 함수의 `set search_path = public`은 `pg_temp` 선행 검색에 노출 → `set search_path = ''` + 스키마 한정 필요. `advance_order`에 `p_store_id` 검증 누락. 테이블 `TRUNCATE` 등 기본 권한 미회수 |
| **P1 (권장)** | 데모 계정 방어 | 공개 데모 계정 JWT로 공격자가 `supabase.auth.updateUser({ password })`를 호출하면 **시연 계정이 탈취되어 면접 데모가 망가짐** → 서버 `/api/demo-login` 경유 + `Secure password change` + `Disable Signup` 필수 |
| **P2 (보강)** | 동시성 / 성능 | `unique_violation` 예외 핸들러의 `not found`/제약명 미확인 버그 → `INSERT ... ON CONFLICT DO NOTHING` 전환. `menus(store_id, sort, id)` 등 인덱스 보강, RLS `(select auth.uid())` InitPlan 최적화 |

---

## 1. SQL 오류 · Supabase 특이사항

### 1-1. `create_order` 입력 검증 누락 및 런타임 오류

1. **`p_items IS NULL` 크래시 (`001_orders.sql:102`)**
   - `jsonb_typeof(NULL) <> 'array'`는 SQL 3치 논리에서 `NULL`(falsy)이므로 `if` 분기를 통과하고, 117줄 `jsonb_array_elements(NULL)`에서 미처리 예외(`22023`)가 발생합니다.
   - `p_items is null or jsonb_typeof(p_items) <> 'array'`로 명시해야 합니다.
2. **비정형 `p_items` 원소 및 `qty` 캐스팅 예외 (`117, 131, 149`)**
   - 원소가 객체가 아니거나 `qty`가 `"abc"`, `1.5`, `null`, `999999999999`일 때 `(i->>'qty')::int`가 raw SQL 예외(`22P02`, `22003`)를 던집니다.
   - `qty`가 `null`이면 131줄 `sum()`에서는 조용히 무시되었다가 149줄 `order_items.qty NOT NULL`에서 실패합니다.
   - **주의**: SQL `WHERE`의 `OR` 조건은 플래너가 순서를 바꿀 수 있어 정규식과 `::int` 캐스팅을 나란히 쓰면 여전히 캐스팅 에러가 날 수 있습니다. **`CASE WHEN ... THEN (elem->>'qty')::int ... ELSE false END`**로 순차 평가를 보장해야 합니다.
3. **중복 `menu_id`로 `qty <= 50` 우회 (`148-150`, `46-53`)**
   - `[{"id":"bibimbap","qty":30}, {"id":"bibimbap","qty":30}]`을 보내면 `order_items`에 `UNIQUE (order_id, menu_id)`가 없어 두 줄이 그대로 들어가고 품목당 최대 50개 제약을 우회합니다.
4. **빈 `idempotency_key`, 범위 밖 `table_no`, `m.store_id` 조인 누락**
   - `idempotency_key = ''`는 `NOT NULL`을 통과해 서로 다른 주문이 충돌합니다.
   - `p_table_no` 범위(1~99) 위반 시 JSON 에러 대신 raw `23514 check_violation`이 발생합니다.
   - 124·132·150줄 `join menus m on m.id = i->>'id'`에 `and m.store_id = p_store_id`가 빠져 있습니다(현재는 `menus.id`가 전역 PK라 우연히 동작하지만 방어적 조인 조건으로 반드시 포함해야 합니다).
5. **`int4` 곱셈 오버플로우 (`131`)**
   - `m.price * (i->>'qty')::int`는 `int4 * int4` 연산이라 큰 값에서 `sum()` 이전에 오버플로우가 날 수 있습니다. `m.price::bigint * (elem->>'qty')::bigint`로 계산 후 상한 검증을 거쳐야 합니다.

### 1-2. `SECURITY DEFINER`, `search_path`, RLS 상호작용

- **`search_path = public`의 `pg_temp` 함정 (`93, 158, 169`)**:
  - PostgreSQL에서 `set search_path = public`만 지정하면 **`pg_temp`가 `public`보다 먼저 암묵적으로 검색**됩니다.
  - PostgreSQL 공식 문서 및 Supabase Security Advisor 권장대로 **`set search_path = ''`**를 쓰고 함수 내부의 모든 객체에 `public.orders`, `public.order_json(...)`처럼 스키마를 명시해야 합니다(최소한 `set search_path = public, pg_temp`로 `pg_temp`를 맨 뒤로 밀어야 함).
- **`SECURITY DEFINER`와 RLS**:
  - Supabase 마이그레이션을 실행하는 `postgres` 역할은 `BYPASSRLS` 속성을 가지므로 `SECURITY DEFINER` 함수 내부 쿼리는 RLS를 우회합니다.
  - 사실 `service_role`도 `BYPASSRLS`를 가지므로 `service_role`만 호출하는 RPC라면 `SECURITY INVOKER`로 두어도 동작하며, 실수로 `authenticated`에 `EXECUTE`를 부여했을 때 피해 반경이 작습니다. 다만 향후 호출 주체 일관성과 내부 헬퍼(`order_json`) 격리를 위해 `SECURITY DEFINER`를 유지한다면 **`set search_path = ''` + `REVOKE ALL`** 조합을 반드시 지켜야 합니다.

### 1-3. `REVOKE / GRANT` 대상과 Supabase 기본 권한 주의점

- **잘한 점 (`181-186`)**: Supabase는 `public` 스키마에 `ALTER DEFAULT PRIVILEGES ... GRANT ALL ON FUNCTIONS TO anon, authenticated, service_role`이 설정되어 있으므로 `from public`만 회수하면 `anon`/`authenticated`가 그대로 호출할 수 있습니다. `public, anon, authenticated` 세 곳에서 모두 `REVOKE`한 것은 정확합니다.
- **보완해야 할 3가지**:
  1. **`order_json(uuid)`의 불필요한 `service_role` 노출 (`185`)**: `order_json`이 `create_order`·`advance_order` 내부 헬퍼일 뿐 Node가 `/rpc/order_json`을 직접 부르지 않는다면 `grant execute ... to service_role`을 빼서 PostgREST RPC 표면을 줄이세요(내부 호출은 `postgres` 소유자로 실행되므로 권한 불필요). 반대로 `GET /api/orders`에서 직접 호출할 계획이라면 유지하되 `service_role`만 허용합니다.
  2. **함수 오버로드 함정**: 추후 `create_order`나 `advance_order`의 파라미터 목록을 바꾸어 `create or replace function`을 실행하면 기존 함수가 덮어쓰이지 않고 **새 오버로드가 생성**되며, 새 오버로드는 Supabase 기본 권한으로 `anon`/`authenticated`에 **자동 개방**됩니다. 시그니처 변경 마이그레이션에서는 반드시 구 시그니처 `DROP FUNCTION`과 신 시그니처 `REVOKE`를 함께 작성해야 합니다.
  3. **테이블 레벨 기본 권한(`TRUNCATE` 등) 미회수**: Supabase 기본 권한으로 `anon`/`authenticated`에 모든 `public` 테이블의 `ALL` 권한(`INSERT`, `UPDATE`, `DELETE`, `TRUNCATE` 포함)이 부여됩니다. **PostgreSQL RLS는 `TRUNCATE`에 전혀 적용되지 않습니다.** PostgREST가 `TRUNCATE`를 노출하지는 않지만, 심층 방어 원칙상 `anon`·`authenticated`에서 모든 쓰기/TRUNCATE 권한을 회수하고 필요한 `SELECT`만 명시적으로 `GRANT`해야 합니다.

### 1-4. `supabase_realtime` Publication 및 Realtime RLS 적용 조건

현재 `alter publication supabase_realtime add table orders;` (`190`)는 정상이며, Supabase Realtime(`postgres_changes`)이 RLS를 올바르게 적용하기 위한 조건과 주의점은 다음과 같습니다.

1. **Realtime RLS 동작 필수 조건**:
   - 대상 테이블이 `supabase_realtime` publication에 포함되어야 함 (충족).
   - 구독 클라이언트가 유효한 `authenticated` JWT로 WebSocket을 연결해야 함 (`auth.uid()` 평가 근거).
   - 테이블에 `ENABLE ROW LEVEL SECURITY`가 켜져 있고, `authenticated` 역할에 **테이블 `SELECT` GRANT** + **`FOR SELECT TO authenticated` RLS 정책**이 모두 존재해야 함 (충족).
2. **`REPLICA IDENTITY`와 `UPDATE`/`DELETE` 이벤트**:
   - 기본 `REPLICA IDENTITY DEFAULT`에서 `INSERT`·`UPDATE`의 `payload.new`에는 전체 컬럼이 담기고 RLS도 정상 평가됩니다.
   - 반면 `payload.old`에는 PK(`id`)만 담깁니다. 현재 설계는 `INSERT`와 `UPDATE`의 새 상태(`new.status`)만 사용하므로 WAL 쓰기 부하를 늘리지 않기 위해 **`DEFAULT` 유지가 합리적**입니다. 단, 추후 "데모 주문 삭제"(`DELETE`)를 Realtime으로 즉시 반영하려면 `ALTER TABLE public.orders REPLICA IDENTITY FULL`을 켜거나 클라이언트에서 재조회해야 합니다.
3. **`orders` INSERT 이벤트 수신 시 `order_items` 조회 흐름**:
   - `create_order()`는 단일 트랜잭션으로 `orders`와 `order_items`를 모두 삽입한 뒤 `COMMIT`합니다. 논리 복제는 `COMMIT` 시점에 발행되므로, 사장님 클라이언트가 `orders` INSERT 이벤트를 받은 시점에는 `order_items`도 이미 커밋되어 있습니다.
   - 다만 `orders` Realtime 페이로드에는 `order_items`가 포함되지 않으므로, 사장님 화면은 `INSERT` 이벤트 수신 시 `order_items`를 추가 조회(예: `from('orders').select('..., order_items(...)').eq('id', payload.new.id)`)해야 메뉴 상세를 표시할 수 있습니다. (이 때문에 `order_items_owner_read` RLS와 `authenticated` `SELECT` 권한이 필수입니다.)
4. **RLS 내 `auth.uid()` InitPlan 최적화 (`71, 76, 81`)**:
   - Realtime WALRUS는 변경 이벤트 1건당 활성 구독자마다 RLS를 평가합니다. `auth.uid()`를 직접 호출하면 행마다 함수가 재실행될 수 있으므로, **`(select auth.uid())`**로 감싸 쿼리당 1회만 평가(InitPlan)되게 최적화해야 합니다.

### 1-5. `gen_random_uuid()` 사용 가능 여부

- **문제없이 사용 가능합니다 (`34, 41`).**
- PostgreSQL 13부터 `gen_random_uuid()`는 `pgcrypto` 확장 없이 **`pg_catalog` 내장 함수**로 제공됩니다(Supabase는 PostgreSQL 15/17 사용).
- `set search_path = ''`를 적용해도 `pg_catalog`는 항상 암묵적으로 검색되므로 오류 없이 동작합니다. (반면 `uuid_generate_v4()`는 `extensions` 스키마에 있어 `search_path` 제한 시 실패하므로 `gen_random_uuid()`가 올바른 선택입니다.)

---

## 2. `create_order` 동시성 분석

### 2-1. 같은 `idempotency_key` 동시 2건 & `unique_violation` 처리

현재 코드(`107-114`, `134-146`)의 흐름을 `READ COMMITTED`(PostgreSQL 기본 격리 수준)에서 추적하면:

1. **정상 경합 흐름**:
   - 트랜잭션 A, B가 동시에 107줄 `SELECT`에서 `not found` → 135줄 `INSERT` 도달.
   - A가 먼저 유니크 인덱스 엔트리를 잠그고, B는 A가 `COMMIT`/`ROLLBACK`할 때까지 자동 대기.
   - A가 `orders`와 `order_items`를 모두 넣고 `COMMIT`하면 B가 깨어나며 `unique_violation` 발생 → 140줄 `SELECT`와 144줄 `order_json()`은 `READ COMMITTED`의 문장별 새 스냅샷으로 A가 커밋한 `orders` + `order_items`를 모두 정상 조회합니다.
2. **현재 예외 처리의 3가지 결함**:
   - **결함 A (`not found` 미검사 및 제약명 미확인)**: `exception when unique_violation`은 어떤 UNIQUE 제약에서 터졌는지 구분하지 않습니다. 또한 140줄 `select * into v_existing`에서 행을 못 찾으면(`not found`) 141줄 `NULL <> p_payload_hash`가 `NULL`(falsy)이 되어 **`{"status":"existing","order":null,"order_token":null}`이라는 깨진 성공 응답**을 반환합니다.
   - **결함 B (SAVEPOINT 비용)**: PL/pgSQL `begin ... exception`은 매 호출마다 내부 서브트랜잭션(SAVEPOINT)을 열어 XID를 소비합니다.
   - **결함 C (`store_id`·`table_no` 미검증 — 매우 중요)**: `payload_hash`가 정렬된 `items`만 해시하는 현재 설계에서, 같은 `idempotency_key`와 같은 `items`로 **`table_no`를 바꿔 재요청하거나 다른 `store_id`로 요청**하면 `conflict`가 아닌 `existing`으로 기존 주문과 `order_token`이 반환됩니다!
3. **권장 해법**:
   - 유니크 제약을 **`unique (store_id, idempotency_key)`**로 매장 스코프 분리.
   - Node API에서 `payload_hash = SHA-256("${storeId}|${tableNo}|${sortedItems}")`로 계산하고, DB에서도 `v_existing.table_no <> p_table_no or v_existing.payload_hash <> p_payload_hash`를 이중 검증.
   - `begin ... exception when unique_violation` 대신 **`INSERT ... ON CONFLICT (store_id, idempotency_key) DO NOTHING RETURNING * INTO v_order`** 사용 (SAVEPOINT 없음, 정확히 멱등성 제약 충돌만 처리, `not found` 시 재조회 + 재조회 실패 예외 처리).

### 2-2. 품절 체크와 INSERT 사이 경합(TOCTOU) + 가격 합계 불일치 버그

현재 `create_order`는 `READ COMMITTED`에서 `menus` 테이블을 잠금 없이 3번 별도 `SELECT`합니다(`118`, `124`, `132`, `150`). 이로 인해 **2가지 TOCTOU 버그**가 발생합니다.

1. **품절 TOCTOU**: 124줄 품절 체크 통과 직후 사장님이 `is_sold_out = true`로 `UPDATE`·`COMMIT` → 품절된 메뉴로 주문이 정상 생성됨.
2. **가격·메뉴명 스냅샷 불일치 (`orders.total` ≠ `order_items` 합계)**:
   - 132줄 `sum(m.price * qty)` 실행 직후 사장님이 가격을 9,500원 → 10,500원으로 수정·커밋.
   - 150줄 `INSERT INTO order_items SELECT ... m.price`는 새 스냅샷(10,500원)을 읽음.
   - 결과: `orders.total = 9500`, `order_items.unit_price = 10500`으로 **한 주문서 안의 금액이 영구적으로 어긋남**.

**권장 해법: 대상 `menus` 행에 `ORDER BY m.id FOR SHARE` 잠금**

```sql
perform 1
from public.menus m
where m.store_id = p_store_id
  and m.id = any(v_item_ids)
order by m.id
for share;
```

- **왜 `FOR KEY SHARE`가 아닌 `FOR SHARE`인가?**
  - `FOR KEY SHARE`는 PK/UK 변경과 `DELETE`만 막고 `is_sold_out`·`price` 같은 일반 컬럼 `UPDATE`는 막지 못합니다.
  - **`FOR SHARE`**는 다른 손님들의 동시 주문(`FOR SHARE`)과는 **전혀 블로킹 없이 병렬 실행**되면서, 사장님의 품절·가격 수정(`UPDATE`가 잡는 `FOR NO KEY UPDATE` 잠금)과만 상호 배타적으로 직렬화됩니다.
- **왜 `ORDER BY m.id`인가?**
  - 사장님이 여러 메뉴를 한 트랜잭션에서 수정하거나 추후 재고 차감(`FOR UPDATE`)을 붙일 때 잠금 획득 순서를 일관되게 고정해 **데드락을 원천 차단**합니다.
- **동작 보장**:
  - 사장님 품절 `UPDATE`가 먼저 커밋되면 → `create_order`가 `FOR SHARE` 대기 후 최신 커밋 행을 읽어 `sold_out` 거절.
  - `create_order`가 `FOR SHARE`를 먼저 잡으면 → 사장님 `UPDATE`가 주문 커밋까지 대기 → 품절 체크·총액 계산·`order_items` 삽입이 **100% 동일한 `menus` 행 상태**에서 완료됨.

---

## 3. 보안 점검

### 3-1. `anon` / `authenticated`의 테이블·RPC 접근 경로

| 대상 | 현재 상태 | 잠재 경로 및 조치 |
|---|---|---|
| `create_order`, `advance_order` | `public, anon, authenticated` `REVOKE` 완료 | 안전. 단, `advance_order`에 `p_store_id` 추가하여 DB 계층에서도 소속 매장 강제 검증 필요 |
| `order_json` | `service_role`에 `GRANT EXECUTE` | Node가 직접 호출하지 않는다면 `service_role` 권한도 제거해 RPC 표면 축소 |
| `stores`, `menus` | RLS로 `SELECT`만 허용 | `anon`, `authenticated`에서 `INSERT, UPDATE, DELETE, TRUNCATE` 명시적 `REVOKE` |
| `owners`, `orders`, `order_items` | RLS `to authenticated`만 `SELECT` | `anon`에 `REVOKE ALL`, `authenticated`에는 `SELECT`만 남기고 `INSERT, UPDATE, DELETE, TRUNCATE` `REVOKE` |
| `order_secrets` (신규 분리) | — | RLS 활성화(정책 0개) + `REVOKE ALL FROM public, anon, authenticated` (`service_role` 전용) |

### 3-2. `order_token` 노출 경로 3곳과 해결책

1. **경로 1 (가장 심각): 사장님 `SELECT *` 및 Realtime WebSocket 페이로드 노출**
   - PostgreSQL RLS는 **행(row)**만 필터링하고 **컬럼(column)**은 숨기지 못합니다.
   - 특히 **Supabase Realtime(`postgres_changes`)은 WAL의 전체 행을 전송하므로, 컬럼 단위 `REVOKE SELECT (order_token)`을 걸더라도 WebSocket `payload.new.order_token`에 평문 토큰이 그대로 노출**됩니다.
   - 데모 사장님 1클릭 로그인은 누구나 접속 가능하므로, 방문자가 DevTools Network → WS 탭만 열면 현재 들어오는 모든 손님의 `order_token`을 수집할 수 있습니다.
   - **근본 해결**: `order_token`을 `orders`에서 제거하고 **`public.order_secrets(order_id PK, order_token)` 테이블로 분리**합니다. `order_secrets`는 `supabase_realtime`에 등록하지 않고 `anon`/`authenticated` 권한을 전면 회수하면 어떤 경로로도 새지 않으면서, `create_order`의 멱등성 재시도(`status: 'existing'`) 복구에도 정상적으로 토큰을 돌려줄 수 있습니다.
2. **경로 2: `GET /api/orders?id=<uuid>&token=<uuid>` URL 쿼리 유출**
   - URL 쿼리스트링의 `token`은 브라우저 방문 기록, Vercel 함수/액세스 로그, `Referer` 헤더에 남습니다.
   - **권장**: `GET /api/orders?id=<uuid>` + **`X-Order-Token: <uuid>` 요청 헤더**로 전달하고, 응답에 **`Cache-Control: no-store`**를 강제하세요. 서버 비교 시 `crypto.timingSafeEqual`을 사용하고 IP/주문 ID 기준 레이트 리밋을 겁니다.
3. **경로 3: 약한 `idempotency_key`로 `existing` 응답 탈취**
   - 누군가 타인의 `idempotency_key`와 `items`를 맞히면 `create_order`가 `existing`과 함께 `order_token`을 반환합니다.
   - 프론트엔드는 UUID v4(122비트 엔트로피)를 생성하고, DB에서도 `idempotency_key` 최소 길이(예: 16자 이상 또는 UUID 형식)를 강제해 `"1"`, `"order-1"` 같은 추측 가능한 키를 거부해야 합니다.

### 3-3. Realtime으로 다른 매장 주문이 새는지 여부

- `orders_owner_read`(`exists (select 1 from owners o where o.user_id = (select auth.uid()) and o.store_id = orders.store_id)`)와 `owners_self`(`user_id = (select auth.uid())`)가 모두 활성화되어 있으므로, **Supabase Realtime WALRUS가 구독자의 `auth.uid()`로 평가할 때 타 매장 주문은 차단**됩니다.
- 클라이언트가 Realtime 구독 시 `filter: 'store_id=eq.xxx'`를 조작하거나 제거하더라도 RLS가 최종 보안 경계로 작동합니다.
- **추가 방어 (`advance_order` 매장 소속 검증)**:
  - 현재 `advance_order(p_order_id uuid, p_from text)`는 `store_id`를 받지 않아 Node API의 사전 소속 확인에만 전적으로 의존합니다.
  - **`advance_order(p_order_id uuid, p_store_id text, p_from text)`**로 변경해 `where id = p_order_id and store_id = p_store_id and status = p_from`을 강제하면, Node 쪽 버그가 있더라도 타 매장 주문 상태 변경이 DB에서 원천 차단되고 Node의 `orders` 사전 조회 왕복 1회도 줄일 수 있습니다.

---

## 4. 사장님 데모 계정 공개(1클릭 로그인)의 위험과 최소 방어

1클릭 로그인은 포트폴리오 시연에 필수적이지만, **로그인 세션(JWT)이 전 세계에 공개**된다는 전제로 최소 방어선을 세워야 합니다.

### 4-1. 주요 위험

1. **데모 계정 비밀번호/이메일 탈취 (가장 치명적)**
   - Supabase Auth에서 로그인한 사용자(`authenticated`)는 자기 JWT만으로 `PUT /auth/v1/user` (`supabase.auth.updateUser({ password: '...' })`)를 호출해 **데모 계정 비밀번호를 바꿀 수 있습니다**.
   - 누군가 비밀번호를 바꾸면 이후 면접관이 1클릭 로그인을 눌렀을 때 즉시 로그인 실패로 이어집니다.
2. **회원가입(Sign-up) 개방 시 스팸 및 쿼터 고갈**
   - 새 가입자가 `owners` 테이블에 행이 없으므로 주문 열람·상태 변경 권한은 얻지 못합니다(`owners` 권한 한정은 유효).
   - **그러나** 회원가입이 열려 있으면 봇이 `auth.users`를 채우고 Supabase Free 티어의 이메일 발송 한도(시간당 극소수)를 고갈시켜 정상 운영을 방해합니다.
3. **데모 매장 데이터 훼손 및 API 남용**
   - 공개 데모 JWT로 봇이 모든 주문을 `served`로 밀거나, Phase 3에서 메뉴 수정/AI 번역 초안 API가 열리면 메뉴명 변조·전 메뉴 품절·LLM 과금을 유발할 수 있습니다.

### 4-2. 포트폴리오 수준 최소 방어 체크리스트

1. **회원가입 전면 비활성화 (`Disable Signup`) + 익명 로그인 비활성화**
   - Supabase Dashboard → Authentication → Settings에서 신규 가입을 끄고, 데모 사장님 계정은 Dashboard/Admin API로 1개만 미리 생성합니다.
2. **비밀번호를 클라이언트 번들에서 제거 + `Secure password change` 활성화 (핵심)**
   - Flutter 웹 번들에 데모 이메일/비밀번호를 직접 넣지 말고, **`POST /api/demo-login` Node 엔드포인트**가 서버 환경변수(`DEMO_OWNER_EMAIL`, `DEMO_OWNER_PASSWORD`)로 Supabase Auth 로그인을 수행해 세션 토큰만 반환하도록 구성합니다(IP 레이트 리밋 적용).
   - 동시에 Supabase Auth 설정에서 **`Secure password change`(기존 비밀번호 확인 필수)**를 활성화합니다.
   - **효과**: 공격자가 `/api/demo-login`으로 JWT를 얻더라도 **원본 비밀번호를 모르므로 `updateUser({ password })`로 비밀번호를 바꿀 수 없습니다.** (이메일 변경 역시 이메일 인증을 요구하므로 차단됨.)
3. **`owners` 권한 한정 + 데모 매장 격리**
   - Phase 2(주문 조회·상태 전이) 범위에서는 `owners` 테이블로 권한을 매장 단위로 한정하는 것으로 충분합니다.
   - 단, 데모 계정은 반드시 전용 매장(`store_id = 'demo'`)에만 연결하고, `owners` 테이블 쓰기 권한을 차단해 스스로 타 매장에 등록하지 못하게 막습니다.
4. **레이트 리밋 & 주기적 데모 리셋 (Phase 3 대비)**
   - `POST /api/orders`, `GET /api/orders`, `PATCH /api/orders`, `POST /api/demo-login` 모두 엔드포인트별 IP 레이트 리밋을 적용합니다.
   - Phase 3에서 메뉴 수정이 붙으면 데모 매장의 메뉴/주문을 매일 새벽(예: GitHub Actions 크론, 슬립 방지 헬스체크와 함께) 초기 시드로 복원하고, 메뉴 가격(`0..1,000,000`)·텍스트 길이·일일 AI 번역 호출 횟수를 제한합니다.

---

## 5. 빠진 인덱스 · 제약 · 상한 · 스키마 세목

### 5-1. 빠진 인덱스

| 테이블 | 추가 권장 인덱스 | 용도 |
|---|---|---|
| `menus` | `create index menus_store_sort on public.menus (store_id, sort, id);` | 손님·사장님 매장별 메뉴 목록 조회(`WHERE store_id = $1 ORDER BY sort`) 및 FK 조인 (현재 `menus`에 `store_id` 인덱스 전무) |
| `owners` | `create index owners_store_id on public.owners (store_id);` | 매장별 사장님 조회 및 `stores` FK 참조 시 Seq Scan 방지 |
| `orders` | `create index orders_store_active on public.orders (store_id, created_at desc) where status <> 'served';` | 사장님 칸반의 미완료(`received`/`cooking`) 주문 조회 최적화 (부분 인덱스) |

*(참고: `unique (store_id, idempotency_key)`는 자동으로 복합 유니크 인덱스를 생성하며, `order_secrets(order_id)`는 PK 인덱스로 O(1) 조회됩니다.)*

### 5-2. 빠진 제약 · 컬럼 및 범위 검토

1. **`qty` 상한 (`order_items.qty`)**:
   - 품목당 `between 1 and 50`은 단체 손님까지 수용하면서 오타(9999개)를 막는 적절한 상한입니다.
   - 반드시 **`unique (order_id, menu_id)`**를 추가하고 `create_order`에서 중복 `id` 거부 + **주문당 품목 종류 최대 50종, 총 수량 최대 100개**를 제한해 분할 우회와 대량 삽입 DoS를 막아야 합니다.
2. **`table_no` 범위 (`orders.table_no`)**:
   - `between 1 and 99`는 일반 식당·포트폴리오 테이블오더로 적절합니다.
   - `create_order` 초입에서도 선검증해 raw `check_violation` 대신 `{"error":"invalid_table"}`를 반환하도록 통일하세요.
3. **기타 누락 제약·컬럼**:
   - `stores.menu_version`: `check (menu_version >= 1)` 및 `stores.name`: `check (length(trim(name)) between 1 and 100)`
   - `menus.price`: `check (price between 0 and 10000000)` (비정상 고액·오버플로우 방어)
   - `menus.name_ko`, `menus.description_ko`, `menus.category`: 빈 문자열/과도한 길이 방어
   - `orders.idempotency_key`: `unique (store_id, idempotency_key)` + `check (length(trim(idempotency_key)) between 16 and 128)` (UUID v4 36자 수용, 추측 가능한 짧은 키 차단)
   - `orders.payload_hash`: `check (payload_hash ~ '^[0-9a-f]{64}$')` (SHA-256 소문자 hex 강제)
   - `orders.total`: `check (total between 0 and 100000000)`
   - `orders.updated_at`: `timestamptz not null default now()` 추가 → `advance_order`에서 `updated_at = now()` 갱신 (상태 전이 시각 기록)
   - `order_items.unit_price`: `check (unit_price between 0 and 10000000)` 누락 보강
   - `order_items.menu_id`: `menus(id)` FK를 의도적으로 두지 않은 것은 "메뉴 삭제 후에도 과거 주문서 보존" 관점에서 합리적입니다(주석으로 의도 명시 + 빈 문자열 방지 체크 추가).
4. **참고: `menus.id` 전역 PK vs 복합 PK `(store_id, id)`**
   - 현재 `menus.id text primary key`는 단일 데모 매장(기존 `assets/menu.json`의 `'bibimbap'` 등 slug 그대로 사용)에서는 간결합니다.
   - 다만 추후 2개 이상 매장이 동시에 `'cola'`, `'bibimbap'` 같은 동일한 slug ID를 써야 한다면 `primary key (store_id, id)`로 바꿔야 합니다. 당장 단일 매장 중심이라면 `id text primary key`를 유지하되 `menus_store_sort` 인덱스와 `m.store_id = p_store_id` 조인 조건을 습관화해 두는 것이 현실적인 타협점입니다.

---

## 6. 권장 수정 SQL 전문 (`supabase/migrations/001_orders.sql` 교체안)

아직 DB에 적용 전이므로, 아래 SQL로 `supabase/migrations/001_orders.sql` 전체를 교체해 적용하는 것을 권장합니다.

```sql
-- Phase 2: 메뉴·주문을 Supabase(Postgres)로 이관
-- 원칙
--  1) 손님(비로그인)은 DB에 직접 쓰지 않는다. 주문은 Node API(service_role)가 create_order() 하나로 넣는다.
--     → 가격·품절은 DB 메뉴를 FOR SHARE로 잠근 뒤 계산하므로 위변조·TOCTOU를 동시에 막는다.
--  2) 같은 (store_id, idempotency_key)는 한 번만 들어간다. 같은 키에 다른 테이블/내용이면 거절(conflict).
--  3) 손님 조회용 비밀값(order_token)은 order_secrets 테이블로 분리해 사장님 SELECT·Realtime 노출을 원천 차단한다.
--  4) 사장님(owners 등록 인증 사용자)만 자기 매장 주문을 읽고 Realtime 구독한다(RLS).

-- ---------- 테이블 ----------
create table if not exists public.stores (
  id text primary key check (length(trim(id)) between 1 and 64),
  name text not null check (length(trim(name)) between 1 and 100),
  menu_version int not null default 1 check (menu_version >= 1),
  created_at timestamptz not null default now()
);

create table if not exists public.menus (
  id text primary key check (length(trim(id)) between 1 and 64),
  store_id text not null references public.stores(id) on delete cascade,
  category text not null check (length(trim(category)) between 1 and 32),
  name_ko text not null check (length(trim(name_ko)) between 1 and 100),
  description_ko text not null default '' check (length(description_ko) <= 500),
  price int not null check (price between 0 and 10000000),
  tags text[] not null default '{}',
  emoji text not null default '' check (length(emoji) <= 16),
  is_sold_out boolean not null default false,
  sort int not null default 0,
  updated_at timestamptz not null default now()
);
create index if not exists menus_store_sort on public.menus (store_id, sort, id);

create table if not exists public.owners (
  user_id uuid primary key references auth.users(id) on delete cascade,
  store_id text not null references public.stores(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists owners_store_id on public.owners (store_id);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  store_id text not null references public.stores(id),
  table_no int not null check (table_no between 1 and 99),
  status text not null default 'received' check (status in ('received', 'cooking', 'served')),
  total int not null check (total between 0 and 100000000),
  idempotency_key text not null check (length(trim(idempotency_key)) between 16 and 128),
  payload_hash text not null check (payload_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (store_id, idempotency_key)
);
create index if not exists orders_store_created on public.orders (store_id, created_at desc);
create index if not exists orders_store_active
  on public.orders (store_id, created_at desc)
  where status <> 'served';

-- 손님 상태 조회용 비밀 토큰 (orders와 분리 → 사장님 SELECT 및 Realtime payload 노출 차단)
create table if not exists public.order_secrets (
  order_id uuid primary key references public.orders(id) on delete cascade,
  order_token uuid not null default gen_random_uuid(),
  created_at timestamptz not null default now()
);

create table if not exists public.order_items (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders(id) on delete cascade,
  -- 메뉴가 삭제되어도 과거 주문서 스냅샷을 유지하기 위해 의도적으로 menus FK를 두지 않는다.
  menu_id text not null check (length(trim(menu_id)) between 1 and 64),
  name_ko text not null check (length(trim(name_ko)) between 1 and 100),
  unit_price int not null check (unit_price between 0 and 10000000),
  qty int not null check (qty between 1 and 50),
  unique (order_id, menu_id)
);
create index if not exists order_items_order on public.order_items (order_id);

-- menus.updated_at 자동 갱신 트리거 (Phase 3 메뉴 수정 대비)
create or replace function public.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists menus_touch_updated_at on public.menus;
create trigger menus_touch_updated_at
  before update on public.menus
  for each row execute function public.touch_updated_at();

-- ---------- 테이블 최소 권한 (Supabase 기본 ALL/TRUNCATE 회수) ----------
revoke all on public.stores from public, anon, authenticated;
revoke all on public.menus from public, anon, authenticated;
revoke all on public.owners from public, anon, authenticated;
revoke all on public.orders from public, anon, authenticated;
revoke all on public.order_items from public, anon, authenticated;
revoke all on public.order_secrets from public, anon, authenticated;

grant select on public.stores to anon, authenticated;
grant select on public.menus to anon, authenticated;
grant select on public.owners to authenticated;
grant select on public.orders to authenticated;
grant select on public.order_items to authenticated;
-- order_secrets: anon/authenticated 권한 없음 (service_role 전용)

-- ---------- RLS ----------
alter table public.stores enable row level security;
alter table public.menus enable row level security;
alter table public.owners enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.order_secrets enable row level security;

-- 매장·메뉴: 누구나 읽기 (쓰기 정책 및 쓰기 GRANT 없음)
drop policy if exists stores_read on public.stores;
create policy stores_read on public.stores
  for select to anon, authenticated using (true);

drop policy if exists menus_read on public.menus;
create policy menus_read on public.menus
  for select to anon, authenticated using (true);

-- 사장님 소속: 자기 행만 읽기 ((select auth.uid())로 InitPlan 최적화)
drop policy if exists owners_self on public.owners;
create policy owners_self on public.owners
  for select to authenticated
  using (user_id = (select auth.uid()));

-- 주문·주문항목: 해당 매장 사장님만 읽기 (Realtime WALRUS도 이 정책으로 행 필터링)
drop policy if exists orders_owner_read on public.orders;
create policy orders_owner_read on public.orders
  for select to authenticated
  using (
    exists (
      select 1 from public.owners o
      where o.user_id = (select auth.uid())
        and o.store_id = orders.store_id
    )
  );

drop policy if exists order_items_owner_read on public.order_items;
create policy order_items_owner_read on public.order_items
  for select to authenticated
  using (
    exists (
      select 1
      from public.orders r
      join public.owners o on o.store_id = r.store_id
      where r.id = order_items.order_id
        and o.user_id = (select auth.uid())
    )
  );

-- order_secrets: RLS 정책 없음 = anon/authenticated 전면 차단

-- ---------- 주문 직렬화 헬퍼 ----------
create or replace function public.order_json(p_order_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', r.id,
    'store_id', r.store_id,
    'table_no', r.table_no,
    'status', r.status,
    'total', r.total,
    'created_at', r.created_at,
    'updated_at', r.updated_at,
    'items', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'menu_id', it.menu_id,
            'name_ko', it.name_ko,
            'unit_price', it.unit_price,
            'qty', it.qty
          )
          order by it.id
        )
        from public.order_items it
        where it.order_id = r.id
      ),
      '[]'::jsonb
    )
  )
  from public.orders r
  where r.id = p_order_id;
$$;

-- ---------- 주문 생성: 단일 트랜잭션 + FOR SHARE + ON CONFLICT ----------
-- p_payload_hash: Node에서 SHA-256("${storeId}|${tableNo}|${sortedIdQty}") 계산
-- p_items: [{"id":"bibimbap","qty":2}, ...] (중복 id 불가, 품목당 1..50, 최대 50종, 총 수량 100 이하)
create or replace function public.create_order(
  p_store_id text,
  p_table_no int,
  p_idempotency_key text,
  p_payload_hash text,
  p_items jsonb
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing public.orders;
  v_existing_token uuid;
  v_order public.orders;
  v_order_token uuid;
  v_total bigint := 0;
  v_total_qty int := 0;
  v_item_count int;
  v_item_ids text[];
  v_unknown text[];
  v_sold_out text[];
begin
  -- 1) 입력 방어 검증
  if p_store_id is null or length(trim(p_store_id)) not between 1 and 64 then
    return jsonb_build_object('error', 'invalid_store');
  end if;
  if p_table_no is null or p_table_no not between 1 and 99 then
    return jsonb_build_object('error', 'invalid_table');
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) not between 16 and 128 then
    return jsonb_build_object('error', 'invalid_idempotency_key');
  end if;
  if p_payload_hash is null or p_payload_hash !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('error', 'invalid_payload_hash');
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    return jsonb_build_object('error', 'empty');
  end if;

  v_item_count := jsonb_array_length(p_items);
  if v_item_count = 0 then
    return jsonb_build_object('error', 'empty');
  end if;
  if v_item_count > 50 then
    return jsonb_build_object('error', 'too_many_items');
  end if;

  -- CASE로 순차 평가 보장 (플래너 재정렬로 인한 ::int 캐스팅 예외 방지)
  if exists (
    select 1
    from jsonb_array_elements(p_items) as elem
    where not (
      case
        when jsonb_typeof(elem) = 'object'
         and jsonb_typeof(elem->'id') = 'string'
         and length(trim(elem->>'id')) between 1 and 64
         and jsonb_typeof(elem->'qty') = 'number'
         and (elem->>'qty') ~ '^[1-9][0-9]{0,1}$'
        then (elem->>'qty')::int between 1 and 50
        else false
      end
    )
  ) then
    return jsonb_build_object('error', 'invalid_items');
  end if;

  select array_agg(distinct elem->>'id' order by elem->>'id'),
         coalesce(sum((elem->>'qty')::int), 0)
    into v_item_ids, v_total_qty
  from jsonb_array_elements(p_items) as elem;

  if coalesce(array_length(v_item_ids, 1), 0) <> v_item_count then
    return jsonb_build_object('error', 'duplicate_item');
  end if;
  if v_total_qty > 100 then
    return jsonb_build_object('error', 'too_many_qty');
  end if;

  -- 2) 1차 멱등성 조회 (기존 키 재시도는 메뉴 잠금 없이 즉시 반환)
  select * into v_existing
  from public.orders
  where store_id = p_store_id
    and idempotency_key = p_idempotency_key;

  if found then
    if v_existing.table_no <> p_table_no or v_existing.payload_hash <> p_payload_hash then
      return jsonb_build_object('error', 'conflict');
    end if;
    select s.order_token into v_existing_token
    from public.order_secrets s
    where s.order_id = v_existing.id;

    return jsonb_build_object(
      'status', 'existing',
      'order', public.order_json(v_existing.id),
      'order_token', v_existing_token
    );
  end if;

  -- 3) 매장 존재 확인
  if not exists (select 1 from public.stores where id = p_store_id) then
    return jsonb_build_object('error', 'unknown_store');
  end if;

  -- 4) 대상 메뉴 행을 id 순으로 정렬해 FOR SHARE 잠금
  --    - 동시 손님 주문(FOR SHARE)끼리는 병렬 허용
  --    - 사장님 품절/가격 UPDATE(FOR NO KEY UPDATE)와는 직렬화 → TOCTOU·금액 불일치 차단
  perform 1
  from public.menus m
  where m.store_id = p_store_id
    and m.id = any(v_item_ids)
  order by m.id
  for share;

  -- 5) 미등록 메뉴 확인
  select array_agg(u.id order by u.id) into v_unknown
  from unnest(v_item_ids) as u(id)
  where not exists (
    select 1 from public.menus m
    where m.store_id = p_store_id and m.id = u.id
  );
  if v_unknown is not null then
    return jsonb_build_object('error', 'unknown_item', 'item_ids', to_jsonb(v_unknown));
  end if;

  -- 6) 품절 메뉴 확인 (FOR SHARE 잠금 상태에서 안전하게 검사)
  select array_agg(m.id order by m.id) into v_sold_out
  from public.menus m
  where m.store_id = p_store_id
    and m.id = any(v_item_ids)
    and m.is_sold_out;
  if v_sold_out is not null then
    return jsonb_build_object('error', 'sold_out', 'item_ids', to_jsonb(v_sold_out));
  end if;

  -- 7) DB 메뉴 가격 기준 합계 계산 (bigint로 중간 오버플로우 방지)
  select coalesce(sum(m.price::bigint * (elem->>'qty')::bigint), 0) into v_total
  from jsonb_array_elements(p_items) as elem
  join public.menus m on m.store_id = p_store_id and m.id = elem->>'id';

  if v_total > 100000000 then
    return jsonb_build_object('error', 'total_exceeded');
  end if;

  -- 8) 주문 생성 (동시 동일 키 경합 시 SAVEPOINT 없이 ON CONFLICT DO NOTHING 처리)
  insert into public.orders (store_id, table_no, total, idempotency_key, payload_hash)
  values (p_store_id, p_table_no, v_total::int, p_idempotency_key, p_payload_hash)
  on conflict (store_id, idempotency_key) do nothing
  returning * into v_order;

  if not found then
    select * into v_existing
    from public.orders
    where store_id = p_store_id
      and idempotency_key = p_idempotency_key;

    if not found then
      raise exception 'idempotency conflict row disappeared for store %, key %', p_store_id, p_idempotency_key;
    end if;
    if v_existing.table_no <> p_table_no or v_existing.payload_hash <> p_payload_hash then
      return jsonb_build_object('error', 'conflict');
    end if;

    select s.order_token into v_existing_token
    from public.order_secrets s
    where s.order_id = v_existing.id;

    return jsonb_build_object(
      'status', 'existing',
      'order', public.order_json(v_existing.id),
      'order_token', v_existing_token
    );
  end if;

  -- 9) 손님 조회용 비밀 토큰 생성
  insert into public.order_secrets (order_id)
  values (v_order.id)
  returning order_token into v_order_token;

  -- 10) 주문 항목 스냅샷 저장 (FOR SHARE 잠금으로 Step 7과 동일한 가격·이름 보장)
  insert into public.order_items (order_id, menu_id, name_ko, unit_price, qty)
  select v_order.id, m.id, m.name_ko, m.price, (elem->>'qty')::int
  from jsonb_array_elements(p_items) as elem
  join public.menus m on m.store_id = p_store_id and m.id = elem->>'id'
  order by m.id;

  return jsonb_build_object(
    'status', 'created',
    'order', public.order_json(v_order.id),
    'order_token', v_order_token
  );
end;
$$;

-- ---------- 상태 전이: received → cooking → served (매장 소속 검증 + 낙관적 잠금) ----------
create or replace function public.advance_order(
  p_order_id uuid,
  p_store_id text,
  p_from text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_next text;
  v_row public.orders;
  v_current_status text;
begin
  if p_order_id is null or p_store_id is null or length(trim(p_store_id)) = 0 then
    return jsonb_build_object('error', 'invalid_request');
  end if;

  v_next := case p_from
    when 'received' then 'cooking'
    when 'cooking' then 'served'
    else null
  end;
  if v_next is null then
    return jsonb_build_object('error', 'invalid_transition');
  end if;

  update public.orders
     set status = v_next,
         updated_at = now()
   where id = p_order_id
     and store_id = p_store_id
     and status = p_from
  returning * into v_row;

  if not found then
    select status into v_current_status
    from public.orders
    where id = p_order_id
      and store_id = p_store_id;

    if not found then
      return jsonb_build_object('error', 'not_found');
    end if;
    return jsonb_build_object('error', 'stale', 'current_status', v_current_status);
  end if;

  return jsonb_build_object('order', public.order_json(v_row.id));
end;
$$;

-- ---------- 함수 권한: service_role(Node API)만 호출 허용 ----------
revoke all on function public.touch_updated_at() from public, anon, authenticated;
revoke all on function public.order_json(uuid) from public, anon, authenticated;
revoke all on function public.create_order(text, int, text, text, jsonb) from public, anon, authenticated;
revoke all on function public.advance_order(uuid, text, text) from public, anon, authenticated;

grant execute on function public.create_order(text, int, text, text, jsonb) to service_role;
grant execute on function public.advance_order(uuid, text, text) to service_role;
-- 참고: Node의 GET /api/orders에서 rpc('order_json')을 직접 호출하려면 아래 1줄을 추가한다.
-- grant execute on function public.order_json(uuid) to service_role;

-- ---------- Realtime: orders 변경만 발행 (order_secrets는 절대 미포함) ----------
do $$ begin
  alter publication supabase_realtime add table public.orders;
exception when duplicate_object then null; end $$;
```

---

## 7. Node API 연동 시 함께 맞춰야 할 체크리스트

1. **`POST /api/orders`**:
   - `payload_hash`는 `items`만 해시하지 말고 반드시 `SHA-256("${storeId}|${tableNo}|${sortedItems}")`로 생성.
   - 요청 직전 중복 `itemId`를 합산할지 거부할지 정책 결정(위 SQL은 중복 `id`를 `duplicate_item`으로 거절하므로 Node에서도 동일하게 정규화·검증).
2. **`GET /api/orders?id=<uuid>`**:
   - `order_token`은 URL 쿼리 대신 **`X-Order-Token` 헤더**로 수신, 응답에 `Cache-Control: no-store` 설정.
   - `service_role`로 `order_secrets`를 조회해 `crypto.timingSafeEqual`로 비교 후 주문 JSON 반환.
3. **`PATCH /api/orders?id=<uuid>`**:
   - `/auth/v1/user`로 JWT 검증 → `owners`에서 사장님의 `store_id` 조회 → `rpc('advance_order', { p_order_id, p_store_id, p_from })` 호출 (`not_found` → 404, `stale` → 409 + `current_status`).
4. **`POST /api/demo-login` + Supabase Auth 설정**:
   - 서버 환경변수로 데모 로그인 대행(번들에 비밀번호 미포함) + Supabase Auth **`Disable Signup`** + **`Secure password change`** 활성화.
