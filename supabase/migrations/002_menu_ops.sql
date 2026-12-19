-- 출처: Claude 초안 → Gemini 검토(docs/review/gemini-phase3-review.md 6-3) 채택. NUL은 Postgres text에 들어갈 수 없어 x01부터 막는다.
-- 3단계: 사장님 메뉴 운영 (품절·가격·한국어 설명 수정) + 사람이 확인하는 번역.
-- 원칙
--  1) 메뉴·번역 쓰기는 Node API(service role)만. 사장님 권한 확인은 API가 하고, DB는 매장 범위(store_id)로 한 번 더 묶는다.
--  2) 메뉴 또는 번역이 실제로 바뀌면 stores.menu_version이 오른다 → 손님 화면·캐시·추천 동기화 기준.
--  3) 번역은 menu_translations 표에. 번역할 때의 한국어 원문 해시(source_hash)를 같이 저장해,
--     사장님이 한국어를 고치면 "번역 다시 필요(stale)"를 알 수 있다 (틀린 번역을 손님에게 보여 주지 않는다).
--  4) 손님 화면이 품절·가격 변경을 바로 알 수 있게 menus 변경을 Realtime으로 보낸다 (메뉴는 원래 공개 정보).

create table if not exists public.menu_translations (
  menu_id text not null references public.menus(id) on delete cascade,
  lang text not null check (lang in ('en', 'vi')),
  name text not null check (
    length(trim(name)) between 1 and 100
    and name !~ E'[\\x01-\\x1f\\x7f]'
  ),
  description text not null default '' check (
    length(description) <= 500
    and description !~ E'[\\x01-\\x08\\x0b\\x0c\\x0e-\\x1f\\x7f]'
  ),
  source text not null check (source in ('seed', 'ai', 'owner')), -- owner = 사장님이 확인·저장한 번역
  source_hash text not null check (source_hash ~ '^[0-9a-f]{64}$'), -- sha256(name_ko || '\n' || description_ko)
  reviewed_at timestamptz,
  updated_at timestamptz not null default now(),
  check ((source = 'owner') = (reviewed_at is not null)),
  primary key (menu_id, lang)
);

-- menu_translations.updated_at 자동 갱신 (001_orders.sql의 touch_updated_at 재사용)
drop trigger if exists menu_translations_touch_updated_at on public.menu_translations;
create trigger menu_translations_touch_updated_at
  before update on public.menu_translations
  for each row execute function public.touch_updated_at();

-- ---------- stores.menu_version 자동 증가 (실제 변경이 있을 때만, 문장당 1회) ----------

-- 1) menus INSERT
create or replace function public.bump_menu_version_menus_ins()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores s
     set menu_version = s.menu_version + 1
   where s.id in (select distinct store_id from new_rows);
  return null;
end;
$$;

-- 2) menus UPDATE (의미 컬럼이 실제로 바뀐 행이 있을 때만 증가 — no-op UPDATE 무시)
create or replace function public.bump_menu_version_menus_upd()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores s
     set menu_version = s.menu_version + 1
   where s.id in (
     select n.store_id
       from new_rows n
       left join old_rows o on o.id = n.id
      where o.id is null
         or (o.category, o.name_ko, o.description_ko, o.price, o.tags, o.emoji, o.is_sold_out, o.sort, o.store_id)
            is distinct from
            (n.category, n.name_ko, n.description_ko, n.price, n.tags, n.emoji, n.is_sold_out, n.sort, n.store_id)
     union
     select o.store_id
       from old_rows o
       left join new_rows n on n.id = o.id
      where n.id is null or o.store_id is distinct from n.store_id
   );
  return null;
end;
$$;

-- 3) menus DELETE
create or replace function public.bump_menu_version_menus_del()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores s
     set menu_version = s.menu_version + 1
   where s.id in (select distinct store_id from old_rows);
  return null;
end;
$$;

-- 4) menu_translations INSERT
create or replace function public.bump_menu_version_trans_ins()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores s
     set menu_version = s.menu_version + 1
   where s.id in (
     select distinct m.store_id
       from new_rows t
       join public.menus m on m.id = t.menu_id
   );
  return null;
