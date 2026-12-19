import { test } from 'node:test';
import assert from 'node:assert/strict';
import orders, { normalizeItems, payloadHash } from '../api/orders.js';

const env = { SUPABASE_URL: 'https://x.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'service' };
const ORDER_ID = '11111111-2222-4333-8444-555555555555';
const TOKEN = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';
const dbOrder = {
  id: ORDER_ID, table_no: 5, status: 'received', total: 19000, created_at: '2026-12-18T12:00:00Z',
  items: [{ menu_id: 'bibimbap', name_ko: '비빔밥', unit_price: 9500, qty: 2 }],
};

function mockRes() {
  return {
    statusCode: 0, headers: {}, body: undefined, ended: false,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.body = b; return this; },
    end() { this.ended = true; return this; },
    setHeader(k, v) { this.headers[k] = v; },
  };
}

/// 가짜 Supabase: 경로별 응답을 정하고, 받은 요청을 기록한다
function fakeSupabase(routes) {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    const u = new URL(url);
    const call = { path: u.pathname, query: u.search, method: init.method ?? 'GET', headers: init.headers,
      body: init.body ? JSON.parse(init.body) : undefined };
    calls.push(call);
    for (const [match, reply] of routes) {
      if (match(call)) {
        const { status = 200, json } = typeof reply === 'function' ? reply(call) : reply;
        return { ok: status < 400, status, json: async () => json, text: async () => JSON.stringify(json ?? '') };
      }
    }
    return { ok: false, status: 404, json: async () => ({}), text: async () => '' };
  };
  return { fetchImpl, calls };
}
let ip = 0;
const req = (extra) => ({ headers: { 'x-real-ip': `10.1.0.${++ip}` }, ...extra });
const validBody = () => ({ table: 5, idempotencyKey: '0f8fad5b-d9cb-469f-a165-70867728950e', items: [{ itemId: 'bibimbap', qty: 2 }] });

test('normalizeItems: 같은 품목은 합치고 id 순으로, 잘못된 값은 거절', () => {
  assert.deepEqual(normalizeItems([{ itemId: 'cola', qty: 1 }, { itemId: 'bibimbap', qty: 1 }, { itemId: 'cola', qty: 2 }]),
    [{ id: 'bibimbap', qty: 1 }, { id: 'cola', qty: 3 }]);
  for (const bad of [[], 'x', [{ itemId: 'cola', qty: 0 }], [{ itemId: 'cola', qty: 1.5 }], [{ itemId: 'Cola!', qty: 1 }],
    [{ itemId: 'cola', qty: 30 }, { itemId: 'cola', qty: 30 }], [{ itemId: 'cola', qty: 1, price: 1 }].map(() => ({ qty: 1 }))]) {
    assert.equal(normalizeItems(bad), null, JSON.stringify(bad));
  }
});

test('payloadHash: 줄 순서가 달라도 같은 장바구니면 같은 값, 테이블·매장이 다르면 다른 값', () => {
  const items = normalizeItems([{ itemId: 'cola', qty: 1 }, { itemId: 'bibimbap', qty: 2 }]);
  const a = payloadHash('hankki', 5, items);
  const b = payloadHash('hankki', 5, normalizeItems([{ itemId: 'bibimbap', qty: 2 }, { itemId: 'cola', qty: 1 }]));
  assert.equal(a, b);
  assert.notEqual(a, payloadHash('hankki', 6, items)); // 다른 테이블
  assert.notEqual(a, payloadHash('other', 5, items)); // 다른 매장
});

