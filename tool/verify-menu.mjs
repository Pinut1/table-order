// 3단계(메뉴 운영)를 실제 Supabase에서 확인한다. 마지막에 데모 메뉴를 처음 상태로 되돌린다.
import { randomUUID } from 'node:crypto';
import { createClient } from '@supabase/supabase-js';
import menuApi from '../api/menu.js';
import orders from '../api/orders.js';
import demoLogin from '../api/demo-login.js';

const { SUPABASE_URL, SUPABASE_ANON_KEY } = process.env;
let failed = 0;
const check = (name, ok, extra = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${extra ? `  (${extra})` : ''}`); if (!ok) failed++; };
let ip = 0;
const call = async (handler, req) => {
  const out = {};
  const res = { status(c) { out.status = c; return this; }, json(b) { out.body = b; return this; }, end() { return this; }, setHeader() {} };
  const headers = { 'x-real-ip': `192.0.2.${++ip % 250}`, ...(req.headers ?? {}) };
  await handler({ ...req, headers }, res);
  return out;
};
const rest = async (path, { method = 'GET', body } = {}) => {
  const r = await fetch(`${SUPABASE_URL}${path}`, {
    method, headers: { apikey: SUPABASE_ANON_KEY, authorization: `Bearer ${SUPABASE_ANON_KEY}`, 'content-type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return { status: r.status, json: await r.json().catch(() => null) };
};

const login = await call(demoLogin, { method: 'POST' });
const auth = { authorization: `Bearer ${login.body.access_token}` };
const getMenu = async () => (await call(menuApi, { method: 'GET' })).body;

await call(menuApi, { method: 'POST', query: { action: 'reset-demo' }, headers: auth });
const m0 = await getMenu();
check('메뉴 12개 + 기본 번역(초안 상태)', m0.items.length === 12 && m0.translations.en.bibimbap?.status === 'draft');

// 손님(anon)은 메뉴 변경 신호(stores.menu_version)를 Realtime으로 받는다
const anon = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: false } });
const versions = [];
await new Promise((resolve) => {
  anon.channel('stores-watch')
    .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'stores', filter: 'id=eq.hankki' }, (p) => versions.push(p.new.menu_version))
    .subscribe((s) => { if (s === 'SUBSCRIBED') resolve(); });
});
await new Promise((r) => setTimeout(r, 1500));

// 품절 → 버전 오름 → 주문 거절
const p1 = await call(menuApi, { method: 'PATCH', query: { id: 'omija' }, body: { isSoldOut: true }, headers: auth });
check('사장님 품절 처리 200', p1.status === 200 && p1.body.items.find((i) => i.id === 'omija').isSoldOut);
check('메뉴 버전이 올랐다', p1.body.store.version > m0.store.version, `${m0.store.version} → ${p1.body.store.version}`);
for (let i = 0; i < 40 && versions.length === 0; i++) await new Promise((r) => setTimeout(r, 100));
check('손님(anon)이 버전 변경을 Realtime으로 받았다', versions.length > 0, `${versions.join(',')}`);
const so = await call(orders, { method: 'POST', body: { table: 3, idempotencyKey: randomUUID(), items: [{ itemId: 'omija', qty: 1 }] } });
check('품절 메뉴 주문 → 409 sold_out', so.status === 409 && so.body.error === 'sold_out');

// 같은 값으로 다시 저장하면 버전이 오르지 않는다 (의미 없는 갱신)
const p2 = await call(menuApi, { method: 'PATCH', query: { id: 'omija' }, body: { isSoldOut: true }, headers: auth });
check('같은 값 저장은 버전 그대로', p2.body.store.version === p1.body.store.version);

// 가격 변경 → 주문은 새 가격
const p3 = await call(menuApi, { method: 'PATCH', query: { id: 'cola' }, body: { price: 3000 }, headers: auth });
const o = await call(orders, { method: 'POST', body: { table: 3, idempotencyKey: randomUUID(), items: [{ itemId: 'cola', qty: 2 }] } });
check('가격 변경 후 주문은 새 가격(3,000×2)', p3.status === 200 && o.status === 201 && o.body.order.total === 6000, `total ${o.body?.order?.total}`);
const bad = await call(menuApi, { method: 'PATCH', query: { id: 'cola' }, body: { price: 0 }, headers: auth });
check('0원은 거절', bad.status === 400);

// 한국어를 바꾸면 기존 번역은 stale → 손님에게 안 보임
const p4 = await call(menuApi, { method: 'PATCH', query: { id: 'bibimbap' }, body: { descriptionKo: '제철 나물 비빔밥 (계란 빼기 가능)' }, headers: auth });
check('한국어 수정 → 번역 stale', p4.body.translations.en.bibimbap.status === 'stale');

// 번역 초안 → 확인 저장 → reviewed
const d = await call(menuApi, { method: 'POST', query: { id: 'bibimbap', action: 'translate' }, headers: auth });
check('AI 초안 + 원문 해시', d.status === 200 && !!d.body.draft?.en?.name && d.body.sourceHash?.length === 64, d.status === 200 ? d.body.draft.en.name : `status ${d.status}`);
const hash = d.body?.sourceHash ?? p4.body.items.find((i) => i.id === 'bibimbap').sourceHash;
const s1 = await call(menuApi, { method: 'PUT', query: { id: 'bibimbap' }, headers: auth,
  body: { sourceHash: hash, en: { name: 'Bibimbap', description: 'Seasonal vegetables on rice; egg can be left out' } } });
check('확인 저장 → reviewed', s1.status === 200 && s1.body.translations.en.bibimbap.status === 'reviewed');
const s2 = await call(menuApi, { method: 'PUT', query: { id: 'bibimbap' }, headers: auth, body: { sourceHash: 'f'.repeat(64), en: { name: 'X' } } });
check('옛 원문 해시로 저장 → 409 source_changed', s2.status === 409 && s2.body.error === 'source_changed');

// 손님(anon)은 메뉴·번역을 직접 못 고친다
const w1 = await rest('/rest/v1/menus?id=eq.cola', { method: 'PATCH', body: { price: 1 } });
const w2 = await rest('/rest/v1/menu_translations', { method: 'POST', body: { menu_id: 'cola', lang: 'en', name: 'x', source: 'owner', source_hash: 'a'.repeat(64), reviewed_at: new Date().toISOString() } });
check('anon: 메뉴·번역 직접 쓰기 불가', w1.status >= 400 && w2.status >= 400, `${w1.status}, ${w2.status}`);
const r1 = await rest('/rest/v1/menu_translations?select=menu_id&limit=1');
check('anon: 번역은 읽을 수 있음', r1.status === 200 && r1.json.length === 1);

// 정리
await call(menuApi, { method: 'POST', query: { action: 'reset-demo' }, headers: auth });
await call(orders, { method: 'DELETE', headers: auth });
const m9 = await getMenu();
check('데모 초기화: 품절·가격·번역 원래대로', !m9.items.some((i) => i.isSoldOut) && m9.items.find((i) => i.id === 'cola').price === 2500
  && m9.translations.en.bibimbap.status === 'draft');
await anon.removeAllChannels();
console.log(failed ? `\n${failed} FAILED` : '\nALL PASSED');
process.exit(failed ? 1 : 0);
