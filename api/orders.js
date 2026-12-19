// 주문 REST API
//  POST   /api/orders                  손님 주문 { table, idempotencyKey, items: [{ itemId, qty }] }
//  GET    /api/orders?id=..            손님이 자기 주문 상태 확인 (주문할 때 받은 token을 X-Order-Token 헤더로)
//  PATCH  /api/orders?id=..            사장님: 상태 한 단계 앞으로 { from } (Authorization: Bearer <로그인 토큰>)
//  DELETE /api/orders                  사장님: 데모 주문 비우기
// 가격·품절·중복은 DB 함수(create_order)가 판단한다. 여기서는 입력 모양과 권한만 확인한다.
import { createHash, timingSafeEqual } from 'node:crypto';
import { rpc, select, remove, userFromJwt, ownerStore, DbUnavailable, STORE_ID } from './_lib/supabase.js';
import { allow, clientIp } from './_lib/ratelimit.js';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const KEY = /^[A-Za-z0-9-]{16,100}$/; // 앱은 UUID(36자)를 쓴다 — 짧아서 추측 가능한 키는 거절

export default async function handler(req, res, deps = {}) {
  res.setHeader('Cache-Control', 'no-store'); // 주문 응답에는 비밀값(orderToken)이 있다 — 어디에도 캐시되면 안 된다
  try {
    switch (req.method) {
      case 'POST': return await placeOrder(req, res, deps);
      case 'GET': return await orderStatus(req, res, deps);
      case 'PATCH': return await advance(req, res, deps);
      case 'DELETE': return await clearDemo(req, res, deps);
      default: return res.status(405).json({ error: 'method_not_allowed' });
    }
  } catch (e) {
    console.error('[orders]', e.message);
    if (e instanceof DbUnavailable) return res.status(503).json({ error: 'db_unavailable' });
    if (e instanceof SyntaxError) return res.status(400).json({ error: 'invalid_json' }); // Vercel이 깨진 JSON 본문을 읽을 때
    return res.status(500).json({ error: 'server_error' });
  }
}

// Vercel은 req.body를 읽는 순간 JSON을 해석하고, 깨졌으면 그때 예외가 난다
const bodyOf = (req) => req.body ?? {};

// 같은 품목이 여러 줄로 와도 합치고, id 순으로 정렬한 "id:qty" 목록 — 같은 장바구니면 항상 같은 값
export function normalizeItems(items) {
  if (!Array.isArray(items) || items.length === 0 || items.length > 30) return null;
  const merged = new Map();
  for (const it of items) {
    const id = it?.itemId;
    const qty = it?.qty;
    if (typeof id !== 'string' || !/^[a-z0-9-]{1,40}$/.test(id)) return null;
    if (!Number.isInteger(qty) || qty < 1 || qty > 50) return null;
    merged.set(id, (merged.get(id) ?? 0) + qty);
  }
  let total = 0;
  for (const qty of merged.values()) {
    if (qty > 50) return null;
    total += qty;
  }
  if (total > 100) return null; // DB와 같은 상한 (주문당 총 100개)
  // 로캘에 따라 달라지지 않게 코드포인트 순으로 정렬 — 같은 장바구니면 어디서나 같은 해시
  return [...merged].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).map(([id, qty]) => ({ id, qty }));
}

// 매장·테이블까지 넣는다: 같은 키로 다른 테이블 주문을 보내면 "같은 주문"이 아니라 conflict가 되게
export const payloadHash = (store, table, items) =>
  createHash('sha256').update(`${store}|${table}|${items.map((i) => `${i.id}:${i.qty}`).join(',')}`).digest('hex');

async function placeOrder(req, res, deps) {
  if (!allow(`orders:${clientIp(req)}`, { limit: 20 })) return res.status(429).json({ error: 'rate_limited' });
  const body = bodyOf(req);
  const table = body.table;
  if (!Number.isInteger(table) || table < 1 || table > 99) return res.status(400).json({ error: 'invalid_table' });
  if (typeof body.idempotencyKey !== 'string' || !KEY.test(body.idempotencyKey)) {
    return res.status(400).json({ error: 'invalid_key' });
  }
  const items = normalizeItems(body.items);
  if (!items) return res.status(400).json({ error: 'invalid_items' });

  const result = await rpc('create_order', {
    p_store_id: STORE_ID,
    p_table_no: table,
    p_idempotency_key: body.idempotencyKey,
    p_payload_hash: payloadHash(STORE_ID, table, items),
    p_items: items,
  }, deps);

  if (result?.error) {
    // 매장 설정 문제는 손님 탓이 아니므로 503, 나머지(unknown_item, invalid_items …)는 입력 문제
    const status = { sold_out: 409, conflict: 409, invalid_store: 503, unknown_store: 503 }[result.error] ?? 400;
    return res.status(status).json({ error: result.error, itemIds: result.item_ids ?? [] });
  }
  return res.status(result.status === 'created' ? 201 : 200).json({
    order: toClient(result.order),
    orderToken: result.order_token,
    duplicate: result.status === 'existing',
  });
}