end;
$$;

-- 5) menu_translations UPDATE (updated_at 제외 실제 변경 시에만 증가)
create or replace function public.bump_menu_version_trans_upd()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores s
     set menu_version = s.menu_version + 1
   where s.id in (
     select distinct m.store_id
       from new_rows n
       left join old_rows o on o.menu_id = n.menu_id and o.lang = n.lang
       join public.menus m on m.id = n.menu_id
      where o.menu_id is null
         or (o.name, o.description, o.source, o.source_hash, o.reviewed_at)
            is distinct from
            (n.name, n.description, n.source, n.source_hash, n.reviewed_at)
   );
  return null;
end;
$$;

-- 6) menu_translations DELETE
create or replace function public.bump_menu_version_trans_del()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores s
     set menu_version = s.menu_version + 1
   where s.id in (
     select distinct m.store_id
       from old_rows t
       join public.menus m on m.id = t.menu_id
   );
  return null;
end;
$$;

-- 기존 초안 트리거/함수 이름 정리
drop trigger if exists menus_bump_version on public.menus;
drop function if exists public.bump_menu_version();

drop trigger if exists menus_bump_version_ins on public.menus;
create trigger menus_bump_version_ins
  after insert on public.menus
  referencing new table as new_rows
  for each statement execute function public.bump_menu_version_menus_ins();

drop trigger if exists menus_bump_version_upd on public.menus;
create trigger menus_bump_version_upd
  after update on public.menus
  referencing old table as old_rows new table as new_rows
  for each statement execute function public.bump_menu_version_menus_upd();

drop trigger if exists menus_bump_version_del on public.menus;
create trigger menus_bump_version_del
  after delete on public.menus
  referencing old table as old_rows
  for each statement execute function public.bump_menu_version_menus_del();

drop trigger if exists menu_translations_bump_version_ins on public.menu_translations;
create trigger menu_translations_bump_version_ins
  after insert on public.menu_translations
  referencing new table as new_rows
  for each statement execute function public.bump_menu_version_trans_ins();

drop trigger if exists menu_translations_bump_version_upd on public.menu_translations;
create trigger menu_translations_bump_version_upd
  after update on public.menu_translations
  referencing old table as old_rows new table as new_rows
  for each statement execute function public.bump_menu_version_trans_upd();

drop trigger if exists menu_translations_bump_version_del on public.menu_translations;
create trigger menu_translations_bump_version_del
  after delete on public.menu_translations
  referencing old table as old_rows
  for each statement execute function public.bump_menu_version_trans_del();

-- ---------- 권한 · RLS ----------
revoke all on public.menu_translations from public, anon, authenticated;
grant select on public.menu_translations to anon, authenticated;
alter table public.menu_translations enable row level security;
drop policy if exists menu_translations_read on public.menu_translations;
create policy menu_translations_read on public.menu_translations
  for select to anon, authenticated using (true);

revoke all on function public.bump_menu_version_menus_ins() from public, anon, authenticated;
revoke all on function public.bump_menu_version_menus_upd() from public, anon, authenticated;
revoke all on function public.bump_menu_version_menus_del() from public, anon, authenticated;
revoke all on function public.bump_menu_version_trans_ins() from public, anon, authenticated;
revoke all on function public.bump_menu_version_trans_upd() from public, anon, authenticated;
revoke all on function public.bump_menu_version_trans_del() from public, anon, authenticated;

-- ---------- Realtime ----------
-- 손님 화면 실시간 품절·가격 표시: menus 변경 발행 (RLS menus_read가 anon/authenticated 허용)
do $$ begin
  alter publication supabase_realtime add table public.menus;
exception when duplicate_object then null; end $$;

-- 선택(권장): 번역 검수 저장(PUT /api/menu)도 손님 화면에 실시간 반영하려면 stores도 발행한다.
-- (stores는 매장당 1행이며 stores_read RLS가 anon/authenticated 허용 → id=eq.hankki 필터로 menu_version 변경 감지 가능)
do $$ begin
  alter publication supabase_realtime add table public.stores;
exception when duplicate_object then null; end $$;
