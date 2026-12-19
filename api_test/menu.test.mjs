import { test } from 'node:test';
import assert from 'node:assert/strict';
import menuApi from '../api/menu.js';
import recommend from '../api/recommend.js';
import { sourceHash } from '../api/_lib/menudb.js';

const env = { SUPABASE_URL: 'https://x.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'service', SUPABASE_ANON_KEY: 'anon' };

function mockRes() {
  return {
    statusCode: 0, headers: {}, body: undefined,
    status(c) { this.statusCode = c; return this; }, json(b) { this.body = b; return this; },
    end() { return this; }, setHeader(k, v) { this.headers[k] = v; },
  };
}

const menus = [
  { id: 'bibimbap', category: 'main', name_ko: '비빔밥', description_ko: '나물 비빔밥', price: 9500, tags: ['vegetarian'], emoji: '🍚', is_sold_out: false, sort: 0 },
  { id: 'jeyuk', category: 'main', name_ko: '제육볶음 정식', description_ko: '매콤한 제육', price: 11000, tags: ['spicy'], emoji: '🍖', is_sold_out: true, sort: 1 },
];
const translations = [
  { menu_id: 'bibimbap', lang: 'en', name: 'Bibimbap', description: 'veg', source: 'owner', source_hash: sourceHash('비빔밥', '나물 비빔밥') },
  { menu_id: 'bibimbap', lang: 'vi', name: 'Cơm trộn', description: '', source: 'seed', source_hash: sourceHash('비빔밥', '나물 비빔밥') },
  { menu_id: 'jeyuk', lang: 'en', name: 'Old name', description: '', source: 'owner', source_hash: sourceHash('예전 이름', '') },
];

/// 가짜 Supabase (경로·메서드별 응답 + 호출 기록)
function fake({ owner = true, ai } = {}) {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    const u = new URL(url);
    const method = init.method ?? 'GET';
    const body = init.body ? JSON.parse(init.body) : undefined;
    calls.push({ path: u.pathname, query: decodeURIComponent(u.search), method, body });
    const reply = (status, json) => ({ ok: status < 400, status, json: async () => json, text: async () => JSON.stringify(json ?? '') });
    if (u.hostname === 'ollama.com') return reply(200, { message: { content: JSON.stringify(ai) } });
    if (u.pathname === '/auth/v1/user') return init.headers.authorization === 'Bearer owner-jwt' && owner ? reply(200, { id: 'u1' }) : reply(401, {});
    if (u.pathname === '/rest/v1/owners') return reply(200, [{ store_id: 'hankki' }]);
    if (u.pathname === '/rest/v1/stores') return reply(200, [{ id: 'hankki', name: '한끼식당', menu_version: 7 }]);
    if (u.pathname === '/rest/v1/menus' && method === 'PATCH') return reply(200, u.search.includes('id=eq.nope') ? [] : [{ id: 'x' }]);
    if (u.pathname === '/rest/v1/menus') return reply(200, u.search.includes('id=eq.nope') ? [] : menus);
    if (u.pathname === '/rest/v1/menu_translations' && method === 'GET') return reply(200, translations);
    if (u.pathname === '/rest/v1/menu_translations') return reply(201, null);
    return reply(404, {});
  };
  return { fetchImpl, calls };
}
let ip = 0;
const req = (extra) => ({ ...extra, headers: { 'x-real-ip': `10.50.0.${++ip}`, ...(extra.headers ?? {}) } });
const ownerReq = (extra) => req({ ...extra, headers: { authorization: 'Bearer owner-jwt' } });

test('GET: 메뉴·품절·버전, 번역 상태(확인됨/초안/한국어가 바뀌어 맞지 않음)', async () => {
  const sb = fake();
  const res = mockRes();
  await menuApi(req({ method: 'GET' }), res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 200);
  assert.equal(res.headers['Cache-Control'], 'no-store');
  assert.equal(res.body.store.version, 7);
  assert.equal(res.body.items.find((i) => i.id === 'jeyuk').isSoldOut, true);
  assert.equal(res.body.translations.en.bibimbap.status, 'reviewed');
  assert.equal(res.body.translations.vi.bibimbap.status, 'draft');
  assert.equal(res.body.translations.en.jeyuk.status, 'stale');
});

test('쓰기는 사장님만: 로그인 없으면 401, DB를 건드리지 않는다', async () => {
  for (const r of [{ method: 'PATCH', query: { id: 'bibimbap' }, body: { isSoldOut: true } },
    { method: 'PUT', query: { id: 'bibimbap' }, body: { en: { name: 'x' } } },
    { method: 'POST', query: { action: 'reset-demo' } }]) {
    const sb = fake();
    const res = mockRes();
    await menuApi(req(r), res, { env, fetchImpl: sb.fetchImpl });
    assert.equal(res.statusCode, 401);
    assert.ok(!sb.calls.some((c) => c.method !== 'GET'), JSON.stringify(r));
  }
});

