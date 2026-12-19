// 데모 메뉴를 처음 상태(assets/menu.json + 기본 번역)로 되돌린다. seed 스크립트·사장님 버튼·매일 정리가 같이 쓴다.
import { upsert } from './supabase.js';
import { menu } from './menu.js';
import i18n from '../../assets/menu_i18n.json' with { type: 'json' };
import { sourceHash } from './menudb.js';

export async function resetDemoMenu(store, deps) {
  await upsert('menus', menu.items.map((i, n) => ({
    id: i.id, store_id: store, category: i.category, name_ko: i.name, description_ko: i.description,
    price: i.price, tags: i.tags, emoji: i.emoji, sort: n, is_sold_out: false,
  })), deps);
  const rows = [];
  for (const lang of ['en', 'vi']) {
    for (const i of menu.items) {
      const t = i18n[lang]?.[i.id];
      if (!t) continue;
      rows.push({ menu_id: i.id, lang, name: t.name, description: t.description, source: 'seed',
        source_hash: sourceHash(i.name, i.description), reviewed_at: null, updated_at: new Date().toISOString() });
    }
  }
  await upsert('menu_translations', rows, deps);
}