async function orderStatus(req, res, deps) {
  // 손님 화면이 5초마다 묻는다(분당 12회/주문). 매장 Wi-Fi는 손님 여럿이 같은 IP라 넉넉하게
  if (!allow(`order-status:${clientIp(req)}`, { limit: 240 })) return res.status(429).json({ error: 'rate_limited' });
  // token은 URL이 아니라 헤더로 받는다 (URL은 방문 기록·접속 로그·Referer에 남는다)
  const id = req.query?.id;
  const token = req.headers?.['x-order-token'];
  if (typeof id !== 'string' || !UUID.test(id) || typeof token !== 'string' || !UUID.test(token)) {
    return res.status(400).json({ error: 'invalid_query' });
  }
  // 비밀값은 orders가 아닌 order_secrets에 있다 (사장님 화면·Realtime으로 새지 않게)
  const secret = await select(`order_secrets?order_id=eq.${id}&select=order_token`, deps);
  const stored = secret?.[0]?.order_token;
  if (!stored || !sameSecret(stored, token)) return res.status(404).json({ error: 'not_found' }); // 틀리면 있는지도 알려 주지 않음
  const rows = await select(
    `orders?id=eq.${id}&select=id,table_no,status,total,created_at,items:order_items(menu_id,name_ko,unit_price,qty)` +
      '&order_items.order=id.asc',
    deps,
  );
  if (!rows?.length) return res.status(404).json({ error: 'not_found' });
  return res.status(200).json({ order: toClient(rows[0]) });
}

// 비교에 걸리는 시간으로 값을 추측하지 못하게 (길이가 같을 때만 비교)
function sameSecret(a, b) {
  const x = Buffer.from(String(a).toLowerCase());
  const y = Buffer.from(String(b).toLowerCase());
  return x.length === y.length && timingSafeEqual(x, y);
}

async function requireOwner(req, deps) {
  const auth = req.headers?.authorization ?? '';
  const jwt = auth.startsWith('Bearer ') ? auth.slice(7).trim() : '';
  const user = await userFromJwt(jwt, deps);
  if (!user?.id) return null;
  return ownerStore(user.id, deps);
}

async function advance(req, res, deps) {
  if (!allow(`orders-patch:${clientIp(req)}`, { limit: 60 })) return res.status(429).json({ error: 'rate_limited' });
  const store = await requireOwner(req, deps);
  if (!store) return res.status(401).json({ error: 'owner_only' });
  const id = req.query?.id;
  const from = bodyOf(req).from;
  if (typeof id !== 'string' || !UUID.test(id)) return res.status(400).json({ error: 'invalid_id' });
  if (!['received', 'cooking'].includes(from)) return res.status(400).json({ error: 'invalid_transition' });
  // 매장 확인은 DB 함수가 한 번 더 한다 (where id = .. and store_id = ..) — 다른 매장 주문은 not_found
  const result = await rpc('advance_order', { p_order_id: id, p_store_id: store, p_from: from }, deps);
  if (result?.error === 'not_found') return res.status(404).json({ error: 'not_found' });
  if (result?.error === 'stale') return res.status(409).json({ error: 'stale', currentStatus: result.current_status }); // 다른 화면에서 먼저 바꿈
  if (result?.error) return res.status(400).json({ error: result.error });
  return res.status(200).json({ order: toClient(result.order) });
}

async function clearDemo(req, res, deps) {
  if (!allow(`orders-delete:${clientIp(req)}`, { limit: 5 })) return res.status(429).json({ error: 'rate_limited' });
  const store = await requireOwner(req, deps);
  if (!store) return res.status(401).json({ error: 'owner_only' });
  await remove(`orders?store_id=eq.${encodeURIComponent(store)}`, deps);
  return res.status(204).end();
}

export function toClient(o) {
  return {
    id: o.id,
    table: o.table_no,
    status: o.status,
    total: o.total,
    createdAt: o.created_at,
    lines: (o.items ?? []).map((i) => ({ itemId: i.menu_id, nameKo: i.name_ko, unitPrice: i.unit_price, qty: i.qty })),
  };
}