test('PATCH: 품절·가격·이름·설명만 바꾸고, 다른 칸(tags·emoji·sort·store_id)은 보내지 않는다', async () => {
  const sb = fake();
  const res = mockRes();
  await menuApi(ownerReq({ method: 'PATCH', query: { id: 'bibimbap' },
    body: { isSoldOut: true, price: 9000, nameKo: ' 비빔밥 ', tags: ['x'], emoji: '💣', sort: -1, store_id: 'other' } }),
  res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 200);
  const p = sb.calls.find((c) => c.method === 'PATCH');
  assert.deepEqual(p.body, { is_sold_out: true, price: 9000, name_ko: '비빔밥' });
  assert.match(p.query, /id=eq\.bibimbap&store_id=eq\.hankki/);
});

test('PATCH: 잘못된 값은 400, 없는 메뉴는 404', async () => {
  const bad = [{ price: -1 }, { price: 1.5 }, { price: 2_000_000 }, { isSoldOut: 'yes' }, { nameKo: '' }, { nameKo: 'x'.repeat(41) },
    { descriptionKo: 'x'.repeat(201) }, {}];
  for (const body of bad) {
    const res = mockRes();
    await menuApi(ownerReq({ method: 'PATCH', query: { id: 'bibimbap' }, body }), res, { env, fetchImpl: fake().fetchImpl });
    assert.equal(res.statusCode, 400, JSON.stringify(body));
  }
  const nf = mockRes();
  await menuApi(ownerReq({ method: 'PATCH', query: { id: 'nope' }, body: { price: 1000 } }), nf, { env, fetchImpl: fake().fetchImpl });
  assert.equal(nf.statusCode, 404);
  const badId = mockRes();
  await menuApi(ownerReq({ method: 'PATCH', query: { id: 'x&store_id=eq.other' }, body: { price: 1 } }), badId, { env, fetchImpl: fake().fetchImpl });
  assert.equal(badId.statusCode, 400);
});

test('번역 초안: AI가 만든 초안을 돌려주기만 하고 저장하지 않는다', async () => {
  const sb = fake({ ai: { en: { name: 'Bibimbap', description: 'rice' }, vi: { name: 'Cơm trộn', description: 'cơm' } } });
  const res = mockRes();
  await menuApi(ownerReq({ method: 'POST', query: { id: 'bibimbap', action: 'translate' } }), res,
    { env: { ...env, OLLAMA_API_KEY: 'k' }, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.draft.vi.name, 'Cơm trộn');
  assert.ok(!sb.calls.some((c) => c.path === '/rest/v1/menu_translations' && c.method !== 'GET'));
});

test('번역 초안: AI 답이 이상하면 503 (저장도 안 함)', async () => {
  const sb = fake({ ai: { en: { name: '' } } });
  const res = mockRes();
  await menuApi(ownerReq({ method: 'POST', query: { id: 'bibimbap', action: 'translate' } }), res,
    { env: { ...env, OLLAMA_API_KEY: 'k' }, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 503);
});

test('번역 저장: 사장님 확인(owner) + 지금 한국어 원문의 해시로', async () => {
  const sb = fake();
  const res = mockRes();
  await menuApi(ownerReq({ method: 'PUT', query: { id: 'bibimbap' }, body: { en: { name: 'Bibimbap', description: 'Rice bowl' } } }),
    res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 200);
  const up = sb.calls.find((c) => c.path === '/rest/v1/menu_translations' && c.method === 'POST');
  assert.equal(up.body.length, 1);
  assert.equal(up.body[0].source, 'owner');
  assert.equal(up.body[0].source_hash, sourceHash('비빔밥', '나물 비빔밥'));
  const empty = mockRes();
  await menuApi(ownerReq({ method: 'PUT', query: { id: 'bibimbap' }, body: { en: { name: '' } } }), empty, { env, fetchImpl: fake().fetchImpl });
  assert.equal(empty.statusCode, 400);
});

test('데모 초기화: 메뉴(품절 해제)와 기본 번역(seed)을 다시 넣는다', async () => {
  const sb = fake();
  const res = mockRes();
  await menuApi(ownerReq({ method: 'POST', query: { action: 'reset-demo' } }), res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 200);
  const menusUp = sb.calls.find((c) => c.path === '/rest/v1/menus' && c.method === 'POST');
  assert.ok(menusUp.body.every((m) => m.is_sold_out === false && m.store_id === 'hankki'));
  const trUp = sb.calls.find((c) => c.path === '/rest/v1/menu_translations' && c.method === 'POST');
  assert.ok(trUp.body.every((t) => t.source === 'seed'));
});

test('추천: 품절 메뉴는 AI가 골라도 빠진다 (DB 메뉴 기준)', async () => {
  const sb = fake({ ai: { message: 'ok', items: [{ id: 'jeyuk', reason: '매콤' }, { id: 'bibimbap', reason: '채식' }] } });
  const res = mockRes();
  await recommend(req({ method: 'POST', body: { query: '아무거나', lang: 'ko' } }), res,
    { env: { ...env, OLLAMA_API_KEY: 'k' }, fetchImpl: sb.fetchImpl });
  assert.equal(res.body.source, 'ai');
  assert.deepEqual(res.body.items.map((i) => i.id), ['bibimbap']);
});
