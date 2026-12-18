-- 2단계: 메뉴·주문을 Supabase(Postgres)로.
-- 원칙
--  1) 손님(로그인 없음)은 DB에 직접 쓰지 않는다. 주문은 Node API(service role)가 create_order() 하나로 넣는다.
--     → 가격·품절은 DB의 메뉴로 다시 계산하므로 브라우저에서 가격을 바꿔 보내도 소용없다.
--  2) 같은 idempotency_key는 한 번만 들어간다 (UNIQUE). 같은 키에 다른 내용이면 거절(409).
--  3) 사장님(owners 표에 등록된 로그인 사용자)만 자기 매장 주문을 읽고 실시간 구독한다 (RLS).

create table if not exists stores (
  id text primary key,
  name text not null,
  menu_version int not null default 1
);

create table if not exists menus (
  id text primary key,
  store_id text not null references stores(id),
  category text not null,
  name_ko text not null,
  description_ko text not null default '',
  price int not null check (price >= 0),
  tags text[] not null default '{}',
  emoji text not null default '',
  is_sold_out boolean not null default false,
  sort int not null default 0,
  updated_at timestamptz not null default now()
);

create table if not exists owners (
  user_id uuid primary key references auth.users(id) on delete cascade,
  store_id text not null references stores(id)
);

create table if not exists orders (
  id uuid primary key default gen_random_uuid(),
  store_id text not null references stores(id),
  table_no int not null check (table_no between 1 and 99),
  status text not null default 'received' check (status in ('received', 'cooking', 'served')),
  total int not null check (total >= 0),
  idempotency_key text not null unique,
  payload_hash text not null,
  order_token uuid not null default gen_random_uuid(), -- 손님이 자기 주문 상태를 볼 때 쓰는 비밀값
  created_at timestamptz not null default now()
);
create index if not exists orders_store_created on orders (store_id, created_at desc);

create table if not exists order_items (
  id bigint generated always as identity primary key,
  order_id uuid not null references orders(id) on delete cascade,
  menu_id text not null,
  name_ko text not null,      -- 주문 시점의 이름·가격을 그대로 (메뉴가 바뀌어도 주문서는 그대로)
  unit_price int not null,
  qty int not null check (qty between 1 and 50)
);
create index if not exists order_items_order on order_items (order_id);

-- ---------- RLS ----------
alter table stores enable row level security;
alter table menus enable row level security;
alter table owners enable row level security;
alter table orders enable row level security;
alter table order_items enable row level security;

-- 메뉴·매장은 누구나 읽기 (쓰기 정책 없음 = 막힘)
drop policy if exists stores_read on stores;
create policy stores_read on stores for select using (true);
drop policy if exists menus_read on menus;
create policy menus_read on menus for select using (true);

-- 사장님은 자기 owners 행만
drop policy if exists owners_self on owners;
create policy owners_self on owners for select to authenticated using (user_id = auth.uid());

-- 주문·주문항목: 그 매장의 사장님만 읽기 (손님은 Node API로만 자기 주문을 본다)
drop policy if exists orders_owner_read on orders;
create policy orders_owner_read on orders for select to authenticated
  using (exists (select 1 from owners o where o.user_id = auth.uid() and o.store_id = orders.store_id));
drop policy if exists order_items_owner_read on order_items;
create policy order_items_owner_read on order_items for select to authenticated
  using (exists (
    select 1 from orders r join owners o on o.store_id = r.store_id
    where r.id = order_items.order_id and o.user_id = auth.uid()
  ));