test('POST: 손님이 보낸 가격은 DB로 넘기지 않고, 정규화한 품목과 해시만 보낸다 → 201', async () => {
  const sb = fakeSupabase([[(c) => c.path === '/rest/v1/rpc/create_order',
    { json: { status: 'created', order: dbOrder, order_token: TOKEN } }]]);
  const res = mockRes();
  const body = { ...validBody(), items: [{ itemId: 'bibimbap', qty: 2, price: 100 }], total: 100 };
  await orders(req({ method: 'POST', body }), res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 201);
  const sent = sb.calls[0].body;
  assert.deepEqual(sent.p_items, [{ id: 'bibimbap', qty: 2 }]);
  assert.equal(sent.p_store_id, 'hankki');
  assert.equal(sent.p_payload_hash.length, 64);
  assert.deepEqual(Object.keys(sent).sort(), ['p_idempotency_key', 'p_items', 'p_payload_hash', 'p_store_id', 'p_table_no']);
  assert.equal(sb.calls[0].headers.authorization, 'Bearer service');
  assert.equal(res.body.order.total, 19000);
  assert.equal(res.body.order.lines[0].nameKo, '비빔밥');
  assert.equal(res.body.orderToken, TOKEN);
});

test('POST: 같은 키로 다시 오면 200 + duplicate, 품절 409, 같은 키·다른 내용 409, 모르는 메뉴 400', async () => {
  const cases = [
    [{ status: 'existing', order: dbOrder, order_token: TOKEN }, 200],
    [{ error: 'sold_out', item_ids: ['bibimbap'] }, 409],
    [{ error: 'conflict' }, 409],
    [{ error: 'unknown_item', item_ids: ['pizza'] }, 400],
  ];
  for (const [json, status] of cases) {
    const sb = fakeSupabase([[() => true, { json }]]);
    const res = mockRes();
    await orders(req({ method: 'POST', body: validBody() }), res, { env, fetchImpl: sb.fetchImpl });
    assert.equal(res.statusCode, status, JSON.stringify(json));
  }
});

test('POST: 잘못된 테이블·키·품목은 DB를 부르기 전에 400', async () => {
  for (const patch of [{ table: 0 }, { table: '5' }, { idempotencyKey: 'short-key-123' }, { idempotencyKey: 'has space 1234567890' },
    { items: [] }, { items: [{ itemId: 'cola', qty: 99 }] }]) {
    const sb = fakeSupabase([]);
    const res = mockRes();
    await orders(req({ method: 'POST', body: { ...validBody(), ...patch } }), res, { env, fetchImpl: sb.fetchImpl });
    assert.equal(res.statusCode, 400, JSON.stringify(patch));
    assert.equal(sb.calls.length, 0);
  }
});

test('POST: DB 설정이 없거나 DB가 죽으면 503', async () => {
  const a = mockRes();
  await orders(req({ method: 'POST', body: validBody() }), a, { env: {} });
  assert.equal(a.statusCode, 503);
  const b = mockRes();
  await orders(req({ method: 'POST', body: validBody() }), b, { env, fetchImpl: fakeSupabase([[() => true, { status: 500, json: {} }]]).fetchImpl });
  assert.equal(b.statusCode, 503);
});

test('GET: token은 헤더로, order_secrets와 맞아야 보이고 틀리면 404 (있는지도 알려 주지 않음)', async () => {
  const sb = fakeSupabase([
    [(c) => c.path === '/rest/v1/order_secrets', { json: [{ order_token: TOKEN }] }],
    [(c) => c.path === '/rest/v1/orders', { json: [dbOrder] }],
  ]);
  const get = (id, token) => ({ method: 'GET', query: { id }, headers: { 'x-real-ip': `10.9.0.${++ip}`, 'x-order-token': token } });
  const ok = mockRes();
  await orders(get(ORDER_ID, TOKEN), ok, { env, fetchImpl: sb.fetchImpl });
  assert.equal(ok.statusCode, 200);
  assert.equal(ok.body.order.status, 'received');
  assert.equal(ok.headers['Cache-Control'], 'no-store');
  assert.ok(!sb.calls.some((c) => c.query.includes(TOKEN)), 'token이 DB 조회 URL에 들어가면 안 된다');
  const wrong = mockRes();
  await orders(get(ORDER_ID, 'bbbbbbbb-bbbb-4ccc-8ddd-eeeeeeeeeeee'), wrong, { env, fetchImpl: sb.fetchImpl });
  assert.equal(wrong.statusCode, 404);
  const inQuery = mockRes(); // 예전처럼 URL로 보내면 거절
  await orders(req({ method: 'GET', query: { id: ORDER_ID, token: TOKEN } }), inQuery, { env, fetchImpl: sb.fetchImpl });
  assert.equal(inQuery.statusCode, 400);
  const injection = mockRes();
  await orders(get(`${ORDER_ID}&select=*`, TOKEN), injection, { env, fetchImpl: sb.fetchImpl });
  assert.equal(injection.statusCode, 400);
});

