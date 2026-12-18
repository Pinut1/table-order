// 데모 매장·메뉴(assets/menu.json)를 DB에 넣고, 데모 사장님 계정을 만들어 매장에 연결한다.
// 여러 번 돌려도 같은 결과 (upsert). service role 키로 REST·Auth Admin API를 부른다.
// 사용: SUPABASE_URL=.. SUPABASE_SERVICE_ROLE_KEY=.. DEMO_OWNER_EMAIL=.. DEMO_OWNER_PASSWORD=.. node tool/seed.mjs
import menu from '../assets/menu.json' with { type: 'json' };

const url = process.env.SUPABASE_URL?.replace(/\/$/, '');
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
const email = process.env.DEMO_OWNER_EMAIL;
const password = process.env.DEMO_OWNER_PASSWORD;
if (!url || !key || !email || !password) throw new Error('env missing');
const STORE_ID = 'hankki';
const headers = { apikey: key, authorization: `Bearer ${key}`, 'content-type': 'application/json' };

async function call(path, init = {}) {
  const res = await fetch(`${url}${path}`, { ...init, headers: { ...headers, ...init.headers } });
  const text = await res.text();
  if (!res.ok) throw new Error(`${init.method ?? 'GET'} ${path} → ${res.status} ${text.slice(0, 200)}`);
  return text ? JSON.parse(text) : null;
}
const upsert = (table, rows) =>
  call(`/rest/v1/${table}`, { method: 'POST', headers: { prefer: 'resolution=merge-duplicates,return=minimal' }, body: JSON.stringify(rows) });

await upsert('stores', [{ id: STORE_ID, name: menu.store.name, menu_version: menu.store.version }]);
await upsert('menus', menu.items.map((i, n) => ({
  id: i.id, store_id: STORE_ID, category: i.category, name_ko: i.name, description_ko: i.description,
  price: i.price, tags: i.tags, emoji: i.emoji, sort: n,
})));
console.log('seeded store + menus', menu.items.length);

// 데모 사장님: 있으면 비밀번호만 맞추고, 없으면 만든다
const users = await call('/auth/v1/admin/users?per_page=200');
let user = users.users.find((u) => u.email === email);
if (user) {
  await call(`/auth/v1/admin/users/${user.id}`, { method: 'PUT', body: JSON.stringify({ password, email_confirm: true }) });
} else {
  user = await call('/auth/v1/admin/users', { method: 'POST', body: JSON.stringify({ email, password, email_confirm: true }) });
}
await upsert('owners', [{ user_id: user.id, store_id: STORE_ID }]);
console.log('demo owner linked to', STORE_ID);
