// 실제 Supabase에 대고 2단계 규칙을 확인한다 (테스트 주문을 넣고 마지막에 지운다).
// 사용: SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY, DEMO_OWNER_EMAIL, DEMO_OWNER_PASSWORD 환경변수
import { randomUUID } from 'node:crypto';
import orders from '../api/orders.js';
import demoLogin from '../api/demo-login.js';

const URL_ = process.env.SUPABASE_URL.replace(/\/$/, '');
const ANON = process.env.SUPABASE_ANON_KEY;
const SERVICE = process.env.SUPABASE_SERVICE_ROLE_KEY;
let failed = 0;
const check = (name, ok, extra = '') => {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${extra ? `  (${extra})` : ''}`);
  if (!ok) failed++;
};

let ipSeq = 0;
async function call(handler, req) {
  const out = { status: 0, body: undefined };
  const res = {
    status(c) { out.status = c; return this; }, json(b) { out.body = b; return this; },
    end() { return this; }, setHeader() {},
  };
  await handler({ headers: { 'x-real-ip': `198.51.100.${++ipSeq % 250}`, ...(req.headers ?? {}) }, ...req, headers: { 'x-real-ip': `198.51.100.${ipSeq % 250}`, ...(req.headers ?? {}) } }, res);
  return out;
}
const rest = async (path, { key = ANON, jwt, method = 'GET', body } = {}) => {
  const r = await fetch(`${URL_}${path}`, {
    method, headers: { apikey: key, authorization: `Bearer ${jwt ?? key}`, 'content-type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  let json = null;
  try { json = await r.json(); } catch {}
  return { status: r.status, json };
};
const post = (body) => call(orders, { method: 'POST', body });
const key = () => randomUUID();

// 1) 주문 생성: 가격은 DB 기준
const k1 = key();
const a = await post({ table: 7, idempotencyKey: k1, items: [{ itemId: 'bibimbap', qty: 2, price: 1 }], total: 1 });
check('주문 생성 201, 합계는 DB 가격(9,500×2)', a.status === 201 && a.body.order.total === 19000, `status ${a.status} total ${a.body?.order?.total}`);
const order = a.body.order;
const token = a.body.orderToken;

// 2) 같은 키 재시도 → 같은 주문
const a2 = await post({ table: 7, idempotencyKey: k1, items: [{ itemId: 'bibimbap', qty: 2 }] });
check('같은 키 재시도는 200 + 같은 주문', a2.status === 200 && a2.body.duplicate && a2.body.order.id === order.id);

// 3) 같은 키 동시 5건 → 1건
const k2 = key();
const burst = await Promise.all(Array.from({ length: 5 }, () => post({ table: 8, idempotencyKey: k2, items: [{ itemId: 'cola', qty: 1 }] })));
const ids = new Set(burst.map((r) => r.body?.order?.id));
check('같은 키 동시 5건 → 주문 1건', ids.size === 1 && burst.filter((r) => r.status === 201).length === 1,
  burst.map((r) => r.status).join(','));

// 4) 같은 키·다른 테이블 → conflict
const c = await post({ table: 9, idempotencyKey: k1, items: [{ itemId: 'bibimbap', qty: 2 }] });
check('같은 키로 다른 테이블 → 409 conflict', c.status === 409 && c.body.error === 'conflict');

// 5) 품절
await rest('/rest/v1/menus?id=eq.omija', { key: SERVICE, method: 'PATCH', body: { is_sold_out: true } });
const s = await post({ table: 7, idempotencyKey: key(), items: [{ itemId: 'omija', qty: 1 }, { itemId: 'cola', qty: 1 }] });
check('품절 메뉴 주문 → 409 sold_out [omija]', s.status === 409 && s.body.error === 'sold_out' && s.body.itemIds?.[0] === 'omija');
await rest('/rest/v1/menus?id=eq.omija', { key: SERVICE, method: 'PATCH', body: { is_sold_out: false } });

// 6) 모르는 메뉴
const u = await post({ table: 7, idempotencyKey: key(), items: [{ itemId: 'pizza', qty: 1 }] });
check('메뉴에 없는 id → 400 unknown_item', u.status === 400 && u.body.error === 'unknown_item');

// 7) 손님 상태 조회 (헤더 token)
const g = await call(orders, { method: 'GET', query: { id: order.id }, headers: { 'x-order-token': token } });
check('손님 상태 조회 200', g.status === 200 && g.body.order.status === 'received');
const g2 = await call(orders, { method: 'GET', query: { id: order.id }, headers: { 'x-order-token': randomUUID() } });
check('틀린 token → 404', g2.status === 404);

// 8) 로그인 안 한 손님(anon 키)이 DB를 직접 만질 수 있는가
const anonOrders = await rest('/rest/v1/orders?select=id');
check('anon: orders 읽기 불가', anonOrders.status >= 400 || (Array.isArray(anonOrders.json) && anonOrders.json.length === 0), `status ${anonOrders.status}`);
const anonSecrets = await rest('/rest/v1/order_secrets?select=order_token');
check('anon: order_secrets 읽기 불가', anonSecrets.status >= 400 || (Array.isArray(anonSecrets.json) && anonSecrets.json.length === 0), `status ${anonSecrets.status}`);
const anonInsert = await rest('/rest/v1/orders', { method: 'POST', body: { store_id: 'hankki', table_no: 1, total: 0, idempotency_key: randomUUID(), payload_hash: '0'.repeat(64) } });
check('anon: orders 직접 쓰기 불가', anonInsert.status >= 400, `status ${anonInsert.status}`);
const anonRpc = await rest('/rest/v1/rpc/create_order', { method: 'POST', body: { p_store_id: 'hankki', p_table_no: 1, p_idempotency_key: randomUUID(), p_payload_hash: '0'.repeat(64), p_items: [{ id: 'cola', qty: 1 }] } });
check('anon: create_order 직접 호출 불가', anonRpc.status >= 400, `status ${anonRpc.status}`);
const anonMenus = await rest('/rest/v1/menus?select=id&limit=1');
check('anon: 메뉴는 읽을 수 있음', anonMenus.status === 200 && anonMenus.json.length === 1);
const anonMenuWrite = await rest('/rest/v1/menus?id=eq.cola', { method: 'PATCH', body: { price: 1 } });
const colaPrice = (await rest('/rest/v1/menus?id=eq.cola&select=price')).json?.[0]?.price;
check('anon: 메뉴 가격 수정 불가', anonMenuWrite.status >= 400 || colaPrice === 2500, `status ${anonMenuWrite.status} price ${colaPrice}`);

// 9) 데모 사장님 로그인 (서버 대행) → 사장님 권한
const login = await call(demoLogin, { method: 'POST' });
check('데모 로그인 → 세션 발급', login.status === 200 && !!login.body.access_token);
const jwt = login.body.access_token;
const ownerOrders = await rest(`/rest/v1/orders?id=eq.${order.id}&select=*`, { jwt });
check('사장님: 자기 매장 주문 읽기', ownerOrders.status === 200 && ownerOrders.json.length === 1);
check('사장님이 읽는 orders에 order_token 컬럼이 없다', ownerOrders.json?.[0] && !('order_token' in ownerOrders.json[0]));
const ownerSecrets = await rest('/rest/v1/order_secrets?select=order_token', { jwt });
check('사장님: order_secrets 읽기 불가', ownerSecrets.status >= 400 || (Array.isArray(ownerSecrets.json) && ownerSecrets.json.length === 0), `status ${ownerSecrets.status}`);
const ownerDirectUpdate = await rest(`/rest/v1/orders?id=eq.${order.id}`, { jwt, method: 'PATCH', body: { total: 1 } });
const totalAfter = (await rest(`/rest/v1/orders?id=eq.${order.id}&select=total`, { key: SERVICE })).json?.[0]?.total;
check('사장님: 주문 금액 직접 수정 불가', totalAfter === 19000, `status ${ownerDirectUpdate.status} total ${totalAfter}`);

// 10) 상태 변경 API
const adv = await call(orders, { method: 'PATCH', query: { id: order.id }, body: { from: 'received' }, headers: { authorization: `Bearer ${jwt}` } });
check('사장님 상태 변경 received→cooking', adv.status === 200 && adv.body.order.status === 'cooking');
const stale = await call(orders, { method: 'PATCH', query: { id: order.id }, body: { from: 'received' }, headers: { authorization: `Bearer ${jwt}` } });
check('이미 바뀐 상태에서 다시 → 409 stale', stale.status === 409 && stale.body.error === 'stale');
const noAuth = await call(orders, { method: 'PATCH', query: { id: order.id }, body: { from: 'cooking' } });
check('로그인 없이 상태 변경 → 401', noAuth.status === 401);
const g3 = await call(orders, { method: 'GET', query: { id: order.id }, headers: { 'x-order-token': token } });
check('손님 화면에도 cooking으로 보인다', g3.body?.order?.status === 'cooking');

// 정리: 테스트 주문 삭제
const del = await call(orders, { method: 'DELETE', headers: { authorization: `Bearer ${jwt}` } });
check('데모 주문 비우기 204', del.status === 204);

console.log(failed ? `\n${failed} FAILED` : '\nALL PASSED');
process.exit(failed ? 1 : 0);
