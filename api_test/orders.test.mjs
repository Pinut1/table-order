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
        return { ok: status < 400, status, json: async () => json };
      }
    }
    return { ok: false, status: 404, json: async () => ({}) };
  };
  return { fetchImpl, calls };
}
let ip = 0;
const req = (extra) => ({ headers: { 'x-real-ip': `10.1.0.${++ip}` }, ...extra });
const validBody = () => ({ table: 5, idempotencyKey: 'key-12345678', items: [{ itemId: 'bibimbap', qty: 2 }] });

test('normalizeItems: 같은 품목은 합치고 id 순으로, 잘못된 값은 거절', () => {
  assert.deepEqual(normalizeItems([{ itemId: 'cola', qty: 1 }, { itemId: 'bibimbap', qty: 1 }, { itemId: 'cola', qty: 2 }]),
    [{ id: 'bibimbap', qty: 1 }, { id: 'cola', qty: 3 }]);
  for (const bad of [[], 'x', [{ itemId: 'cola', qty: 0 }], [{ itemId: 'cola', qty: 1.5 }], [{ itemId: 'Cola!', qty: 1 }],
    [{ itemId: 'cola', qty: 30 }, { itemId: 'cola', qty: 30 }], [{ itemId: 'cola', qty: 1, price: 1 }].map(() => ({ qty: 1 }))]) {
    assert.equal(normalizeItems(bad), null, JSON.stringify(bad));
  }
});

test('payloadHash: 줄 순서가 달라도 같은 장바구니면 같은 값, 테이블이 다르면 다른 값', () => {
  const a = payloadHash(5, normalizeItems([{ itemId: 'cola', qty: 1 }, { itemId: 'bibimbap', qty: 2 }]));
  const b = payloadHash(5, normalizeItems([{ itemId: 'bibimbap', qty: 2 }, { itemId: 'cola', qty: 1 }]));
  assert.equal(a, b);
  assert.notEqual(a, payloadHash(6, normalizeItems([{ itemId: 'cola', qty: 1 }, { itemId: 'bibimbap', qty: 2 }])));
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
  for (const patch of [{ table: 0 }, { table: '5' }, { idempotencyKey: 'short' }, { idempotencyKey: 'has space 123' },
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

test('GET: id와 token이 둘 다 맞아야 보이고, 틀리면 404 (있는지도 알려 주지 않음)', async () => {
  const sb = fakeSupabase([[(c) => c.query.includes(`order_token=eq.${TOKEN}`), { json: [dbOrder] }], [() => true, { json: [] }]]);
  const ok = mockRes();
  await orders(req({ method: 'GET', query: { id: ORDER_ID, token: TOKEN } }), ok, { env, fetchImpl: sb.fetchImpl });
  assert.equal(ok.statusCode, 200);
  assert.equal(ok.body.order.status, 'received');
  assert.equal(ok.headers['Cache-Control'], 'no-store');
  const wrong = mockRes();
  await orders(req({ method: 'GET', query: { id: ORDER_ID, token: 'bbbbbbbb-bbbb-4ccc-8ddd-eeeeeeeeeeee' } }), wrong, { env, fetchImpl: sb.fetchImpl });
  assert.equal(wrong.statusCode, 404);
  const injection = mockRes();
  await orders(req({ method: 'GET', query: { id: `${ORDER_ID}&order_token=neq.x`, token: TOKEN } }), injection, { env, fetchImpl: sb.fetchImpl });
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

test('PATCH: 사장님이면 advance_order 호출, 다른 화면에서 먼저 바꿨으면 409, 다른 매장 주문은 404', async () => {
  const sb = fakeSupabase(ownerRoutes([
    [(c) => c.path === '/rest/v1/orders', { json: [{ id: ORDER_ID }] }],
    [(c) => c.path === '/rest/v1/rpc/advance_order', (c) => (c.body.p_from === 'received'
      ? { json: { order: { ...dbOrder, status: 'cooking' } } } : { json: { error: 'stale' } })],
  ]));
  const auth = { authorization: 'Bearer good-jwt' };
  const ok = mockRes();
  await orders({ method: 'PATCH', headers: auth, query: { id: ORDER_ID }, body: { from: 'received' } }, ok, { env, fetchImpl: sb.fetchImpl });
  assert.equal(ok.statusCode, 200);
  assert.equal(ok.body.order.status, 'cooking');
  const stale = mockRes();
  await orders({ method: 'PATCH', headers: auth, query: { id: ORDER_ID }, body: { from: 'cooking' } }, stale, { env, fetchImpl: sb.fetchImpl });
  assert.equal(stale.statusCode, 409);

  const other = fakeSupabase(ownerRoutes([[(c) => c.path === '/rest/v1/orders', { json: [] }]]));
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
