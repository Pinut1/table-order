-- 출처: Claude 초안 → Gemini 검토(docs/review/gemini-phase2-sql-review.md) 수정안 채택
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
