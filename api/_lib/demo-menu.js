// 데모 메뉴를 처음 상태(assets/menu.json + 기본 번역)로 되돌린다. seed 스크립트·사장님 버튼·매일 정리가 같이 쓴다.
import { upsert } from './supabase.js';
import { menu } from './menu.js';
import i18n from '../../assets/menu_i18n.json' with { type: 'json' };
import { sourceHash } from './menudb.js';

export async function resetDemoMenu(store, deps) {
  // create_order는 메뉴 행을 id 순으로 잠근다. 여기서도 id 순으로 써야 동시에 들어온 주문과 서로 기다리다 막히지(교착) 않는다.
  const rows = menu.items.map((i, n) => ({
    id: i.id, store_id: store, category: i.category, name_ko: i.name, description_ko: i.description,
    price: i.price, tags: i.tags, emoji: i.emoji, sort: n, is_sold_out: false,
  }));
  rows.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  await upsert('menus', rows, deps);
  const trans = [];
  for (const lang of ['en', 'vi']) {
    for (const i of menu.items) {
      const t = i18n[lang]?.[i.id];
      if (!t) continue;
      trans.push({ menu_id: i.id, lang, name: t.name, description: t.description, source: 'seed',
        source_hash: sourceHash(i.name, i.description), reviewed_at: null, updated_at: new Date().toISOString() });
    }
  }
  trans.sort((a, b) => (a.menu_id < b.menu_id ? -1 : a.menu_id > b.menu_id ? 1 : a.lang < b.lang ? -1 : 1));
  await upsert('menu_translations', trans, deps);
}