const ownerRoutes = (extra = []) => [
  [(c) => c.path === '/auth/v1/user', (c) => (c.headers.authorization === 'Bearer good-jwt'
    ? { json: { id: 'user-1' } } : { status: 401, json: {} })],
  [(c) => c.path === '/rest/v1/owners', { json: [{ store_id: 'hankki' }] }],
  ...extra,
];

test('PATCH: 로그인 안 했거나 토큰이 가짜면 401, DB 함수는 부르지 않는다', async () => {
  for (const headers of [{}, { authorization: 'Bearer fake' }]) {
    const sb = fakeSupabase(ownerRoutes());
    const res = mockRes();
    await orders({ method: 'PATCH', headers, query: { id: ORDER_ID }, body: { from: 'received' } }, res, { env, fetchImpl: sb.fetchImpl });
    assert.equal(res.statusCode, 401);
    assert.ok(!sb.calls.some((c) => c.path.includes('/rpc/')));
  }
});

test('PATCH: 사장님이면 advance_order(매장 포함) 호출, 다른 화면에서 먼저 바꿨으면 409, 다른 매장 주문은 404', async () => {
  const sb = fakeSupabase(ownerRoutes([
    [(c) => c.path === '/rest/v1/rpc/advance_order', (c) => (c.body.p_from === 'received'
      ? { json: { order: { ...dbOrder, status: 'cooking' } } } : { json: { error: 'stale', current_status: 'served' } })],
  ]));
  const auth = { authorization: 'Bearer good-jwt' };
  const ok = mockRes();
  await orders({ method: 'PATCH', headers: auth, query: { id: ORDER_ID }, body: { from: 'received' } }, ok, { env, fetchImpl: sb.fetchImpl });
  assert.equal(ok.statusCode, 200);
  assert.equal(ok.body.order.status, 'cooking');
  assert.equal(sb.calls.find((c) => c.path === '/rest/v1/rpc/advance_order').body.p_store_id, 'hankki');
  const stale = mockRes();
  await orders({ method: 'PATCH', headers: auth, query: { id: ORDER_ID }, body: { from: 'cooking' } }, stale, { env, fetchImpl: sb.fetchImpl });
  assert.equal(stale.statusCode, 409);
  assert.equal(stale.body.currentStatus, 'served');

  const other = fakeSupabase(ownerRoutes([[(c) => c.path === '/rest/v1/rpc/advance_order', { json: { error: 'not_found' } }]]));
  const nf = mockRes();
  await orders({ method: 'PATCH', headers: auth, query: { id: ORDER_ID }, body: { from: 'received' } }, nf, { env, fetchImpl: other.fetchImpl });
  assert.equal(nf.statusCode, 404);
  const bad = mockRes();
  await orders({ method: 'PATCH', headers: auth, query: { id: ORDER_ID }, body: { from: 'served' } }, bad, { env, fetchImpl: sb.fetchImpl });
  assert.equal(bad.statusCode, 400);
});

test('DELETE: 사장님만, 자기 매장 주문만 지운다', async () => {
  const sb = fakeSupabase(ownerRoutes([[(c) => c.method === 'DELETE', { status: 204, json: null }]]));
  const res = mockRes();
  await orders({ method: 'DELETE', headers: { authorization: 'Bearer good-jwt' } }, res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 204);
  assert.match(sb.calls.find((c) => c.method === 'DELETE').query, /store_id=eq\.hankki/);
  const anon = mockRes();
  await orders({ method: 'DELETE', headers: {} }, anon, { env, fetchImpl: sb.fetchImpl });
  assert.equal(anon.statusCode, 401);
});