-- ---------- 주문 넣기: 한 트랜잭션 ----------
-- p_items = [{"id":"bibimbap","qty":2}, ...]
-- 결과: {"status":"created"|"existing", "order": {...}, "order_token": "..."}
--   에러: sold_out(품절 id 목록), unknown_item, conflict(같은 키·다른 내용), empty
create or replace function create_order(
  p_store_id text, p_table_no int, p_idempotency_key text, p_payload_hash text, p_items jsonb
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_existing orders;
  v_order orders;
  v_total int := 0;
  v_unknown text[];
  v_sold_out text[];
begin
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    return jsonb_build_object('error', 'empty');
  end if;

  -- 같은 키가 이미 있으면: 내용이 같으면 그 주문을, 다르면 conflict
  select * into v_existing from orders where idempotency_key = p_idempotency_key;
  if found then
    if v_existing.payload_hash <> p_payload_hash then
      return jsonb_build_object('error', 'conflict');
    end if;
    return jsonb_build_object('status', 'existing', 'order', order_json(v_existing.id),
                              'order_token', v_existing.order_token);
  end if;

  select array_agg(i->>'id') into v_unknown
  from jsonb_array_elements(p_items) i
  where not exists (select 1 from menus m where m.id = i->>'id' and m.store_id = p_store_id);
  if v_unknown is not null then
    return jsonb_build_object('error', 'unknown_item', 'item_ids', to_jsonb(v_unknown));
  end if;

  select array_agg(m.id) into v_sold_out
  from jsonb_array_elements(p_items) i join menus m on m.id = i->>'id'
  where m.is_sold_out;
  if v_sold_out is not null then
    return jsonb_build_object('error', 'sold_out', 'item_ids', to_jsonb(v_sold_out));
  end if;

  -- 가격은 DB 메뉴 기준으로 계산 (손님이 보낸 가격은 받지도 않는다)
  select coalesce(sum(m.price * (i->>'qty')::int), 0) into v_total
  from jsonb_array_elements(p_items) i join menus m on m.id = i->>'id';

  begin
    insert into orders (store_id, table_no, total, idempotency_key, payload_hash)
    values (p_store_id, p_table_no, v_total, p_idempotency_key, p_payload_hash)
    returning * into v_order;
  exception when unique_violation then
    -- 동시에 같은 키가 두 번 들어온 경우: 먼저 들어간 쪽을 돌려준다
    select * into v_existing from orders where idempotency_key = p_idempotency_key;
    if v_existing.payload_hash <> p_payload_hash then
      return jsonb_build_object('error', 'conflict');
    end if;
    return jsonb_build_object('status', 'existing', 'order', order_json(v_existing.id),
                              'order_token', v_existing.order_token);
  end;

  insert into order_items (order_id, menu_id, name_ko, unit_price, qty)
  select v_order.id, m.id, m.name_ko, m.price, (i->>'qty')::int
  from jsonb_array_elements(p_items) i join menus m on m.id = i->>'id';

  return jsonb_build_object('status', 'created', 'order', order_json(v_order.id),
                            'order_token', v_order.order_token);
end;
$$;

create or replace function order_json(p_order_id uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', r.id, 'table_no', r.table_no, 'status', r.status, 'total', r.total, 'created_at', r.created_at,
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'menu_id', it.menu_id, 'name_ko', it.name_ko, 'unit_price', it.unit_price, 'qty', it.qty) order by it.id)
      from order_items it where it.order_id = r.id), '[]'::jsonb))
  from orders r where r.id = p_order_id;
$$;

-- 상태는 앞으로만: received → cooking → served. 다른 사람이 먼저 바꿨으면 바뀌지 않는다(낙관적 잠금).
create or replace function advance_order(p_order_id uuid, p_from text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_next text; v_row orders;
begin
  v_next := case p_from when 'received' then 'cooking' when 'cooking' then 'served' else null end;
  if v_next is null then return jsonb_build_object('error', 'invalid_transition'); end if;
  update orders set status = v_next where id = p_order_id and status = p_from returning * into v_row;
  if not found then return jsonb_build_object('error', 'stale'); end if;
  return jsonb_build_object('order', order_json(v_row.id));
end;
$$;

-- service role(Node API)만 부를 수 있게: 손님·로그인 사용자 모두 직접 호출 금지
revoke all on function create_order(text, int, text, text, jsonb) from public, anon, authenticated;
revoke all on function order_json(uuid) from public, anon, authenticated;
revoke all on function advance_order(uuid, text) from public, anon, authenticated;
grant execute on function create_order(text, int, text, text, jsonb) to service_role;
grant execute on function order_json(uuid) to service_role;
grant execute on function advance_order(uuid, text) to service_role;

-- 사장님 화면 실시간: orders 변경을 Realtime으로 (RLS가 적용되어 자기 매장만 받는다)
do $$ begin
  alter publication supabase_realtime add table orders;
exception when duplicate_object then null; end $$;
