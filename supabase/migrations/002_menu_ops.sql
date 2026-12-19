-- 3단계: 사장님 메뉴 운영 (품절·가격·한국어 설명 수정) + 사람이 확인하는 번역.
-- 원칙
--  1) 메뉴 쓰기는 Node API(service role)만. 사장님 권한 확인은 API가 하고, DB는 매장 범위(store_id)로 한 번 더 묶는다.
--  2) 메뉴가 바뀌면 stores.menu_version이 오른다 → 손님 화면·추천이 새 메뉴를 다시 읽는 기준.
--  3) 번역은 menu_translations 표에. 번역할 때의 한국어 원문 해시(source_hash)를 같이 저장해,
--     사장님이 한국어를 고치면 "번역 다시 필요"를 알 수 있다 (틀린 번역을 손님에게 보여 주지 않는다).
--  4) 손님 화면이 품절을 바로 알 수 있게 menus 변경을 Realtime으로 보낸다 (메뉴는 원래 공개 정보).

create table if not exists public.menu_translations (
  menu_id text not null references public.menus(id) on delete cascade,
  lang text not null check (lang in ('en', 'vi')),
  name text not null check (length(trim(name)) between 1 and 100),
  description text not null default '' check (length(description) <= 500),
  source text not null check (source in ('seed', 'ai', 'owner')), -- owner = 사장님이 확인·저장한 번역
  source_hash text not null check (source_hash ~ '^[0-9a-f]{64}$'), -- 번역할 때의 sha256(name_ko || '\n' || description_ko)
  reviewed_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (menu_id, lang)
);

-- 메뉴가 바뀌면 그 매장의 menu_version을 올린다 (한 문장에서 여러 메뉴가 바뀌어도 한 번)
create or replace function public.bump_menu_version()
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

drop trigger if exists menus_bump_version on public.menus;
create trigger menus_bump_version
  after update on public.menus
  referencing new table as new_rows
  for each statement execute function public.bump_menu_version();

-- 권한: 누구나 읽기, 쓰기는 service role만
revoke all on public.menu_translations from public, anon, authenticated;
grant select on public.menu_translations to anon, authenticated;
alter table public.menu_translations enable row level security;
drop policy if exists menu_translations_read on public.menu_translations;
create policy menu_translations_read on public.menu_translations
  for select to anon, authenticated using (true);

revoke all on function public.bump_menu_version() from public, anon, authenticated;

-- 손님 화면 실시간 품절 표시: menus 변경 발행 (RLS menus_read가 누구나 읽기라 anon도 받는다)
do $$ begin
  alter publication supabase_realtime add table public.menus;
exception when duplicate_object then null; end $$;