test('PUT 등 다른 메서드는 405', async () => {
  const res = mockRes();
  await orders({ method: 'PUT', headers: {} }, res, { env });
  assert.equal(res.statusCode, 405);
});

import demoLogin from '../api/demo-login.js';

test('demo-login: 서버가 대신 로그인해 세션만 돌려주고, 비밀번호는 응답에 없다', async () => {
  let sent;
  const fetchImpl = async (url, init) => {
    sent = { url, body: JSON.parse(init.body), headers: init.headers };
    return { ok: true, status: 200, json: async () => ({ access_token: 'at', refresh_token: 'rt', expires_in: 3600, user: { id: 'u' } }) };
  };
  const denv = { SUPABASE_URL: 'https://x.supabase.co/', SUPABASE_ANON_KEY: 'anon', DEMO_OWNER_EMAIL: 'demo@x.dev', DEMO_OWNER_PASSWORD: 'pw-secret' };
  const res = mockRes();
  await demoLogin(req({ method: 'POST' }), res, { env: denv, fetchImpl });
  assert.equal(res.statusCode, 200);
  assert.equal(sent.url, 'https://x.supabase.co/auth/v1/token?grant_type=password');
  assert.equal(sent.body.password, 'pw-secret');
  assert.deepEqual(Object.keys(res.body).sort(), ['access_token', 'expires_in', 'refresh_token']);
  assert.ok(!JSON.stringify(res.body).includes('pw-secret'));
});

test('demo-login: 설정이 없거나 로그인 실패면 503, GET 405, 1분 5회 제한', async () => {
  const a = mockRes(); await demoLogin(req({ method: 'POST' }), a, { env: {} });
  assert.equal(a.statusCode, 503);
  const b = mockRes(); await demoLogin(req({ method: 'GET' }), b, { env: {} });
  assert.equal(b.statusCode, 405);
  const same = { method: 'POST', headers: { 'x-real-ip': '10.200.0.1' } };
  const codes = [];
  for (let i = 0; i < 6; i++) { const r = mockRes(); await demoLogin(same, r, { env: {} }); codes.push(r.statusCode); }
  assert.deepEqual(codes, [503, 503, 503, 503, 503, 429]);
});

// ---- Phase 2 구현 검토 반영 ----
test('POST 응답도 캐시 금지 (orderToken이 들어 있다)', async () => {
  const sb = fakeSupabase([[() => true, { json: { status: 'created', order: dbOrder, order_token: TOKEN } }]]);
  const res = mockRes();
  await orders(req({ method: 'POST', body: validBody() }), res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.headers['Cache-Control'], 'no-store');
});

test('총 수량 100개 초과는 DB에 가기 전에 400', async () => {
  const sb = fakeSupabase([]);
  const res = mockRes();
  const items = [{ itemId: 'cola', qty: 50 }, { itemId: 'sikhye', qty: 50 }, { itemId: 'omija', qty: 1 }];
  await orders(req({ method: 'POST', body: { ...validBody(), items } }), res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 400);
  assert.equal(sb.calls.length, 0);
});

test('깨진 JSON 본문은 400 (Vercel은 req.body를 읽을 때 SyntaxError)', async () => {
  const res = mockRes();
  const bad = { method: 'POST', headers: { 'x-real-ip': '10.77.0.1' }, get body() { throw new SyntaxError('Unexpected token'); } };
  await orders(bad, res, { env });
  assert.equal(res.statusCode, 400);
  assert.equal(res.body.error, 'invalid_json');
});

test('매장 설정 오류(unknown_store)는 손님 탓이 아니므로 503', async () => {
  const sb = fakeSupabase([[() => true, { json: { error: 'unknown_store' } }]]);
  const res = mockRes();
  await orders(req({ method: 'POST', body: validBody() }), res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 503);
});

