// DB의 메뉴·번역을 읽어 앱·추천이 쓰는 모양으로 만든다.
import { createHash } from 'node:crypto';
import { select, STORE_ID } from './supabase.js';
import { menu as seedMenu } from './menu.js';

/// 번역할 때의 한국어 원문 해시 — 사장님이 한국어를 고치면 값이 달라져 "번역 다시 필요"를 알 수 있다
export const sourceHash = (nameKo, descriptionKo) =>
  createHash('sha256').update(`${nameKo}\n${descriptionKo}`).digest('hex');

/// { store, categories, items, translations: { en: { [id]: { name, description, status } }, vi } }
/// status: reviewed(사장님 확인) | draft(시드·AI, 확인 전) | stale(한국어가 바뀐 뒤라 맞지 않음)
export async function loadMenu(deps, store = STORE_ID) {
  const [stores, menus, trans] = await Promise.all([
    select(`stores?id=eq.${encodeURIComponent(store)}&select=id,name,menu_version`, deps),
    select(`menus?store_id=eq.${encodeURIComponent(store)}&select=id,category,name_ko,description_ko,price,tags,emoji,is_sold_out,sort&order=sort.asc,id.asc`, deps),
    select(`menu_translations?select=menu_id,lang,name,description,source,source_hash,reviewed_at,menus!inner(store_id)&menus.store_id=eq.${encodeURIComponent(store)}`, deps),
  ]);
  const row = stores?.[0];
  if (!row) throw new Error('store not found');
  const hashes = Object.fromEntries(menus.map((m) => [m.id, sourceHash(m.name_ko, m.description_ko)]));
  const translations = { en: {}, vi: {} };
  for (const t of trans ?? []) {
    if (!translations[t.lang] || !(t.menu_id in hashes)) continue;
    const status = t.source_hash !== hashes[t.menu_id] ? 'stale' : t.source === 'owner' ? 'reviewed' : 'draft';
    translations[t.lang][t.menu_id] = { name: t.name, description: t.description, status };
  }
  return {
    store: { id: row.id, name: row.name, version: row.menu_version, table: seedMenu.store.table },
    categories: seedMenu.categories,
    items: menus.map((m) => ({
      id: m.id, category: m.category, name: m.name_ko, description: m.description_ko, price: m.price,
      tags: m.tags, emoji: m.emoji, isSoldOut: m.is_sold_out, sourceHash: hashes[m.id],
    })),
    translations,
  };
}

/// 추천용: 지금 팔 수 있는 메뉴만, 번역 없이 한 번의 조회로
export async function loadAvailableItems(deps, store = STORE_ID) {
  const rows = await select(`menus?store_id=eq.${encodeURIComponent(store)}&is_sold_out=is.false` +
    '&select=id,category,name_ko,description_ko,price,tags&order=sort.asc,id.asc', deps);
  return rows.map((m) => ({ id: m.id, category: m.category, name: m.name_ko, description: m.description_ko, price: m.price, tags: m.tags }));
}