test('Supabase Auth가 죽으면 401이 아니라 503', async () => {
  const sb = fakeSupabase([[(c) => c.path === '/auth/v1/user', { status: 502, json: {} }]]);
  const res = mockRes();
  await orders({ method: 'PATCH', headers: { authorization: 'Bearer good-jwt', 'x-real-ip': '10.78.0.1' }, query: { id: ORDER_ID }, body: { from: 'received' } },
    res, { env, fetchImpl: sb.fetchImpl });
  assert.equal(res.statusCode, 503);
});

test('DELETE는 IP당 1분 5회까지', async () => {
  const sb = fakeSupabase(ownerRoutes([[(c) => c.method === 'DELETE', { status: 204, json: null }]]));
  const codes = [];
  for (let i = 0; i < 6; i++) {
    const res = mockRes();
    await orders({ method: 'DELETE', headers: { authorization: 'Bearer good-jwt', 'x-real-ip': '10.79.0.1' } }, res, { env, fetchImpl: sb.fetchImpl });
    codes.push(res.statusCode);
  }
  assert.deepEqual(codes, [204, 204, 204, 204, 204, 429]);
});

test('demo-login: 로그인 전에 데모 계정 user_metadata를 비운다 (큰 값으로 토큰을 망가뜨리는 공격 방지)', async () => {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push({ url, method: init.method ?? 'GET', body: init.body });
    if (url.includes('/admin/users?')) return { ok: true, status: 200, json: async () => ({ users: [{ id: 'u1', email: 'demo@x.dev', user_metadata: { junk: 'x'.repeat(20000) } }] }) };
    if (url.includes('/admin/users/u1')) return { ok: true, status: 200, json: async () => ({}) };
    return { ok: true, status: 200, json: async () => ({ access_token: 'at', refresh_token: 'rt', expires_in: 3600 }) };
  };
  const denv = { SUPABASE_URL: 'https://x.supabase.co', SUPABASE_ANON_KEY: 'anon', SUPABASE_SERVICE_ROLE_KEY: 'service',
    DEMO_OWNER_EMAIL: 'demo@x.dev', DEMO_OWNER_PASSWORD: 'pw' };
  const res = mockRes();
  await demoLogin({ method: 'POST', headers: { 'x-real-ip': '10.80.0.1' } }, res, { env: denv, fetchImpl });
  assert.equal(res.statusCode, 200);
  const reset = calls.find((c) => c.method === 'PUT');
  assert.deepEqual(JSON.parse(reset.body), { user_metadata: {} });
  assert.ok(calls.indexOf(reset) < calls.findIndex((c) => c.url.includes('grant_type=password')), '비운 다음 로그인');
});

import maintenance from '../api/maintenance.js';

test('maintenance: CRON_SECRET이 맞을 때만, 하루 지난 데모 주문만 지운다', async () => {
  const sb = fakeSupabase([[(c) => c.method === 'DELETE', { status: 204, json: null }], [() => true, { json: [{ id: 'x' }] }]]);
  const menv = { ...env, CRON_SECRET: 'cron-secret-123' };
  const denied = mockRes();
  await maintenance({ headers: { authorization: 'Bearer wrong-secret-12' } }, denied, { env: menv, fetchImpl: sb.fetchImpl });
  assert.equal(denied.statusCode, 401);
  const noSecret = mockRes();
  await maintenance({ headers: { authorization: 'Bearer undefined' } }, noSecret, { env, fetchImpl: sb.fetchImpl });
  assert.equal(noSecret.statusCode, 401);
  assert.equal(sb.calls.length, 0);
  const ok = mockRes();
  await maintenance({ headers: { authorization: 'Bearer cron-secret-123' } }, ok, { env: menv, fetchImpl: sb.fetchImpl });
  assert.equal(ok.statusCode, 200);
  const del = sb.calls.find((c) => c.method === 'DELETE');
  assert.match(decodeURIComponent(del.query), /store_id=eq\.hankki&created_at=lt\.\d{4}-/);
});
